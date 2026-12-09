import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PlayableSource } from '../bridge/WhaleCoreBridge';

const DOMAIN = 0x0026;

export interface PlayerEventHandlers {
  onStateChange: (state: media.AVPlayerState, isPlaying: boolean) => void;
  onTimeUpdate: (timeMs: number) => void;
  onDurationUpdate: (durationMs: number) => void;
  onCompleted: () => void;
  onError: (message: string) => void;
  onAudioInterruptState?: (isPlaying: boolean) => void;
}

/**
 * Native HarmonyOS AVPlayer wrapper supporting:
 * - Remote HTTP streams with custom headers via `media.createMediaSourceWithUrl` + `setMediaSource`
 * - Local files via direct `avPlayer.url` (or `fd://` when opening raw sandbox paths)
 * - Configurable audio concurrency (`CONCURRENCY_MIX_WITH_OTHERS`) & interrupt auto-resume
 */
export class HarmonyAudioPlayer {
  private player: media.AVPlayer | null = null;
  private currentState: media.AVPlayerState = 'idle';
  private openLocalFd: number = -1;
  private handlers: PlayerEventHandlers | null = null;
  private playGeneration: number = 0;
  private activeSourceGen: number = 0;
  private isResetting: boolean = false;
  private opChain: Promise<void> = Promise.resolve();
  private mixWithOthers: boolean = false;
  private autoResumeAfterInterrupt: boolean = true;
  private pausedByAudioInterrupt: boolean = false;
  private audioSessionMgr: audio.AudioSessionManager | null = null;

  private getAudioSessionManager(): audio.AudioSessionManager | null {
    if (this.audioSessionMgr !== null) {
      return this.audioSessionMgr;
    }
    try {
      this.audioSessionMgr = audio.getAudioManager().getSessionManager();
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleAudio', 'getSessionManager failed: %{public}s', String(err));
    }
    return this.audioSessionMgr;
  }

  /**
   * 实时应用「与其他应用同时播放」及「自动续播」音频焦点策略：
   * - 开启同时播放时激活系统 CONCURRENCY_MIX_WITH_OTHERS 会话，允许与其他应用混音；
   * - 关闭时停用混音会话，回归标准独占音频焦点并交由 audioInterrupt 事件处理打断与自动续播。
   */
  async setAudioFocusPolicy(mixWithOthers: boolean, autoResumeAfterInterrupt: boolean): Promise<void> {
    this.mixWithOthers = mixWithOthers;
    this.autoResumeAfterInterrupt = autoResumeAfterInterrupt;
    if (mixWithOthers) {
      this.pausedByAudioInterrupt = false;
    }
    await this.syncAudioSessionStrategy();
  }

  private async syncAudioSessionStrategy(): Promise<void> {
    const mgr = this.getAudioSessionManager();
    if (mgr === null) {
      return;
    }
    try {
      if (this.mixWithOthers) {
        await mgr.activateAudioSession({
          concurrencyMode: audio.AudioConcurrencyMode.CONCURRENCY_MIX_WITH_OTHERS
        });
      } else if (mgr.isAudioSessionActivated()) {
        await mgr.deactivateAudioSession();
      }
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleAudio', 'syncAudioSessionStrategy warning: %{public}s', String(err));
    }
  }

