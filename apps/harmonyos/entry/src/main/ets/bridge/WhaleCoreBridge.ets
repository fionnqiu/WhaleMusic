import whaleCore from 'libwhale_ffi_ohos.so';
import { hilog } from '@kit.PerformanceAnalysisKit';

export type AudioQuality = 'low' | 'standard' | 'high' | 'super';
export type SearchType = 'music' | 'artist' | 'album' | 'sheet';
export type FallbackPolicy = 'same_source_quality_first' | 'lossless_over_original';
export type DownloadState = 'pending' | 'downloading' | 'paused' | 'completed' | 'failed' | 'cancelled';

export interface Track {
  uid: string;
  plugin_id: string;
  raw_id: string;
  title: string;
  artist: string;
  album?: string;
  duration_sec?: number;
  artwork_url?: string;
  extra_json: string;
}

export interface ArtistItem {
  plugin_id: string;
  raw_id: string;
  name: string;
  avatar_url?: string;
  works_num?: number;
  extra_json: string;
}

export interface AlbumItem {
  plugin_id: string;
  raw_id: string;
  title: string;
  artist?: string;
  artwork_url?: string;
  date?: string;
  extra_json: string;
}

export interface MusicSheet {
  plugin_id: string;
  raw_id: string;
  title: string;
  artist?: string;
  cover_url?: string;
  description?: string;
  play_count?: number;
  tracks: Track[];
  extra_json: string;
}

export interface SearchResult {
  is_end: boolean;
  tracks: Track[];
  artists: ArtistItem[];
  albums: AlbumItem[];
  sheets: MusicSheet[];
  /** 成功返回结果的音源数（仅聚合搜索，单源搜索为 0）。 */
  sources_searched?: number;
  /** 搜索失败或超时的音源数（仅聚合搜索，单源搜索为 0）。 */
  sources_failed?: number;
}

export interface TrackSourceOption {
  plugin_id: string;
  plugin_name: string;
  score: number;
  is_original: boolean;
  track: Track;
}

/** Cross-source home feed: merged chart songs + recommended sheets. */
export interface HomeFeed {
  tracks: Track[];
  sheets: MusicSheet[];
}

export interface TopListItem {
  plugin_id: string;
  raw_id: string;
  title: string;
  cover_url?: string;
  description?: string;
  extra_json: string;
}

export interface TopListGroup {
  title: string;
  items: TopListItem[];
}

export interface RecommendTag {
  id: string;
  title: string;
}

export interface UserVariableSpec {
  key: string;
  name: string;
  hint?: string;
  secret: boolean;
}

export interface PluginMeta {
  id: string;
  name: string;
  version: string;
  author?: string;
  src_url?: string;
  enabled: boolean;
  source_kind: string;
  lx_supported_platforms: string[];
  priority: number;
  supported_search_types: string[];
  capabilities: string[];
  user_variables: UserVariableSpec[];
  user_vars_values: Record<string, string>;
  updated_at: number;
}

export interface QualityOption {
  id: string;
  label: string;
  tier: AudioQuality;
}

export interface PlayableSource {
  uri: string;
  is_local: boolean;
  headers: Record<string, string>;
  quality: AudioQuality;
  quality_id?: string;
  quality_label?: string;
  mime_hint?: string;
  resolved_plugin_id?: string;
  fallback_used: boolean;
  expires_at_ms?: number;
}

export interface LyricLine {
  time_ms: number;
  text: string;
  translation?: string;
}

export interface LyricData {
  raw_lrc?: string;
  translation_lrc?: string;
  lines: LyricLine[];
}

export interface Playlist {
  id: string;
  name: string;
  cover_url?: string;
  source_url?: string;
  sort_order: number;
  track_count: number;
  updated_at: number;
}

export interface DownloadTask {
  id: string;
  track_uid: string;
  title: string;
  artist: string;
  album?: string;
  duration_sec?: number;
  artwork_url?: string;
  quality: AudioQuality;
  state: DownloadState;
  received_bytes: number;
  total_bytes?: number;
  temp_path: string;
  final_path?: string;
  error_msg?: string;
  created_at: number;
  updated_at: number;
}

