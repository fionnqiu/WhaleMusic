import { common } from '@kit.AbilityKit';
import { avSession } from '@kit.AVSessionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AppSettings,
  AudioQuality,
  DownloadTask,
  LanSyncHostInfo,
  LocalTrack,
  LyricLine,
  PlayableSource,
  Playlist,
  PluginLogEntry,
  PluginMeta,
  Subscription,
  Track,
  WhaleCoreBridge,
  WhaleEventEnvelope
} from '../bridge/WhaleCoreBridge';
import { HarmonyAudioPlayer } from '../audio/HarmonyAudioPlayer';
import { AVSessionManager } from '../audio/AVSessionManager';
import { BackgroundTaskHelper } from '../audio/BackgroundTaskHelper';

const DOMAIN = 0x0026;

export const LOOP_LIST: number = 0;
export const LOOP_SINGLE: number = 1;
export const LOOP_SHUFFLE: number = 2;

export function defaultAppSettings(): AppSettings {
  const s: AppSettings = {
    preferred_quality: 'high',
    download_quality: 'super',
    fallback_policy: 'same_source_quality_first',
    prefer_local_playback: true,
    max_concurrent_downloads: 3,
    download_dir: '',
    filename_template: '{artist} - {title}.{ext}',
    write_sibling_lrc: false,
    stream_cache_max_bytes: 1024 * 1024 * 1024
  };
  return s;
}

/**
 * Centralized reactive store & playback coordinator for WhaleMusic HarmonyOS 7.
 * Bridges Rust `WhaleCoreBridge`, native `HarmonyAudioPlayer`, `AVSessionManager`,
 * and `BackgroundTaskHelper` into AppStorage-backed ArkUI state.
 */
export class WhaleStore {
  private static instance: WhaleStore | null = null;

  private audioPlayer: HarmonyAudioPlayer = new HarmonyAudioPlayer();
  private avSessionMgr: AVSessionManager = new AVSessionManager();
  private bgTaskHelper: BackgroundTaskHelper = new BackgroundTaskHelper();
  private initialized: boolean = false;
  private lastSessionSyncMs: number = 0;

  static get(): WhaleStore {
    if (WhaleStore.instance === null) {
      WhaleStore.instance = new WhaleStore();
    }
    return WhaleStore.instance;
  }

  initDefaults(): void {
    AppStorage.setOrCreate<boolean>('wm_engineReady', false);
    AppStorage.setOrCreate<string>('wm_engineVersion', '');
    AppStorage.setOrCreate<Track | null>('wm_currentTrack', null);
    AppStorage.setOrCreate<PlayableSource | null>('wm_currentSource', null);
    AppStorage.setOrCreate<Track[]>('wm_queue', []);
    AppStorage.setOrCreate<number>('wm_queueIndex', -1);
    AppStorage.setOrCreate<boolean>('wm_isPlaying', false);
    AppStorage.setOrCreate<boolean>('wm_isBuffering', false);
    AppStorage.setOrCreate<number>('wm_positionMs', 0);
    AppStorage.setOrCreate<number>('wm_durationMs', 0);
    AppStorage.setOrCreate<number>('wm_loopMode', LOOP_LIST);
    AppStorage.setOrCreate<AudioQuality>('wm_qualityPref', 'high');
    AppStorage.setOrCreate<LyricLine[]>('wm_lyricLines', []);
    AppStorage.setOrCreate<number>('wm_activeLyricIdx', -1);
    AppStorage.setOrCreate<boolean>('wm_showNowPlaying', false);
    AppStorage.setOrCreate<PluginMeta[]>('wm_plugins', []);
    AppStorage.setOrCreate<string>('wm_activePluginId', '');
    AppStorage.setOrCreate<Subscription[]>('wm_subscriptions', []);
    AppStorage.setOrCreate<PluginLogEntry[]>('wm_logs', []);
    AppStorage.setOrCreate<Track[]>('wm_favorites', []);
    AppStorage.setOrCreate<string[]>('wm_favoriteUids', []);
    AppStorage.setOrCreate<Playlist[]>('wm_playlists', []);
    AppStorage.setOrCreate<Track[]>('wm_history', []);
    AppStorage.setOrCreate<LocalTrack[]>('wm_localTracks', []);
    AppStorage.setOrCreate<string>('wm_scanStatus', '');
    AppStorage.setOrCreate<DownloadTask[]>('wm_downloads', []);
    AppStorage.setOrCreate<AppSettings>('wm_settings', defaultAppSettings());
    AppStorage.setOrCreate<number>('wm_cacheBytes', 0);
    AppStorage.setOrCreate<LanSyncHostInfo | null>('wm_lanHostInfo', null);
    AppStorage.setOrCreate<string>('wm_playbackError', '');
  }