  async ensureCreated(handlers: PlayerEventHandlers): Promise<media.AVPlayer> {
    this.handlers = handlers;
    if (this.player !== null) {
      return this.player;
    }
    const avPlayer = await media.createAVPlayer();
    this.player = avPlayer;

    avPlayer.on('stateChange', (state: media.AVPlayerState) => {
      this.currentState = state;
      hilog.info(DOMAIN, 'WhaleAudio', 'AVPlayer state -> %{public}s', state);
      const eventGen = this.activeSourceGen;
      if (this.isResetting || eventGen !== this.playGeneration) {
        return;
      }
      if (state === 'initialized') {
        // 显式声明音乐流类型，确保音频焦点策略、音量通道与后台 AUDIO_PLAYBACK 一致性校验准确
        try {
          avPlayer.audioRendererInfo = {
            usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
            rendererFlags: 0
          };
        } catch (_infoErr) {
          // Ignore if renderer info is already set or unsupported on simulator.
        }
        avPlayer.prepare().catch((err: BusinessError) => {
          if (eventGen === this.playGeneration && !this.isResetting) {
            this.handlers?.onError(`Prepare failed: ${err.message}`);
          }
        });
      } else if (state === 'prepared') {
        if (avPlayer.duration > 0) {
          this.handlers?.onDurationUpdate(avPlayer.duration);
        }
        avPlayer.play().catch((err: BusinessError) => {
          if (eventGen === this.playGeneration && !this.isResetting) {
            this.handlers?.onError(`Play failed: ${err.message}`);
          }
        });
      } else if (state === 'completed') {
        this.pausedByAudioInterrupt = false;
        this.handlers?.onCompleted();
      }
      const isPlaying = state === 'playing';
      this.handlers?.onStateChange(state, isPlaying);
    });

    avPlayer.on('audioInterrupt', (interruptEvent: audio.InterruptEvent) => {
      hilog.info(
        DOMAIN,
        'WhaleAudio',
        'audioInterrupt force=%{public}d hint=%{public}d mix=%{public}s autoResume=%{public}s',
        interruptEvent.forceType,
        interruptEvent.hintType,
        String(this.mixWithOthers),
        String(this.autoResumeAfterInterrupt)
      );
      // 开启「与其他应用同时播放」时忽略外源暂停提示，保持混音不中断
      if (this.mixWithOthers) {
        return;
      }
      const hint = interruptEvent.hintType;
      if (interruptEvent.forceType === audio.InterruptForceType.INTERRUPT_FORCE) {
        if (hint === audio.InterruptHint.INTERRUPT_HINT_PAUSE || hint === audio.InterruptHint.INTERRUPT_HINT_STOP) {
          if (this.currentState === 'playing' || this.currentState === 'prepared') {
            this.pausedByAudioInterrupt = true;
          }
          this.handlers?.onAudioInterruptState?.(false);
        } else if (hint === audio.InterruptHint.INTERRUPT_HINT_DUCK) {
          try {
            avPlayer.setVolume(0.25);
          } catch (_volErr) {
            // Ignore volume duck failure.
          }
        } else if (hint === audio.InterruptHint.INTERRUPT_HINT_UNDUCK) {
          try {
            avPlayer.setVolume(1.0);
          } catch (_volErr) {
            // Ignore volume unduck failure.
          }
        }
      } else if (interruptEvent.forceType === audio.InterruptForceType.INTERRUPT_SHARE) {
        if (hint === audio.InterruptHint.INTERRUPT_HINT_PAUSE || hint === audio.InterruptHint.INTERRUPT_HINT_STOP) {
          if (this.currentState === 'playing') {
            this.pausedByAudioInterrupt = true;
            avPlayer.pause().catch(() => {});
            this.handlers?.onAudioInterruptState?.(false);
          }
        } else if (hint === audio.InterruptHint.INTERRUPT_HINT_RESUME) {
          const shouldResume = this.autoResumeAfterInterrupt && this.pausedByAudioInterrupt;
          this.pausedByAudioInterrupt = false;
          if (shouldResume && this.currentState === 'paused') {
            avPlayer.play().then(() => {
              this.handlers?.onAudioInterruptState?.(true);
            }).catch(() => {});
          }
        }
      }
    });

    // 监听音频输出设备变更（如蓝牙/有线耳机断开时自动暂停，防止意外外放）
    avPlayer.on('audioOutputDeviceChangeWithInfo', (changeInfo: audio.AudioStreamDeviceChangeInfo) => {
      if (changeInfo.changeReason === audio.AudioStreamDeviceChangeReason.REASON_OLD_DEVICE_UNAVAILABLE) {
        if (this.currentState === 'playing') {
          this.pausedByAudioInterrupt = false;
          avPlayer.pause().then(() => {
            this.handlers?.onAudioInterruptState?.(false);
          }).catch(() => {});
        }
      }
    });

    avPlayer.on('timeUpdate', (timeMs: number) => {
      if (this.isResetting || this.activeSourceGen !== this.playGeneration) {
        return;
      }
      this.handlers?.onTimeUpdate(timeMs);
    });

    avPlayer.on('durationUpdate', (durationMs: number) => {
      if (this.isResetting || this.activeSourceGen !== this.playGeneration) {
        return;
      }
      this.handlers?.onDurationUpdate(durationMs);
    });

    avPlayer.on('error', (err: BusinessError) => {
      hilog.error(DOMAIN, 'WhaleAudio', 'AVPlayer error code=%{public}d msg=%{public}s', err.code, err.message);
      if (this.isResetting || this.activeSourceGen !== this.playGeneration) {
        return;
      }
      this.handlers?.onError(`Playback error (${err.code}): ${err.message}`);
    });

    return avPlayer;
  }

  private closeOpenFd(): void {
    if (this.openLocalFd >= 0) {
      try {
        fileIo.closeSync(this.openLocalFd);
      } catch (_err) {
        // Ignore already-closed fd.
      }
      this.openLocalFd = -1;
    }
  }