export interface LocalTrack {
  id: string;
  file_path: string;
  title: string;
  artist: string;
  album?: string;
  duration_sec?: number;
  file_size: number;
  mtime: number;
  format: string;
}

export interface PluginLogEntry {
  plugin_id: string;
  level: string;
  message: string;
  timestamp_ms: number;
}

export interface PluginDebugResult {
  ok: boolean;
  duration_ms: number;
  raw_json?: string;
  error?: string;
  logs: PluginLogEntry[];
}

export interface LanSyncHostInfo {
  host_ip: string;
  port: number;
  session_token: string;
  pairing_pin: string;
  qr_payload: string;
  expires_at_ms: number;
}

export interface LanSyncResult {
  merged_plugins: number;
  merged_subscriptions: number;
  merged_playlists: number;
  merged_favorites: number;
  merged_settings: number;
}

export interface PlatformAccountInfo {
  platform_id: string;
  logged_in: boolean;
  user_id?: string;
  nickname?: string;
  avatar_url?: string;
  is_vip: boolean;
  vip_label?: string;
}

export interface CloudPlaylistSyncResult {
  platform_id: string;
  synced_playlists: number;
  total_tracks: number;
}

export interface BackupSummary {
  path: string;
  encrypted: boolean;
  plugins_count: number;
  subscriptions_count: number;
  playlists_count: number;
  favorites_count: number;
}

export type StreamCacheLimitMode = 'bytes' | 'count';

export interface AppSettings {
  preferred_quality: AudioQuality;
  download_quality: AudioQuality;
  fallback_policy: FallbackPolicy;
  prefer_local_playback: boolean;
  max_concurrent_downloads: number;
  download_dir: string;
  filename_template: string;
  write_sibling_lrc: boolean;
  stream_cache_max_bytes: number;
  stream_cache_limit_mode?: StreamCacheLimitMode;
  stream_cache_max_tracks?: number;
}

export interface WhaleEventEnvelope {
  type: 'download_progress' | 'download_state_changed' | 'local_scan_progress' | 'plugin_log';
  task_id?: string;
  received_bytes?: number;
  total_bytes?: number;
  speed_bps?: number;
  state?: DownloadState;
  local_path?: string;
  error?: string;
  scanned?: number;
  indexed?: number;
  finished?: boolean;
  plugin_id?: string;
  level?: string;
  message?: string;
  timestamp_ms?: number;
}

interface OhosErrorEnvelope {
  kind?: string;
  message?: string;
}

interface UrlPayload {
  url: string;
}

interface InstallCodePayload {
  code: string;
  srcUrl?: string;
}

interface PluginIdPayload {
  pluginId: string;
}

interface SetPluginEnabledPayload {
  pluginId: string;
  enabled: boolean;
}

interface SetPluginUserVarsPayload {
  pluginId: string;
  vars: Record<string, string>;
}

interface ReorderLxSourcesPayload {
  orderedIds: string[];
}

interface DebugPluginPayload {
  pluginId: string;
  method: string;
  argsJson: string;
}

interface ListLogsPayload {
  pluginId?: string;
  limit: number;
}

interface SearchPayload {
  pluginId: string;
  query: string;
  page: number;
  searchType: SearchType;
}

interface SheetDetailPayload {
  pluginId: string;
  extraJson: string;
  page: number;
}

interface SearchAllPayload {
  query: string;
  page: number;
  searchType: SearchType;
  preferredSource?: string;
}

interface RecommendSheetsPayload {
  pluginId: string;
  tagId?: string;
  page: number;
}

interface HomeFeedPayload {
  trackLimit: number;
  sheetLimit: number;
}

interface ImportSheetPayload {
  pluginId: string;
  urlLike: string;
}

interface ResolvePlayablePayload {
  track: Track;
  qualityId?: string;
  qualityPref?: AudioQuality;
  allowCrossSource?: boolean;
}

interface ReportPlaybackFailurePayload {
  trackUid: string;
  pluginId: string;
}

interface TrackPayload {
  track: Track;
}

interface SyncCloudPlaylistPayload {
  pluginId: string;
  extraJson: string;
  fallbackTitle?: string;
  fallbackCover?: string;
}

