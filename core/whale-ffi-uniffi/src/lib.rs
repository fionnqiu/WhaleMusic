use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use whale_core::{
    AlbumItem, AppSettings, ArtistItem, AudioQuality, BackupSummary, CloudPlaylistSyncResult,
    DownloadState, DownloadTask, EngineConfig, FallbackPolicy, LanSyncHostInfo, LanSyncResult,
    LocalTrack, LyricData, LyricLine, MusicSheet, PlatformAccountInfo, PlatformLoginConfig,
    PlatformSourceScores, PlayableSource, Playlist, PluginDebugResult, PluginLogEntry, PluginMeta,
    QualityOption, RecommendTag, SearchResult, SearchType, SourceScoreItem, StreamCacheLimitMode,
    TopListGroup, TopListItem, Track, TrackSourceOption, UserVariableSpec,
    VerifyPlatformCookieResult, WhaleEngine, WhaleError, WhaleEvent,
};

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum FfiWhaleError {
    #[error("PluginError: {detail}")]
    PluginError { detail: String },
    #[error("FallbackExhausted: {detail}")]
    FallbackExhausted { detail: String },
    #[error("NetworkError: {detail}")]
    NetworkError { detail: String },
    #[error("CorruptMedia: {detail}")]
    CorruptMedia { detail: String },
    #[error("StorageError: {detail}")]
    StorageError { detail: String },
    #[error("SyncError: {detail}")]
    SyncError { detail: String },
    #[error("InvalidArgument: {detail}")]
    InvalidArgument { detail: String },
}

