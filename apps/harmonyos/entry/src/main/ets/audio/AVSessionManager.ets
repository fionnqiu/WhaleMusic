import { avSession } from '@kit.AVSessionKit';
import { common, wantAgent } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Track } from '../bridge/WhaleCoreBridge';

const DOMAIN = 0x0026;

export interface AVSessionCallbacks {
  onPlay: () => void;
  onPause: () => void;
  onStop: () => void;
  onNext: () => void;
  onPrevious: () => void;
  onSeek: (timeMs: number) => void;
  onToggleFavorite: (assetId: string) => void;
  onSetLoopMode: (mode: avSession.LoopMode) => void;
  onSetTargetLoopMode: (mode: avSession.LoopMode) => void;
}

export interface AVMetadataPayload {
  track: Track;
  durationMs: number;
  rawLyric: string;
  singleLyricText: string;
  previousAssetId?: string;
  nextAssetId?: string;
}

export interface AVPlaybackStatePayload {
  isPlaying: boolean;
  isBuffering: boolean;
  positionMs: number;
  durationMs: number;
  isFavorite: boolean;
  loopMode: avSession.LoopMode;
}

/**
 * Coordinates HarmonyOS Media Controller (`avSession`) metadata, playback state,
 * Live Window (实况窗) capsule sync, lock-screen/control-center transport buttons,
 * and progress scrubbing.
 *
 * Uses a single serialized IPC queue with monotonic sequence numbers so rapid track
 * switches, duration updates, and async lyric fetches can never overwrite newer
 * playback state in the Live Window.
 */
export class AVSessionManager {
  private session: avSession.AVSession | null = null;
  private initialized: boolean = false;
  private fallbackCover: image.PixelMap | null = null;
  private syncChain: Promise<void> = Promise.resolve();
  private metaSeq: number = 0;
  private stateSeq: number = 0;
  private lyricSeq: number = 0;
  private lastAssetId: string = '';
  private pendingMeta: AVMetadataPayload | null = null;
  private pendingState: AVPlaybackStatePayload | null = null;

  /**
   * 规范化封面地址：补全协议头并将 http 升级为 https，避免系统播控中心/实况窗因明文 HTTP 或无效空串拒绝更新整条元数据。
   */
  private normalizeArtworkUrl(url?: string): string {
    const trimmed = (url ?? '').trim();
    if (trimmed.length === 0) {
      return '';
    }
    if (trimmed.startsWith('//')) {
      return `https:${trimmed}`;
    }
    if (trimmed.startsWith('http://')) {
      return `https://${trimmed.slice(7)}`;
    }
    if (trimmed.startsWith('https://') || trimmed.startsWith('file://') || trimmed.startsWith('/')) {
      return trimmed;
    }
    return '';
  }

  /**
   * 预解码应用品牌图标作为兜底封面 PixelMap：当本地音频无封面或外链封面被系统拒绝时，
   * 用兜底图主动覆盖实况窗旧封面，防止切歌后实况窗残留上一首歌曲的封面。
   */
  private async loadFallbackCover(context: common.UIAbilityContext): Promise<void> {
    if (this.fallbackCover !== null) {
      return;
    }
    let imgSource: image.ImageSource | null = null;
    try {
      const bytes = await context.resourceManager.getMediaContent($r('app.media.whale_logo').id);
      const buffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
      imgSource = image.createImageSource(buffer);
      this.fallbackCover = await imgSource.createPixelMap({
        desiredSize: { width: 256, height: 256 }
      });
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleAVSession', 'loadFallbackCover warning: %{public}s', JSON.stringify(err));
    } finally {
      if (imgSource !== null) {
        try {
          await imgSource.release();
        } catch (_err) {
          // Ignore imageSource release failure.
        }
      }
    }
  }