interface LimitPayload {
  limit: number;
}

interface NamePayload {
  name: string;
}

interface PlaylistIdPayload {
  playlistId: string;
}

interface AddTracksToPlaylistPayload {
  playlistId: string;
  tracks: Track[];
}

interface RemoveTracksFromPlaylistPayload {
  playlistId: string;
  trackUids: string[];
}

interface TracksPayload {
  tracks: Track[];
}

interface TrackUidsPayload {
  trackUids: string[];
}

interface DirPathPayload {
  dirPath: string;
}

interface TrackUidPayload {
  trackUid: string;
}

interface RemoveLocalTrackPayload {
  filePath: string;
  deleteFile: boolean;
}

interface DeleteDownloadTaskPayload {
  taskId: string;
  deleteFile: boolean;
}

interface EnqueueDownloadPayload {
  tracks: Track[];
  quality: AudioQuality;
  targetDir?: string;
}

interface TaskIdPayload {
  taskId: string;
}

interface SaveSettingsPayload {
  settings: AppSettings;
}

interface PairingPayload {
  pairingPayload: string;
}

interface BackupPayload {
  path: string;
  passphrase?: string;
}

export type WhaleEventListener = (event: WhaleEventEnvelope) => void;

/**
 * Typed ArkTS service wrapping `libwhale_ffi_ohos.so` N-API exports.
 * Normalizes Rust `OhosErrorEnvelope` JSON rejections into human-readable Errors.
 */
export class WhaleCoreBridge {
  private static initialized: boolean = false;
  private static eventSubscribed: boolean = false;
  private static listeners: WhaleEventListener[] = [];

  static ping(): string {
    return whaleCore.ping();
  }

  static version(): string {
    return whaleCore.version();
  }

  static async initEngine(dataDir: string, secretKeyHex?: string): Promise<string> {
    if (WhaleCoreBridge.initialized) {
      return whaleCore.version();
    }
    const ver = await whaleCore.initEngine(dataDir, secretKeyHex);
    WhaleCoreBridge.initialized = true;
    return ver;
  }

  static addEventListener(listener: WhaleEventListener): void {
    if (WhaleCoreBridge.listeners.indexOf(listener) === -1) {
      WhaleCoreBridge.listeners.push(listener);
    }
    if (!WhaleCoreBridge.eventSubscribed && WhaleCoreBridge.initialized) {
      WhaleCoreBridge.eventSubscribed = true;
      whaleCore.subscribeEvents((err: Error | null, eventJson: string) => {
        if (err !== null || !eventJson) {
          return;
        }
        try {
          const parsed = JSON.parse(eventJson) as WhaleEventEnvelope;
          for (let i = 0; i < WhaleCoreBridge.listeners.length; i++) {
            WhaleCoreBridge.listeners[i](parsed);
          }
        } catch (_parseErr) {
          // Drop malformed event payload defensively.
        }
      });
    }
  }

  static removeEventListener(listener: WhaleEventListener): void {
    WhaleCoreBridge.listeners = WhaleCoreBridge.listeners.filter((item) => item !== listener);
  }

  private static async callJson<T>(op: string, payloadObj?: Object): Promise<T> {
    const payloadStr = payloadObj !== undefined ? JSON.stringify(payloadObj) : '{}';
    try {
      const raw: Object = await whaleCore.invoke(op, payloadStr) as Object;
      // napi-ohos 在异步失败时可能将 Error 对象作为 Promise resolve 值返回，需拦截并提取真实错误信息
      if (typeof raw !== 'string') {
        throw new Error(WhaleCoreBridge.extractErrorMessage(raw));
      }
      return JSON.parse(raw) as T;
    } catch (err) {
      const msg = WhaleCoreBridge.extractErrorMessage(err);
      hilog.error(0x0026, 'WhaleCoreBridge', 'callJson(%{public}s) failed: %{public}s', op, msg);
      throw new Error(msg);
    }
  }