  async initialize(): Promise<void> {
    if (this.initialized) {
      return;
    }
    this.initDefaults();
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    if (filesDir.length === 0) {
      return;
    }

    try {
      const ver = WhaleCoreBridge.initEngine(filesDir);
      AppStorage.setOrCreate<string>('wm_engineVersion', ver);
      AppStorage.setOrCreate<boolean>('wm_engineReady', true);
      this.initialized = true;

      WhaleCoreBridge.addEventListener((ev: WhaleEventEnvelope) => {
        this.handleEngineEvent(ev);
      });

      const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
      await this.avSessionMgr.init(ctx, {
        onPlay: () => {
          this.resumePlayback();
        },
        onPause: () => {
          this.pausePlayback();
        },
        onStop: () => {
          this.stopPlayback();
        },
        onNext: () => {
          this.playNext();
        },
        onPrevious: () => {
          this.playPrevious();
        },
        onSeek: (timeMs: number) => {
          this.seekTo(timeMs);
        },
        onToggleFavorite: (_assetId: string) => {
          const cur = AppStorage.get<Track | null>('wm_currentTrack');
          if (cur !== null && cur !== undefined) {
            this.toggleFavorite(cur);
          }
        }
      });

      await this.refreshAllState();
      hilog.info(DOMAIN, 'WhaleStore', 'Initialized whale_core v%{public}s', ver);
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      AppStorage.setOrCreate<string>('wm_playbackError', `Engine init failed: ${msg}`);
      hilog.error(DOMAIN, 'WhaleStore', 'Init error: %{public}s', msg);
    }
  }

  async refreshAllState(): Promise<void> {
    try {
      const settings = await WhaleCoreBridge.getSettings();
      AppStorage.setOrCreate<AppSettings>('wm_settings', settings);
      AppStorage.setOrCreate<AudioQuality>('wm_qualityPref', settings.preferred_quality);
    } catch (_err) {
      // Keep default settings if initial load fails.
    }

    await Promise.all([
      this.refreshPlugins(),
      this.refreshSubscriptions(),
      this.refreshFavorites(),
      this.refreshPlaylists(),
      this.refreshHistory(),
      this.refreshLocalTracks(),
      this.refreshDownloads(),
      this.refreshCacheSize(),
      this.refreshLogs()
    ]);
  }

  async refreshPlugins(): Promise<void> {
    try {
      const list = await WhaleCoreBridge.listPlugins();
      AppStorage.setOrCreate<PluginMeta[]>('wm_plugins', list);
      const currentActive = AppStorage.get<string>('wm_activePluginId') ?? '';
      const enabled = list.filter((p) => p.enabled);
      if (enabled.length > 0) {
        const stillValid = enabled.some((p) => p.id === currentActive);
        if (!stillValid) {
          AppStorage.setOrCreate<string>('wm_activePluginId', enabled[0].id);
        }
      } else {
        AppStorage.setOrCreate<string>('wm_activePluginId', '');
      }
    } catch (_err) {
      // Ignore transient load error.
    }
  }

  async refreshSubscriptions(): Promise<void> {
    try {
      const subs = await WhaleCoreBridge.listSubscriptions();
      AppStorage.setOrCreate<Subscription[]>('wm_subscriptions', subs);
    } catch (_err) {
      // Ignore.
    }
  }

  async refreshFavorites(): Promise<void> {
    try {
      const favs = await WhaleCoreBridge.listFavorites();
      AppStorage.setOrCreate<Track[]>('wm_favorites', favs);
      AppStorage.setOrCreate<string[]>('wm_favoriteUids', favs.map((t) => t.uid));
    } catch (_err) {
      // Ignore.
    }
  }

