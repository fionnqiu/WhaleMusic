use serde::{Deserialize, Serialize};
use std::collections::HashMap;

/// Supported audio quality tiers in descending preference order.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AudioQuality {
    Low,
    Standard,
    High,
    Super,
}

impl AudioQuality {
    pub fn as_str(&self) -> &'static str {
        match self {
            AudioQuality::Low => "low",
            AudioQuality::Standard => "standard",
            AudioQuality::High => "high",
            AudioQuality::Super => "super",
        }
    }

    /// Numeric tier rank for comparing cached vs requested quality.
    pub fn rank(&self) -> u8 {
        match self {
            AudioQuality::Low => 0,
            AudioQuality::Standard => 1,
            AudioQuality::High => 2,
            AudioQuality::Super => 3,
        }
    }

    pub fn from_str_lossy(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "low" => AudioQuality::Low,
            "high" => AudioQuality::High,
            "super" | "lossless" | "flac" => AudioQuality::Super,
            _ => AudioQuality::Standard,
        }
    }

    /// Descending order used for same-source quality fallback.
    pub fn fallback_order(preferred: AudioQuality) -> Vec<AudioQuality> {
        let all = [
            AudioQuality::Super,
            AudioQuality::High,
            AudioQuality::Standard,
            AudioQuality::Low,
        ];
        let start_idx = all.iter().position(|q| *q == preferred).unwrap_or(2);
        all[start_idx..].to_vec()
    }
}

/// Fine-grained playable/downloadable audio quality option discovered from enabled sources.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct QualityOption {
    pub id: String,
    pub label: String,
    pub tier: AudioQuality,
}

impl QualityOption {
    /// Normalizes heterogeneous LX/platform quality strings to a canonical fine-grained ID.
    pub fn canonical_id(raw: &str) -> Option<&'static str> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "master" => Some("master"),
            "atmos_plus" | "atmosplus" => Some("atmos_plus"),
            "atmos" | "atmos_2" | "spatial" => Some("atmos"),
            "hires" | "hi-res" | "hi_res" => Some("hires"),
            "flac24bit" | "sq24" | "hr" => Some("flac24bit"),
            "flac" | "super" | "lossless" | "sq" | "ape" => Some("flac"),
            "320k" | "high" | "hq" | "320" => Some("320k"),
            "192k" | "standard" | "192" => Some("192k"),
            "128k" | "low" | "128" => Some("128k"),
            _ => None,
        }
    }

    pub fn from_raw_id(raw: &str) -> Option<QualityOption> {
        let canon = Self::canonical_id(raw)?;
        let (label, tier) = match canon {
            "master" => ("臻品母带", AudioQuality::Super),
            "atmos_plus" => ("臻品全景声", AudioQuality::Super),
            "atmos" => ("全景声", AudioQuality::Super),
            "hires" => ("Hi-Res", AudioQuality::Super),
            "flac24bit" => ("Hi-Res 24bit", AudioQuality::Super),
            "flac" => ("无损 FLAC", AudioQuality::Super),
            "320k" => ("极高 320k", AudioQuality::High),
            "192k" => ("高品质 192k", AudioQuality::Standard),
            "128k" => ("标准 128k", AudioQuality::Low),
            _ => return None,
        };
        Some(QualityOption {
            id: canon.to_string(),
            label: label.to_string(),
            tier,
        })
    }

    pub fn from_coarse(q: AudioQuality) -> QualityOption {
        let id = match q {
            AudioQuality::Super => "flac",
            AudioQuality::High => "320k",
            AudioQuality::Standard => "192k",
            AudioQuality::Low => "128k",
        };
        Self::from_raw_id(id).unwrap_or(QualityOption {
            id: "192k".to_string(),
            label: "高品质 192k".to_string(),
            tier: AudioQuality::Standard,
        })
    }

    pub fn rank_for_id(id: &str) -> i32 {
        match Self::canonical_id(id).unwrap_or("") {
            "master" => 8,
            "atmos_plus" => 7,
            "atmos" => 6,
            "hires" => 5,
            "flac24bit" => 4,
            "flac" => 3,
            "320k" => 2,
            "192k" => 1,
            "128k" => 0,
            _ => -1,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SearchType {
    Music,
    Artist,
    Album,
    Sheet,
}

impl SearchType {
    pub fn as_str(&self) -> &'static str {
        match self {
            SearchType::Music => "music",
            SearchType::Artist => "artist",
            SearchType::Album => "album",
            SearchType::Sheet => "sheet",
        }
    }
}

/// Strategy when preferred quality is missing on the track's original source.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FallbackPolicy {
    /// Try original plugin across descending qualities first, then cross-source fallback.
    SameSourceQualityFirst,
    /// When lossless/target quality is unavailable on original plugin, try cross-source first.
    LosslessOverOriginal,
}

