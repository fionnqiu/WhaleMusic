import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { window } from '@kit.ArkUI';
import { avSession } from '@kit.AVSessionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AppImmersiveStyle,
  AppMaterialComponentKey,
  AppMaterialLevel,
  AppThemeMode,
  ComponentMaterialConfig,
  WhaleTheme
} from '../theme/WhaleTheme';
import {
  AppSettings,
  AudioQuality,
  DownloadTask,
  LanSyncHostInfo,
  LocalTrack,
  LyricLine,
  MusicSheet,
  PlayableSource,
  PlatformAccountInfo,
  Playlist,
  PluginLogEntry,
  PluginMeta,
  QualityOption,
  Track,
  WhaleCoreBridge,
  WhaleEventEnvelope
} from '../bridge/WhaleCoreBridge';
import { HarmonyAudioPlayer } from '../audio/HarmonyAudioPlayer';
import { AVMetadataPayload, AVPlaybackStatePayload, AVSessionManager } from '../audio/AVSessionManager';
import { BackgroundTaskHelper } from '../audio/BackgroundTaskHelper';
import { CredentialKeyStore } from '../storage/CredentialKeyStore';
import { WhaleEventListener } from '../bridge/WhaleCoreBridge';

const DOMAIN = 0x0026;

// 与 HarmonyOS avSession.LoopMode 枚举数值一一对应：0=顺序播放，1=单曲循环，2=列表循环，3=随机播放
export const LOOP_SEQUENCE: number = 0;
export const LOOP_SINGLE: number = 1;
export const LOOP_LIST: number = 2;
export const LOOP_SHUFFLE: number = 3;

export type PlaylistSortMode = 'default' | 'title' | 'artist' | 'reverse';
export type SleepTimerMode = 'off' | 'countdown' | 'waiting_track_end';

interface CloudPlaylistCachePayload {
  platformId: string;
  userId: string;
  sheets: MusicSheet[];
  details: Record<string, MusicSheet>;
}

interface LyricPrefsPayload {
  sizeLevel?: number;
  showTranslation?: boolean;
}

interface AudioFocusPrefsPayload {
  mixWithOthers?: boolean;
  autoResumeAfterInterrupt?: boolean;
}

interface LastPlaybackPayload {
  track?: Track;
  queue?: Track[];
  queueIndex?: number;
  positionMs?: number;
  durationMs?: number;
  loopMode?: number;
}