  /**
   * 切歌瞬间在解析新曲直链的同时并行预复位 AVPlayer：
   * 把昂贵的媒体管线 reset() 隐藏在网络解析期间，直链返回后 AVPlayer 已处于 idle 可零等待直接喂源。
   */
  prepareReset(): void {
    const gen = ++this.playGeneration;
    this.pausedByAudioInterrupt = false;
    if (this.player === null || this.currentState === 'idle' || this.currentState === 'released') {
      this.closeOpenFd();
      return;
    }
    const runReset = this.opChain.then(async () => {
      if (gen !== this.playGeneration || this.player === null) {
        return;
      }
      if (this.currentState !== 'idle' && this.currentState !== 'released') {
        this.isResetting = true;
        try {
          await this.player.reset();
        } catch (_resetErr) {
          // Ignore transient reset errors during rapid track switching.
        } finally {
          this.isResetting = false;
        }
      }
      this.closeOpenFd();
    });
    this.opChain = runReset.catch(() => {});
  }

  async playSource(source: PlayableSource, handlers: PlayerEventHandlers): Promise<void> {
    const gen = ++this.playGeneration;
    this.handlers = handlers;
    this.pausedByAudioInterrupt = false;
    if (this.mixWithOthers) {
      await this.syncAudioSessionStrategy();
    }

    // 串行化 reset/setMediaSource，避免快速连续切歌时多个 reset 交叉污染 AVPlayer 状态机
    const runTask = this.opChain.then(async () => {
      if (gen !== this.playGeneration) {
        return;
      }
      const avPlayer = await this.ensureCreated(handlers);
      if (gen !== this.playGeneration) {
        return;
      }

      if (this.currentState !== 'idle' && this.currentState !== 'released') {
        this.isResetting = true;
        try {
          await avPlayer.reset();
        } catch (_resetErr) {
          // Ignore transient reset failure when transitioning rapidly.
        } finally {
          this.isResetting = false;
        }
      }
      this.closeOpenFd();

      if (gen !== this.playGeneration) {
        return;
      }

      this.activeSourceGen = gen;
      const headerKeys = Object.keys(source.headers);
      if (!source.is_local && headerKeys.length > 0) {
        // Remote plugin stream with custom Referer / Cookie / User-Agent headers
        const mediaSource = media.createMediaSourceWithUrl(source.uri, source.headers);
        await avPlayer.setMediaSource(mediaSource);
        return;
      }

      if (source.is_local && source.uri.startsWith('/')) {
        try {
          const file = fileIo.openSync(source.uri, fileIo.OpenMode.READ_ONLY);
          this.openLocalFd = file.fd;
          avPlayer.url = `fd://${file.fd}`;
          return;
        } catch (_fsErr) {
          // Fallback to direct URI string if sandbox path is already a media URI.
        }
      }

      avPlayer.url = source.uri;
    });
    this.opChain = runTask.catch(() => {});
    await runTask;
  }

  async play(): Promise<void> {
    this.pausedByAudioInterrupt = false;
    if (this.mixWithOthers) {
      await this.syncAudioSessionStrategy();
    }
    if (this.player === null) {
      return;
    }
    if (this.currentState === 'prepared' || this.currentState === 'paused' || this.currentState === 'completed') {
      await this.player.play();
    }
  }

  async pause(): Promise<void> {
    this.pausedByAudioInterrupt = false;
    if (this.player === null) {
      return;
    }
    if (this.currentState === 'playing') {
      await this.player.pause();
    }
  }

  async seek(timeMs: number): Promise<void> {
    if (this.player === null) {
      return;
    }
    if (
      this.currentState === 'prepared' ||
      this.currentState === 'playing' ||
      this.currentState === 'paused' ||
      this.currentState === 'completed'
    ) {
      const clamped = Math.max(0, Math.floor(timeMs));
      this.player.seek(clamped, media.SeekMode.SEEK_CLOSEST);
    }
  }

  async stop(): Promise<void> {
    if (this.player === null) {
      return;
    }
    try {
      if (this.currentState !== 'idle' && this.currentState !== 'released') {
        await this.player.reset();
      }
    } catch (_err) {
      // Ignore reset errors on teardown.
    }
    this.closeOpenFd();
  }

  /** 当重试耗尽或不可恢复错误发生时重置 AVPlayer 脱离 error 状态并释放本地 fd。 */
  async resetOnError(): Promise<void> {
    this.pausedByAudioInterrupt = false;
    await this.stop();
  }

  async release(): Promise<void> {
    this.closeOpenFd();
    this.pausedByAudioInterrupt = false;
    if (this.audioSessionMgr !== null) {
      try {
        if (this.audioSessionMgr.isAudioSessionActivated()) {
          await this.audioSessionMgr.deactivateAudioSession();
        }
      } catch (_err) {
        // Ignore audio session teardown errors.
      }
    }
    if (this.player === null) {
      return;
    }
    try {
      this.player.off('stateChange');
      this.player.off('audioInterrupt');
      this.player.off('audioOutputDeviceChangeWithInfo');
      this.player.off('timeUpdate');
      this.player.off('durationUpdate');
      this.player.off('error');
      await this.player.release();
    } catch (_err) {
      // Ignore release errors.
    }
    this.player = null;
    this.currentState = 'released';
  }
}
