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

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SearchResult {
    pub is_end: bool,
    pub tracks: Vec<Track>,
    pub artists: Vec<ArtistItem>,
    pub albums: Vec<AlbumItem>,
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
    pub supported_search_types: Vec<String>,
    pub capabilities: Vec<String>,
    pub user_variables: Vec<UserVariableSpec>,
    pub user_vars_values: HashMap<String, String>,
    pub updated_at: i64,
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
    #[serde(default)]
    pub mime_hint: Option<String>,
    #[serde(default)]
    pub resolved_plugin_id: Option<String>,
    pub fallback_used: bool,
    #[serde(default)]
    pub expires_at_ms: Option<i64>,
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
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            preferred_quality: AudioQuality::High,
            download_quality: AudioQuality::Super,
            fallback_policy: FallbackPolicy::SameSourceQualityFirst,
            prefer_local_playback: true,
            max_concurrent_downloads: 3,
            download_dir: String::new(),
            filename_template: "{artist} - {title}.{ext}".to_string(),
            write_sibling_lrc: false,
            stream_cache_max_bytes: 1024 * 1024 * 1024, // 1 GiB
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
    pub subscriptions: Vec<SyncSubscriptionRecord>,
    pub tracks: Vec<Track>,
    pub playlists: Vec<SyncPlaylistRecord>,
    pub playlist_tracks: Vec<SyncPlaylistTrackRecord>,
    pub favorites: Vec<SyncFavoriteRecord>,
    pub settings: Vec<SyncSettingRecord>,
}