  async init(context: common.UIAbilityContext | undefined, callbacks: AVSessionCallbacks): Promise<void> {
    if (this.initialized || context === undefined) {
      return;
    }
    try {
      const created = await avSession.createAVSession(context, 'WhaleMusic', 'audio');
      this.session = created;
      created.on('play', () => {
        callbacks.onPlay();
      });
      created.on('pause', () => {
        callbacks.onPause();
      });
      created.on('stop', () => {
        callbacks.onStop();
      });
      created.on('playNext', () => {
        callbacks.onNext();
      });
      created.on('playPrevious', () => {
        callbacks.onPrevious();
      });
      created.on('seek', (time: number) => {
        callbacks.onSeek(time);
      });
      created.on('toggleFavorite', (assetId: string) => {
        callbacks.onToggleFavorite(assetId);
      });
      // 注册系统播控中心/实况窗循环模式切换回调，使灵动胶囊卡片可直接控制顺序/单曲/列表/随机模式
      created.on('setLoopMode', (mode: avSession.LoopMode) => {
        callbacks.onSetLoopMode(mode);
      });
      try {
        created.on('setTargetLoopMode', (mode: avSession.LoopMode) => {
          callbacks.onSetTargetLoopMode(mode);
        });
      } catch (_err) {
        // 部分系统版本若未开放 target 事件则降级使用 setLoopMode
      }
      try {
        await created.setSupportedLoopModes([
          avSession.LoopMode.LOOP_MODE_SEQUENCE,
          avSession.LoopMode.LOOP_MODE_SINGLE,
          avSession.LoopMode.LOOP_MODE_LIST,
          avSession.LoopMode.LOOP_MODE_SHUFFLE
        ]);
      } catch (err) {
        hilog.warn(DOMAIN, 'WhaleAVSession', 'setSupportedLoopModes warning: %{public}s', JSON.stringify(err));
      }
      // 绑定点击实况窗/播控卡片直达应用主界面
      try {
        const launchInfo: wantAgent.WantAgentInfo = {
          wants: [
            {
              bundleName: context.abilityInfo.bundleName,
              abilityName: context.abilityInfo.name
            }
          ],
          actionType: wantAgent.OperationType.START_ABILITY,
          requestCode: 0,
          actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
        };
        const agent = await wantAgent.getWantAgent(launchInfo);
        await created.setLaunchAbility(agent);
      } catch (err) {
        hilog.warn(DOMAIN, 'WhaleAVSession', 'setLaunchAbility warning: %{public}s', JSON.stringify(err));
      }
      await created.activate();
      this.initialized = true;
      hilog.info(DOMAIN, 'WhaleAVSession', 'AVSession activated');

      // 异步准备兜底图标，不阻塞初始化后的首次状态回放
      this.loadFallbackCover(context).catch(() => {});

      // 若初始化完成前已有待同步的曲目与播放状态，立即按顺序补刷到实况窗
      if (this.pendingMeta !== null) {
        this.setMetadata(this.pendingMeta);
      }
      if (this.pendingState !== null) {
        this.setPlaybackState(this.pendingState);
      }
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleAVSession', 'AVSession init failed: %{public}s', JSON.stringify(err));
    }
  }

  /**
   * 在起播/恢复播放时重新激活会话，确保被其他媒体应用抢占后实况窗能够立即切回 WhaleMusic 当前曲目。
   */
  ensureActivated(): void {
    if (this.session === null) {
      return;
    }
    this.syncChain = this.syncChain.then(async () => {
      if (this.session === null) {
        return;
      }
      try {
        await this.session.activate();
      } catch (_err) {
        // Ignore redundant activate errors when session is already active.
      }
    });
  }

  private buildMetadata(payload: AVMetadataPayload, coverMode: 'normal' | 'fallback' | 'omit'): avSession.AVMetadata {
    const track = payload.track;
    const assetId = (track.uid ?? '').trim() || `${track.plugin_id}_${track.raw_id}` || 'whale_track';
    const title = (track.title ?? '').trim() || '未知歌曲';
    const artist = (track.artist ?? '').trim() || '未知歌手';
    const album = (track.album ?? '').trim() || 'WhaleMusic';
    const resolvedDur = payload.durationMs > 0
      ? payload.durationMs
      : Math.round((track.duration_sec ?? 0) * 1000);

    const meta: avSession.AVMetadata = {
      assetId: assetId,
      title: title,
      artist: artist,
      author: artist,
      album: album,
      duration: Math.max(0, Math.floor(resolvedDur)),
      // 显式写入空字符串以覆盖上一首歌遗留在实况窗内的完整歌词与单行胶囊歌词
      lyric: payload.rawLyric,
      singleLyricText: payload.singleLyricText
    };

    if (coverMode === 'normal') {
      const normalizedCover = this.normalizeArtworkUrl(track.artwork_url);
      if (normalizedCover.length > 0) {
        meta.mediaImage = normalizedCover;
      } else if (this.fallbackCover !== null) {
        meta.mediaImage = this.fallbackCover;
      }
    } else if (coverMode === 'fallback' && this.fallbackCover !== null) {
      meta.mediaImage = this.fallbackCover;
    }

    if (payload.previousAssetId !== undefined && payload.previousAssetId.trim().length > 0) {
      meta.previousAssetId = payload.previousAssetId.trim();
    }
    if (payload.nextAssetId !== undefined && payload.nextAssetId.trim().length > 0) {
      meta.nextAssetId = payload.nextAssetId.trim();
    }
    return meta;
  }