  async refreshPlaylists(): Promise<void> {
    try {
      const lists = await WhaleCoreBridge.listPlaylists();
      AppStorage.setOrCreate<Playlist[]>('wm_playlists', lists);
    } catch (_err) {
      // Ignore.
    }
  }

  async refreshHistory(): Promise<void> {
    try {
      const hist = await WhaleCoreBridge.listPlayHistory(50);
      AppStorage.setOrCreate<Track[]>('wm_history', hist);
    } catch (_err) {
      // Ignore.
    }
  }

  async refreshLocalTracks(): Promise<void> {
    try {
      const locals = await WhaleCoreBridge.listLocalTracks();
      AppStorage.setOrCreate<LocalTrack[]>('wm_localTracks', locals);
    } catch (_err) {
      // Ignore.
    }
  }

  async refreshDownloads(): Promise<void> {
    try {
      const tasks = await WhaleCoreBridge.listDownloads();
      AppStorage.setOrCreate<DownloadTask[]>('wm_downloads', tasks);
    } catch (_err) {
      // Ignore.
    }
  }

  async refreshCacheSize(): Promise<void> {
    try {
      const bytes = await WhaleCoreBridge.streamCacheSizeBytes();
      AppStorage.setOrCreate<number>('wm_cacheBytes', bytes);
    } catch (_err) {
      // Ignore.
    }
  }

  async refreshLogs(pluginId?: string): Promise<void> {
    try {
      const logs = await WhaleCoreBridge.listLogs(pluginId, 120);
      AppStorage.setOrCreate<PluginLogEntry[]>('wm_logs', logs);
    } catch (_err) {
      // Ignore.
    }
  }

  private handleEngineEvent(ev: WhaleEventEnvelope): void {
    if (ev.type === 'download_progress' && ev.task_id !== undefined) {
      const current = AppStorage.get<DownloadTask[]>('wm_downloads') ?? [];
      let changed = false;
      const updated = current.map((task: DownloadTask): DownloadTask => {
        if (task.id === ev.task_id) {
          changed = true;
          const nextTask: DownloadTask = {
            id: task.id,
            track_uid: task.track_uid,
            title: task.title,
            artist: task.artist,
            quality: task.quality,
            state: 'downloading',
            received_bytes: ev.received_bytes ?? task.received_bytes,
            total_bytes: ev.total_bytes ?? task.total_bytes,
            temp_path: task.temp_path,
            final_path: task.final_path,
            error_msg: task.error_msg,
            created_at: task.created_at,
            updated_at: Date.now()
          };
          return nextTask;
        }
        return task;
      });
      if (changed) {
        AppStorage.setOrCreate<DownloadTask[]>('wm_downloads', updated);
      }
    } else if (ev.type === 'download_state_changed') {
      this.refreshDownloads();
    } else if (ev.type === 'local_scan_progress') {
      const scanned = ev.scanned ?? 0;
      const indexed = ev.indexed ?? 0;
      if (ev.finished) {
        AppStorage.setOrCreate<string>('wm_scanStatus', `Scanned ${scanned}, indexed ${indexed} tracks`);
        this.refreshLocalTracks();
      } else {
        AppStorage.setOrCreate<string>('wm_scanStatus', `Scanning ${scanned} files (${indexed} indexed)...`);
      }
    } else if (ev.type === 'plugin_log' && ev.plugin_id !== undefined) {
      const existing = AppStorage.get<PluginLogEntry[]>('wm_logs') ?? [];
      const entry: PluginLogEntry = {
        plugin_id: ev.plugin_id,
        level: ev.level ?? 'info',
        message: ev.message ?? '',
        timestamp_ms: ev.timestamp_ms ?? Date.now()
      };
      const nextLogs = [entry].concat(existing).slice(0, 150);
      AppStorage.setOrCreate<PluginLogEntry[]>('wm_logs', nextLogs);
    }
  }

  isFavorite(uid: string): boolean {
    const uids = AppStorage.get<string[]>('wm_favoriteUids') ?? [];
    return uids.indexOf(uid) !== -1;
  }