impl Default for FallbackPolicy {
    fn default() -> Self {
        Self::SameSourceQualityFirst
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Track {
    pub uid: String,
    pub plugin_id: String,
    pub raw_id: String,
    pub title: String,
    pub artist: String,
    #[serde(default)]
    pub album: Option<String>,
    #[serde(default)]
    pub duration_sec: Option<f64>,
    #[serde(default)]
    pub artwork_url: Option<String>,
    /// Preserved raw plugin item fields (`id`, `platform`, `qualities`, etc.) required by getMediaSource/getLyric.
    #[serde(default)]
    pub extra_json: String,
}

impl Track {
    pub fn compute_uid(plugin_id: &str, raw_id: &str) -> String {
        format!("{plugin_id}:{raw_id}")
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ArtistItem {
    pub plugin_id: String,
    pub raw_id: String,
    pub name: String,
    #[serde(default)]
    pub avatar_url: Option<String>,
    #[serde(default)]
    pub works_num: Option<u32>,
    #[serde(default)]
    pub extra_json: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AlbumItem {
    pub plugin_id: String,
    pub raw_id: String,
    pub title: String,
    #[serde(default)]
    pub artist: Option<String>,
    #[serde(default)]
    pub artwork_url: Option<String>,
    #[serde(default)]
    pub date: Option<String>,
    #[serde(default)]
    pub extra_json: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MusicSheet {
    pub plugin_id: String,
    pub raw_id: String,
    pub title: String,
    #[serde(default)]
    pub artist: Option<String>,
    #[serde(default)]
    pub cover_url: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub play_count: Option<u64>,
    #[serde(default)]
    pub tracks: Vec<Track>,
    #[serde(default)]
    pub extra_json: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SearchResult {
    pub is_end: bool,
    pub tracks: Vec<Track>,
    pub artists: Vec<ArtistItem>,
    pub albums: Vec<AlbumItem>,
    pub sheets: Vec<MusicSheet>,
    /// Number of sources that answered without error (aggregate search only;
    /// `0` for single-source search so existing payloads stay unchanged).
    #[serde(default)]
    pub sources_searched: u32,
    /// Number of sources that errored or timed out during aggregate search.
    #[serde(default)]
    pub sources_failed: u32,
}

/// Candidate platform option returned when probing which enabled built-in
/// platforms carry a matching copy of the active track for manual switching.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TrackSourceOption {
    pub plugin_id: String,
    pub plugin_name: String,
    pub score: u8,
    pub is_original: bool,
    pub track: Track,
}

/// Logged-in account profile and VIP status for a built-in music platform.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct PlatformAccountInfo {
    pub platform_id: String,
    pub logged_in: bool,
    #[serde(default)]
    pub user_id: Option<String>,
    #[serde(default)]
    pub nickname: Option<String>,
    #[serde(default)]
    pub avatar_url: Option<String>,
    #[serde(default)]
    pub is_vip: bool,
    #[serde(default)]
    pub vip_label: Option<String>,
}

/// Shared web-login entry configuration & cookie-capture rules for a music platform.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct PlatformLoginConfig {
    pub platform_id: String,
    pub display_name: String,
    pub mobile_url: String,
    pub desktop_url: String,
    pub default_desktop: bool,
    pub auto_click_login: bool,
    pub auto_click_script: String,
    #[serde(default)]
    pub cookie_urls: Vec<String>,
    #[serde(default)]
    pub cookie_domains: Vec<String>,
    pub cookie_tutorial_host: String,
    pub required_keys_hint: String,
    pub tip: String,
}

/// Outcome of verifying and saving a platform cookie in core (with automatic rollback on failure).
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct VerifyPlatformCookieResult {
    pub verified: bool,
    pub can_force: bool,
    pub account: PlatformAccountInfo,
    pub message: String,
}

/// Summary returned after syncing one platform's cloud playlists into local storage.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct CloudPlaylistSyncResult {
    pub platform_id: String,
    pub synced_playlists: usize,
    pub total_tracks: usize,
}

/// Unified home feed aggregated across every enabled source.
///
/// `tracks` come from each source's first chart (deduped by normalized
/// title + primary artist); `sheets` come from each source's first recommend
/// page (deduped by normalized title).
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct HomeFeed {
    pub tracks: Vec<Track>,
    pub sheets: Vec<MusicSheet>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TopListItem {
    pub plugin_id: String,
    pub raw_id: String,
    pub title: String,
    #[serde(default)]
    pub cover_url: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub extra_json: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TopListGroup {
    pub title: String,
    pub items: Vec<TopListItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RecommendTag {
    pub id: String,
    pub title: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UserVariableSpec {
    pub key: String,
    pub name: String,
    #[serde(default)]
    pub hint: Option<String>,
    #[serde(default)]
    pub secret: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PluginMeta {
    pub id: String,
    pub name: String,
    pub version: String,
    #[serde(default)]
    pub author: Option<String>,
    #[serde(default)]
    pub src_url: Option<String>,
    pub enabled: bool,
    pub source_kind: String,
    #[serde(default)]
    pub lx_supported_platforms: Vec<String>,
    pub priority: i32,
    pub supported_search_types: Vec<String>,
    pub capabilities: Vec<String>,
    pub user_variables: Vec<UserVariableSpec>,
    pub user_vars_values: HashMap<String, String>,
    pub updated_at: i64,
}

/// 单个音源在指定音乐平台下的动态评分快照（满分 100 分，由错误率/命中率/准确度/延迟/重试率五维度加权得出）。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SourceScoreItem {
    pub platform_id: String,
    pub source_id: String,
    pub source_name: String,
    pub enabled: bool,
    pub total_score: f64,
    pub error_score: f64,
    pub hit_score: f64,
    /// 时长匹配准确度得分（0.0 ~ 100.0），反映返回音频时长与目标曲目时长是否吻合。
    #[serde(default)]
    pub accuracy_score: f64,
    pub latency_score: f64,
    pub retry_score: f64,
    pub avg_latency_ms: u32,
    pub error_rate: f64,
    pub hit_rate: f64,
    /// 时长匹配准确度比率（0.0 ~ 1.0）。
    #[serde(default)]
    pub accuracy_rate: f64,
    pub retry_rate: f64,
    pub total_requests: u64,
    pub consecutive_failures: u32,
    pub in_cooldown: bool,
    pub updated_at: i64,
}

/// 单个内置平台（wy / tx / kg）下按总分降序排列的音源评分列表。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlatformSourceScores {
    pub platform_id: String,
    pub platform_name: String,
    pub sources: Vec<SourceScoreItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Subscription {
    pub id: String,
    pub name: String,
    pub url: String,
    #[serde(default)]
    pub last_synced_at: Option<i64>,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlayableSource {
    pub uri: String,
    pub is_local: bool,
    #[serde(default)]
    pub headers: HashMap<String, String>,
    pub quality: AudioQuality,
    /// Canonical fine-grained quality ID actually resolved (`master`, `flac24bit`, `flac`, `320k`, `128k`, ...).
    #[serde(default)]
    pub quality_id: Option<String>,
    /// User-facing Simplified Chinese label for `quality_id`.
    #[serde(default)]
    pub quality_label: Option<String>,
    #[serde(default)]
    pub mime_hint: Option<String>,
    #[serde(default)]
    pub resolved_plugin_id: Option<String>,
    pub fallback_used: bool,
    #[serde(default)]
    pub expires_at_ms: Option<i64>,
}

impl PlayableSource {
    /// Aligns `quality`, `quality_id`, and `quality_label` from an optional exact quality ID.
    pub fn populate_quality_meta(&mut self, exact_id: Option<&str>) {
        let opt = exact_id
            .and_then(QualityOption::from_raw_id)
            .unwrap_or_else(|| QualityOption::from_coarse(self.quality));
        self.quality = opt.tier;
        self.quality_id = Some(opt.id);
        self.quality_label = Some(opt.label);
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LyricLine {
    pub time_ms: u64,
    pub text: String,
    #[serde(default)]
    pub translation: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LyricData {
    #[serde(default)]
    pub raw_lrc: Option<String>,
    #[serde(default)]
    pub translation_lrc: Option<String>,
    pub lines: Vec<LyricLine>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Playlist {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub cover_url: Option<String>,
    #[serde(default)]
    pub source_url: Option<String>,
    pub sort_order: i64,
    pub track_count: usize,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DownloadState {
    Pending,
    Downloading,
    Paused,
    Completed,
    Failed,
    Cancelled,
}

impl DownloadState {
    pub fn as_str(&self) -> &'static str {
        match self {
            DownloadState::Pending => "pending",
            DownloadState::Downloading => "downloading",
            DownloadState::Paused => "paused",
            DownloadState::Completed => "completed",
            DownloadState::Failed => "failed",
            DownloadState::Cancelled => "cancelled",
        }
    }

    pub fn from_str(s: &str) -> Self {
        match s {
            "downloading" => DownloadState::Downloading,
            "paused" => DownloadState::Paused,
            "completed" => DownloadState::Completed,
            "failed" => DownloadState::Failed,
            "cancelled" => DownloadState::Cancelled,
            _ => DownloadState::Pending,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DownloadTask {
    pub id: String,
    pub track_uid: String,
    pub title: String,
    pub artist: String,
    #[serde(default)]
    pub album: Option<String>,
    #[serde(default)]
    pub duration_sec: Option<f64>,
    #[serde(default)]
    pub artwork_url: Option<String>,
    pub quality: AudioQuality,
    pub state: DownloadState,
    pub received_bytes: u64,
    pub total_bytes: Option<u64>,
    pub temp_path: String,
    pub final_path: Option<String>,
    pub error_msg: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LocalTrack {
    pub id: String,
    pub file_path: String,
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub duration_sec: Option<f64>,
    pub file_size: u64,
    pub mtime: i64,
    pub format: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LocalScanProgress {
    pub scanned: usize,
    pub indexed: usize,
    pub finished: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PluginLogEntry {
    pub plugin_id: String,
    pub level: String,
    pub message: String,
    pub timestamp_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PluginDebugResult {
    pub ok: bool,
    pub duration_ms: u64,
    pub raw_json: Option<String>,
    pub error: Option<String>,
    pub logs: Vec<PluginLogEntry>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LanSyncHostInfo {
    pub host_ip: String,
    pub port: u16,
    pub session_token: String,
    pub pairing_pin: String,
    pub qr_payload: String,
    pub expires_at_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LanSyncResult {
    pub merged_plugins: usize,
    pub merged_subscriptions: usize,
    pub merged_playlists: usize,
    pub merged_favorites: usize,
    pub merged_settings: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupSummary {
    pub path: String,
    pub encrypted: bool,
    pub plugins_count: usize,
    pub subscriptions_count: usize,
    pub playlists_count: usize,
    pub favorites_count: usize,
}

/// Eviction strategy for automatic playback stream cache.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StreamCacheLimitMode {
    /// Evict oldest cached audio once total bytes exceed `stream_cache_max_bytes`.
    Bytes,
    /// Evict oldest cached audio once cached track count exceeds `stream_cache_max_tracks`.
    Count,
}

impl Default for StreamCacheLimitMode {
    fn default() -> Self {
        Self::Bytes
    }
}

fn default_stream_cache_max_tracks() -> usize {
    100
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppSettings {
    pub preferred_quality: AudioQuality,
    pub download_quality: AudioQuality,
    pub fallback_policy: FallbackPolicy,
    pub prefer_local_playback: bool,
    pub max_concurrent_downloads: usize,
    pub download_dir: String,
    pub filename_template: String,
    pub write_sibling_lrc: bool,
    pub stream_cache_max_bytes: u64,
    #[serde(default)]
    pub stream_cache_limit_mode: StreamCacheLimitMode,
    #[serde(default = "default_stream_cache_max_tracks")]
    pub stream_cache_max_tracks: usize,
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            // 默认音质统一设为标准音质（Low / 128k）
            preferred_quality: AudioQuality::Low,
            download_quality: AudioQuality::Low,
            fallback_policy: FallbackPolicy::SameSourceQualityFirst,
            prefer_local_playback: true,
            max_concurrent_downloads: 3,
            download_dir: String::new(),
            filename_template: "{artist} - {title}.{ext}".to_string(),
            write_sibling_lrc: false,
            stream_cache_max_bytes: 1024 * 1024 * 1024, // 1 GiB
            stream_cache_limit_mode: StreamCacheLimitMode::Bytes,
            stream_cache_max_tracks: default_stream_cache_max_tracks(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum WhaleEvent {
    DownloadProgress {
        task_id: String,
        received_bytes: u64,
        total_bytes: Option<u64>,
        speed_bps: u64,
    },
    DownloadStateChanged {
        task_id: String,
        state: DownloadState,
        local_path: Option<String>,
        error: Option<String>,
    },
    LocalScanProgress {
        scanned: usize,
        indexed: usize,
        finished: bool,
    },
    PluginLog {
        plugin_id: String,
        level: String,
        message: String,
        timestamp_ms: i64,
    },
}

fn default_plugin_priority() -> i32 {
    100
}

/// Tombstone-aware sync records exchanged over LAN P2P or `.whalebkp` backups.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncPluginRecord {
    pub id: String,
    pub name: String,
    pub version: String,
    pub src_url: Option<String>,
    pub code: String,
    pub enabled: bool,
    pub user_vars_json: String,
    #[serde(default)]
    pub meta_json: String,
    #[serde(default = "default_plugin_priority")]
    pub priority: i32,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncSubscriptionRecord {
    pub id: String,
    pub name: String,
    pub url: String,
    pub last_synced_at: Option<i64>,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncPlaylistRecord {
    pub id: String,
    pub name: String,
    pub cover_url: Option<String>,
    pub source_url: Option<String>,
    pub sort_order: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncPlaylistTrackRecord {
    pub playlist_id: String,
    pub track_uid: String,
    pub position: i64,
    pub added_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncFavoriteRecord {
    pub track_uid: String,
    pub added_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncSettingRecord {
    pub key: String,
    pub value_json: String,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SyncSnapshot {
    pub schema_version: u32,
    pub generated_at_ms: i64,
    pub plugins: Vec<SyncPluginRecord>,
    #[serde(default)]
    pub subscriptions: Vec<SyncSubscriptionRecord>,
    pub tracks: Vec<Track>,
    pub playlists: Vec<SyncPlaylistRecord>,
    pub playlist_tracks: Vec<SyncPlaylistTrackRecord>,
    pub favorites: Vec<SyncFavoriteRecord>,
    pub settings: Vec<SyncSettingRecord>,
}