export function defaultAppSettings(): AppSettings {
  const s: AppSettings = {
    preferred_quality: 'low',
    download_quality: 'low',
    fallback_policy: 'same_source_quality_first',
    prefer_local_playback: true,
    max_concurrent_downloads: 3,
    download_dir: '',
    filename_template: '{artist} - {title}.{ext}',
    write_sibling_lrc: false,
    stream_cache_max_bytes: 1024 * 1024 * 1024,
    stream_cache_limit_mode: 'bytes',
    stream_cache_max_tracks: 100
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
  private lastPlaybackSaveMs: number = 0;
  private pendingResumeSeekMs: number = 0;
  private toastTimer: number = -1;
  private toastSeq: number = 0;
  private playRequestId: number = 0;
  private bufferingTimer: number = -1;
  private sleepTimerInterval: number = -1;
  private sleepTimerEndAtMs: number = 0;
  private lyricOffsets: Map<string, number> = new Map<string, number>();
  private playlistSortPrefs: Record<string, PlaylistSortMode> = {};
  private cloudCache: CloudPlaylistCachePayload | null = null;
  private cloudCacheLoaded: boolean = false;
  // 记录当前曲目已拉取的完整 LRC 与最近推送到 AVSession 的元数据签名，保证实况窗元数据单一来源、零乱序覆盖
  private currentRawLyricUid: string = '';
  private currentRawLyric: string = '';
  private lastSentMetaKey: string = '';
  private engineEventListener: WhaleEventListener | null = null;
  private diskWriteChain: Promise<void> = Promise.resolve();

  /** 串行异步写入沙箱文件，避免 UI 主线程同步写盘及并发写同一路径引发截断竞态。 */
  private enqueueAsyncFileWrite(path: string, content: string): void {
    this.diskWriteChain = this.diskWriteChain.then(async () => {
      let f: fileIo.File | null = null;
      try {
        f = await fileIo.open(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
        await fileIo.write(f.fd, content);
      } catch (_err) {
        // Ignore non-fatal sandbox write failures.
      } finally {
        if (f !== null) {
          try {
            await fileIo.close(f.fd);
          } catch (_closeErr) {
            // Ignore close failure.
          }
        }
      }
    });
  }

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
    AppStorage.setOrCreate<SleepTimerMode>('wm_sleepTimerMode', 'off');
    AppStorage.setOrCreate<number>('wm_sleepTimerRemainSec', 0);
    AppStorage.setOrCreate<number>('wm_sleepTimerSelectedMin', 0);
    AppStorage.setOrCreate<boolean>('wm_sleepTimerFinishTrack', false);
    AppStorage.setOrCreate<boolean>('wm_playerDirectRestore', false);
    AppStorage.setOrCreate<boolean>('wm_playerRestoreActionDrawer', false);
    AppStorage.setOrCreate<boolean>('wm_playerInstantHide', false);
    AppStorage.setOrCreate<number>('wm_playerBackPressTick', 0);
    AppStorage.setOrCreate<QualityOption[]>('wm_availableQualities', []);
    AppStorage.setOrCreate<LyricLine[]>('wm_lyricLines', []);
    AppStorage.setOrCreate<number>('wm_activeLyricIdx', -1);
    AppStorage.setOrCreate<number>('wm_lyricOffsetMs', 0);
    AppStorage.setOrCreate<boolean>('wm_showNowPlaying', false);
    AppStorage.setOrCreate<PluginMeta[]>('wm_plugins', []);
    AppStorage.setOrCreate<string>('wm_activePluginId', '');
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
    AppStorage.setOrCreate<number>('wm_cacheTrackCount', 0);
    AppStorage.setOrCreate<number>('wm_lxUpdateTick', 0);
    AppStorage.setOrCreate<boolean>('wm_lxUpdating', false);
    AppStorage.setOrCreate<LanSyncHostInfo | null>('wm_lanHostInfo', null);
    AppStorage.setOrCreate<string>('wm_playbackError', '');
    // 全局顶部悬浮消息胶囊（自动收起，不常驻占用页面）
    AppStorage.setOrCreate<string>('wm_toastMessage', '');
    AppStorage.setOrCreate<string>('wm_toastType', 'info');
    AppStorage.setOrCreate<number>('wm_localDownloadsTab', 0);
    AppStorage.setOrCreate<number>('wm_localImportTrigger', 0);
    // 「我的」页平台登录管理：各平台账号状态、当前选中平台、以及菜单发起的登录请求
    AppStorage.setOrCreate<PlatformAccountInfo[]>('wm_platformAccounts', []);
    AppStorage.setOrCreate<string>('wm_mineActivePlatform', '');
    AppStorage.setOrCreate<string>('wm_mineLoginRequest', '');
    // 外观主题与组件材质偏好可能已由 EntryAbility.onCreate() 从 theme_mode.json 恢复，
    // 严禁使用无条件 setOrCreate 覆盖已恢复的持久化值，仅在键缺失时回填默认值。
    if (!AppStorage.has('wm_themeMode')) {
      AppStorage.setOrCreate<AppThemeMode>('wm_themeMode', 'system');
    }
    if (!AppStorage.has('wm_materialLevel')) {
      AppStorage.setOrCreate<AppMaterialLevel>('wm_materialLevel', WhaleTheme.DEFAULT_MATERIAL_LEVEL);
    }
    if (!AppStorage.has('wm_immersiveStyle')) {
      AppStorage.setOrCreate<AppImmersiveStyle>('wm_immersiveStyle', WhaleTheme.DEFAULT_IMMERSIVE_STYLE);
    }
    if (!AppStorage.has('wm_componentMaterials')) {
      AppStorage.setOrCreate<Record<string, ComponentMaterialConfig>>(
        'wm_componentMaterials',
        WhaleTheme.defaultComponentMaterials()
      );
    }
    if (!AppStorage.has('wm_materialRev')) {
      AppStorage.setOrCreate<number>('wm_materialRev', 0);
    }
    AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', false);
    AppStorage.setOrCreate<boolean>('wm_sheetSearchOpen', false);
    AppStorage.setOrCreate<string>('wm_sheetFilterQuery', '');
    // 播控台几何锚点与歌词偏好（用于点对点一镜到底展开/收起及歌词抽屉配置）
    AppStorage.setOrCreate<number>('wm_dockX', 16);
    AppStorage.setOrCreate<number>('wm_dockY', 740);
    AppStorage.setOrCreate<number>('wm_dockW', 358);
    AppStorage.setOrCreate<number>('wm_dockH', 56);
    AppStorage.setOrCreate<number>('wm_dockCoverX', 74);
    AppStorage.setOrCreate<number>('wm_dockCoverY', 751);
    AppStorage.setOrCreate<number>('wm_dockCoverSize', 32);
    AppStorage.setOrCreate<number>('wm_lyricSizeLevel', 1);
    AppStorage.setOrCreate<boolean>('wm_showTranslation', true);
    // 音频焦点混音与打断续播偏好（默认独占焦点并在打断结束后自动续播）
    if (!AppStorage.has('wm_mixWithOthers')) {
      AppStorage.setOrCreate<boolean>('wm_mixWithOthers', false);
    }
    if (!AppStorage.has('wm_autoResumeAfterInterrupt')) {
      AppStorage.setOrCreate<boolean>('wm_autoResumeAfterInterrupt', true);
    }
  }

  private saveAppearancePrefs(): void {
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    if (filesDir.length === 0) {
      return;
    }
    const path = `${filesDir}/theme_mode.json`;
    const body = JSON.stringify({
      mode: AppStorage.get<AppThemeMode>('wm_themeMode') ?? 'system',
      components: AppStorage.get<Record<string, ComponentMaterialConfig>>('wm_componentMaterials')
        ?? WhaleTheme.defaultComponentMaterials()
    });
    this.enqueueAsyncFileWrite(path, body);
  }

  /** 实时切换应用外观模式（跟随系统 / 浅色模式 / 深色模式）并持久化到本地文件 */
  setThemeMode(mode: AppThemeMode): void {
    AppStorage.setOrCreate<AppThemeMode>('wm_themeMode', mode);
    this.saveAppearancePrefs();
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    if (ctx !== undefined) {
      let colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
      if (mode === 'light') {
        colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
      } else if (mode === 'dark') {
        colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      }
      ctx.getApplicationContext().setColorMode(colorMode);
      if (mode === 'dark') {
        AppStorage.setOrCreate<boolean>('isDarkMode', true);
      } else if (mode === 'light') {
        AppStorage.setOrCreate<boolean>('isDarkMode', false);
      } else {
        AppStorage.setOrCreate<boolean>(
          'isDarkMode',
          ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK
        );
      }
    }
    this.syncWindowStatusBar();
  }

  private cloneComponentMaterials(): Record<string, ComponentMaterialConfig> {
    const next: Record<string, ComponentMaterialConfig> = {};
    const cur = AppStorage.get<Record<string, ComponentMaterialConfig>>('wm_componentMaterials');
    for (let i = 0; i < WhaleTheme.MATERIAL_COMPONENT_KEYS.length; i++) {
      const k = WhaleTheme.MATERIAL_COMPONENT_KEYS[i];
      const existing = cur !== undefined && cur !== null ? cur[k] : undefined;
      next[k] = existing !== undefined && existing !== null
        ? { materialLevel: existing.materialLevel, immersiveStyle: existing.immersiveStyle }
        : {
            materialLevel: WhaleTheme.DEFAULT_MATERIAL_LEVEL,
            immersiveStyle: WhaleTheme.DEFAULT_IMMERSIVE_STYLE
          };
    }
    return next;
  }

  /** 单独设置指定组件的沉浸光感强度（MaterialLevel）并持久化 */
  setComponentMaterialLevel(key: AppMaterialComponentKey, level: AppMaterialLevel): void {
    const next = this.cloneComponentMaterials();
    next[key] = {
      materialLevel: level,
      immersiveStyle: next[key].immersiveStyle
    };
    AppStorage.setOrCreate<Record<string, ComponentMaterialConfig>>('wm_componentMaterials', next);
    if (key === 'titlebar') {
      AppStorage.setOrCreate<AppMaterialLevel>('wm_materialLevel', level);
    }
    const rev = AppStorage.get<number>('wm_materialRev') ?? 0;
    AppStorage.setOrCreate<number>('wm_materialRev', rev + 1);
    this.saveAppearancePrefs();
  }

  /** 单独设置指定组件的材质厚度/样式（ImmersiveStyle）并持久化 */
  setComponentImmersiveStyle(key: AppMaterialComponentKey, style: AppImmersiveStyle): void {
    const next = this.cloneComponentMaterials();
    next[key] = {
      materialLevel: next[key].materialLevel,
      immersiveStyle: style
    };
    AppStorage.setOrCreate<Record<string, ComponentMaterialConfig>>('wm_componentMaterials', next);
    if (key === 'dock') {
      AppStorage.setOrCreate<AppImmersiveStyle>('wm_immersiveStyle', style);
    }
    const rev = AppStorage.get<number>('wm_materialRev') ?? 0;
    AppStorage.setOrCreate<number>('wm_materialRev', rev + 1);
    this.saveAppearancePrefs();
  }

  /** 兼容保留：同步更新标题栏强度。 */
  setMaterialLevel(level: AppMaterialLevel): void {
    this.setComponentMaterialLevel('titlebar', level);
  }

  /** 兼容保留：同步更新底部 Dock 厚度。 */
  setImmersiveStyle(style: AppImmersiveStyle): void {
    this.setComponentImmersiveStyle('dock', style);
  }

  /** 状态栏样式由 HdsNavigation/HdsNavDestination 的 systemBarStyle 统一接管，不再混用 setWindowSystemBarProperties（避免转场闪烁）。 */
  syncWindowStatusBar(_forceDarkOverlay?: boolean): void {
  }

  /** 弹出鸿蒙原生沉浸光感顶部即时反馈（PromptAction.showToast，自动适配系统光感厚度）。 */
  showToast(message: string, _kind: 'error' | 'success' | 'info' = 'info', durationMs: number = 2200): void {
    const trimmed = message.trim();
    if (trimmed.length === 0) {
      return;
    }
    const win = AppStorage.get<window.Window | null>('mainWindow');
    if (win !== null && win !== undefined) {
      try {
        const uiCtx = win.getUIContext();
        const topSafeVp = AppStorage.get<number>('topSafeVp') ?? 36;
        // SDK 要求 offset 单位为 px，使用 uiCtx.vp2px 精准换算顶部安全避让距离
        const dyPx = uiCtx.vp2px(Math.max(12, topSafeVp + 10));
        uiCtx.getPromptAction().showToast({
          message: trimmed,
          duration: Math.max(1500, Math.min(10000, durationMs)),
          alignment: Alignment.Top,
          offset: { dx: 0, dy: dyPx }
        });
        return;
      } catch (_err) {
        // Fallback silently if UIContext is momentarily unavailable during teardown.
      }
    }
  }

  showError(message: string): void {
    this.showToast(message, 'error', 3200);
  }

  showSuccess(message: string): void {
    this.showToast(message, 'success', 2400);
  }

  clearToast(): void {
    if (this.toastTimer !== -1) {
      clearTimeout(this.toastTimer);
      this.toastTimer = -1;
    }
    AppStorage.setOrCreate<string>('wm_toastMessage', '');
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
      this.loadLyricOffsets();
      this.loadLyricPrefs();
      this.loadAudioFocusPrefs();
      this.loadPlaylistSortPrefs();
      this.loadCloudPlaylistCacheFromDisk();
      this.audioPlayer.setAudioFocusPolicy(
        AppStorage.get<boolean>('wm_mixWithOthers') ?? false,
        AppStorage.get<boolean>('wm_autoResumeAfterInterrupt') ?? true
      );
      const secretKeyHex = await CredentialKeyStore.getOrCreateSecretKeyHex(filesDir);
      const ver = await WhaleCoreBridge.initEngine(filesDir, secretKeyHex);
      AppStorage.setOrCreate<string>('wm_engineVersion', ver);
      AppStorage.setOrCreate<boolean>('wm_engineReady', true);
      this.initialized = true;

      if (this.engineEventListener === null) {
        this.engineEventListener = (ev: WhaleEventEnvelope) => {
          this.handleEngineEvent(ev);
        };
        WhaleCoreBridge.addEventListener(this.engineEventListener);
      }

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
        },
        onSetLoopMode: (mode: avSession.LoopMode) => {
          this.handleAVSessionLoopMode(mode, false);
        },
        onSetTargetLoopMode: (mode: avSession.LoopMode) => {
          this.handleAVSessionLoopMode(mode, true);
        }
      });

      await this.refreshAllState();
      this.restoreLastPlaybackState();
      hilog.info(DOMAIN, 'WhaleStore', 'Initialized whale_core v%{public}s', ver);
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      AppStorage.setOrCreate<string>('wm_playbackError', `内核初始化失败: ${msg}`);
      hilog.error(DOMAIN, 'WhaleStore', 'Init error: %{public}s', msg);
    }
  }

  async refreshAllState(): Promise<void> {
    try {
      const settings = await WhaleCoreBridge.getSettings();
      AppStorage.setOrCreate<AppSettings>('wm_settings', settings);
    } catch (_err) {
      // Keep default settings if initial load fails.
    }

    await Promise.all([
      this.refreshPlugins(),
      this.refreshFavorites(),
      this.refreshPlaylists(),
      this.refreshHistory(),
      this.refreshLocalTracks(),
      this.refreshDownloads(),
      this.refreshCacheSize(),
      this.refreshLogs()
    ]);
    // 账号状态需要网络请求且依赖插件列表，放在首屏状态就绪后后台刷新，不阻塞启动
    this.refreshPlatformAccounts();
  }

  /** 刷新已启用内置平台的登录状态与账号昵称；关闭或无 Cookie 的平台自动过滤，避免展示已禁用平台。 */
  async refreshPlatformAccounts(): Promise<void> {
    const plugins = AppStorage.get<PluginMeta[]>('wm_plugins') ?? [];
    const enabledBuiltins = plugins.filter(
      (p: PluginMeta) => p.source_kind === 'builtin_platform' && p.enabled && p.id !== 'kg'
    );
    const results: PlatformAccountInfo[] = await Promise.all(
      plugins
        .filter((p: PluginMeta) => p.source_kind === 'builtin_platform')
        .map(async (p: PluginMeta): Promise<PlatformAccountInfo> => {
          const offline: PlatformAccountInfo = { platform_id: p.id, logged_in: false, is_vip: false };
          if (!p.enabled || p.id === 'kg' || (p.user_vars_values['cookie'] ?? '').trim().length === 0) {
            return offline;
          }
          try {
            return await WhaleCoreBridge.getPlatformAccountInfo(p.id);
          } catch (_err) {
            return offline;
          }
        })
    );
    AppStorage.setOrCreate<PlatformAccountInfo[]>('wm_platformAccounts', results);
    const currentMine = AppStorage.get<string>('wm_mineActivePlatform') ?? '';
    const isCurrentSupported = enabledBuiltins.some((p: PluginMeta) => p.id === currentMine);
    if (currentMine.length === 0 || !isCurrentSupported) {
      const firstLoggedIn = results.find(
        (a: PlatformAccountInfo) => a.logged_in && enabledBuiltins.some((p: PluginMeta) => p.id === a.platform_id)
      );
      if (firstLoggedIn !== undefined) {
        AppStorage.setOrCreate<string>('wm_mineActivePlatform', firstLoggedIn.platform_id);
      } else if (!isCurrentSupported) {
        AppStorage.setOrCreate<string>('wm_mineActivePlatform', '');
      }
    }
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
      const currentMine = AppStorage.get<string>('wm_mineActivePlatform') ?? '';
      if (currentMine.length > 0) {
        const stillEnabledMine = list.some(
          (p) => p.source_kind === 'builtin_platform' && p.enabled && p.id !== 'kg' && p.id === currentMine
        );
        if (!stillEnabledMine) {
          const accounts = AppStorage.get<PlatformAccountInfo[]>('wm_platformAccounts') ?? [];
          const fallback = accounts.find((a) =>
            a.logged_in && list.some((p) => p.source_kind === 'builtin_platform' && p.enabled && p.id !== 'kg' && p.id === a.platform_id)
          );
          AppStorage.setOrCreate<string>('wm_mineActivePlatform', fallback !== undefined ? fallback.platform_id : '');
        }
      }
      // 音源启用状态变更后同步刷新当前曲目可选音质集合
      this.refreshAvailableQualities();
    } catch (_err) {
      // Ignore transient load error.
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
      const hist = await WhaleCoreBridge.listPlayHistory(500);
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
      const count = await WhaleCoreBridge.streamCacheTrackCount();
      AppStorage.setOrCreate<number>('wm_cacheBytes', bytes);
      AppStorage.setOrCreate<number>('wm_cacheTrackCount', count);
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
            album: task.album,
            duration_sec: task.duration_sec,
            artwork_url: task.artwork_url,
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
        AppStorage.setOrCreate<string>('wm_scanStatus', `扫描完成：共发现 ${scanned} 个文件，已入库 ${indexed} 首`);
        this.refreshLocalTracks();
      } else {
        AppStorage.setOrCreate<string>('wm_scanStatus', `正在扫描 ${scanned} 个文件（已入库 ${indexed} 首）...`);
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

  /**
   * 批量收藏（乐观即时更新 + 后台单事务异步落库）：
   * 多选点击「收藏」后立即同步内存状态并让界面退出多选与弹出反馈，避免逐首 await 造成主线程感知卡顿。
   */
  addFavoritesInBackground(tracks: Track[]): number {
    if (tracks.length === 0) {
      return 0;
    }
    const existingUids = new Set<string>(AppStorage.get<string[]>('wm_favoriteUids') ?? []);
    const toAdd: Track[] = [];
    for (let i = 0; i < tracks.length; i++) {
      const t = tracks[i];
      if (!existingUids.has(t.uid)) {
        existingUids.add(t.uid);
        toAdd.push(t);
      }
    }
    if (toAdd.length === 0) {
      return 0;
    }
    const prevFavorites = AppStorage.get<Track[]>('wm_favorites') ?? [];
    const nextFavorites = toAdd.concat(prevFavorites);
    AppStorage.setOrCreate<Track[]>('wm_favorites', nextFavorites);
    AppStorage.setOrCreate<string[]>('wm_favoriteUids', nextFavorites.map((t: Track) => t.uid));

    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    if (cur !== null && cur !== undefined && toAdd.some((t: Track) => t.uid === cur.uid)) {
      this.syncAVSessionState();
    }

    WhaleCoreBridge.addFavoritesBatch(toAdd)
      .then(() => {
        this.refreshFavorites();
      })
      .catch((err: Object) => {
        this.refreshFavorites();
        this.showError(err instanceof Error ? err.message : String(err));
      });

    return toAdd.length;
  }

  /**
   * 批量取消收藏（乐观即时更新 + 后台单事务异步落库）。
   */
  removeFavoritesInBackground(trackUids: string[]): number {
    if (trackUids.length === 0) {
      return 0;
    }
    const targetSet = new Set<string>(trackUids);
    const prevFavorites = AppStorage.get<Track[]>('wm_favorites') ?? [];
    const removedCount = prevFavorites.filter((t: Track) => targetSet.has(t.uid)).length;
    if (removedCount === 0) {
      return 0;
    }
    const nextFavorites = prevFavorites.filter((t: Track) => !targetSet.has(t.uid));
    AppStorage.setOrCreate<Track[]>('wm_favorites', nextFavorites);
    AppStorage.setOrCreate<string[]>('wm_favoriteUids', nextFavorites.map((t: Track) => t.uid));

    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    if (cur !== null && cur !== undefined && targetSet.has(cur.uid)) {
      this.syncAVSessionState();
    }

    WhaleCoreBridge.removeFavoritesBatch(trackUids)
      .then(() => {
        this.refreshFavorites();
      })
      .catch((err: Object) => {
        this.refreshFavorites();
        this.showError(err instanceof Error ? err.message : String(err));
      });

    return removedCount;
  }

  /**
   * 将单首或多首曲目追加到当前待播队列末尾（按 uid 去重）；
   * 若当前没有任何在播曲目，则自动载入并开始播放队列首曲。
   */
  addTracksToQueue(tracks: Track[]): number {
    if (tracks.length === 0) {
      return 0;
    }
    const queue = AppStorage.get<Track[]>('wm_queue') ?? [];
    const existingUids = new Set<string>(queue.map((t: Track) => t.uid));
    const toAppend: Track[] = [];
    for (let i = 0; i < tracks.length; i++) {
      const t = tracks[i];
      if (!existingUids.has(t.uid)) {
        existingUids.add(t.uid);
        toAppend.push(t);
      }
    }
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    if (cur === null || cur === undefined) {
      const uniqueAll: Track[] = [];
      const seen = new Set<string>();
      for (let i = 0; i < tracks.length; i++) {
        if (!seen.has(tracks[i].uid)) {
          seen.add(tracks[i].uid);
          uniqueAll.push(tracks[i]);
        }
      }
      if (uniqueAll.length === 0) {
        return 0;
      }
      this.playTrack(uniqueAll[0], uniqueAll);
      return uniqueAll.length;
    }
    if (toAppend.length === 0) {
      return 0;
    }
    AppStorage.setOrCreate<Track[]>('wm_queue', queue.concat(toAppend));
    this.saveLastPlaybackState(true);
    return toAppend.length;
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

  private clearBufferingWatchdog(): void {
    if (this.bufferingTimer >= 0) {
      clearTimeout(this.bufferingTimer);
      this.bufferingTimer = -1;
    }
  }

  async playTrack(track: Track, newQueue?: Track[], qualityIdOverride?: string): Promise<void> {
    await this.playTrackInternal(track, newQueue, qualityIdOverride);
  }

  /** 按当前已启用音源与平台自动探测歌曲可选音质档位列表，供播放页音质与下载菜单动态渲染 */
  async refreshAvailableQualities(track?: Track | null): Promise<void> {
    const target = track !== undefined ? track : AppStorage.get<Track | null>('wm_currentTrack');
    if (target === null || target === undefined) {
      AppStorage.setOrCreate<QualityOption[]>('wm_availableQualities', []);
      return;
    }
    try {
      const options = await WhaleCoreBridge.getAvailableQualities(target);
      const latest = AppStorage.get<Track | null>('wm_currentTrack');
      if (latest !== null && latest !== undefined && latest.uid === target.uid) {
        AppStorage.setOrCreate<QualityOption[]>('wm_availableQualities', options);
      }
    } catch (_err) {
      // Keep previous list on transient probe failure.
    }
  }

  private async playTrackInternal(
    track: Track,
    newQueue?: Track[],
    qualityIdOverride?: string,
    attemptCount: number = 0,
    existingRequestId?: number,
    requestedQualityLabel?: string
  ): Promise<void> {
    const reqId = existingRequestId !== undefined ? existingRequestId : ++this.playRequestId;
    this.clearBufferingWatchdog();

    // 切歌瞬间并行预复位 AVPlayer 并立即刷新元数据，把媒体管线重置隐藏在直链解析期间，大幅缩短起播首帧耗时
    if (attemptCount === 0) {
      this.audioPlayer.prepareReset();
      AppStorage.setOrCreate<boolean>('wm_isPlaying', false);
      AppStorage.setOrCreate<PlayableSource | null>('wm_currentSource', null);
      AppStorage.setOrCreate<string>('wm_playbackError', '');
      AppStorage.setOrCreate<boolean>('wm_isBuffering', true);
      AppStorage.setOrCreate<Track | null>('wm_currentTrack', track);
      AppStorage.setOrCreate<number>('wm_positionMs', 0);
      const initialDurationMs = Math.round((track.duration_sec ?? 0) * 1000);
      AppStorage.setOrCreate<number>('wm_durationMs', initialDurationMs);
      AppStorage.setOrCreate<LyricLine[]>('wm_lyricLines', []);
      AppStorage.setOrCreate<number>('wm_activeLyricIdx', -1);
      AppStorage.setOrCreate<number>('wm_lyricOffsetMs', this.lyricOffsets.get(track.uid) ?? 0);
      // 切歌瞬间清空上一首歌的歌词缓存与元数据签名，确保实况窗立即刷新为新曲目而非残留旧歌信息
      this.currentRawLyricUid = '';
      this.currentRawLyric = '';
      this.lastSentMetaKey = '';
      if (qualityIdOverride === undefined) {
        AppStorage.setOrCreate<QualityOption[]>('wm_availableQualities', []);
      }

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
      this.avSessionMgr.ensureActivated();
      this.syncAVSessionMetadata(true);
      this.syncAVSessionState();
      this.refreshAvailableQualities(track);
    }

    try {
      let source: PlayableSource;
      if (track.plugin_id === 'local') {
        const lower = track.raw_id.toLowerCase();
        const isLossless = lower.endsWith('.flac') || lower.endsWith('.wav') || lower.endsWith('.alac');
        source = {
          uri: track.raw_id,
          is_local: true,
          headers: {},
          quality: isLossless ? 'super' : 'high',
          quality_id: 'local',
          quality_label: isLossless ? '本地无损' : '本地音频',
          resolved_plugin_id: 'local',
          fallback_used: false
        };
      } else {
        // 常规播放按设置中的 4 档「播放音质」起播并在缺失时由内核自动降档；
        // 单曲手动切换音质时传入细粒度 qualityIdOverride（可高于全局默认），自动匹配对应音源。
        const savedSettings = AppStorage.get<AppSettings>('wm_settings');
        const defaultQuality: AudioQuality = savedSettings?.preferred_quality ?? 'low';
        const targetQualityId: string = qualityIdOverride ?? defaultQuality;
        source = await WhaleCoreBridge.resolvePlayable(track, targetQualityId, true);
      }

      if (reqId !== this.playRequestId) {
        return;
      }

      AppStorage.setOrCreate<PlayableSource | null>('wm_currentSource', source);

      if (attemptCount === 0 && qualityIdOverride !== undefined) {
        const actualLabel = WhaleTheme.resolvedQualityBadge(
          source.quality_label,
          source.quality_id,
          source.quality
        );
        if (source.quality_id !== undefined && source.quality_id !== qualityIdOverride) {
          this.showToast(`暂不支持 ${requestedQualityLabel ?? qualityIdOverride}，已切换为 ${actualLabel}`, 'info');
        } else {
          this.showSuccess(`已切换音质：${actualLabel}`);
        }
      }

      const triggerAutoFailover = (reason: string): void => {
        if (reqId !== this.playRequestId) {
          return;
        }
        this.clearBufferingWatchdog();
        const failedPlugin = source.resolved_plugin_id ?? track.plugin_id;
        if (!source.is_local && attemptCount < 2) {
          // 上报当前失效音源并在后台静默切换到下一个可用音源
          WhaleCoreBridge.reportPlaybackFailure(track.uid, failedPlugin).catch(() => {});
          this.playTrackInternal(track, undefined, qualityIdOverride, attemptCount + 1, reqId, requestedQualityLabel).catch(() => {});
          return;
        }
        this.audioPlayer.resetOnError().catch(() => {});
        AppStorage.setOrCreate<boolean>('wm_isBuffering', false);
        AppStorage.setOrCreate<boolean>('wm_isPlaying', false);
        AppStorage.setOrCreate<string>('wm_playbackError', reason);
        this.showError(reason);
      };

      // 后台长时任务申请与 AVPlayer 喂源并行执行，避免 IPC 阻塞起播首帧
      const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
      this.bgTaskHelper.start(ctx).catch(() => {});

      if (!source.is_local) {
        this.bufferingTimer = setTimeout(() => {
          triggerAutoFailover('当前音源缓冲超时，已尝试切换其他音源');
        }, 5000);
      }

      await this.audioPlayer.playSource(source, {
        onStateChange: (_state, isPlaying: boolean) => {
          if (reqId !== this.playRequestId) {
            return;
          }
          AppStorage.setOrCreate<boolean>('wm_isPlaying', isPlaying);
          if (isPlaying) {
            this.clearBufferingWatchdog();
            AppStorage.setOrCreate<boolean>('wm_isBuffering', false);
            if (this.pendingResumeSeekMs > 1500) {
              const targetSeek = this.pendingResumeSeekMs;
              this.pendingResumeSeekMs = 0;
              this.audioPlayer.seek(targetSeek).catch(() => {});
              AppStorage.setOrCreate<number>('wm_positionMs', targetSeek);
            }
            // 起播成功时重新激活会话并校准元数据，确保实况窗与当前出声曲目严格一致
            this.avSessionMgr.ensureActivated();
            this.syncAVSessionMetadata(true);
          }
          this.syncAVSessionState();
        },
        onTimeUpdate: (timeMs: number) => {
          if (reqId !== this.playRequestId) {
            return;
          }
          AppStorage.setOrCreate<number>('wm_positionMs', timeMs);
          this.updateActiveLyricIndex(timeMs);
          const now = Date.now();
          if (now - this.lastSessionSyncMs > 1500) {
            this.lastSessionSyncMs = now;
            this.syncAVSessionState();
          }
          if (now - this.lastPlaybackSaveMs > 5000) {
            this.saveLastPlaybackState(false);
          }
        },
        onDurationUpdate: (durationMs: number) => {
          if (reqId !== this.playRequestId) {
            return;
          }
          if (durationMs > 0) {
            AppStorage.setOrCreate<number>('wm_durationMs', durationMs);
            this.syncAVSessionMetadata();
          }
        },
        onCompleted: () => {
          if (reqId !== this.playRequestId) {
            return;
          }
          this.handleTrackCompleted();
        },
        onError: (msg: string) => {
          if (reqId !== this.playRequestId) {
            return;
          }
          triggerAutoFailover(msg);
        },
        onAudioInterruptState: (isPlaying: boolean) => {
          if (reqId !== this.playRequestId) {
            return;
          }
          AppStorage.setOrCreate<boolean>('wm_isPlaying', isPlaying);
          const abilityCtx = AppStorage.get<common.UIAbilityContext>('abilityContext');
          if (isPlaying) {
            // 系统打断恢复续播时重新申请 AUDIO_PLAYBACK 长时任务，防止退后台静音
            this.bgTaskHelper.start(abilityCtx).catch(() => {});
            this.avSessionMgr.ensureActivated();
            this.syncAVSessionMetadata();
          } else {
            this.bgTaskHelper.stop(abilityCtx).catch(() => {});
          }
          this.syncAVSessionState();
        }
      });

      if (reqId !== this.playRequestId) {
        return;
      }

      if (attemptCount === 0) {
        this.saveLastPlaybackState(true);
        WhaleCoreBridge.recordPlayHistory(track).then(() => {
          if (reqId === this.playRequestId) {
            this.refreshHistory();
          }
        }).catch(() => {});

        this.fetchLyricsForTrack(track);
        // 后台缓存完成后刷新缓存占用与曲目计数
        setTimeout(() => {
          this.refreshCacheSize();
        }, 3500);
      }
      if (reqId === this.playRequestId) {
        this.syncAVSessionMetadata();
        this.syncAVSessionState();
      }
    } catch (err) {
      if (reqId !== this.playRequestId) {
        return;
      }
      this.clearBufferingWatchdog();
      AppStorage.setOrCreate<boolean>('wm_isBuffering', false);
      AppStorage.setOrCreate<boolean>('wm_isPlaying', false);
      const msg = err instanceof Error ? err.message : String(err);
      AppStorage.setOrCreate<string>('wm_playbackError', msg);
      this.showError(msg);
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
        this.currentRawLyricUid = track.uid;
        this.currentRawLyric = lyricData.raw_lrc ?? '';
        this.updateActiveLyricIndex(AppStorage.get<number>('wm_positionMs') ?? 0);
        // 歌词就绪后通过统一元数据入口推送完整 LRC 与当前实时词行，避免覆盖或错配
        this.syncAVSessionMetadata(true);
      }
    } catch (_err) {
      // Lyrics are optional; leave empty state when unavailable.
    }
  }

  private lastPlaybackPath(): string {
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    return filesDir.length > 0 ? `${filesDir}/last_playback.json` : '';
  }

  /** 将当前播放曲目、待播队列（最多保留 100 首以控制启动反序列化耗时）与播放进度持久化到本地沙箱。 */
  private saveLastPlaybackState(force: boolean): void {
    const now = Date.now();
    if (!force && now - this.lastPlaybackSaveMs < 4000) {
      return;
    }
    const path = this.lastPlaybackPath();
    const track = AppStorage.get<Track | null>('wm_currentTrack');
    if (path.length === 0 || track === null || track === undefined) {
      return;
    }
    this.lastPlaybackSaveMs = now;
    try {
      const fullQueue = AppStorage.get<Track[]>('wm_queue') ?? [];
      const curIdx = AppStorage.get<number>('wm_queueIndex') ?? 0;
      let savedQueue = fullQueue;
      let savedIndex = curIdx;
      if (fullQueue.length > 100) {
        const start = Math.max(0, Math.min(curIdx - 20, fullQueue.length - 100));
        savedQueue = fullQueue.slice(start, start + 100);
        savedIndex = Math.max(0, curIdx - start);
      }
      const payload: LastPlaybackPayload = {
        track: track,
        queue: savedQueue,
        queueIndex: savedIndex,
        positionMs: AppStorage.get<number>('wm_positionMs') ?? 0,
        durationMs: AppStorage.get<number>('wm_durationMs') ?? 0,
        loopMode: AppStorage.get<number>('wm_loopMode') ?? LOOP_LIST
      };
      this.enqueueAsyncFileWrite(path, JSON.stringify(payload));
    } catch (_err) {
      // Ignore transient sandbox write error.
    }
  }

  /** 启动时恢复上次播放记录（暂停待播态，点按播放即无缝继续）；若首次升级无存档则兜底回填最近播放首曲。 */
  private restoreLastPlaybackState(): void {
    const existing = AppStorage.get<Track | null>('wm_currentTrack');
    if (existing !== null && existing !== undefined) {
      return;
    }
    const path = this.lastPlaybackPath();
    let restoredTrack: Track | null = null;
    let restoredQueue: Track[] = [];
    let restoredIndex = 0;
    let restoredPos = 0;
    let restoredDur = 0;
    let restoredLoop = LOOP_LIST;

    if (path.length > 0) {
      try {
        if (fileIo.accessSync(path)) {
          const parsed = JSON.parse(fileIo.readTextSync(path)) as LastPlaybackPayload;
          if (parsed.track !== undefined && parsed.track.uid) {
            restoredTrack = parsed.track;
            restoredQueue = (parsed.queue !== undefined && parsed.queue.length > 0)
              ? parsed.queue
              : [parsed.track];
            restoredIndex = parsed.queueIndex !== undefined && parsed.queueIndex >= 0 && parsed.queueIndex < restoredQueue.length
              ? parsed.queueIndex
              : 0;
            restoredPos = Math.max(0, parsed.positionMs ?? 0);
            restoredDur = parsed.durationMs && parsed.durationMs > 0
              ? parsed.durationMs
              : Math.round((parsed.track.duration_sec ?? 0) * 1000);
            if (parsed.loopMode !== undefined && parsed.loopMode >= LOOP_SEQUENCE && parsed.loopMode <= LOOP_SHUFFLE) {
              restoredLoop = parsed.loopMode;
            }
          }
        }
      } catch (_err) {
        // Ignore corrupted last playback state.
      }
    }

    if (restoredTrack === null) {
      const history = AppStorage.get<Track[]>('wm_history') ?? [];
      if (history.length > 0) {
        restoredTrack = history[0];
        restoredQueue = history.slice(0, 50);
        restoredIndex = 0;
        restoredDur = Math.round((restoredTrack.duration_sec ?? 0) * 1000);
      }
    }

    if (restoredTrack !== null) {
      AppStorage.setOrCreate<Track | null>('wm_currentTrack', restoredTrack);
      AppStorage.setOrCreate<Track[]>('wm_queue', restoredQueue);
      AppStorage.setOrCreate<number>('wm_queueIndex', restoredIndex);
      AppStorage.setOrCreate<number>('wm_positionMs', restoredPos);
      AppStorage.setOrCreate<number>('wm_durationMs', restoredDur);
      AppStorage.setOrCreate<number>('wm_loopMode', restoredLoop);
      AppStorage.setOrCreate<boolean>('wm_isPlaying', false);
      AppStorage.setOrCreate<PlayableSource | null>('wm_currentSource', null);
      AppStorage.setOrCreate<number>('wm_lyricOffsetMs', this.lyricOffsets.get(restoredTrack.uid) ?? 0);
      this.currentRawLyricUid = '';
      this.currentRawLyric = '';
      this.lastSentMetaKey = '';
      this.refreshAvailableQualities(restoredTrack);
      this.fetchLyricsForTrack(restoredTrack);
      this.syncAVSessionMetadata(true);
      this.syncAVSessionState();
    }
  }

  private audioFocusPrefsPath(): string {
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    return filesDir.length > 0 ? `${filesDir}/audio_focus_prefs.json` : '';
  }

  /** 读取「与其他应用同时播放」与「自动续播」持久化偏好。 */
  private loadAudioFocusPrefs(): void {
    const path = this.audioFocusPrefsPath();
    if (path.length === 0) {
      return;
    }
    try {
      if (!fileIo.accessSync(path)) {
        return;
      }
      const parsed = JSON.parse(fileIo.readTextSync(path)) as AudioFocusPrefsPayload;
      if (typeof parsed.mixWithOthers === 'boolean') {
        AppStorage.setOrCreate<boolean>('wm_mixWithOthers', parsed.mixWithOthers);
      }
      if (typeof parsed.autoResumeAfterInterrupt === 'boolean') {
        AppStorage.setOrCreate<boolean>('wm_autoResumeAfterInterrupt', parsed.autoResumeAfterInterrupt);
      }
    } catch (_err) {
      // Ignore unreadable audio focus prefs file.
    }
  }

  private saveAudioFocusPrefs(): void {
    const path = this.audioFocusPrefsPath();
    if (path.length === 0) {
      return;
    }
    const payload: AudioFocusPrefsPayload = {
      mixWithOthers: AppStorage.get<boolean>('wm_mixWithOthers') ?? false,
      autoResumeAfterInterrupt: AppStorage.get<boolean>('wm_autoResumeAfterInterrupt') ?? true
    };
    this.enqueueAsyncFileWrite(path, JSON.stringify(payload));
  }

  /** 设置是否允许与其他应用同时播放音频，并即时同步底层 AudioSession 混音策略。 */
  setMixWithOthers(enabled: boolean): void {
    AppStorage.setOrCreate<boolean>('wm_mixWithOthers', enabled);
    this.saveAudioFocusPrefs();
    const autoResume = AppStorage.get<boolean>('wm_autoResumeAfterInterrupt') ?? true;
    this.audioPlayer.setAudioFocusPolicy(enabled, autoResume);
  }

  /** 设置独占播放模式下被其他应用音频打断后，对方停止时是否自动续播。 */
  setAutoResumeAfterInterrupt(enabled: boolean): void {
    AppStorage.setOrCreate<boolean>('wm_autoResumeAfterInterrupt', enabled);
    this.saveAudioFocusPrefs();
    const mixWithOthers = AppStorage.get<boolean>('wm_mixWithOthers') ?? false;
    this.audioPlayer.setAudioFocusPolicy(mixWithOthers, enabled);
  }

  private lyricOffsetsPath(): string {
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    return filesDir.length > 0 ? `${filesDir}/lyric_offsets.json` : '';
  }

  private lyricPrefsPath(): string {
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    return filesDir.length > 0 ? `${filesDir}/lyric_prefs.json` : '';
  }

  private loadLyricPrefs(): void {
    const path = this.lyricPrefsPath();
    if (path.length === 0) {
      return;
    }
    try {
      if (!fileIo.accessSync(path)) {
        return;
      }
      const parsed = JSON.parse(fileIo.readTextSync(path)) as LyricPrefsPayload;
      if (typeof parsed.sizeLevel === 'number') {
        const clamped = Math.max(0, Math.min(3, Math.round(parsed.sizeLevel)));
        AppStorage.setOrCreate<number>('wm_lyricSizeLevel', clamped);
      }
      if (typeof parsed.showTranslation === 'boolean') {
        AppStorage.setOrCreate<boolean>('wm_showTranslation', parsed.showTranslation);
      }
    } catch (_err) {
      // Ignore unreadable lyric preferences file.
    }
  }

  private saveLyricPrefs(): void {
    const path = this.lyricPrefsPath();
    if (path.length === 0) {
      return;
    }
    try {
      const payload: LyricPrefsPayload = {
        sizeLevel: AppStorage.get<number>('wm_lyricSizeLevel') ?? 1,
        showTranslation: AppStorage.get<boolean>('wm_showTranslation') ?? true
      };
      const f = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(payload));
      } finally {
        fileIo.closeSync(f.fd);
      }
    } catch (_err) {
      // Ignore write failures for lyric preferences.
    }
  }

  setLyricSizeLevel(level: number): void {
    const clamped = Math.max(0, Math.min(3, Math.round(level)));
    AppStorage.setOrCreate<number>('wm_lyricSizeLevel', clamped);
    this.saveLyricPrefs();
  }

  setShowTranslation(enabled: boolean): void {
    AppStorage.setOrCreate<boolean>('wm_showTranslation', enabled);
    this.saveLyricPrefs();
  }

  private loadLyricOffsets(): void {
    const path = this.lyricOffsetsPath();
    if (path.length === 0) {
      return;
    }
    try {
      if (!fileIo.accessSync(path)) {
        return;
      }
      const raw = fileIo.readTextSync(path);
      const parsed: Object = JSON.parse(raw);
      if (Array.isArray(parsed)) {
        const entries = parsed as Array<[string, number]>;
        for (let i = 0; i < entries.length; i++) {
          const item = entries[i];
          if (Array.isArray(item) && item.length === 2 && typeof item[0] === 'string' && typeof item[1] === 'number') {
            this.lyricOffsets.set(item[0], item[1]);
          }
        }
      }
    } catch (_err) {
      // Ignore unreadable offset cache.
    }
  }

  private saveLyricOffsets(): void {
    const path = this.lyricOffsetsPath();
    if (path.length === 0) {
      return;
    }
    try {
      const f = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(Array.from(this.lyricOffsets.entries())));
      } finally {
        fileIo.closeSync(f.fd);
      }
    } catch (_err) {
      // Ignore write failures for lyric offsets.
    }
  }

  /** 调节当前歌曲歌词同步偏移（正值=歌词提前，负值=歌词延后），并持久化按曲目保存。 */
  adjustLyricOffset(deltaMs: number): void {
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    const current = AppStorage.get<number>('wm_lyricOffsetMs') ?? 0;
    const next = Math.max(-15000, Math.min(15000, Math.round(current + deltaMs)));
    AppStorage.setOrCreate<number>('wm_lyricOffsetMs', next);
    if (cur !== null && cur !== undefined) {
      if (next === 0) {
        this.lyricOffsets.delete(cur.uid);
      } else {
        this.lyricOffsets.set(cur.uid, next);
      }
      this.saveLyricOffsets();
    }
    this.updateActiveLyricIndex(AppStorage.get<number>('wm_positionMs') ?? 0);
  }

  resetLyricOffset(): void {
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    AppStorage.setOrCreate<number>('wm_lyricOffsetMs', 0);
    if (cur !== null && cur !== undefined) {
      this.lyricOffsets.delete(cur.uid);
      this.saveLyricOffsets();
    }
    this.updateActiveLyricIndex(AppStorage.get<number>('wm_positionMs') ?? 0);
  }

  private updateActiveLyricIndex(positionMs: number): void {
    const lines = AppStorage.get<LyricLine[]>('wm_lyricLines') ?? [];
    if (lines.length === 0) {
      return;
    }
    const offsetMs = AppStorage.get<number>('wm_lyricOffsetMs') ?? 0;
    const effectiveMs = positionMs + offsetMs;
    let idx = -1;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].time_ms <= effectiveMs + 120) {
        idx = i;
      } else {
        break;
      }
    }
    const prev = AppStorage.get<number>('wm_activeLyricIdx') ?? -1;
    if (idx !== prev) {
      AppStorage.setOrCreate<number>('wm_activeLyricIdx', idx);
      // 同步当前高亮词行到实况窗单行歌词字段，保证实况窗胶囊实时跟随 App 内当前歌词（含同步偏移）
      const cur = AppStorage.get<Track | null>('wm_currentTrack');
      if (cur !== null && cur !== undefined) {
        const lineText = idx >= 0 && idx < lines.length ? (lines[idx].text ?? '').trim() : '';
        this.avSessionMgr.updateSingleLyric(cur.uid, lineText);
      }
    }
  }

  /**
   * Switches playback quality for the currently playing track without losing queue state or timestamp.
   */
  async switchQuality(qualityId: string, label?: string): Promise<void> {
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    if (cur !== null && cur !== undefined) {
      this.pendingResumeSeekMs = AppStorage.get<number>('wm_positionMs') ?? 0;
      await this.playTrackInternal(cur, undefined, qualityId, 0, undefined, label);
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
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    const src = AppStorage.get<PlayableSource | null>('wm_currentSource');
    // 若是从持久化恢复的待播曲目（尚未装载音频流），直接解析并续播到上次进度
    if (cur !== null && cur !== undefined && (src === null || src === undefined)) {
      this.pendingResumeSeekMs = AppStorage.get<number>('wm_positionMs') ?? 0;
      await this.playTrackInternal(cur);
      return;
    }
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    await this.bgTaskHelper.start(ctx);
    await this.audioPlayer.play();
    AppStorage.setOrCreate<boolean>('wm_isPlaying', true);
    this.avSessionMgr.ensureActivated();
    this.syncAVSessionMetadata(true);
    this.syncAVSessionState();
  }

  async pausePlayback(): Promise<void> {
    await this.audioPlayer.pause();
    AppStorage.setOrCreate<boolean>('wm_isPlaying', false);
    this.saveLastPlaybackState(true);
    // 遵循后台长时任务一致性规范：用户主动暂停时及时取消 AUDIO_PLAYBACK 任务
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    await this.bgTaskHelper.stop(ctx);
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
    this.saveLastPlaybackState(true);
    this.syncAVSessionState();
  }

  setLoopMode(mode: number): void {
    const clamped = mode >= LOOP_SEQUENCE && mode <= LOOP_SHUFFLE ? mode : LOOP_LIST;
    AppStorage.setOrCreate<number>('wm_loopMode', clamped);
    this.saveLastPlaybackState(true);
    this.syncAVSessionState();
  }

  cycleLoopMode(): void {
    const current = AppStorage.get<number>('wm_loopMode') ?? LOOP_LIST;
    let next = LOOP_LIST;
    if (current === LOOP_LIST) {
      next = LOOP_SINGLE;
    } else if (current === LOOP_SINGLE) {
      next = LOOP_SEQUENCE;
    } else if (current === LOOP_SEQUENCE) {
      next = LOOP_SHUFFLE;
    } else {
      next = LOOP_LIST;
    }
    this.setLoopMode(next);
  }

  private mapAVLoopMode(mode: avSession.LoopMode): number {
    switch (mode) {
      case avSession.LoopMode.LOOP_MODE_SEQUENCE:
        return LOOP_SEQUENCE;
      case avSession.LoopMode.LOOP_MODE_SINGLE:
        return LOOP_SINGLE;
      case avSession.LoopMode.LOOP_MODE_SHUFFLE:
        return LOOP_SHUFFLE;
      case avSession.LoopMode.LOOP_MODE_LIST:
      default:
        return LOOP_LIST;
    }
  }

  /**
   * 响应实况窗/播控中心发来的循环模式指令：
   * - `setTargetLoopMode`（isTarget=true）直接切换到指定目标模式；
   * - 传统 `setLoopMode` 若传入当前正在使用的模式，则按系统播控按钮语义自动步进到下一个模式。
   */
  handleAVSessionLoopMode(mode: avSession.LoopMode, isTarget: boolean): void {
    const mapped = this.mapAVLoopMode(mode);
    const current = AppStorage.get<number>('wm_loopMode') ?? LOOP_LIST;
    if (!isTarget && mapped === current) {
      this.cycleLoopMode();
      return;
    }
    this.setLoopMode(mapped);
  }

  private clearSleepTimerInterval(): void {
    if (this.sleepTimerInterval !== -1) {
      clearInterval(this.sleepTimerInterval);
      this.sleepTimerInterval = -1;
    }
    this.sleepTimerEndAtMs = 0;
  }

  /**
   * 定时关闭最终执行：重置定时状态、暂停并保存播放进度、释放后台长时任务后关闭应用。
   */
  private async executeSleepTimerShutdown(): Promise<void> {
    this.clearSleepTimerInterval();
    AppStorage.setOrCreate<SleepTimerMode>('wm_sleepTimerMode', 'off');
    AppStorage.setOrCreate<number>('wm_sleepTimerRemainSec', 0);
    AppStorage.setOrCreate<number>('wm_sleepTimerSelectedMin', 0);
    this.showToast('定时关闭已触发，正在关闭应用', 'info');
    try {
      await this.pausePlayback();
    } catch (_err) {
      // Ignore pause errors during shutdown.
    }
    this.saveLastPlaybackState(true);
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    try {
      await this.bgTaskHelper.stop(ctx);
    } catch (_err) {
      // Ignore background task stop errors during shutdown.
    }
    if (ctx !== undefined) {
      try {
        await ctx.terminateSelf();
      } catch (err) {
        hilog.error(DOMAIN, 'WhaleStore', 'terminateSelf failed: %{public}s', String(err));
      }
    }
  }

  /** 开启倒计时定时关闭（分钟），每秒刷新剩余秒数；到期结合「播完当前歌曲后关闭」开关决定立即关闭或等待当前曲目播完。 */
  setSleepTimerMinutes(minutes: number): void {
    this.clearSleepTimerInterval();
    const clampedMin = Math.max(1, Math.min(1440, Math.round(minutes)));
    const totalSec = clampedMin * 60;
    this.sleepTimerEndAtMs = Date.now() + totalSec * 1000;
    AppStorage.setOrCreate<SleepTimerMode>('wm_sleepTimerMode', 'countdown');
    AppStorage.setOrCreate<number>('wm_sleepTimerSelectedMin', clampedMin);
    AppStorage.setOrCreate<number>('wm_sleepTimerRemainSec', totalSec);
    this.sleepTimerInterval = setInterval(() => {
      const remainMs = this.sleepTimerEndAtMs - Date.now();
      if (remainMs <= 0) {
        this.clearSleepTimerInterval();
        const finishTrack = AppStorage.get<boolean>('wm_sleepTimerFinishTrack') === true;
        const isPlaying = AppStorage.get<boolean>('wm_isPlaying') === true;
        const hasTrack = (AppStorage.get<Track | null>('wm_currentTrack') ?? null) !== null;
        if (finishTrack && isPlaying && hasTrack) {
          AppStorage.setOrCreate<SleepTimerMode>('wm_sleepTimerMode', 'waiting_track_end');
          AppStorage.setOrCreate<number>('wm_sleepTimerRemainSec', 0);
          this.showToast('定时已到，将在当前歌曲播完后关闭应用', 'info');
        } else {
          this.executeSleepTimerShutdown();
        }
      } else {
        AppStorage.setOrCreate<number>('wm_sleepTimerRemainSec', Math.ceil(remainMs / 1000));
      }
    }, 1000);
    const finishTrack = AppStorage.get<boolean>('wm_sleepTimerFinishTrack') === true;
    this.showSuccess(
      finishTrack
        ? `已开启定时关闭：${clampedMin} 分钟后（播完当前歌曲后关闭）`
        : `已开启定时关闭：${clampedMin} 分钟后关闭应用`
    );
  }

  /** 切换「播完当前歌曲后关闭」开关；若当前正处于等待歌曲播完态且用户关闭开关，则立即执行关闭。 */
  setSleepTimerFinishTrack(enabled: boolean): void {
    AppStorage.setOrCreate<boolean>('wm_sleepTimerFinishTrack', enabled);
    const mode = AppStorage.get<SleepTimerMode>('wm_sleepTimerMode') ?? 'off';
    if (!enabled && mode === 'waiting_track_end') {
      this.executeSleepTimerShutdown();
    }
  }

  /** 取消当前定时关闭任务。 */
  cancelSleepTimer(silent: boolean = false): void {
    this.clearSleepTimerInterval();
    AppStorage.setOrCreate<SleepTimerMode>('wm_sleepTimerMode', 'off');
    AppStorage.setOrCreate<number>('wm_sleepTimerRemainSec', 0);
    AppStorage.setOrCreate<number>('wm_sleepTimerSelectedMin', 0);
    if (!silent) {
      this.showToast('已关闭定时关闭', 'info');
    }
  }

  private handleTrackCompleted(): void {
    const sleepMode = AppStorage.get<SleepTimerMode>('wm_sleepTimerMode') ?? 'off';
    if (sleepMode === 'waiting_track_end') {
      this.executeSleepTimerShutdown();
      return;
    }
    const mode = AppStorage.get<number>('wm_loopMode') ?? LOOP_LIST;
    if (mode === LOOP_SINGLE) {
      const cur = AppStorage.get<Track | null>('wm_currentTrack');
      if (cur !== null && cur !== undefined) {
        this.playTrack(cur);
        return;
      }
    }
    if (mode === LOOP_SEQUENCE) {
      const queue = AppStorage.get<Track[]>('wm_queue') ?? [];
      const curIdx = AppStorage.get<number>('wm_queueIndex') ?? 0;
      if (curIdx + 1 < queue.length) {
        this.playTrack(queue[curIdx + 1], queue);
      } else {
        // 顺序播放在列表末尾自然停止并回到起点，不再从头循环
        this.stopPlayback();
      }
      return;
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

  /**
   * 统一从 AppStorage 当前曲目快照组装并推送 AVSession 元数据，杜绝切歌/解码/歌词多路异步并发写入导致实况窗与 App 内容错配。
   */
  private syncAVSessionMetadata(force: boolean = false): void {
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    if (cur === null || cur === undefined) {
      return;
    }
    const storedDur = AppStorage.get<number>('wm_durationMs') ?? 0;
    const durationMs = storedDur > 0 ? storedDur : Math.round((cur.duration_sec ?? 0) * 1000);
    const rawLyric = this.currentRawLyricUid === cur.uid ? this.currentRawLyric : '';
    const lines = AppStorage.get<LyricLine[]>('wm_lyricLines') ?? [];
    const activeIdx = AppStorage.get<number>('wm_activeLyricIdx') ?? -1;
    const singleLyricText = (activeIdx >= 0 && activeIdx < lines.length)
      ? (lines[activeIdx].text ?? '').trim()
      : '';

    const queue = AppStorage.get<Track[]>('wm_queue') ?? [];
    const qIdx = AppStorage.get<number>('wm_queueIndex') ?? -1;
    let previousAssetId: string | undefined = undefined;
    let nextAssetId: string | undefined = undefined;
    if (queue.length > 1 && qIdx >= 0 && qIdx < queue.length) {
      previousAssetId = queue[(qIdx - 1 + queue.length) % queue.length].uid;
      nextAssetId = queue[(qIdx + 1) % queue.length].uid;
    }

    const key = `${cur.uid}|${cur.title}|${cur.artist}|${cur.artwork_url ?? ''}|${durationMs}|${rawLyric.length}|${previousAssetId ?? ''}|${nextAssetId ?? ''}`;
    if (!force && key === this.lastSentMetaKey) {
      return;
    }
    this.lastSentMetaKey = key;

    const payload: AVMetadataPayload = {
      track: cur,
      durationMs: durationMs,
      rawLyric: rawLyric,
      singleLyricText: singleLyricText,
      previousAssetId: previousAssetId,
      nextAssetId: nextAssetId
    };
    this.avSessionMgr.setMetadata(payload).catch(() => {});
  }

  /**
   * 立即强制将当前曲目元数据与播放状态全量同步到实况窗/播控中心（用于退至后台或状态校准）。
   */
  syncAVSessionNow(): void {
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    if (cur === null || cur === undefined) {
      return;
    }
    const isPlaying = AppStorage.get<boolean>('wm_isPlaying') ?? false;
    if (isPlaying) {
      this.avSessionMgr.ensureActivated();
    }
    this.syncAVSessionMetadata(true);
    this.syncAVSessionState();
  }

  private syncAVSessionState(): void {
    const isPlaying = AppStorage.get<boolean>('wm_isPlaying') ?? false;
    const isBuffering = AppStorage.get<boolean>('wm_isBuffering') ?? false;
    const pos = AppStorage.get<number>('wm_positionMs') ?? 0;
    const dur = AppStorage.get<number>('wm_durationMs') ?? 0;
    const cur = AppStorage.get<Track | null>('wm_currentTrack');
    const fav = cur !== null && cur !== undefined ? this.isFavorite(cur.uid) : false;
    const mode = AppStorage.get<number>('wm_loopMode') ?? LOOP_LIST;
    let avLoop = avSession.LoopMode.LOOP_MODE_LIST;
    if (mode === LOOP_SEQUENCE) {
      avLoop = avSession.LoopMode.LOOP_MODE_SEQUENCE;
    } else if (mode === LOOP_SINGLE) {
      avLoop = avSession.LoopMode.LOOP_MODE_SINGLE;
    } else if (mode === LOOP_SHUFFLE) {
      avLoop = avSession.LoopMode.LOOP_MODE_SHUFFLE;
    }
    const payload: AVPlaybackStatePayload = {
      isPlaying: isPlaying,
      isBuffering: isBuffering,
      positionMs: pos,
      durationMs: dur,
      isFavorite: fav,
      loopMode: avLoop
    };
    this.avSessionMgr.setPlaybackState(payload).catch(() => {});
  }

  async release(): Promise<void> {
    this.clearBufferingWatchdog();
    if (this.sleepTimerInterval !== -1) {
      clearInterval(this.sleepTimerInterval);
      this.sleepTimerInterval = -1;
    }
    if (this.toastTimer !== -1) {
      clearTimeout(this.toastTimer);
      this.toastTimer = -1;
    }
    if (this.engineEventListener !== null) {
      WhaleCoreBridge.removeEventListener(this.engineEventListener);
      this.engineEventListener = null;
    }
    await this.audioPlayer.release();
    await this.avSessionMgr.release();
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    await this.bgTaskHelper.release(ctx);
    this.initialized = false;
  }

  // ───────────────────────── 歌单排序持久化 ─────────────────────────

  private playlistSortPrefsPath(): string {
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    return filesDir.length > 0 ? `${filesDir}/playlist_sort_prefs.json` : '';
  }

  private loadPlaylistSortPrefs(): void {
    const path = this.playlistSortPrefsPath();
    if (path.length === 0) {
      return;
    }
    try {
      if (!fileIo.accessSync(path)) {
        return;
      }
      const raw = fileIo.readTextSync(path);
      const parsed: Object = JSON.parse(raw);
      if (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)) {
        const next: Record<string, PlaylistSortMode> = {};
        const rec = parsed as Record<string, string>;
        const keys = Object.keys(rec);
        for (let i = 0; i < keys.length; i++) {
          const k = keys[i];
          const v = rec[k];
          if (v === 'title') {
            next[k] = 'title';
          } else if (v === 'artist') {
            next[k] = 'artist';
          } else if (v === 'reverse') {
            next[k] = 'reverse';
          } else if (v === 'default') {
            next[k] = 'default';
          }
        }
        this.playlistSortPrefs = next;
      }
    } catch (_err) {
      // Ignore unreadable sort prefs.
    }
  }

  private savePlaylistSortPrefs(): void {
    const path = this.playlistSortPrefsPath();
    if (path.length === 0) {
      return;
    }
    try {
      const f = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(this.playlistSortPrefs));
      } finally {
        fileIo.closeSync(f.fd);
      }
    } catch (_err) {
      // Ignore non-fatal write errors.
    }
  }

  getPlaylistSortMode(sortKey: string): PlaylistSortMode {
    if (sortKey.length === 0) {
      return 'default';
    }
    const mode = this.playlistSortPrefs[sortKey];
    if (mode === 'title' || mode === 'artist' || mode === 'reverse' || mode === 'default') {
      return mode;
    }
    return 'default';
  }

  setPlaylistSortMode(sortKey: string, mode: PlaylistSortMode): void {
    if (sortKey.length === 0) {
      return;
    }
    if (mode === 'default') {
      const next: Record<string, PlaylistSortMode> = {};
      const keys = Object.keys(this.playlistSortPrefs);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        if (k !== sortKey) {
          next[k] = this.playlistSortPrefs[k];
        }
      }
      this.playlistSortPrefs = next;
    } else {
      this.playlistSortPrefs[sortKey] = mode;
    }
    this.savePlaylistSortPrefs();
  }

  // ───────────────────────── 云端歌单本地缓存（切平台自动释放） ─────────────────────────

  private cloudPlaylistCachePath(): string {
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    return filesDir.length > 0 ? `${filesDir}/cloud_playlist_cache.json` : '';
  }

  private loadCloudPlaylistCacheFromDisk(): void {
    if (this.cloudCacheLoaded) {
      return;
    }
    this.cloudCacheLoaded = true;
    const path = this.cloudPlaylistCachePath();
    if (path.length === 0) {
      return;
    }
    try {
      if (!fileIo.accessSync(path)) {
        return;
      }
      const raw = fileIo.readTextSync(path);
      const parsed = JSON.parse(raw) as CloudPlaylistCachePayload;
      if (parsed !== null && typeof parsed === 'object' && typeof parsed.platformId === 'string') {
        const emptyDetails: Record<string, MusicSheet> = {};
        this.cloudCache = {
          platformId: parsed.platformId,
          userId: typeof parsed.userId === 'string' ? parsed.userId : '',
          sheets: Array.isArray(parsed.sheets) ? parsed.sheets : [],
          details: parsed.details !== null && typeof parsed.details === 'object' ? parsed.details : emptyDetails
        };
      }
    } catch (_err) {
      this.cloudCache = null;
    }
  }

  private writeCloudPlaylistCacheToDisk(): void {
    const path = this.cloudPlaylistCachePath();
    if (path.length === 0) {
      return;
    }
    if (this.cloudCache === null) {
      fileIo.unlink(path).catch(() => {});
      return;
    }
    this.enqueueAsyncFileWrite(path, JSON.stringify(this.cloudCache));
  }

  getCachedCloudPlaylists(platformId: string, userId: string): MusicSheet[] | null {
    this.loadCloudPlaylistCacheFromDisk();
    if (
      this.cloudCache !== null &&
      this.cloudCache.platformId === platformId &&
      this.cloudCache.userId === userId
    ) {
      return this.cloudCache.sheets;
    }
    return null;
  }

  saveCachedCloudPlaylists(platformId: string, userId: string, sheets: MusicSheet[]): void {
    this.loadCloudPlaylistCacheFromDisk();
    const keepDetails: Record<string, MusicSheet> =
      this.cloudCache !== null &&
      this.cloudCache.platformId === platformId &&
      this.cloudCache.userId === userId
        ? this.cloudCache.details
        : {};
    this.cloudCache = {
      platformId: platformId,
      userId: userId,
      sheets: sheets,
      details: keepDetails
    };
    this.writeCloudPlaylistCacheToDisk();
  }

  getCachedCloudSheetDetail(platformId: string, detailKey: string): MusicSheet | null {
    this.loadCloudPlaylistCacheFromDisk();
    if (this.cloudCache === null || this.cloudCache.platformId !== platformId) {
      return null;
    }
    return this.cloudCache.details[detailKey] ?? null;
  }

  saveCachedCloudSheetDetail(platformId: string, userId: string, detailKey: string, sheet: MusicSheet): void {
    this.loadCloudPlaylistCacheFromDisk();
    if (this.cloudCache === null || this.cloudCache.platformId !== platformId) {
      this.cloudCache = {
        platformId: platformId,
        userId: userId,
        sheets: [],
        details: {}
      };
    }
    this.cloudCache.details[detailKey] = sheet;
    this.writeCloudPlaylistCacheToDisk();
  }

  /** 切换平台或退出登录时释放旧平台内存与磁盘中的云端歌单缓存。 */
  releaseCloudPlaylistCache(): void {
    this.cloudCacheLoaded = true;
    this.cloudCache = null;
    this.writeCloudPlaylistCacheToDisk();
  }
}