  async toggleFavorite(track: Track): Promise<boolean> {
    try {
      const fav = await WhaleCoreBridge.toggleFavorite(track);
      await this.refreshFavorites();
      const cur = AppStorage.get<Track | null>('wm_currentTrack');
      if (cur !== null && cur !== undefined && cur.uid === track.uid) {
        this.syncAVSessionState();
      }
      return fav;
    } catch (_err) {
      return false;
    }
  }

  async playLocalTrack(local: LocalTrack, allLocals?: LocalTrack[]): Promise<void> {
    const mapToTrack = (item: LocalTrack): Track => {
      const t: Track = {
        uid: `local:${item.id}`,
        plugin_id: 'local',
        raw_id: item.file_path,
        title: item.title,
        artist: item.artist,
        album: item.album,
        duration_sec: item.duration_sec,
        extra_json: '{}'
      };
      return t;
    };
    const track = mapToTrack(local);
    const queue = allLocals !== undefined ? allLocals.map(mapToTrack) : [track];
    await this.playTrack(track, queue);
  }

  async playTrack(track: Track, newQueue?: Track[], qualityOverride?: AudioQuality): Promise<void> {
    AppStorage.setOrCreate<string>('wm_playbackError', '');
    AppStorage.setOrCreate<boolean>('wm_isBuffering', true);
    AppStorage.setOrCreate<Track | null>('wm_currentTrack', track);
    AppStorage.setOrCreate<number>('wm_positionMs', 0);
    AppStorage.setOrCreate<number>('wm_durationMs', Math.round((track.duration_sec ?? 0) * 1000));
    AppStorage.setOrCreate<LyricLine[]>('wm_lyricLines', []);
    AppStorage.setOrCreate<number>('wm_activeLyricIdx', -1);

    if (newQueue !== undefined && newQueue.length > 0) {
      AppStorage.setOrCreate<Track[]>('wm_queue', newQueue);
      const idx = newQueue.findIndex((item) => item.uid === track.uid);
      AppStorage.setOrCreate<number>('wm_queueIndex', idx >= 0 ? idx : 0);
    } else {
      const queue = AppStorage.get<Track[]>('wm_queue') ?? [];
      let idx = queue.findIndex((item) => item.uid === track.uid);
      if (idx === -1) {
        const nextQueue = [track].concat(queue);
        AppStorage.setOrCreate<Track[]>('wm_queue', nextQueue);
        idx = 0;
      }
      AppStorage.setOrCreate<number>('wm_queueIndex', idx);
    }

    const pref = qualityOverride ?? (AppStorage.get<AudioQuality>('wm_qualityPref') ?? 'high');
    if (qualityOverride !== undefined) {
      AppStorage.setOrCreate<AudioQuality>('wm_qualityPref', qualityOverride);
    }

    try {
      let source: PlayableSource;
      if (track.plugin_id === 'local') {
        source = {
          uri: track.raw_id,
          is_local: true,
          headers: {},
          quality: 'super',
          resolved_plugin_id: 'local',
          fallback_used: false
        };
      } else {
        source = await WhaleCoreBridge.resolvePlayable(track, pref);
      }

      AppStorage.setOrCreate<PlayableSource | null>('wm_currentSource', source);

      const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
      await this.bgTaskHelper.start(ctx);

      await this.audioPlayer.playSource(source, {
        onStateChange: (_state, isPlaying: boolean) => {
          AppStorage.setOrCreate<boolean>('wm_isPlaying', isPlaying);
          if (isPlaying) {
            AppStorage.setOrCreate<boolean>('wm_isBuffering', false);
          }
          this.syncAVSessionState();
        },
        onTimeUpdate: (timeMs: number) => {
          AppStorage.setOrCreate<number>('wm_positionMs', timeMs);
          this.updateActiveLyricIndex(timeMs);
          const now = Date.now();
          if (now - this.lastSessionSyncMs > 1500) {
            this.lastSessionSyncMs = now;
            this.syncAVSessionState();
          }
        },
        onDurationUpdate: (durationMs: number) => {
          if (durationMs > 0) {
            AppStorage.setOrCreate<number>('wm_durationMs', durationMs);
            const cur = AppStorage.get<Track | null>('wm_currentTrack');
            if (cur !== null && cur !== undefined) {
              this.avSessionMgr.setMetadata(cur, durationMs);
            }
          }
        },
        onCompleted: () => {
          this.handleTrackCompleted();
        },
        onError: (msg: string) => {
          AppStorage.setOrCreate<boolean>('wm_isBuffering', false);
          AppStorage.setOrCreate<boolean>('wm_isPlaying', false);
          AppStorage.setOrCreate<string>('wm_playbackError', msg);
        }
      });

      WhaleCoreBridge.recordPlayHistory(track).then(() => {
        this.refreshHistory();
      }).catch(() => {});

      this.fetchLyricsForTrack(track);
      await this.avSessionMgr.setMetadata(
        track,
        Math.round((track.duration_sec ?? 0) * 1000)
      );
      this.syncAVSessionState();
    } catch (err) {
      AppStorage.setOrCreate<boolean>('wm_isBuffering', false);
      AppStorage.setOrCreate<boolean>('wm_isPlaying', false);
      const msg = err instanceof Error ? err.message : String(err);
      AppStorage.setOrCreate<string>('wm_playbackError', msg);
    }
  }