  private static async callVoid(op: string, payloadObj?: Object): Promise<void> {
    const payloadStr = payloadObj !== undefined ? JSON.stringify(payloadObj) : '{}';
    try {
      const raw: Object = await whaleCore.invoke(op, payloadStr) as Object;
      if (typeof raw !== 'string') {
        throw new Error(WhaleCoreBridge.extractErrorMessage(raw));
      }
    } catch (err) {
      const msg = WhaleCoreBridge.extractErrorMessage(err);
      hilog.error(0x0026, 'WhaleCoreBridge', 'callVoid(%{public}s) failed: %{public}s', op, msg);
      throw new Error(msg);
    }
  }

  private static extractErrorMessage(err: Object): string {
    const rawMsg = err instanceof Error ? err.message : String(err);
    const trimmed = rawMsg.trim();
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        const env = JSON.parse(trimmed) as OhosErrorEnvelope;
        if (env.message && env.message.length > 0) {
          return env.kind ? `[${env.kind}] ${env.message}` : env.message;
        }
      } catch (_e) {
        // Fall back to raw message string.
      }
    }
    return rawMsg;
  }

  // --- Built-in Platforms & LX Custom Sources ---

  static async installPluginFromUrl(url: string): Promise<PluginMeta> {
    const payload: UrlPayload = { url };
    return await WhaleCoreBridge.callJson<PluginMeta>('installPluginFromUrl', payload);
  }

  static async installPluginFromCode(code: string, srcUrl?: string): Promise<PluginMeta> {
    const payload: InstallCodePayload = { code, srcUrl };
    return await WhaleCoreBridge.callJson<PluginMeta>('installPluginFromCode', payload);
  }

  static async listPlugins(): Promise<PluginMeta[]> {
    return await WhaleCoreBridge.callJson<PluginMeta[]>('listPlugins');
  }

  /** 恢复被删除的内置平台（网易云音乐 / QQ 音乐）；仅被停用的不会被重新启用。 */
  static async restoreBuiltinPlugins(): Promise<string[]> {
    return await WhaleCoreBridge.callJson<string[]>('restoreBuiltinPlugins');
  }

  static async setPluginEnabled(pluginId: string, enabled: boolean): Promise<void> {
    const payload: SetPluginEnabledPayload = { pluginId, enabled };
    await WhaleCoreBridge.callVoid('setPluginEnabled', payload);
  }

  static async setPluginUserVars(pluginId: string, vars: Record<string, string>): Promise<void> {
    const payload: SetPluginUserVarsPayload = { pluginId, vars };
    await WhaleCoreBridge.callVoid('setPluginUserVars', payload);
  }

  static async reorderLxSources(orderedIds: string[]): Promise<void> {
    const payload: ReorderLxSourcesPayload = { orderedIds };
    await WhaleCoreBridge.callVoid('reorderLxSources', payload);
  }

  static async removePlugin(pluginId: string): Promise<void> {
    const payload: PluginIdPayload = { pluginId };
    await WhaleCoreBridge.callVoid('removePlugin', payload);
  }

  static async debugPlugin(pluginId: string, method: string, argsJson: string): Promise<PluginDebugResult> {
    const payload: DebugPluginPayload = { pluginId, method, argsJson };
    return await WhaleCoreBridge.callJson<PluginDebugResult>('debugPlugin', payload);
  }

  static async listLogs(pluginId?: string, limit: number = 100): Promise<PluginLogEntry[]> {
    const payload: ListLogsPayload = { pluginId, limit };
    return await WhaleCoreBridge.callJson<PluginLogEntry[]>('listLogs', payload);
  }

  // --- Discovery & Search ---

  static async search(
    pluginId: string,
    query: string,
    page: number = 1,
    searchType: SearchType = 'music'
  ): Promise<SearchResult> {
    const payload: SearchPayload = {
      pluginId,
      query,
      page,
      searchType
    };
    return await WhaleCoreBridge.callJson<SearchResult>('search', payload);
  }

  static async getTopLists(pluginId: string): Promise<TopListGroup[]> {
    const payload: PluginIdPayload = { pluginId };
    return await WhaleCoreBridge.callJson<TopListGroup[]>('getTopLists', payload);
  }

  /** 全源聚合搜索：内核并发搜索所有支持该类型的已启用音源，支持按指定音源优先排序并去重。 */
  static async searchAll(
    query: string,
    page: number = 1,
    searchType: SearchType = 'music',
    preferredSource?: string
  ): Promise<SearchResult> {
    const payload: SearchAllPayload = { query, page, searchType, preferredSource };
    return await WhaleCoreBridge.callJson<SearchResult>('searchAll', payload);
  }

  static async getTopListDetail(pluginId: string, extraJson: string, page: number = 1): Promise<MusicSheet> {
    const payload: SheetDetailPayload = { pluginId, extraJson, page };
    return await WhaleCoreBridge.callJson<MusicSheet>('getTopListDetail', payload);
  }

  static async getRecommendSheetTags(pluginId: string): Promise<RecommendTag[]> {
    const payload: PluginIdPayload = { pluginId };
    return await WhaleCoreBridge.callJson<RecommendTag[]>('getRecommendSheetTags', payload);
  }

  static async getRecommendSheets(pluginId: string, tagId?: string, page: number = 1): Promise<MusicSheet[]> {
    const payload: RecommendSheetsPayload = { pluginId, tagId, page };
    return await WhaleCoreBridge.callJson<MusicSheet[]>('getRecommendSheets', payload);
  }

  /** 全源聚合首页：每个音源取榜单第一张的全部歌曲 + 第一页推荐歌单，后端已完成去重。 */
  static async aggregateHomeFeed(trackLimit: number = 100, sheetLimit: number = 30): Promise<HomeFeed> {
    const payload: HomeFeedPayload = { trackLimit, sheetLimit };
    return await WhaleCoreBridge.callJson<HomeFeed>('aggregateHomeFeed', payload);
  }

  static async getMusicSheetInfo(pluginId: string, extraJson: string, page: number = 1): Promise<MusicSheet> {
    const payload: SheetDetailPayload = { pluginId, extraJson, page };
    return await WhaleCoreBridge.callJson<MusicSheet>('getMusicSheetInfo', payload);
  }

  static async getAlbumInfo(pluginId: string, extraJson: string, page: number = 1): Promise<MusicSheet> {
    const payload: SheetDetailPayload = { pluginId, extraJson, page };
    return await WhaleCoreBridge.callJson<MusicSheet>('getAlbumInfo', payload);
  }

  static async getArtistWorks(pluginId: string, extraJson: string, page: number = 1): Promise<MusicSheet> {
    const payload: SheetDetailPayload = { pluginId, extraJson, page };
    return await WhaleCoreBridge.callJson<MusicSheet>('getArtistWorks', payload);
  }

  static async importMusicSheet(pluginId: string, urlLike: string): Promise<MusicSheet> {
    const payload: ImportSheetPayload = { pluginId, urlLike };
    return await WhaleCoreBridge.callJson<MusicSheet>('importMusicSheet', payload);
  }

  // --- Playback & Lyrics ---

  static async resolvePlayable(
    track: Track,
    qualityId?: string,
    allowCrossSource: boolean = true
  ): Promise<PlayableSource> {
    const payload: ResolvePlayablePayload = { track, qualityId, allowCrossSource };
    return await WhaleCoreBridge.callJson<PlayableSource>('resolvePlayable', payload);
  }

  static async getAvailableQualities(track: Track): Promise<QualityOption[]> {
    const payload: TrackPayload = { track };
    return await WhaleCoreBridge.callJson<QualityOption[]>('getAvailableQualities', payload);
  }

  static async reportPlaybackFailure(trackUid: string, pluginId: string): Promise<void> {
    const payload: ReportPlaybackFailurePayload = { trackUid, pluginId };
    await WhaleCoreBridge.callJson<boolean>('reportPlaybackFailure', payload);
  }

  static async findTrackSources(track: Track): Promise<TrackSourceOption[]> {
    const payload: TrackPayload = { track };
    return await WhaleCoreBridge.callJson<TrackSourceOption[]>('findTrackSources', payload);
  }

  static async getLyric(track: Track): Promise<LyricData> {
    const payload: TrackPayload = { track };
    return await WhaleCoreBridge.callJson<LyricData>('getLyric', payload);
  }

  // --- Library & Local ---

  static async toggleFavorite(track: Track): Promise<boolean> {
    const payload: TrackPayload = { track };
    return await WhaleCoreBridge.callJson<boolean>('toggleFavorite', payload);
  }

  static async addFavoritesBatch(tracks: Track[]): Promise<number> {
    const payload: TracksPayload = { tracks };
    return await WhaleCoreBridge.callJson<number>('addFavoritesBatch', payload);
  }

  static async removeFavoritesBatch(trackUids: string[]): Promise<number> {
    const payload: TrackUidsPayload = { trackUids };
    return await WhaleCoreBridge.callJson<number>('removeFavoritesBatch', payload);
  }

  static async listFavorites(): Promise<Track[]> {
    return await WhaleCoreBridge.callJson<Track[]>('listFavorites');
  }

  static async recordPlayHistory(track: Track): Promise<void> {
    const payload: TrackPayload = { track };
    await WhaleCoreBridge.callVoid('recordPlayHistory', payload);
  }

  static async listPlayHistory(limit: number = 50): Promise<Track[]> {
    const payload: LimitPayload = { limit };
    return await WhaleCoreBridge.callJson<Track[]>('listPlayHistory', payload);
  }

  static async createPlaylist(name: string): Promise<Playlist> {
    const payload: NamePayload = { name };
    return await WhaleCoreBridge.callJson<Playlist>('createPlaylist', payload);
  }

  static async listPlaylists(): Promise<Playlist[]> {
    return await WhaleCoreBridge.callJson<Playlist[]>('listPlaylists');
  }

  static async addTracksToPlaylist(playlistId: string, tracks: Track[]): Promise<void> {
    const payload: AddTracksToPlaylistPayload = { playlistId, tracks };
    await WhaleCoreBridge.callVoid('addTracksToPlaylist', payload);
  }

  static async getPlaylistTracks(playlistId: string): Promise<Track[]> {
    const payload: PlaylistIdPayload = { playlistId };
    return await WhaleCoreBridge.callJson<Track[]>('getPlaylistTracks', payload);
  }

  static async removeTracksFromPlaylist(playlistId: string, trackUids: string[]): Promise<number> {
    const payload: RemoveTracksFromPlaylistPayload = { playlistId, trackUids };
    return await WhaleCoreBridge.callJson<number>('removeTracksFromPlaylist', payload);
  }

  static async deletePlaylist(playlistId: string): Promise<void> {
    const payload: PlaylistIdPayload = { playlistId };
    await WhaleCoreBridge.callVoid('deletePlaylist', payload);
  }

  static async scanLocalDirectory(dirPath: string): Promise<LocalTrack[]> {
    const payload: DirPathPayload = { dirPath };
    return await WhaleCoreBridge.callJson<LocalTrack[]>('scanLocalDirectory', payload);
  }

  static async listLocalTracks(): Promise<LocalTrack[]> {
    return await WhaleCoreBridge.callJson<LocalTrack[]>('listLocalTracks');
  }

  static async getTrack(trackUid: string): Promise<Track | null> {
    const payload: TrackUidPayload = { trackUid };
    return await WhaleCoreBridge.callJson<Track | null>('getTrack', payload);
  }

  static async removeLocalTrack(filePath: string, deleteFile: boolean = false): Promise<void> {
    const payload: RemoveLocalTrackPayload = { filePath, deleteFile };
    await WhaleCoreBridge.callVoid('removeLocalTrack', payload);
  }

  // --- Downloads & Cache ---

  static async enqueueDownload(
    tracks: Track[],
    quality: AudioQuality = 'super',
    targetDir?: string
  ): Promise<DownloadTask[]> {
    const payload: EnqueueDownloadPayload = { tracks, quality, targetDir };
    return await WhaleCoreBridge.callJson<DownloadTask[]>('enqueueDownload', payload);
  }

  static async pauseDownload(taskId: string): Promise<void> {
    const payload: TaskIdPayload = { taskId };
    await WhaleCoreBridge.callVoid('pauseDownload', payload);
  }

  static async resumeDownload(taskId: string): Promise<void> {
    const payload: TaskIdPayload = { taskId };
    await WhaleCoreBridge.callVoid('resumeDownload', payload);
  }

  static async cancelDownload(taskId: string): Promise<void> {
    const payload: TaskIdPayload = { taskId };
    await WhaleCoreBridge.callVoid('cancelDownload', payload);
  }

  static async deleteDownloadTask(taskId: string, deleteFile: boolean = false): Promise<void> {
    const payload: DeleteDownloadTaskPayload = { taskId, deleteFile };
    await WhaleCoreBridge.callVoid('deleteDownloadTask', payload);
  }

  static async listDownloads(): Promise<DownloadTask[]> {
    return await WhaleCoreBridge.callJson<DownloadTask[]>('listDownloads');
  }

  static async streamCacheSizeBytes(): Promise<number> {
    return await WhaleCoreBridge.callJson<number>('streamCacheSizeBytes');
  }

  static async streamCacheTrackCount(): Promise<number> {
    return await WhaleCoreBridge.callJson<number>('streamCacheTrackCount');
  }

  static async clearStreamCache(): Promise<void> {
    await WhaleCoreBridge.callVoid('clearStreamCache');
  }

  // --- Settings, LAN Sync & Backup ---

  static async getSettings(): Promise<AppSettings> {
    return await WhaleCoreBridge.callJson<AppSettings>('getSettings');
  }

  static async saveSettings(settings: AppSettings): Promise<void> {
    const payload: SaveSettingsPayload = { settings };
    await WhaleCoreBridge.callVoid('saveSettings', payload);
  }

  static async startLanSyncHost(): Promise<LanSyncHostInfo> {
    return await WhaleCoreBridge.callJson<LanSyncHostInfo>('startLanSyncHost');
  }

  static async stopLanSyncHost(): Promise<void> {
    await WhaleCoreBridge.callVoid('stopLanSyncHost');
  }

  static async syncWithLanPeer(pairingPayload: string): Promise<LanSyncResult> {
    const payload: PairingPayload = { pairingPayload };
    return await WhaleCoreBridge.callJson<LanSyncResult>('syncWithLanPeer', payload);
  }

  static async exportBackup(path: string, passphrase?: string): Promise<BackupSummary> {
    const payload: BackupPayload = { path, passphrase };
    return await WhaleCoreBridge.callJson<BackupSummary>('exportBackup', payload);
  }

  static async importBackup(path: string, passphrase?: string): Promise<BackupSummary> {
    const payload: BackupPayload = { path, passphrase };
    return await WhaleCoreBridge.callJson<BackupSummary>('importBackup', payload);
  }

  static async restoreBuiltinLxSources(): Promise<string[]> {
    return await WhaleCoreBridge.callJson<string[]>('restoreBuiltinLxSources');
  }

  static async updateBuiltinLxSources(): Promise<number> {
    return await WhaleCoreBridge.callJson<number>('updateBuiltinLxSources');
  }

  static async getPlatformAccountInfo(pluginId: string): Promise<PlatformAccountInfo> {
    const payload: PluginIdPayload = { pluginId };
    return await WhaleCoreBridge.callJson<PlatformAccountInfo>('getPlatformAccountInfo', payload);
  }

  static async listPlatformAccountPlaylists(pluginId: string): Promise<MusicSheet[]> {
    const payload: PluginIdPayload = { pluginId };
    return await WhaleCoreBridge.callJson<MusicSheet[]>('listPlatformAccountPlaylists', payload);
  }

  static async syncCloudPlaylist(
    pluginId: string,
    extraJson: string,
    fallbackTitle?: string,
    fallbackCover?: string
  ): Promise<Playlist> {
    const payload: SyncCloudPlaylistPayload = { pluginId, extraJson, fallbackTitle, fallbackCover };
    return await WhaleCoreBridge.callJson<Playlist>('syncCloudPlaylist', payload);
  }

  static async syncAllPlatformPlaylists(pluginId: string): Promise<CloudPlaylistSyncResult> {
    const payload: PluginIdPayload = { pluginId };
    return await WhaleCoreBridge.callJson<CloudPlaylistSyncResult>('syncAllPlatformPlaylists', payload);
  }
}