  setMetadata(payload: AVMetadataPayload): Promise<void> {
    this.pendingMeta = payload;
    const seq = ++this.metaSeq;
    // 任何全量元数据更新都会令此前的单行歌词增量更新作废，防止旧词反向覆盖新歌
    this.lyricSeq++;
    if (this.session === null) {
      return Promise.resolve();
    }
    this.syncChain = this.syncChain.then(async () => {
      if (seq !== this.metaSeq || this.session === null) {
        return;
      }
      const primaryMeta = this.buildMetadata(payload, 'normal');
      try {
        await this.session.setAVMetadata(primaryMeta);
        this.lastAssetId = primaryMeta.assetId;
        return;
      } catch (err) {
        hilog.warn(DOMAIN, 'WhaleAVSession', 'setAVMetadata primary warning: %{public}s', JSON.stringify(err));
      }
      // 若远端封面 URL 被系统校验拒绝，立即降级为兜底图标或无封面重试，确保歌名/歌手/歌词必达实况窗
      if (seq !== this.metaSeq || this.session === null) {
        return;
      }
      try {
        const fallbackMeta = this.buildMetadata(payload, this.fallbackCover !== null ? 'fallback' : 'omit');
        await this.session.setAVMetadata(fallbackMeta);
        this.lastAssetId = fallbackMeta.assetId;
      } catch (err2) {
        hilog.warn(DOMAIN, 'WhaleAVSession', 'setAVMetadata fallback warning: %{public}s', JSON.stringify(err2));
        if (seq !== this.metaSeq || this.session === null) {
          return;
        }
        try {
          const minimalMeta = this.buildMetadata(payload, 'omit');
          await this.session.setAVMetadata(minimalMeta);
          this.lastAssetId = minimalMeta.assetId;
        } catch (err3) {
          hilog.warn(DOMAIN, 'WhaleAVSession', 'setAVMetadata minimal warning: %{public}s', JSON.stringify(err3));
        }
      }
    });
    return this.syncChain;
  }

  /**
   * 仅更新当前曲目的实况窗单行实时歌词，不重复提交封面字段，避免切行时闪烁或重复拉图。
   */
  updateSingleLyric(assetId: string, singleLyricText: string): void {
    const cleanId = assetId.trim();
    if (this.session === null || cleanId.length === 0) {
      return;
    }
    const seq = ++this.lyricSeq;
    const capturedMetaSeq = this.metaSeq;
    if (this.pendingMeta !== null && (this.pendingMeta.track.uid ?? '').trim() === cleanId) {
      this.pendingMeta = {
        track: this.pendingMeta.track,
        durationMs: this.pendingMeta.durationMs,
        rawLyric: this.pendingMeta.rawLyric,
        singleLyricText: singleLyricText,
        previousAssetId: this.pendingMeta.previousAssetId,
        nextAssetId: this.pendingMeta.nextAssetId
      };
    }
    this.syncChain = this.syncChain.then(async () => {
      if (
        seq !== this.lyricSeq
        || capturedMetaSeq !== this.metaSeq
        || this.session === null
        || this.lastAssetId !== cleanId
      ) {
        return;
      }
      try {
        const partial: avSession.AVMetadata = {
          assetId: cleanId,
          singleLyricText: singleLyricText
        };
        await this.session.setAVMetadata(partial);
      } catch (_err) {
        // Ignore transient single-lyric update failures.
      }
    });
  }

  setPlaybackState(payload: AVPlaybackStatePayload): Promise<void> {
    this.pendingState = payload;
    const seq = ++this.stateSeq;
    if (this.session === null) {
      return Promise.resolve();
    }
    this.syncChain = this.syncChain.then(async () => {
      if (seq !== this.stateSeq || this.session === null) {
        return;
      }
      try {
        let playbackState = avSession.PlaybackState.PLAYBACK_STATE_PAUSE;
        if (payload.isPlaying) {
          playbackState = avSession.PlaybackState.PLAYBACK_STATE_PLAY;
        } else if (payload.isBuffering) {
          playbackState = avSession.PlaybackState.PLAYBACK_STATE_BUFFERING;
        }
        const state: avSession.AVPlaybackState = {
          state: playbackState,
          // HarmonyOS AVSession 参数校验要求 speed > 0（传入 0 会触发 401 拒绝整次更新）；
          // 暂停/缓冲状态已由 state 字段告知系统停止外推进度，此处固定传 1.0。
          speed: 1.0,
          position: {
            elapsedTime: Math.max(0, Math.floor(payload.positionMs)),
            updateTime: Date.now()
          },
          duration: Math.max(0, Math.floor(payload.durationMs)),
          loopMode: payload.loopMode,
          isFavorite: payload.isFavorite
        };
        await this.session.setAVPlaybackState(state);
      } catch (err) {
        hilog.warn(DOMAIN, 'WhaleAVSession', 'setAVPlaybackState warning: %{public}s', JSON.stringify(err));
      }
    });
    return this.syncChain;
  }

  async release(): Promise<void> {
    this.pendingMeta = null;
    this.pendingState = null;
    this.lastAssetId = '';
    if (this.fallbackCover !== null) {
      try {
        await this.fallbackCover.release();
      } catch (_err) {
        // Ignore pixelMap release errors during teardown.
      }
      this.fallbackCover = null;
    }
    if (this.session === null) {
      return;
    }
    try {
      this.session.off('play');
      this.session.off('pause');
      this.session.off('stop');
      this.session.off('playNext');
      this.session.off('playPrevious');
      this.session.off('seek');
      this.session.off('toggleFavorite');
      this.session.off('setLoopMode');
      try {
        this.session.off('setTargetLoopMode');
      } catch (_err) {
        // Ignore if not registered on older OS builds.
      }
      await this.session.deactivate();
      await this.session.destroy();
    } catch (_err) {
      // Ignore cleanup errors during Ability teardown.
    }
    this.session = null;
    this.initialized = false;
  }
}