impl From<WhaleError> for FfiWhaleError {
    fn from(err: WhaleError) -> Self {
        let detail = err.to_string();
        match err {
            WhaleError::PluginError(_) => Self::PluginError { detail },
            WhaleError::FallbackExhausted { attempts } => {
                let summary = attempts
                    .iter()
                    .map(|a| format!("{}({}): {}", a.plugin_name, a.quality, a.reason))
                    .collect::<Vec<_>>()
                    .join("; ");
                Self::FallbackExhausted {
                    detail: if summary.is_empty() { detail } else { summary },
                }
            }
            WhaleError::NetworkError(_) => Self::NetworkError { detail },
            WhaleError::CorruptMedia(_) => Self::CorruptMedia { detail },
            WhaleError::StorageError(_) => Self::StorageError { detail },
            WhaleError::SyncError(_) => Self::SyncError { detail },
            WhaleError::InvalidArgument(_) => Self::InvalidArgument { detail },
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiAudioQuality {
    Low,
    Standard,
    High,
    Super,
}

impl From<AudioQuality> for FfiAudioQuality {
    fn from(q: AudioQuality) -> Self {
        match q {
            AudioQuality::Low => Self::Low,
            AudioQuality::Standard => Self::Standard,
            AudioQuality::High => Self::High,
            AudioQuality::Super => Self::Super,
        }
    }
}

impl From<FfiAudioQuality> for AudioQuality {
    fn from(q: FfiAudioQuality) -> Self {
        match q {
            FfiAudioQuality::Low => Self::Low,
            FfiAudioQuality::Standard => Self::Standard,
            FfiAudioQuality::High => Self::High,
            FfiAudioQuality::Super => Self::Super,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSearchType {
    Music,
    Artist,
    Album,
    Sheet,
}

impl From<FfiSearchType> for SearchType {
    fn from(t: FfiSearchType) -> Self {
        match t {
            FfiSearchType::Music => Self::Music,
            FfiSearchType::Artist => Self::Artist,
            FfiSearchType::Album => Self::Album,
            FfiSearchType::Sheet => Self::Sheet,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiFallbackPolicy {
    SameSourceQualityFirst,
    LosslessOverOriginal,
}

impl From<FallbackPolicy> for FfiFallbackPolicy {
    fn from(p: FallbackPolicy) -> Self {
        match p {
            FallbackPolicy::SameSourceQualityFirst => Self::SameSourceQualityFirst,
            FallbackPolicy::LosslessOverOriginal => Self::LosslessOverOriginal,
        }
    }
}

impl From<FfiFallbackPolicy> for FallbackPolicy {
    fn from(p: FfiFallbackPolicy) -> Self {
        match p {
            FfiFallbackPolicy::SameSourceQualityFirst => Self::SameSourceQualityFirst,
            FfiFallbackPolicy::LosslessOverOriginal => Self::LosslessOverOriginal,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiDownloadState {
    Pending,
    Downloading,
    Paused,
    Completed,
    Failed,
    Cancelled,
}

impl From<DownloadState> for FfiDownloadState {
    fn from(s: DownloadState) -> Self {
        match s {
            DownloadState::Pending => Self::Pending,
            DownloadState::Downloading => Self::Downloading,
            DownloadState::Paused => Self::Paused,
            DownloadState::Completed => Self::Completed,
            DownloadState::Failed => Self::Failed,
            DownloadState::Cancelled => Self::Cancelled,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiTrack {
    pub uid: String,
    pub plugin_id: String,
    pub raw_id: String,
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub duration_sec: Option<f64>,
    pub artwork_url: Option<String>,
    pub extra_json: String,
}

impl From<Track> for FfiTrack {
    fn from(t: Track) -> Self {
        Self {
            uid: t.uid,
            plugin_id: t.plugin_id,
            raw_id: t.raw_id,
            title: t.title,
            artist: t.artist,
            album: t.album,
            duration_sec: t.duration_sec,
            artwork_url: t.artwork_url,
            extra_json: t.extra_json,
        }
    }
}

impl From<FfiTrack> for Track {
    fn from(t: FfiTrack) -> Self {
        Self {
            uid: t.uid,
            plugin_id: t.plugin_id,
            raw_id: t.raw_id,
            title: t.title,
            artist: t.artist,
            album: t.album,
            duration_sec: t.duration_sec,
            artwork_url: t.artwork_url,
            extra_json: t.extra_json,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiArtistItem {
    pub plugin_id: String,
    pub raw_id: String,
    pub name: String,
    pub avatar_url: Option<String>,
    pub works_num: Option<u32>,
    pub extra_json: String,
}

impl From<ArtistItem> for FfiArtistItem {
    fn from(a: ArtistItem) -> Self {
        Self {
            plugin_id: a.plugin_id,
            raw_id: a.raw_id,
            name: a.name,
            avatar_url: a.avatar_url,
            works_num: a.works_num,
            extra_json: a.extra_json,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiAlbumItem {
    pub plugin_id: String,
    pub raw_id: String,
    pub title: String,
    pub artist: Option<String>,
    pub artwork_url: Option<String>,
    pub date: Option<String>,
    pub extra_json: String,
}

impl From<AlbumItem> for FfiAlbumItem {
    fn from(a: AlbumItem) -> Self {
        Self {
            plugin_id: a.plugin_id,
            raw_id: a.raw_id,
            title: a.title,
            artist: a.artist,
            artwork_url: a.artwork_url,
            date: a.date,
            extra_json: a.extra_json,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiMusicSheet {
    pub plugin_id: String,
    pub raw_id: String,
    pub title: String,
    pub artist: Option<String>,
    pub cover_url: Option<String>,
    pub description: Option<String>,
    pub play_count: Option<u64>,
    pub tracks: Vec<FfiTrack>,
    pub extra_json: String,
}

impl From<MusicSheet> for FfiMusicSheet {
    fn from(s: MusicSheet) -> Self {
        Self {
            plugin_id: s.plugin_id,
            raw_id: s.raw_id,
            title: s.title,
            artist: s.artist,
            cover_url: s.cover_url,
            description: s.description,
            play_count: s.play_count,
            tracks: s.tracks.into_iter().map(Into::into).collect(),
            extra_json: s.extra_json,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiSearchResult {
    pub is_end: bool,
    pub tracks: Vec<FfiTrack>,
    pub artists: Vec<FfiArtistItem>,
    pub albums: Vec<FfiAlbumItem>,
    pub sheets: Vec<FfiMusicSheet>,
    /// Sources that answered successfully (aggregate search only; 0 for single-source).
    pub sources_searched: u32,
    /// Sources that errored or timed out during aggregate search.
    pub sources_failed: u32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiHomeFeed {
    pub tracks: Vec<FfiTrack>,
    pub sheets: Vec<FfiMusicSheet>,
}

/// 单个 LX 音源在指定音乐平台下的动态评分快照（UniFFI 桥接结构）。
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiSourceScoreItem {
    pub platform_id: String,
    pub source_id: String,
    pub source_name: String,
    pub enabled: bool,
    pub total_score: f64,
    pub error_score: f64,
    pub hit_score: f64,
    pub accuracy_score: f64,
    pub latency_score: f64,
    pub retry_score: f64,
    pub avg_latency_ms: u32,
    pub error_rate: f64,
    pub hit_rate: f64,
    pub accuracy_rate: f64,
    pub retry_rate: f64,
    pub total_requests: u64,
    pub consecutive_failures: u32,
    pub in_cooldown: bool,
    pub updated_at: i64,
}

impl From<SourceScoreItem> for FfiSourceScoreItem {
    fn from(s: SourceScoreItem) -> Self {
        Self {
            platform_id: s.platform_id,
            source_id: s.source_id,
            source_name: s.source_name,
            enabled: s.enabled,
            total_score: s.total_score,
            error_score: s.error_score,
            hit_score: s.hit_score,
            accuracy_score: s.accuracy_score,
            latency_score: s.latency_score,
            retry_score: s.retry_score,
            avg_latency_ms: s.avg_latency_ms,
            error_rate: s.error_rate,
            hit_rate: s.hit_rate,
            accuracy_rate: s.accuracy_rate,
            retry_rate: s.retry_rate,
            total_requests: s.total_requests,
            consecutive_failures: s.consecutive_failures,
            in_cooldown: s.in_cooldown,
            updated_at: s.updated_at,
        }
    }
}

/// 单个内置平台（wy / tx / kg）下按总分降序排列的 LX 音源评分列表。
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPlatformSourceScores {
    pub platform_id: String,
    pub platform_name: String,
    pub sources: Vec<FfiSourceScoreItem>,
}

impl From<PlatformSourceScores> for FfiPlatformSourceScores {
    fn from(p: PlatformSourceScores) -> Self {
        Self {
            platform_id: p.platform_id,
            platform_name: p.platform_name,
            sources: p.sources.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<SearchResult> for FfiSearchResult {
    fn from(r: SearchResult) -> Self {
        Self {
            is_end: r.is_end,
            tracks: r.tracks.into_iter().map(Into::into).collect(),
            artists: r.artists.into_iter().map(Into::into).collect(),
            albums: r.albums.into_iter().map(Into::into).collect(),
            sheets: r.sheets.into_iter().map(Into::into).collect(),
            sources_searched: r.sources_searched,
            sources_failed: r.sources_failed,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiTrackSourceOption {
    pub plugin_id: String,
    pub plugin_name: String,
    pub score: u8,
    pub is_original: bool,
    pub track: FfiTrack,
}

impl From<TrackSourceOption> for FfiTrackSourceOption {
    fn from(o: TrackSourceOption) -> Self {
        Self {
            plugin_id: o.plugin_id,
            plugin_name: o.plugin_name,
            score: o.score,
            is_original: o.is_original,
            track: o.track.into(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiTopListItem {
    pub plugin_id: String,
    pub raw_id: String,
    pub title: String,
    pub cover_url: Option<String>,
    pub description: Option<String>,
    pub extra_json: String,
}

impl From<TopListItem> for FfiTopListItem {
    fn from(i: TopListItem) -> Self {
        Self {
            plugin_id: i.plugin_id,
            raw_id: i.raw_id,
            title: i.title,
            cover_url: i.cover_url,
            description: i.description,
            extra_json: i.extra_json,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiTopListGroup {
    pub title: String,
    pub items: Vec<FfiTopListItem>,
}

impl From<TopListGroup> for FfiTopListGroup {
    fn from(g: TopListGroup) -> Self {
        Self {
            title: g.title,
            items: g.items.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiRecommendTag {
    pub id: String,
    pub title: String,
}

impl From<RecommendTag> for FfiRecommendTag {
    fn from(t: RecommendTag) -> Self {
        Self {
            id: t.id,
            title: t.title,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiUserVariableSpec {
    pub key: String,
    pub name: String,
    pub hint: Option<String>,
    pub secret: bool,
}

impl From<UserVariableSpec> for FfiUserVariableSpec {
    fn from(u: UserVariableSpec) -> Self {
        Self {
            key: u.key,
            name: u.name,
            hint: u.hint,
            secret: u.secret,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPluginMeta {
    pub id: String,
    pub name: String,
    pub version: String,
    pub author: Option<String>,
    pub src_url: Option<String>,
    pub enabled: bool,
    pub source_kind: String,
    pub lx_supported_platforms: Vec<String>,
    pub priority: i32,
    pub supported_search_types: Vec<String>,
    pub capabilities: Vec<String>,
    pub user_variables: Vec<FfiUserVariableSpec>,
    pub user_vars_values: HashMap<String, String>,
    pub updated_at: i64,
}

impl From<PluginMeta> for FfiPluginMeta {
    fn from(p: PluginMeta) -> Self {
        Self {
            id: p.id,
            name: p.name,
            version: p.version,
            author: p.author,
            src_url: p.src_url,
            enabled: p.enabled,
            source_kind: p.source_kind,
            lx_supported_platforms: p.lx_supported_platforms,
            priority: p.priority,
            supported_search_types: p.supported_search_types,
            capabilities: p.capabilities,
            user_variables: p.user_variables.into_iter().map(Into::into).collect(),
            user_vars_values: p.user_vars_values,
            updated_at: p.updated_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiQualityOption {
    pub id: String,
    pub label: String,
    pub tier: FfiAudioQuality,
}

impl From<QualityOption> for FfiQualityOption {
    fn from(q: QualityOption) -> Self {
        Self {
            id: q.id,
            label: q.label,
            tier: q.tier.into(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPlayableSource {
    pub uri: String,
    pub is_local: bool,
    pub headers: HashMap<String, String>,
    pub quality: FfiAudioQuality,
    pub quality_id: Option<String>,
    pub quality_label: Option<String>,
    pub mime_hint: Option<String>,
    pub resolved_plugin_id: Option<String>,
    pub fallback_used: bool,
    pub expires_at_ms: Option<i64>,
}

impl From<PlayableSource> for FfiPlayableSource {
    fn from(p: PlayableSource) -> Self {
        Self {
            uri: p.uri,
            is_local: p.is_local,
            headers: p.headers,
            quality: p.quality.into(),
            quality_id: p.quality_id,
            quality_label: p.quality_label,
            mime_hint: p.mime_hint,
            resolved_plugin_id: p.resolved_plugin_id,
            fallback_used: p.fallback_used,
            expires_at_ms: p.expires_at_ms,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiLyricLine {
    pub time_ms: u64,
    pub text: String,
    pub translation: Option<String>,
}

impl From<LyricLine> for FfiLyricLine {
    fn from(l: LyricLine) -> Self {
        Self {
            time_ms: l.time_ms,
            text: l.text,
            translation: l.translation,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiLyricData {
    pub raw_lrc: Option<String>,
    pub translation_lrc: Option<String>,
    pub lines: Vec<FfiLyricLine>,
}

impl From<LyricData> for FfiLyricData {
    fn from(l: LyricData) -> Self {
        Self {
            raw_lrc: l.raw_lrc,
            translation_lrc: l.translation_lrc,
            lines: l.lines.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPlaylist {
    pub id: String,
    pub name: String,
    pub cover_url: Option<String>,
    pub source_url: Option<String>,
    pub sort_order: i64,
    pub track_count: u64,
    pub updated_at: i64,
}

impl From<Playlist> for FfiPlaylist {
    fn from(p: Playlist) -> Self {
        Self {
            id: p.id,
            name: p.name,
            cover_url: p.cover_url,
            source_url: p.source_url,
            sort_order: p.sort_order,
            track_count: p.track_count as u64,
            updated_at: p.updated_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiDownloadTask {
    pub id: String,
    pub track_uid: String,
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub duration_sec: Option<f64>,
    pub artwork_url: Option<String>,
    pub quality: FfiAudioQuality,
    pub state: FfiDownloadState,
    pub received_bytes: u64,
    pub total_bytes: Option<u64>,
    pub temp_path: String,
    pub final_path: Option<String>,
    pub error_msg: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

impl From<DownloadTask> for FfiDownloadTask {
    fn from(t: DownloadTask) -> Self {
        Self {
            id: t.id,
            track_uid: t.track_uid,
            title: t.title,
            artist: t.artist,
            album: t.album,
            duration_sec: t.duration_sec,
            artwork_url: t.artwork_url,
            quality: t.quality.into(),
            state: t.state.into(),
            received_bytes: t.received_bytes,
            total_bytes: t.total_bytes,
            temp_path: t.temp_path,
            final_path: t.final_path,
            error_msg: t.error_msg,
            created_at: t.created_at,
            updated_at: t.updated_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiLocalTrack {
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

impl From<LocalTrack> for FfiLocalTrack {
    fn from(t: LocalTrack) -> Self {
        Self {
            id: t.id,
            file_path: t.file_path,
            title: t.title,
            artist: t.artist,
            album: t.album,
            duration_sec: t.duration_sec,
            file_size: t.file_size,
            mtime: t.mtime,
            format: t.format,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPluginLogEntry {
    pub plugin_id: String,
    pub level: String,
    pub message: String,
    pub timestamp_ms: i64,
}

impl From<PluginLogEntry> for FfiPluginLogEntry {
    fn from(e: PluginLogEntry) -> Self {
        Self {
            plugin_id: e.plugin_id,
            level: e.level,
            message: e.message,
            timestamp_ms: e.timestamp_ms,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPluginDebugResult {
    pub ok: bool,
    pub duration_ms: u64,
    pub raw_json: Option<String>,
    pub error: Option<String>,
    pub logs: Vec<FfiPluginLogEntry>,
}

impl From<PluginDebugResult> for FfiPluginDebugResult {
    fn from(r: PluginDebugResult) -> Self {
        Self {
            ok: r.ok,
            duration_ms: r.duration_ms,
            raw_json: r.raw_json,
            error: r.error,
            logs: r.logs.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiLanSyncHostInfo {
    pub host_ip: String,
    pub port: u16,
    pub session_token: String,
    pub pairing_pin: String,
    pub qr_payload: String,
    pub expires_at_ms: i64,
}

impl From<LanSyncHostInfo> for FfiLanSyncHostInfo {
    fn from(i: LanSyncHostInfo) -> Self {
        Self {
            host_ip: i.host_ip,
            port: i.port,
            session_token: i.session_token,
            pairing_pin: i.pairing_pin,
            qr_payload: i.qr_payload,
            expires_at_ms: i.expires_at_ms,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiLanSyncResult {
    pub merged_plugins: u64,
    pub merged_subscriptions: u64,
    pub merged_playlists: u64,
    pub merged_favorites: u64,
    pub merged_settings: u64,
}

impl From<LanSyncResult> for FfiLanSyncResult {
    fn from(r: LanSyncResult) -> Self {
        Self {
            merged_plugins: r.merged_plugins as u64,
            merged_subscriptions: r.merged_subscriptions as u64,
            merged_playlists: r.merged_playlists as u64,
            merged_favorites: r.merged_favorites as u64,
            merged_settings: r.merged_settings as u64,
        }
    }
}

/// 复用原合并摘要，额外区分歌单成员、跳过记录和缺失文件。
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiMergeReport {
    pub merged: FfiLanSyncResult,
    pub playlist_tracks: u64,
    pub skipped_playlists: u64,
    pub skipped_tracks: u64,
    pub skipped_favorites: u64,
    pub missing_files: u64,
}

impl From<whale_core::storage::MergeReport> for FfiMergeReport {
    fn from(report: whale_core::storage::MergeReport) -> Self {
        let counts = report.counts;
        Self {
            merged: FfiLanSyncResult {
                merged_plugins: counts.plugins as u64,
                merged_subscriptions: counts.subscriptions as u64,
                merged_playlists: counts.playlists as u64,
                merged_favorites: counts.favorites as u64,
                merged_settings: counts.settings as u64,
            },
            playlist_tracks: report.playlist_tracks as u64,
            skipped_playlists: report.skipped_playlists as u64,
            skipped_tracks: report.skipped_tracks as u64,
            skipped_favorites: report.skipped_favorites as u64,
            missing_files: report.missing_files as u64,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiLanProgress {
    pub revision: u64,
    pub latest: Option<FfiMergeReport>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiBackupSummary {
    pub path: String,
    pub encrypted: bool,
    pub plugins_count: u64,
    pub subscriptions_count: u64,
    pub playlists_count: u64,
    pub favorites_count: u64,
}

impl From<BackupSummary> for FfiBackupSummary {
    fn from(b: BackupSummary) -> Self {
        Self {
            path: b.path,
            encrypted: b.encrypted,
            plugins_count: b.plugins_count as u64,
            subscriptions_count: b.subscriptions_count as u64,
            playlists_count: b.playlists_count as u64,
            favorites_count: b.favorites_count as u64,
        }
    }
}

/// Eviction strategy for the automatic playback stream cache.
/// Mirrors `whale_core::StreamCacheLimitMode` so Android/macOS can offer the same
/// "limit by bytes" / "limit by track count" LRU modes as the HarmonyOS shell.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiStreamCacheLimitMode {
    Bytes,
    Count,
}

impl From<StreamCacheLimitMode> for FfiStreamCacheLimitMode {
    fn from(m: StreamCacheLimitMode) -> Self {
        match m {
            StreamCacheLimitMode::Bytes => Self::Bytes,
            StreamCacheLimitMode::Count => Self::Count,
        }
    }
}

impl From<FfiStreamCacheLimitMode> for StreamCacheLimitMode {
    fn from(m: FfiStreamCacheLimitMode) -> Self {
        match m {
            FfiStreamCacheLimitMode::Bytes => Self::Bytes,
            FfiStreamCacheLimitMode::Count => Self::Count,
        }
    }
}

/// Logged-in account profile + VIP status for a built-in platform.
/// `is_vip` already reflects the strict per-platform membership validation in core,
/// so shells must render the badge from this flag instead of re-deriving it.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPlatformAccountInfo {
    pub platform_id: String,
    pub logged_in: bool,
    pub user_id: Option<String>,
    pub nickname: Option<String>,
    pub avatar_url: Option<String>,
    pub is_vip: bool,
    pub vip_label: Option<String>,
}

impl From<PlatformAccountInfo> for FfiPlatformAccountInfo {
    fn from(i: PlatformAccountInfo) -> Self {
        Self {
            platform_id: i.platform_id,
            logged_in: i.logged_in,
            user_id: i.user_id,
            nickname: i.nickname,
            avatar_url: i.avatar_url,
            is_vip: i.is_vip,
            vip_label: i.vip_label,
        }
    }
}

/// Summary returned after syncing one platform's cloud playlists into local storage.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiCloudPlaylistSyncResult {
    pub platform_id: String,
    pub synced_playlists: u64,
    pub total_tracks: u64,
}

/// Shared web-login entry configuration & cookie-capture rules for a music platform.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiPlatformLoginConfig {
    pub platform_id: String,
    pub display_name: String,
    pub mobile_url: String,
    pub desktop_url: String,
    pub default_desktop: bool,
    pub auto_click_login: bool,
    pub auto_click_script: String,
    pub cookie_urls: Vec<String>,
    pub cookie_domains: Vec<String>,
    pub cookie_tutorial_host: String,
    pub required_keys_hint: String,
    pub tip: String,
}

impl From<PlatformLoginConfig> for FfiPlatformLoginConfig {
    fn from(c: PlatformLoginConfig) -> Self {
        Self {
            platform_id: c.platform_id,
            display_name: c.display_name,
            mobile_url: c.mobile_url,
            desktop_url: c.desktop_url,
            default_desktop: c.default_desktop,
            auto_click_login: c.auto_click_login,
            auto_click_script: c.auto_click_script,
            cookie_urls: c.cookie_urls,
            cookie_domains: c.cookie_domains,
            cookie_tutorial_host: c.cookie_tutorial_host,
            required_keys_hint: c.required_keys_hint,
            tip: c.tip,
        }
    }
}

/// Outcome of verifying and saving a platform cookie in core.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiVerifyPlatformCookieResult {
    pub verified: bool,
    pub can_force: bool,
    pub account: FfiPlatformAccountInfo,
    pub message: String,
}

impl From<VerifyPlatformCookieResult> for FfiVerifyPlatformCookieResult {
    fn from(r: VerifyPlatformCookieResult) -> Self {
        Self {
            verified: r.verified,
            can_force: r.can_force,
            account: r.account.into(),
            message: r.message,
        }
    }
}

impl From<CloudPlaylistSyncResult> for FfiCloudPlaylistSyncResult {
    fn from(r: CloudPlaylistSyncResult) -> Self {
        Self {
            platform_id: r.platform_id,
            synced_playlists: r.synced_playlists as u64,
            total_tracks: r.total_tracks as u64,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiAppSettings {
    pub preferred_quality: FfiAudioQuality,
    pub download_quality: FfiAudioQuality,
    pub fallback_policy: FfiFallbackPolicy,
    pub prefer_local_playback: bool,
    pub max_concurrent_downloads: u32,
    pub download_dir: String,
    pub filename_template: String,
    pub write_sibling_lrc: bool,
    pub stream_cache_max_bytes: u64,
    /// LRU eviction mode; previously dropped by this binding, which made the
    /// "limit by track count" cache mode unreachable from Android/macOS.
    pub stream_cache_limit_mode: FfiStreamCacheLimitMode,
    /// Track-count cap used when `stream_cache_limit_mode == Count`.
    pub stream_cache_max_tracks: u32,
}

impl From<AppSettings> for FfiAppSettings {
    fn from(s: AppSettings) -> Self {
        Self {
            preferred_quality: s.preferred_quality.into(),
            download_quality: s.download_quality.into(),
            fallback_policy: s.fallback_policy.into(),
            prefer_local_playback: s.prefer_local_playback,
            max_concurrent_downloads: s.max_concurrent_downloads as u32,
            download_dir: s.download_dir,
            filename_template: s.filename_template,
            write_sibling_lrc: s.write_sibling_lrc,
            stream_cache_max_bytes: s.stream_cache_max_bytes,
            stream_cache_limit_mode: s.stream_cache_limit_mode.into(),
            stream_cache_max_tracks: s.stream_cache_max_tracks as u32,
        }
    }
}

impl From<FfiAppSettings> for AppSettings {
    fn from(s: FfiAppSettings) -> Self {
        Self {
            preferred_quality: s.preferred_quality.into(),
            download_quality: s.download_quality.into(),
            fallback_policy: s.fallback_policy.into(),
            prefer_local_playback: s.prefer_local_playback,
            max_concurrent_downloads: s.max_concurrent_downloads as usize,
            download_dir: s.download_dir,
            filename_template: s.filename_template,
            write_sibling_lrc: s.write_sibling_lrc,
            stream_cache_max_bytes: s.stream_cache_max_bytes,
            // Round-trip the caller's cache mode instead of resetting to defaults,
            // otherwise saving settings would silently undo the user's choice.
            stream_cache_limit_mode: s.stream_cache_limit_mode.into(),
            stream_cache_max_tracks: s.stream_cache_max_tracks as usize,
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiWhaleEvent {
    DownloadProgress {
        task_id: String,
        received_bytes: u64,
        total_bytes: Option<u64>,
        speed_bps: u64,
    },
    DownloadStateChanged {
        task_id: String,
        state: FfiDownloadState,
        local_path: Option<String>,
        error: Option<String>,
    },
    LocalScanProgress {
        scanned: u64,
        indexed: u64,
        finished: bool,
    },
    PluginLog {
        plugin_id: String,
        level: String,
        message: String,
        timestamp_ms: i64,
    },
}

impl From<WhaleEvent> for FfiWhaleEvent {
    fn from(e: WhaleEvent) -> Self {
        match e {
            WhaleEvent::DownloadProgress {
                task_id,
                received_bytes,
                total_bytes,
                speed_bps,
            } => Self::DownloadProgress {
                task_id,
                received_bytes,
                total_bytes,
                speed_bps,
            },
            WhaleEvent::DownloadStateChanged {
                task_id,
                state,
                local_path,
                error,
            } => Self::DownloadStateChanged {
                task_id,
                state: state.into(),
                local_path,
                error,
            },
            WhaleEvent::LocalScanProgress {
                scanned,
                indexed,
                finished,
            } => Self::LocalScanProgress {
                scanned: scanned as u64,
                indexed: indexed as u64,
                finished,
            },
            WhaleEvent::PluginLog {
                plugin_id,
                level,
                message,
                timestamp_ms,
            } => Self::PluginLog {
                plugin_id,
                level,
                message,
                timestamp_ms,
            },
        }
    }
}

#[uniffi::export(callback_interface)]
pub trait FfiWhaleEventListener: Send + Sync {
    fn on_event(&self, event: FfiWhaleEvent);
}

#[derive(uniffi::Object)]
pub struct FfiWhaleEngine {
    inner: WhaleEngine,
    runtime: tokio::runtime::Runtime,
    listener: Arc<Mutex<Option<Box<dyn FfiWhaleEventListener>>>>,
}

/// Shared constructor body for [`FfiWhaleEngine::new`] and
/// [`FfiWhaleEngine::new_with_secret_key`]. It lives outside the `#[uniffi::export]`
/// impl block because UniFFI 0.28 rejects non-exported associated functions inside it.
fn build_engine(
    data_dir: String,
    secret_key_hex: Option<String>,
) -> Result<Arc<FfiWhaleEngine>, FfiWhaleError> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .map_err(|e| FfiWhaleError::StorageError {
            detail: format!("failed creating tokio runtime: {e}"),
        })?;
    // Enter the runtime briefly so `DownloadManager::recover_unfinished_tasks` can spawn on Tokio.
    let inner = {
        let _guard = runtime.enter();
        let mut cfg = EngineConfig::with_data_dir(data_dir);
        // `None` keeps the legacy plaintext behaviour; a 64-char hex key makes core
        // encrypt sensitive plugin `user_vars` (platform cookies) at rest.
        cfg.secret_key_hex = secret_key_hex;
        WhaleEngine::new(cfg)?
    };
    let listener: Arc<Mutex<Option<Box<dyn FfiWhaleEventListener>>>> = Arc::new(Mutex::new(None));

    let mut rx = inner.subscribe_events();
    let listener_ref = listener.clone();
    runtime.spawn(async move {
        while let Ok(ev) = rx.recv().await {
            if let Ok(guard) = listener_ref.lock() {
                if let Some(cb) = guard.as_ref() {
                    cb.on_event(ev.into());
                }
            }
        }
    });

    Ok(Arc::new(FfiWhaleEngine {
        inner,
        runtime,
        listener,
    }))
}

#[uniffi::export(async_runtime = "tokio")]
impl FfiWhaleEngine {
    #[uniffi::constructor]
    pub fn new(data_dir: String) -> Result<Arc<Self>, FfiWhaleError> {
        build_engine(data_dir, None)
    }

    /// Same as [`Self::new`] but lets the shell supply a 32-byte hex key used by core
    /// to encrypt sensitive plugin `user_vars` (platform cookies) at rest.
    /// HarmonyOS passes its Asset-Store key through `initEngine(dataDir, secretKeyHex)`;
    /// Android/macOS obtain the key from Keystore/Keychain and pass it here.
    #[uniffi::constructor]
    pub fn new_with_secret_key(
        data_dir: String,
        secret_key_hex: Option<String>,
    ) -> Result<Arc<Self>, FfiWhaleError> {
        build_engine(data_dir, secret_key_hex)
    }

    pub fn set_event_listener(&self, listener: Option<Box<dyn FfiWhaleEventListener>>) {
        if let Ok(mut guard) = self.listener.lock() {
            *guard = listener;
        }
    }

    pub fn ping(&self) -> String {
        self.inner.ping().to_string()
    }

    pub fn version(&self) -> String {
        self.inner.version().to_string()
    }

    pub fn list_logs(&self, plugin_id: Option<String>, limit: u32) -> Vec<FfiPluginLogEntry> {
        self.inner
            .list_logs(plugin_id.as_deref(), limit as usize)
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub async fn install_plugin_from_url(&self, url: String) -> Result<FfiPluginMeta, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.install_plugin_from_url(&url).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn import_plugins_from_url(
        &self,
        url: String,
    ) -> Result<Vec<FfiPluginMeta>, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.import_plugins_from_url(&url).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(|v| v.into_iter().map(Into::into).collect())
            .map_err(Into::into)
    }

    pub async fn install_plugin_from_code(
        &self,
        code: String,
        src_url: Option<String>,
    ) -> Result<FfiPluginMeta, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.install_plugin_from_code(&code, src_url).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub fn list_plugins(&self) -> Result<Vec<FfiPluginMeta>, FfiWhaleError> {
        Ok(self
            .inner
            .list_plugins()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn set_plugin_enabled(&self, plugin_id: String, enabled: bool) -> Result<(), FfiWhaleError> {
        Ok(self.inner.set_plugin_enabled(&plugin_id, enabled)?)
    }

    pub fn set_plugin_user_vars(
        &self,
        plugin_id: String,
        vars: HashMap<String, String>,
    ) -> Result<(), FfiWhaleError> {
        Ok(self.inner.set_plugin_user_vars(&plugin_id, vars)?)
    }

    pub fn reorder_lx_sources(&self, ordered_ids: Vec<String>) -> Result<(), FfiWhaleError> {
        Ok(self.inner.reorder_lx_sources(ordered_ids)?)
    }

    /// Restores built-in platforms the user deleted; disabled ones stay disabled.
    /// Returns the ids that were restored.
    pub fn restore_builtin_plugins(&self) -> Result<Vec<String>, FfiWhaleError> {
        let eng = self.inner.clone();
        eng.restore_builtin_plugins().map_err(Into::into)
    }

    pub fn remove_plugin(&self, plugin_id: String) -> Result<(), FfiWhaleError> {
        Ok(self.inner.remove_plugin(&plugin_id)?)
    }

    pub async fn debug_plugin(
        &self,
        plugin_id: String,
        method: String,
        args_json: String,
    ) -> Result<FfiPluginDebugResult, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.debug_plugin(&plugin_id, &method, &args_json).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn search(
        &self,
        plugin_id: String,
        query: String,
        page: u32,
        search_type: FfiSearchType,
    ) -> Result<FfiSearchResult, FfiWhaleError> {
        let eng = self.inner.clone();
        let st: SearchType = search_type.into();
        self.runtime
            .spawn(async move { eng.search(&plugin_id, &query, page, st).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    /// Unified search across every enabled source: results are merged
    /// round-robin and deduplicated in the Rust core (same rules as the home feed).
    pub async fn search_all(
        &self,
        query: String,
        page: u32,
        search_type: FfiSearchType,
    ) -> Result<FfiSearchResult, FfiWhaleError> {
        self.search_all_sorted(query, page, search_type, None).await
    }

    /// Unified search with optional preferred-platform priority ordering so the
    /// chosen platform's matches come first and win cross-source deduplication.
    pub async fn search_all_sorted(
        &self,
        query: String,
        page: u32,
        search_type: FfiSearchType,
        preferred_source: Option<String>,
    ) -> Result<FfiSearchResult, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move {
                eng.search_all_with_sort(
                    &query,
                    page,
                    SearchType::from(search_type),
                    preferred_source.as_deref(),
                )
                .await
            })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn get_top_lists(
        &self,
        plugin_id: String,
    ) -> Result<Vec<FfiTopListGroup>, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.get_top_lists(&plugin_id).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(|v| v.into_iter().map(Into::into).collect())
            .map_err(Into::into)
    }

    pub async fn get_top_list_detail(
        &self,
        plugin_id: String,
        extra_json: String,
        page: u32,
    ) -> Result<Vec<FfiTrack>, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.get_top_list_detail(&plugin_id, &extra_json, page).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(|v| v.into_iter().map(Into::into).collect())
            .map_err(Into::into)
    }

    pub async fn get_recommend_sheet_tags(
        &self,
        plugin_id: String,
    ) -> Result<Vec<FfiRecommendTag>, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.get_recommend_sheet_tags(&plugin_id).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(|v| v.into_iter().map(Into::into).collect())
            .map_err(Into::into)
    }

    pub async fn get_recommend_sheets(
        &self,
        plugin_id: String,
        tag_id: Option<String>,
        page: u32,
    ) -> Result<Vec<FfiMusicSheet>, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move {
                eng.get_recommend_sheets(&plugin_id, tag_id.as_deref(), page)
                    .await
            })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(|v| v.into_iter().map(Into::into).collect())
            .map_err(Into::into)
    }

    /// Cross-source home feed: merged charts + recommended sheets, deduplicated
    /// in the Rust core so every shell shares the same ordering/merge rules.
    pub async fn aggregate_home_feed(
        &self,
        track_limit: u32,
        sheet_limit: u32,
    ) -> Result<FfiHomeFeed, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move {
                eng.aggregate_home_feed(track_limit as usize, sheet_limit as usize)
                    .await
            })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(|feed| FfiHomeFeed {
                tracks: feed.tracks.into_iter().map(Into::into).collect(),
                sheets: feed.sheets.into_iter().map(Into::into).collect(),
            })
            .map_err(Into::into)
    }

    pub async fn get_music_sheet_info(
        &self,
        plugin_id: String,
        extra_json: String,
        page: u32,
    ) -> Result<FfiMusicSheet, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.get_music_sheet_info(&plugin_id, &extra_json, page).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn get_album_info(
        &self,
        plugin_id: String,
        extra_json: String,
        page: u32,
    ) -> Result<FfiMusicSheet, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.get_album_info(&plugin_id, &extra_json, page).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn get_artist_works(
        &self,
        plugin_id: String,
        extra_json: String,
        page: u32,
    ) -> Result<FfiMusicSheet, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.get_artist_works(&plugin_id, &extra_json, page).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn import_music_sheet(
        &self,
        plugin_id: String,
        url_like: String,
    ) -> Result<FfiPlaylist, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.import_music_sheet(&plugin_id, &url_like).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn resolve_playable(
        &self,
        track: FfiTrack,
        quality_pref: FfiAudioQuality,
    ) -> Result<FfiPlayableSource, FfiWhaleError> {
        let eng = self.inner.clone();
        let t: Track = track.into();
        let q: AudioQuality = quality_pref.into();
        self.runtime
            .spawn(async move { eng.resolve_playable(&t, q).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn resolve_playable_strict(
        &self,
        track: FfiTrack,
        quality_pref: FfiAudioQuality,
    ) -> Result<FfiPlayableSource, FfiWhaleError> {
        let eng = self.inner.clone();
        let t: Track = track.into();
        let q: AudioQuality = quality_pref.into();
        self.runtime
            .spawn(async move { eng.resolve_playable_for_source(&t, q).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn get_available_qualities(
        &self,
        track: FfiTrack,
    ) -> Result<Vec<FfiQualityOption>, FfiWhaleError> {
        let eng = self.inner.clone();
        let t: Track = track.into();
        self.runtime
            .spawn(async move { eng.get_available_qualities(&t).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(|v| v.into_iter().map(Into::into).collect())
            .map_err(Into::into)
    }

    pub async fn resolve_playable_auto(
        &self,
        track: FfiTrack,
        quality_id: Option<String>,
        allow_cross_source: bool,
    ) -> Result<FfiPlayableSource, FfiWhaleError> {
        let eng = self.inner.clone();
        let t: Track = track.into();
        self.runtime
            .spawn(async move {
                eng.resolve_playable_by_quality_id(&t, quality_id.as_deref(), allow_cross_source)
                    .await
            })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn find_track_sources(
        &self,
        track: FfiTrack,
    ) -> Result<Vec<FfiTrackSourceOption>, FfiWhaleError> {
        let eng = self.inner.clone();
        let t: Track = track.into();
        self.runtime
            .spawn(async move { eng.find_track_sources(&t).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(|v| v.into_iter().map(Into::into).collect())
            .map_err(Into::into)
    }

    pub async fn get_lyric(&self, track: FfiTrack) -> Result<FfiLyricData, FfiWhaleError> {
        let eng = self.inner.clone();
        let t: Track = track.into();
        self.runtime
            .spawn(async move { eng.get_lyric(&t).await })
            .await
            .map_err(|e| FfiWhaleError::PluginError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub fn toggle_favorite(&self, track: FfiTrack) -> Result<bool, FfiWhaleError> {
        Ok(self.inner.toggle_favorite(&track.into())?)
    }

    pub fn list_favorites(&self) -> Result<Vec<FfiTrack>, FfiWhaleError> {
        Ok(self
            .inner
            .list_favorites()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn record_play_history(&self, track: FfiTrack) -> Result<(), FfiWhaleError> {
        Ok(self.inner.record_play_history(&track.into())?)
    }

    pub fn list_play_history(&self, limit: u32) -> Result<Vec<FfiTrack>, FfiWhaleError> {
        Ok(self
            .inner
            .list_play_history(limit as usize)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn create_playlist(&self, name: String) -> Result<FfiPlaylist, FfiWhaleError> {
        Ok(self.inner.create_playlist(&name)?.into())
    }

    pub fn list_playlists(&self) -> Result<Vec<FfiPlaylist>, FfiWhaleError> {
        Ok(self
            .inner
            .list_playlists()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn add_tracks_to_playlist(
        &self,
        playlist_id: String,
        tracks: Vec<FfiTrack>,
    ) -> Result<(), FfiWhaleError> {
        let core_tracks: Vec<Track> = tracks.into_iter().map(Into::into).collect();
        Ok(self.inner.add_tracks_to_playlist(&playlist_id, &core_tracks)?)
    }

    pub fn get_playlist_tracks(&self, playlist_id: String) -> Result<Vec<FfiTrack>, FfiWhaleError> {
        Ok(self
            .inner
            .get_playlist_tracks(&playlist_id)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn delete_playlist(&self, playlist_id: String) -> Result<(), FfiWhaleError> {
        Ok(self.inner.delete_playlist(&playlist_id)?)
    }

    pub fn scan_local_directory(&self, dir_path: String) -> Result<Vec<FfiLocalTrack>, FfiWhaleError> {
        Ok(self
            .inner
            .scan_local_directory(&dir_path)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn list_local_tracks(&self) -> Result<Vec<FfiLocalTrack>, FfiWhaleError> {
        Ok(self
            .inner
            .list_local_tracks()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub async fn enqueue_download(
        &self,
        tracks: Vec<FfiTrack>,
        quality: FfiAudioQuality,
        target_dir: Option<String>,
    ) -> Result<Vec<FfiDownloadTask>, FfiWhaleError> {
        let eng = self.inner.clone();
        let core_tracks: Vec<Track> = tracks.into_iter().map(Into::into).collect();
        let q: AudioQuality = quality.into();
        self.runtime
            .spawn(async move { eng.enqueue_download(core_tracks, q, target_dir).await })
            .await
            .map_err(|e| FfiWhaleError::StorageError {
                detail: e.to_string(),
            })?
            .map(|v| v.into_iter().map(Into::into).collect())
            .map_err(Into::into)
    }

    pub async fn pause_download(&self, task_id: String) -> Result<(), FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.pause_download(&task_id).await })
            .await
            .map_err(|e| FfiWhaleError::StorageError {
                detail: e.to_string(),
            })?
            .map_err(Into::into)
    }

    pub async fn resume_download(&self, task_id: String) -> Result<(), FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.resume_download(&task_id).await })
            .await
            .map_err(|e| FfiWhaleError::StorageError {
                detail: e.to_string(),
            })?
            .map_err(Into::into)
    }

    pub async fn cancel_download(&self, task_id: String) -> Result<(), FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.cancel_download(&task_id).await })
            .await
            .map_err(|e| FfiWhaleError::StorageError {
                detail: e.to_string(),
            })?
            .map_err(Into::into)
    }

    pub fn list_downloads(&self) -> Result<Vec<FfiDownloadTask>, FfiWhaleError> {
        Ok(self
            .inner
            .list_downloads()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn stream_cache_size_bytes(&self) -> u64 {
        self.inner.stream_cache_size_bytes()
    }

    pub fn clear_stream_cache(&self) -> Result<(), FfiWhaleError> {
        Ok(self.inner.clear_stream_cache()?)
    }

    pub fn get_settings(&self) -> Result<FfiAppSettings, FfiWhaleError> {
        Ok(self.inner.get_settings()?.into())
    }

    pub fn save_settings(&self, settings: FfiAppSettings) -> Result<(), FfiWhaleError> {
        Ok(self.inner.save_settings(&settings.into())?)
    }

    /// 主机空闲时只读取内存中的提交序号和最近结果。
    pub fn lan_host_progress(&self) -> Option<FfiLanProgress> {
        self.inner.lan_host_progress().map(|progress| FfiLanProgress {
            revision: progress.revision,
            latest: progress.latest.map(Into::into),
        })
    }

    pub async fn sync_with_lan_peer_report(
        &self,
        pairing_payload: String,
    ) -> Result<FfiMergeReport, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.sync_with_lan_peer_report(&pairing_payload).await })
            .await
            .map_err(|e| FfiWhaleError::SyncError { detail: e.to_string() })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub fn import_backup_report(
        &self,
        path: String,
        passphrase: Option<String>,
    ) -> Result<FfiMergeReport, FfiWhaleError> {
        Ok(self.inner.import_backup_report(&path, passphrase.as_deref())?.into())
    }

    pub async fn start_lan_sync_host(&self) -> Result<FfiLanSyncHostInfo, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.start_lan_sync_host().await })
            .await
            .map_err(|e| FfiWhaleError::SyncError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub async fn stop_lan_sync_host(&self) -> Result<(), FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.stop_lan_sync_host().await })
            .await
            .map_err(|e| FfiWhaleError::SyncError {
                detail: e.to_string(),
            })?
            .map_err(Into::into)
    }

    pub async fn sync_with_lan_peer(
        &self,
        pairing_payload: String,
    ) -> Result<FfiLanSyncResult, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.sync_with_lan_peer(&pairing_payload).await })
            .await
            .map_err(|e| FfiWhaleError::SyncError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    pub fn export_backup(
        &self,
        path: String,
        passphrase: Option<String>,
    ) -> Result<FfiBackupSummary, FfiWhaleError> {
        Ok(self
            .inner
            .export_backup(&path, passphrase.as_deref())?
            .into())
    }

    pub fn import_backup(
        &self,
        path: String,
        passphrase: Option<String>,
    ) -> Result<FfiBackupSummary, FfiWhaleError> {
        Ok(self
            .inner
            .import_backup(&path, passphrase.as_deref())?
            .into())
    }

    // --- Platform accounts & cloud playlists ---
    //
    // The HarmonyOS shell reaches these through its JSON bridge; they were missing from
    // this binding, which left Android/macOS without login state, VIP validation and
    // cloud playlists. They are thin forwarders so all shells share one core implementation.

    /// Returns the shared web-login configuration for `plugin_id`.
    pub fn get_platform_login_config(&self, plugin_id: String) -> FfiPlatformLoginConfig {
        self.inner.get_platform_login_config(&plugin_id).into()
    }

    /// Evaluates whether a captured `Cookie` header satisfies `plugin_id`'s credential keys.
    pub fn is_platform_cookie_authenticated(&self, plugin_id: String, cookie_header: String) -> bool {
        self.inner
            .is_platform_cookie_authenticated(&plugin_id, &cookie_header)
    }

    /// Saves a cookie and verifies the login state via core (rolling back on failure unless `force` is true).
    pub async fn verify_and_save_platform_cookie(
        &self,
        plugin_id: String,
        cookie: String,
        force: bool,
    ) -> Result<FfiVerifyPlatformCookieResult, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move {
                eng.verify_and_save_platform_cookie(&plugin_id, &cookie, force)
                    .await
            })
            .await
            .map_err(|e| FfiWhaleError::NetworkError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    /// Fetches the logged-in profile and strictly validated VIP status for a built-in platform.
    pub async fn get_platform_account_info(
        &self,
        plugin_id: String,
    ) -> Result<FfiPlatformAccountInfo, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.get_platform_account_info(&plugin_id).await })
            .await
            .map_err(|e| FfiWhaleError::NetworkError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    /// Lists the cloud playlists of the account currently logged in on `plugin_id`.
    pub async fn list_platform_account_playlists(
        &self,
        plugin_id: String,
    ) -> Result<Vec<FfiMusicSheet>, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.list_platform_account_playlists(&plugin_id).await })
            .await
            .map_err(|e| FfiWhaleError::NetworkError {
                detail: e.to_string(),
            })?
            .map(|v| v.into_iter().map(Into::into).collect())
            .map_err(Into::into)
    }

    /// Syncs one cloud playlist into local storage and returns the resulting local playlist.
    /// `fallback_title` / `fallback_cover` are used when the remote sheet lacks them.
    pub async fn sync_cloud_playlist(
        &self,
        plugin_id: String,
        extra_json: String,
        fallback_title: Option<String>,
        fallback_cover: Option<String>,
    ) -> Result<FfiPlaylist, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move {
                eng.sync_cloud_playlist(
                    &plugin_id,
                    &extra_json,
                    fallback_title.as_deref(),
                    fallback_cover.as_deref(),
                )
                .await
            })
            .await
            .map_err(|e| FfiWhaleError::NetworkError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    /// Syncs every cloud playlist of `plugin_id` into local storage.
    pub async fn sync_all_platform_playlists(
        &self,
        plugin_id: String,
    ) -> Result<FfiCloudPlaylistSyncResult, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.sync_all_platform_playlists(&plugin_id).await })
            .await
            .map_err(|e| FfiWhaleError::NetworkError {
                detail: e.to_string(),
            })?
            .map(Into::into)
            .map_err(Into::into)
    }

    // --- Batch library mutations ---

    /// Adds many tracks to favorites in one transaction; returns how many were newly added.
    pub fn add_favorites_batch(&self, tracks: Vec<FfiTrack>) -> Result<u32, FfiWhaleError> {
        let tracks: Vec<Track> = tracks.into_iter().map(Into::into).collect();
        Ok(self.inner.add_favorites_batch(&tracks)? as u32)
    }

    /// Removes many tracks from favorites in one transaction; returns how many were removed.
    pub fn remove_favorites_batch(&self, track_uids: Vec<String>) -> Result<u32, FfiWhaleError> {
        Ok(self.inner.remove_favorites_batch(&track_uids)? as u32)
    }

    /// Removes tracks from a self-created playlist; returns how many were removed.
    pub fn remove_tracks_from_playlist(
        &self,
        playlist_id: String,
        track_uids: Vec<String>,
    ) -> Result<u32, FfiWhaleError> {
        Ok(self
            .inner
            .remove_tracks_from_playlist(&playlist_id, &track_uids)? as u32)
    }

    /// Looks up a previously stored track by uid (used to resolve download tasks back
    /// to their original online track so favorites stay in sync).
    pub fn get_track(&self, track_uid: String) -> Result<Option<FfiTrack>, FfiWhaleError> {
        Ok(self.inner.get_track(&track_uid)?.map(Into::into))
    }

    /// Drops a local track from the index, optionally deleting the audio file on disk.
    pub fn remove_local_track(
        &self,
        file_path: String,
        delete_file: bool,
    ) -> Result<(), FfiWhaleError> {
        Ok(self
            .inner
            .remove_local_track(&file_path, delete_file)?)
    }

    /// Tells the resolver a source failed for a track so automatic failover can move on
    /// to the next candidate. Also purges corrupted `stream_cache` files and updates
    /// the per-platform dynamic source score.
    pub fn report_playback_failure(&self, track_uid: String, plugin_id: String) {
        self.inner.report_playback_failure(&track_uid, &plugin_id);
    }

    /// Validates actual resolved audio duration against expected track duration, updating
    /// the source's accuracy score dimension and returning `false` on severe mismatch.
    pub fn report_source_duration_check(
        &self,
        track_uid: String,
        platform_id: Option<String>,
        plugin_id: String,
        expected_duration_sec: f64,
        actual_duration_sec: f64,
    ) -> bool {
        self.inner.report_source_duration_check(
            &track_uid,
            platform_id.as_deref(),
            &plugin_id,
            expected_duration_sec,
            actual_duration_sec,
        )
    }

    /// Returns per-platform LX source dynamic scores across `wy` / `tx` / `kg`,
    /// sorted by total score descending within each platform.
    pub fn list_platform_source_scores(&self) -> Result<Vec<FfiPlatformSourceScores>, FfiWhaleError> {
        Ok(self
            .inner
            .list_platform_source_scores()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Resets dynamic source scores (and circuit breakers) for all platforms or one platform.
    pub fn reset_source_scores(&self, platform_id: Option<String>) -> Result<(), FfiWhaleError> {
        Ok(self.inner.reset_source_scores(platform_id.as_deref())?)
    }

    /// Evicts cached stream files for `track_uid` when local playback reports corruption.
    pub fn invalidate_track_stream_cache(&self, track_uid: String) -> u32 {
        self.inner.invalidate_track_stream_cache(&track_uid) as u32
    }

    // --- Downloads & stream cache ---

    /// Deletes a download task record, optionally deleting the downloaded/temp file.
    pub async fn delete_download_task(
        &self,
        task_id: String,
        delete_file: bool,
    ) -> Result<(), FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.delete_download_task(&task_id, delete_file).await })
            .await
            .map_err(|e| FfiWhaleError::StorageError {
                detail: e.to_string(),
            })?
            .map_err(Into::into)
    }

    /// Number of tracks currently held in the playback stream cache (for the count-based LRU UI).
    pub fn stream_cache_track_count(&self) -> u64 {
        self.inner.stream_cache_track_count() as u64
    }

    // --- Built-in LX sources ---

    /// Revives soft-deleted bundled LX sources; returns the ids that were restored.
    pub fn restore_builtin_lx_sources(&self) -> Result<Vec<String>, FfiWhaleError> {
        Ok(self.inner.restore_builtin_lx_sources()?)
    }

    /// Re-downloads the bundled LX source scripts; returns how many were updated.
    pub async fn update_builtin_lx_sources(&self) -> Result<u32, FfiWhaleError> {
        let eng = self.inner.clone();
        self.runtime
            .spawn(async move { eng.update_builtin_lx_sources().await })
            .await
            .map_err(|e| FfiWhaleError::NetworkError {
                detail: e.to_string(),
            })?
            .map(|n| n as u32)
            .map_err(Into::into)
    }
}