  private async fetchLyricsForTrack(track: Track): Promise<void> {
    if (track.plugin_id === 'local') {
      return;
    }
    try {
      const lyricData = await WhaleCoreBridge.getLyric(track);
      const cur = AppStorage.get<Track | null>('wm_currentTrack');
      if (cur !== null && cur !== undefined && cur.uid === track.uid) {
        AppStorage.setOrCreate<LyricLine[]>('wm_lyricLines', lyricData.lines ?? []);
        this.updateActiveLyricIndex(AppStorage.get<number>('wm_positionMs') ?? 0);
        if (lyricData.raw_lrc) {
          const dur = AppStorage.get<number>('wm_durationMs') ?? 0;
          await this.avSessionMgr.setMetadata(track, dur, lyricData.raw_lrc);
        }
      }
    } catch (_err) {
      // Lyrics are optional; leave empty state when unavailable.
    }
  }

  private updateActiveLyricIndex(positionMs: number): void {
    const lines = AppStorage.get<LyricLine[]>('wm_lyricLines') ?? [];
    if (lines.length === 0) {
      return;
    }
    let idx = -1;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].time_ms <= positionMs + 120) {
        idx = i;
      } else {
        break;
      }
    }
    const prev = AppStorage.get<number>('wm_activeLyricIdx') ?? -1;
    if (idx !== prev) {
      AppStorage.setOrCreate<number>('wm_activeLyricIdx', idx);
    }
  }

  /**
   * Switches playback quality for the currently playing track without losing queue state.
   */
  async switchQuality(quality: AudioQuality): Promise<void> {
    AppStorage.setOrCreate<AudioQuality>('wm_qualityPref', quality);
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    if (cur !== null && cur !== undefined) {
      await this.playTrack(cur, undefined, quality);
    }
  }

  /**
   * Manually switches the active audio source for the current track to a user-selected plugin.
   * Searches the target plugin for the track title + artist and resolves the best match.
   */
  async switchTrackToPlugin(targetPluginId: string): Promise<string> {
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    if (cur === null || cur === undefined) {
      return 'No track playing';
    }
    try {
      const query = `${cur.title} ${cur.artist}`.trim();
      const res = await WhaleCoreBridge.search(targetPluginId, query, 1, 'music');
      if (res.tracks.length === 0) {
        return `No matches found in ${targetPluginId}`;
      }
      const candidate = res.tracks[0];
      await this.playTrack(candidate);
      return `Switched source to ${targetPluginId}`;
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      AppStorage.setOrCreate<string>('wm_playbackError', msg);
      return msg;
    }
  }

  async togglePlayPause(): Promise<void> {
    const playing = AppStorage.get<boolean>('wm_isPlaying') ?? false;
    if (playing) {
      await this.pausePlayback();
    } else {
      await this.resumePlayback();
    }
  }

  async resumePlayback(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    await this.bgTaskHelper.start(ctx);
    await this.audioPlayer.play();
    AppStorage.setOrCreate<boolean>('wm_isPlaying', true);
    this.syncAVSessionState();
  }

  async pausePlayback(): Promise<void> {
    await this.audioPlayer.pause();
    AppStorage.setOrCreate<boolean>('wm_isPlaying', false);
    this.syncAVSessionState();
  }

  async stopPlayback(): Promise<void> {
    await this.audioPlayer.stop();
    AppStorage.setOrCreate<boolean>('wm_isPlaying', false);
    AppStorage.setOrCreate<number>('wm_positionMs', 0);
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    await this.bgTaskHelper.stop(ctx);
    this.syncAVSessionState();
  }

  async seekTo(timeMs: number): Promise<void> {
    AppStorage.setOrCreate<number>('wm_positionMs', timeMs);
    this.updateActiveLyricIndex(timeMs);
    await this.audioPlayer.seek(timeMs);
    this.syncAVSessionState();
  }

  cycleLoopMode(): void {
    const current = AppStorage.get<number>('wm_loopMode') ?? LOOP_LIST;
    const next = (current + 1) % 3;
    AppStorage.setOrCreate<number>('wm_loopMode', next);
    this.syncAVSessionState();
  }

  private handleTrackCompleted(): void {
    const mode = AppStorage.get<number>('wm_loopMode') ?? LOOP_LIST;
    if (mode === LOOP_SINGLE) {
      const cur = AppStorage.get<Track | null>('wm_currentTrack');
      if (cur !== null && cur !== undefined) {
        this.playTrack(cur);
        return;
      }
    }
    this.playNext();
  }

  async playNext(): Promise<void> {
    const queue = AppStorage.get<Track[]>('wm_queue') ?? [];
    if (queue.length === 0) {
      return;
    }
    const mode = AppStorage.get<number>('wm_loopMode') ?? LOOP_LIST;
    const curIdx = AppStorage.get<number>('wm_queueIndex') ?? 0;
    let nextIdx = 0;
    if (mode === LOOP_SHUFFLE && queue.length > 1) {
      nextIdx = Math.floor(Math.random() * queue.length);
      if (nextIdx === curIdx) {
        nextIdx = (curIdx + 1) % queue.length;
      }
    } else {
      nextIdx = (curIdx + 1) % queue.length;
    }
    await this.playTrack(queue[nextIdx], queue);
  }

  async playPrevious(): Promise<void> {
    const queue = AppStorage.get<Track[]>('wm_queue') ?? [];
    if (queue.length === 0) {
      return;
    }
    const pos = AppStorage.get<number>('wm_positionMs') ?? 0;
    if (pos > 4000) {
      await this.seekTo(0);
      return;
    }
    const curIdx = AppStorage.get<number>('wm_queueIndex') ?? 0;
    const prevIdx = (curIdx - 1 + queue.length) % queue.length;
    await this.playTrack(queue[prevIdx], queue);
  }

  private syncAVSessionState(): void {
    const isPlaying = AppStorage.get<boolean>('wm_isPlaying') ?? false;
    const pos = AppStorage.get<number>('wm_positionMs') ?? 0;
    const dur = AppStorage.get<number>('wm_durationMs') ?? 0;
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    const fav = cur !== null && cur !== undefined ? this.isFavorite(cur.uid) : false;
    const mode = AppStorage.get<number>('wm_loopMode') ?? LOOP_LIST;
    let avLoop = avSession.LoopMode.LOOP_MODE_LIST;
    if (mode === LOOP_SINGLE) {
      avLoop = avSession.LoopMode.LOOP_MODE_SINGLE;
    } else if (mode === LOOP_SHUFFLE) {
      avLoop = avSession.LoopMode.LOOP_MODE_SHUFFLE;
    }
    this.avSessionMgr.setPlaybackState(isPlaying, pos, dur, fav, avLoop);
  }

  async release(): Promise<void> {
    await this.audioPlayer.release();
    await this.avSessionMgr.release();
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    await this.bgTaskHelper.stop(ctx);
  }
}
