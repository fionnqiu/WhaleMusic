use crate::downloader::{DownloadManager, StreamCacheManager};
use crate::error::WhaleError;
use crate::logging::RedactingLogBuffer;
use crate::lyrics::merge_bilingual_lyrics;
use crate::models::{
    AlbumItem, AppSettings, ArtistItem, AudioQuality, BackupSummary, CloudPlaylistSyncResult,
    DownloadTask, HomeFeed, LanSyncHostInfo, LanSyncResult, LocalTrack, LyricData, MusicSheet,
    PlatformAccountInfo, PlayableSource, Playlist, PluginDebugResult, PluginLogEntry, PluginMeta,
    QualityOption, RecommendTag, SearchResult, SearchType, TopListGroup, Track, TrackSourceOption,
    WhaleEvent,
};
use crate::platforms::{canonical_platform_id, is_builtin_platform, PlatformRegistry};
use crate::resolver::{build_lx_music_item, PlayableResolver};
use crate::scanner;
use crate::search_cache::SearchCache;
use crate::storage::{Database, StoredPlugin};
use crate::sync::SyncManager;
use chrono::Utc;
use futures::StreamExt;
use rand::Rng;
use serde::Deserialize;
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// 每次首页刷新自增一次，用于轮换抓取的多热门榜单组合与推荐歌单页码/分类标签，避免刷新结果固化。
static HOME_FEED_REFRESH_SEQ: AtomicU64 = AtomicU64::new(0);
use tokio::sync::broadcast;
use uuid::Uuid;
use whale_plugin_runtime::{LxPlatformCapability, PluginRuntime, RuntimeConfig};

#[derive(Debug, Clone)]
pub struct EngineConfig {
    pub db_path: PathBuf,
    pub default_download_dir: PathBuf,
    pub stream_cache_dir: PathBuf,
    pub runtime_config: RuntimeConfig,
    /// Whether the built-in platforms (`wy`, `tx`, `kg`, `kw`) are registered on start-up.
    pub register_builtins: bool,
    /// Whether the 17 bundled `pdone/lx-music-source` scripts are registered on start-up.
    pub register_builtin_lx_sources: bool,
    /// Optional 32-byte hex key used to encrypt sensitive plugin `user_vars_json` (e.g. cookies) at rest.
    pub secret_key_hex: Option<String>,
}

impl EngineConfig {
    pub fn with_data_dir<P: Into<PathBuf>>(data_dir: P) -> Self {
        let dir = data_dir.into();
        Self {
            db_path: dir.join("whalemusic.db"),
            default_download_dir: dir.join("downloads"),
            stream_cache_dir: dir.join("stream_cache"),
            runtime_config: RuntimeConfig::default(),
            register_builtins: true,
            register_builtin_lx_sources: true,
            secret_key_hex: None,
        }
    }
}

/// Primary Facade exposed across macOS/Android (UniFFI) and HarmonyOS 7 (N-API).
#[derive(Clone)]
pub struct WhaleEngine {
    db: Database,
    runtime: PluginRuntime,
    platforms: PlatformRegistry,
    resolver: PlayableResolver,
    search_cache: SearchCache,
    downloader: DownloadManager,
    stream_cache: StreamCacheManager,
    sync: SyncManager,
    logs: RedactingLogBuffer,
    event_tx: broadcast::Sender<WhaleEvent>,
}

impl WhaleEngine {
    pub fn new(config: EngineConfig) -> Result<Self, WhaleError> {
        Self::with_custom_platforms(config, None)
    }

    /// Test-friendly constructor allowing callers to supply mock `wy`/`tx` endpoints.
    pub fn with_platforms(config: EngineConfig, platforms: PlatformRegistry) -> Result<Self, WhaleError> {
        Self::with_custom_platforms(config, Some(platforms))
    }

    fn with_custom_platforms(
        config: EngineConfig,
        custom_platforms: Option<PlatformRegistry>,
    ) -> Result<Self, WhaleError> {
        let db = Database::open_with_secret_key(&config.db_path, config.secret_key_hex.as_deref())?;
        let (event_tx, _) = broadcast::channel(512);
        let logs = RedactingLogBuffer::new(event_tx.clone());
        logs.register_secrets(db.collect_all_user_var_secrets());

        let logs_cb_ref = logs.clone();
        let runtime = PluginRuntime::new(
            config.runtime_config,
            Some(Arc::new(move |level, msg| {
                logs_cb_ref.push("sandbox", level, msg);
            })),
        )
        .map_err(|e| WhaleError::PluginError(e.to_string()))?;

        let platforms =
            custom_platforms.unwrap_or_else(|| PlatformRegistry::new(runtime.http_client().clone()));
        let settings = db.get_settings().unwrap_or_default();
        let search_cache = SearchCache::new();
        let resolver = PlayableResolver::with_search_cache(
            db.clone(),
            runtime.clone(),
            platforms.clone(),
            logs.clone(),
            search_cache.clone(),
        );
        let downloader = DownloadManager::new(
            db.clone(),
            resolver.clone(),
            runtime.clone(),
            platforms.clone(),
            logs.clone(),
            event_tx.clone(),
            config.default_download_dir,
            settings.max_concurrent_downloads,
        );
        let stream_cache = StreamCacheManager::new(config.stream_cache_dir);
        let sync = SyncManager::new(db.clone(), runtime.http_client().clone(), logs.clone());

        if config.register_builtins {
            if let Err(err) = crate::builtin::register_builtins(&db) {
                logs.push(
                    "builtin",
                    "warn",
                    &format!("failed registering built-in platforms: {err}"),
                );
            }
        }
        if config.register_builtin_lx_sources {
            if let Err(err) = crate::builtin_lx::register_builtin_lx_sources(&db) {
                logs.push(
                    "builtin_lx",
                    "warn",
                    &format!("failed registering bundled LX sources: {err}"),
                );
            }
        }

        let _ = downloader.recover_unfinished_tasks();

        Ok(Self {
            db,
            runtime,
            platforms,
            resolver,
            search_cache,
            downloader,
            stream_cache,
            sync,
            logs,
            event_tx,
        })
    }

    pub fn ping(&self) -> &'static str {
        "pong"
    }

    pub fn version(&self) -> &'static str {
        env!("CARGO_PKG_VERSION")
    }

    pub fn subscribe_events(&self) -> broadcast::Receiver<WhaleEvent> {
        self.event_tx.subscribe()
    }

    pub fn list_logs(&self, plugin_id: Option<&str>, limit: usize) -> Vec<PluginLogEntry> {
        self.logs.list(plugin_id, limit)
    }

    // --- Built-in Platforms & LX Custom Source Management ---

    async fn fetch_url_text(&self, url: &str) -> Result<String, WhaleError> {
        let trimmed = url.trim();
        if trimmed.is_empty() {
            return Err(WhaleError::InvalidArgument("URL 不能为空".to_string()));
        }
        let resp = self
            .runtime
            .http_client()
            .get(trimmed)
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("请求 URL 失败 {trimmed}: {e}")))?;
        if !resp.status().is_success() {
            return Err(WhaleError::NetworkError(format!(
                "URL {trimmed} 返回 HTTP {}",
                resp.status().as_u16()
            )));
        }
        resp.text()
            .await
            .map_err(|e| WhaleError::NetworkError(e.to_string()))
    }

    pub async fn install_plugin_from_url(&self, url: &str) -> Result<PluginMeta, WhaleError> {
        let body = self.fetch_url_text(url).await?;
        if looks_like_json_manifest(&body) {
            return Err(WhaleError::InvalidArgument(
                "不再支持 MusicFree JSON 订阅清单，请直接导入落雪 (LX Music) .js 自定义音源链接"
                    .to_string(),
            ));
        }
        self.install_plugin_from_code(&body, Some(url.trim().to_string()))
            .await
    }

    /// Imports a single LX Music `.js` custom source from URL.
    pub async fn import_plugins_from_url(&self, url: &str) -> Result<Vec<PluginMeta>, WhaleError> {
        let meta = self.install_plugin_from_url(url).await?;
        Ok(vec![meta])
    }

    pub async fn install_plugin_from_code(
        &self,
        code: &str,
        src_url: Option<String>,
    ) -> Result<PluginMeta, WhaleError> {
        let lx_meta = self
            .runtime
            .inspect_lx_source(code)
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;

        let raw_name = lx_meta.name.trim();
        if raw_name.is_empty() {
            return Err(WhaleError::PluginError(
                "LX 音源脚本必须包含 @name 注释或有效数据源名称".to_string(),
            ));
        }

        let mut id = normalize_plugin_id(raw_name);
        if is_builtin_platform(&id) || matches!(id.as_str(), "kg" | "kw" | "mg" | "wy" | "tx") {
            id = format!("lx_{id}");
        }

        let existing = self.db.get_plugin_any_state(&id)?;
        let existing_vars = existing
            .as_ref()
            .map(|p| p.user_vars.clone())
            .unwrap_or_default();
        let priority = match existing.as_ref().filter(|p| p.deleted_at.is_none()) {
            Some(active) => active.priority,
            None => self.db.next_lx_priority()?,
        };

        let mut supported_platforms: Vec<String> = lx_meta
            .sources
            .iter()
            .filter(|(k, v)| k.as_str() != "local" && v.source_type != "local")
            .map(|(k, _)| k.clone())
            .collect();
        supported_platforms.sort();

        let effective_src_url = src_url.or(lx_meta.homepage);
        let version = if lx_meta.version.trim().is_empty() {
            "1.0.0".to_string()
        } else {
            lx_meta.version.trim().to_string()
        };

        let meta_json = serde_json::json!({
            "platform": raw_name,
            "version": version,
            "author": lx_meta.author,
            "description": lx_meta.description,
            "srcUrl": effective_src_url,
            "sourceKind": "lx_source",
            "lxSupportedPlatforms": supported_platforms,
            "lxSources": lx_meta.sources,
            "supportedSearchType": [],
            "capabilities": ["getMediaSource"],
            "userVariables": []
        })
        .to_string();

        let now = Utc::now().timestamp_millis();
        let stored = StoredPlugin {
            id: id.clone(),
            name: raw_name.to_string(),
            version,
            src_url: effective_src_url,
            code: code.to_string(),
            enabled: existing
                .as_ref()
                .filter(|p| p.deleted_at.is_none())
                .map(|p| p.enabled)
                .unwrap_or(true),
            user_vars: existing_vars,
            meta_json,
            priority,
            updated_at: now,
            deleted_at: None,
        };
        self.db.upsert_plugin(&stored)?;
        Ok(Database::to_plugin_meta(stored))
    }

    pub fn list_plugins(&self) -> Result<Vec<PluginMeta>, WhaleError> {
        self.db.list_plugins_meta()
    }

    pub fn set_plugin_enabled(&self, plugin_id: &str, enabled: bool) -> Result<(), WhaleError> {
        let id = canonical_platform_id(plugin_id);
        self.db.set_plugin_enabled(id, enabled)
    }

    pub fn set_plugin_user_vars(
        &self,
        plugin_id: &str,
        vars: HashMap<String, String>,
    ) -> Result<(), WhaleError> {
        let id = canonical_platform_id(plugin_id);
        self.logs.register_secrets(vars.values().cloned());
        self.db.set_plugin_user_vars(id, &vars)
    }

    pub fn reorder_lx_sources(&self, ordered_ids: Vec<String>) -> Result<(), WhaleError> {
        self.db.reorder_lx_sources(&ordered_ids)
    }

    pub fn remove_plugin(&self, plugin_id: &str) -> Result<(), WhaleError> {
        let id = canonical_platform_id(plugin_id);
        self.db.soft_delete_plugin(id)
    }

    /// Restores built-in platforms (`wy` / `tx` / `kg` / `kw`) the user has deleted.
    pub fn restore_builtin_plugins(&self) -> Result<Vec<String>, WhaleError> {
        crate::builtin::restore_builtins(&self.db)
            .map(|ids| ids.into_iter().map(String::from).collect())
    }

    /// Restores soft-deleted bundled `pdone/lx-music-source` scripts.
    pub fn restore_builtin_lx_sources(&self) -> Result<Vec<String>, WhaleError> {
        crate::builtin_lx::restore_builtin_lx_sources(&self.db)
            .map(|ids| ids.into_iter().map(String::from).collect())
    }

    async fn fetch_builtin_lx_update(
        &self,
        slug: String,
        mut existing: StoredPlugin,
    ) -> Option<StoredPlugin> {
        let mut fetched_code: Option<(String, String)> = None;
        for url in crate::builtin_lx::builtin_lx_update_urls(&slug) {
            if let Ok(body) = self.fetch_url_text(&url).await {
                if !looks_like_json_manifest(&body)
                    && (body.contains("globalThis") || body.contains("lx"))
                {
                    fetched_code = Some((body, url));
                    break;
                }
            }
        }
        let (code, src_url) = fetched_code?;
        let lx_meta = self.runtime.inspect_lx_source(&code).await.ok()?;
        let version = if lx_meta.version.trim().is_empty() {
            existing.version.clone()
        } else {
            lx_meta.version.trim().to_string()
        };
        if let Ok(mut meta_val) = serde_json::from_str::<serde_json::Value>(&existing.meta_json) {
            if let Some(obj) = meta_val.as_object_mut() {
                obj.insert("version".to_string(), serde_json::json!(version));
                obj.insert("srcUrl".to_string(), serde_json::json!(src_url));
                if !lx_meta.sources.is_empty() {
                    let mut platforms: Vec<String> = lx_meta
                        .sources
                        .keys()
                        .filter(|k| k.as_str() != "local")
                        .cloned()
                        .collect();
                    platforms.sort();
                    obj.insert("lxSupportedPlatforms".to_string(), serde_json::json!(platforms));
                    obj.insert("lxSources".to_string(), serde_json::json!(lx_meta.sources));
                }
            }
            existing.meta_json = meta_val.to_string();
        }
        existing.code = code;
        existing.version = version;
        existing.src_url = Some(src_url);
        existing.updated_at = Utc::now().timestamp_millis();
        Some(existing)
    }

    /// Fetches the latest script definitions for bundled `pdone/lx-music-source` entries online,
    /// preserving each entry's enable switch and custom priority order.
    pub async fn update_builtin_lx_sources(&self) -> Result<usize, WhaleError> {
        let mut active_defs: Vec<(String, StoredPlugin)> = Vec::new();
        for def in crate::builtin_lx::BUILTIN_LX_DEFS {
            if let Some(existing) = self.db.get_plugin_any_state(def.id)? {
                if existing.deleted_at.is_none() {
                    active_defs.push((def.slug.to_string(), existing));
                }
            }
        }
        if active_defs.is_empty() {
            return Ok(0);
        }

        let results: Vec<Option<StoredPlugin>> = futures::stream::iter(active_defs)
            .map(|(slug, existing)| self.fetch_builtin_lx_update(slug, existing))
            .buffer_unordered(4)
            .collect()
            .await;

        let mut updated = 0usize;
        for record in results.into_iter().flatten() {
            self.db.upsert_plugin(&record)?;
            updated += 1;
        }
        Ok(updated)
    }

    // --- Built-in Platform Account & Cloud Playlist Sync ---

    pub async fn get_platform_account_info(
        &self,
        plugin_id: &str,
    ) -> Result<PlatformAccountInfo, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        // Temporarily disable KuGou (`kg`) account login until its auth flow is reworked.
        if pid == "kg" {
            return Ok(PlatformAccountInfo {
                platform_id: pid.to_string(),
                logged_in: false,
                user_id: None,
                nickname: None,
                avatar_url: None,
                is_vip: false,
                vip_label: None,
            });
        }
        let cookie = self.get_builtin_platform_cookie(pid);
        self.platforms
            .get_account_info(pid, cookie.as_deref())
            .await
    }

    pub async fn list_platform_account_playlists(
        &self,
        plugin_id: &str,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        if pid == "kg" {
            return Ok(Vec::new());
        }
        let cookie = self.get_builtin_platform_cookie(pid);
        self.platforms
            .list_account_playlists(pid, cookie.as_deref())
            .await
    }

    /// Incrementally syncs a single cloud playlist into the local SQLite library without deleting local additions.
    pub async fn sync_cloud_playlist(
        &self,
        plugin_id: &str,
        extra_json: &str,
        fallback_title: Option<&str>,
        fallback_cover: Option<&str>,
    ) -> Result<Playlist, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let parsed_extra: serde_json::Value = serde_json::from_str(extra_json).unwrap_or_default();
        let sheet_id = parsed_extra
            .get("id")
            .or_else(|| parsed_extra.get("tid"))
            .or_else(|| parsed_extra.get("dissid"))
            .or_else(|| parsed_extra.get("rawId"))
            .and_then(|v| {
                v.as_str()
                    .map(String::from)
                    .or_else(|| v.as_i64().map(|n| n.to_string()))
            })
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| extra_json.to_string());
        let source_url = format!("cloud:{pid}:{sheet_id}");

        let mut all_tracks: Vec<Track> = Vec::new();
        let mut seen_uids: HashSet<String> = HashSet::new();
        let mut resolved_title = fallback_title
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("同步歌单")
            .to_string();
        let mut resolved_cover = fallback_cover.map(String::from);

        for page in 1..=50 {
            let sheet = self.get_music_sheet_info(pid, extra_json, page).await?;
            if page == 1 {
                if !sheet.title.trim().is_empty() {
                    resolved_title = sheet.title.clone();
                }
                if sheet.cover_url.is_some() {
                    resolved_cover = sheet.cover_url.clone();
                }
            }
            if sheet.tracks.is_empty() {
                break;
            }
            let mut added_this_page = 0usize;
            for t in sheet.tracks {
                if seen_uids.insert(t.uid.clone()) {
                    all_tracks.push(t);
                    added_this_page += 1;
                }
            }
            if added_this_page == 0 {
                break;
            }
        }

        self.db.upsert_synced_playlist(
            &source_url,
            &resolved_title,
            resolved_cover.as_deref(),
            &all_tracks,
        )
    }

    /// Incrementally syncs all accessible cloud playlists for the given logged-in platform.
    pub async fn sync_all_platform_playlists(
        &self,
        plugin_id: &str,
    ) -> Result<CloudPlaylistSyncResult, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let sheets = self.list_platform_account_playlists(pid).await?;
        let mut synced_playlists = 0usize;
        let mut total_tracks = 0usize;
        for sheet in sheets {
            match self
                .sync_cloud_playlist(
                    pid,
                    &sheet.extra_json,
                    Some(&sheet.title),
                    sheet.cover_url.as_deref(),
                )
                .await
            {
                Ok(pl) => {
                    synced_playlists += 1;
                    total_tracks += pl.track_count;
                }
                Err(err) => {
                    self.logs.push(
                        pid,
                        "warn",
                        &format!("同步云端歌单《{}》失败: {err}", sheet.title),
                    );
                }
            }
        }
        Ok(CloudPlaylistSyncResult {
            platform_id: pid.to_string(),
            synced_playlists,
            total_tracks,
        })
    }

    /// Single-step diagnostic invocation for the UI Debug Console.
    pub async fn debug_plugin(
        &self,
        plugin_id: &str,
        method: &str,
        args_json: &str,
    ) -> Result<PluginDebugResult, WhaleError> {
        let target_id = canonical_platform_id(plugin_id);
        let plugin = self
            .db
            .get_plugin(target_id)?
            .ok_or_else(|| WhaleError::PluginError(format!("未找到音源: {plugin_id}")))?;
        let started = Instant::now();

        let res: Result<serde_json::Value, WhaleError> = if is_builtin_platform(&plugin.id) {
            self.debug_builtin_platform(&plugin, method, args_json).await
        } else {
            self.debug_lx_source(&plugin, method, args_json).await
        };

        match res {
            Ok(val) => Ok(PluginDebugResult {
                ok: true,
                duration_ms: started.elapsed().as_millis() as u64,
                raw_json: Some(
                    serde_json::to_string_pretty(&val).unwrap_or_else(|_| val.to_string()),
                ),
                error: None,
                logs: self.logs.list(None, 30),
            }),
            Err(err) => {
                let redacted = self.logs.redact(&err.to_string());
                self.logs.push(&plugin.id, "error", &redacted);
                Ok(PluginDebugResult {
                    ok: false,
                    duration_ms: started.elapsed().as_millis() as u64,
                    raw_json: None,
                    error: Some(redacted),
                    logs: self.logs.list(None, 30),
                })
            }
        }
    }

    async fn debug_builtin_platform(
        &self,
        plugin: &StoredPlugin,
        method: &str,
        args_json: &str,
    ) -> Result<serde_json::Value, WhaleError> {
        let args: Vec<serde_json::Value> = serde_json::from_str(args_json).map_err(|e| {
            WhaleError::InvalidArgument(format!("调试参数必须为 JSON 数组: {e}"))
        })?;
        let pid = canonical_platform_id(&plugin.id);
        let cookie = plugin.user_vars.get("cookie").map(String::as_str);

        match method {
            "search" => {
                let query = args.first().and_then(|v| v.as_str()).unwrap_or("晴天");
                let page = args.get(1).and_then(|v| v.as_u64()).unwrap_or(1) as u32;
                let st = match args.get(2).and_then(|v| v.as_str()).unwrap_or("music") {
                    "album" => SearchType::Album,
                    "artist" => SearchType::Artist,
                    "sheet" => SearchType::Sheet,
                    _ => SearchType::Music,
                };
                let res = self.platforms.search(pid, query, page, st, cookie).await?;
                serde_json::to_value(res).map_err(|e| WhaleError::PluginError(e.to_string()))
            }
            "getMediaSource" => {
                let item = args.first().cloned().unwrap_or_else(|| serde_json::json!({}));
                let raw_id = item
                    .get("id")
                    .and_then(|v| match v {
                        serde_json::Value::String(s) => Some(s.clone()),
                        serde_json::Value::Number(n) => Some(n.to_string()),
                        _ => None,
                    })
                    .unwrap_or_default();
                let quality = args
                    .get(1)
                    .and_then(|v| v.as_str())
                    .map(AudioQuality::from_str_lossy)
                    .unwrap_or(AudioQuality::High);
                let dummy = Track {
                    uid: Track::compute_uid(pid, &raw_id),
                    plugin_id: pid.to_string(),
                    raw_id,
                    title: item.get("title").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                    artist: item.get("artist").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                    album: None,
                    duration_sec: None,
                    artwork_url: None,
                    extra_json: item.to_string(),
                };
                let src = self.platforms.get_media_url(pid, &dummy, quality, cookie).await?;
                serde_json::to_value(src).map_err(|e| WhaleError::PluginError(e.to_string()))
            }
            "getLyric" => {
                let item = args.first().cloned().unwrap_or_else(|| serde_json::json!({}));
                let raw_id = item
                    .get("id")
                    .and_then(|v| match v {
                        serde_json::Value::String(s) => Some(s.clone()),
                        serde_json::Value::Number(n) => Some(n.to_string()),
                        _ => None,
                    })
                    .unwrap_or_default();
                let dummy = Track {
                    uid: Track::compute_uid(pid, &raw_id),
                    plugin_id: pid.to_string(),
                    raw_id,
                    title: String::new(),
                    artist: String::new(),
                    album: None,
                    duration_sec: None,
                    artwork_url: None,
                    extra_json: item.to_string(),
                };
                let (raw, trans) = self.platforms.get_lyric(pid, &dummy, cookie).await?;
                Ok(serde_json::json!({ "rawLrc": raw, "translation": trans }))
            }
            "getTopLists" => {
                let groups = self.platforms.get_top_lists(pid, cookie).await?;
                serde_json::to_value(groups).map_err(|e| WhaleError::PluginError(e.to_string()))
            }
            "getRecommendSheets" => {
                let tag = args.first().and_then(|v| v.as_str());
                let page = args.get(1).and_then(|v| v.as_u64()).unwrap_or(1) as u32;
                let sheets = self
                    .platforms
                    .get_recommend_sheets(pid, tag, page, cookie)
                    .await?;
                serde_json::to_value(sheets).map_err(|e| WhaleError::PluginError(e.to_string()))
            }
            "getAlbumInfo" => {
                let item = args.first().cloned().unwrap_or_else(|| serde_json::json!({}));
                let page = args.get(1).and_then(|v| v.as_u64()).unwrap_or(1) as u32;
                let album = self
                    .platforms
                    .get_album_info(pid, &item.to_string(), page, cookie)
                    .await?;
                serde_json::to_value(album).map_err(|e| WhaleError::PluginError(e.to_string()))
            }
            "getArtistWorks" => {
                let item = args.first().cloned().unwrap_or_else(|| serde_json::json!({}));
                let page = args.get(1).and_then(|v| v.as_u64()).unwrap_or(1) as u32;
                let works = self
                    .platforms
                    .get_artist_works(pid, &item.to_string(), page, cookie)
                    .await?;
                serde_json::to_value(works).map_err(|e| WhaleError::PluginError(e.to_string()))
            }
            other => Err(WhaleError::InvalidArgument(format!(
                "内置平台不支持调试方法: {other}"
            ))),
        }
    }

    async fn debug_lx_source(
        &self,
        plugin: &StoredPlugin,
        method: &str,
        args_json: &str,
    ) -> Result<serde_json::Value, WhaleError> {
        #[derive(Deserialize, Default)]
        #[serde(rename_all = "camelCase")]
        struct MetaSources {
            #[serde(default)]
            lx_sources: HashMap<String, LxPlatformCapability>,
        }
        let parsed_meta: MetaSources = serde_json::from_str(&plugin.meta_json).unwrap_or_default();
        let default_source = parsed_meta
            .lx_sources
            .keys()
            .next()
            .cloned()
            .unwrap_or_else(|| "wy".to_string());

        let parsed_args: serde_json::Value = serde_json::from_str(args_json).map_err(|e| {
            WhaleError::InvalidArgument(format!("调试参数必须为有效 JSON: {e}"))
        })?;

        let (source_key, info_val) = if let Some(arr) = parsed_args.as_array() {
            if arr.len() >= 2 && arr[0].is_string() {
                (
                    arr[0].as_str().unwrap_or(&default_source).to_string(),
                    arr[1].clone(),
                )
            } else if let Some(first) = arr.first() {
                (default_source, first.clone())
            } else {
                (default_source, serde_json::json!({}))
            }
        } else if let Some(obj) = parsed_args.as_object() {
            let sk = obj
                .get("source")
                .and_then(|v| v.as_str())
                .unwrap_or(&default_source)
                .to_string();
            let info = obj.get("info").cloned().unwrap_or_else(|| parsed_args.clone());
            (sk, info)
        } else {
            (default_source, serde_json::json!({}))
        };

        let action = if method.trim().is_empty() {
            "musicUrl"
        } else {
            method.trim()
        };

        self.runtime
            .invoke_lx_request(&plugin.code, &source_key, action, info_val)
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))
    }

    // --- Search & Discovery (Built-in Platform Layer) ---

    fn get_builtin_platform_cookie(&self, platform_id: &str) -> Option<String> {
        let pid = canonical_platform_id(platform_id);
        self.db
            .get_plugin(pid)
            .ok()
            .flatten()
            .and_then(|p| p.user_vars.get("cookie").cloned())
            .map(|c| c.trim().to_string())
            .filter(|c| !c.is_empty())
    }

    pub async fn search(
        &self,
        plugin_id: &str,
        query: &str,
        page: u32,
        search_type: SearchType,
    ) -> Result<SearchResult, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let cache_key = SearchCache::build_key(pid, query, page, search_type.as_str());
        if let Some(cached) = self.search_cache.get(&cache_key) {
            if let Ok(parsed) = serde_json::from_str::<SearchResult>(&cached) {
                return Ok(parsed);
            }
        }

        let cookie = self.get_builtin_platform_cookie(pid);
        let result = self
            .platforms
            .search(pid, query, page, search_type, cookie.as_deref())
            .await?;

        if let Ok(serialized) = serde_json::to_string(&result) {
            self.search_cache.put(cache_key, serialized);
        }
        Ok(result)
    }

    /// Searches every enabled built-in platform concurrently and merges the
    /// results into one deduplicated list (default round-robin order).
    pub async fn search_all(
        &self,
        query: &str,
        page: u32,
        search_type: SearchType,
    ) -> Result<SearchResult, WhaleError> {
        self.search_all_with_sort(query, page, search_type, None).await
    }

    /// Searches every enabled built-in platform concurrently and merges results.
    /// When `preferred_source` matches a platform id, that platform's results
    /// are placed first and win cross-source deduplication before remaining
    /// platforms are interleaved round-robin.
    pub async fn search_all_with_sort(
        &self,
        query: &str,
        page: u32,
        search_type: SearchType,
        preferred_source: Option<&str>,
    ) -> Result<SearchResult, WhaleError> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return Err(WhaleError::InvalidArgument("搜索关键词不能为空".to_string()));
        }

        let mut plugins: Vec<StoredPlugin> = self
            .db
            .list_stored_plugins(true)?
            .into_iter()
            .filter(|p| is_builtin_platform(&p.id))
            .filter(|plugin| {
                let meta = Database::to_plugin_meta(plugin.clone());
                meta.supported_search_types.is_empty()
                    || meta
                        .supported_search_types
                        .iter()
                        .any(|t| t == search_type.as_str())
            })
            .collect();

        let empty = SearchResult {
            is_end: true,
            tracks: Vec::new(),
            artists: Vec::new(),
            albums: Vec::new(),
            sheets: Vec::new(),
            sources_searched: 0,
            sources_failed: 0,
        };
        if plugins.is_empty() {
            return Ok(empty);
        }

        let preferred_pid = preferred_source
            .map(canonical_platform_id)
            .map(str::trim)
            .filter(|s| !s.is_empty());
        let has_preferred = preferred_pid
            .and_then(|pid| plugins.iter().position(|p| canonical_platform_id(&p.id) == pid))
            .map(|pos| {
                if pos > 0 {
                    let chosen = plugins.remove(pos);
                    plugins.insert(0, chosen);
                }
            })
            .is_some();

        let plugin_count = plugins.len();
        let stream = futures::stream::iter(plugins.into_iter().enumerate().map(|(index, plugin)| {
            let engine = self.clone();
            async move {
                match tokio::time::timeout(
                    Duration::from_secs(8),
                    engine.search(&plugin.id, trimmed, page, search_type),
                )
                .await
                {
                    Ok(Ok(result)) => (index, Some(result), Option::<String>::None),
                    Ok(Err(err)) => (index, None, Some(err.to_string())),
                    Err(_) => (index, None, Some("搜索超时 (8s)".to_string())),
                }
            }
        }))
        .buffer_unordered(6);
        let mut stream = Box::pin(stream);

        let mut buckets: Vec<Option<SearchResult>> = vec![None; plugin_count];
        let mut failed_sources: u32 = 0;
        while let Some((index, result, error)) = stream.next().await {
            if let Some(err) = error {
                if let Some(bucket) = buckets.get_mut(index) {
                    *bucket = Some(SearchResult {
                        is_end: true,
                        tracks: Vec::new(),
                        artists: Vec::new(),
                        albums: Vec::new(),
                        sheets: Vec::new(),
                        sources_searched: 0,
                        sources_failed: 0,
                    });
                }
                failed_sources += 1;
                self.logs
                    .push("search", "warn", &format!("aggregate search: {err}"));
                continue;
            }
            if let Some(bucket) = buckets.get_mut(index) {
                *bucket = result;
            }
        }

        let is_end = buckets.iter().flatten().all(|result| result.is_end);
        let ordered_results: Vec<SearchResult> = buckets.into_iter().flatten().collect();

        Ok(SearchResult {
            is_end,
            tracks: merge_dedup_sorted(
                &ordered_results
                    .iter()
                    .map(|r| r.tracks.clone())
                    .collect::<Vec<_>>(),
                dedup_track_key,
                has_preferred,
            ),
            artists: merge_dedup_sorted(
                &ordered_results
                    .iter()
                    .map(|r| r.artists.clone())
                    .collect::<Vec<_>>(),
                |artist: &ArtistItem| normalize_dedup_text(&artist.name),
                has_preferred,
            ),
            albums: merge_dedup_sorted(
                &ordered_results
                    .iter()
                    .map(|r| r.albums.clone())
                    .collect::<Vec<_>>(),
                |album: &AlbumItem| {
                    format!(
                        "{}|{}",
                        normalize_dedup_text(&album.title),
                        album
                            .artist
                            .as_deref()
                            .map(normalize_dedup_artist)
                            .unwrap_or_default()
                    )
                },
                has_preferred,
            ),
            sheets: merge_dedup_sorted(
                &ordered_results
                    .iter()
                    .map(|r| r.sheets.clone())
                    .collect::<Vec<_>>(),
                |sheet: &MusicSheet| normalize_dedup_text(&sheet.title),
                has_preferred,
            ),
            sources_searched: plugin_count as u32 - failed_sources,
            sources_failed: failed_sources,
        })
    }

    pub async fn get_top_lists(&self, plugin_id: &str) -> Result<Vec<TopListGroup>, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let cookie = self.get_builtin_platform_cookie(pid);
        self.platforms.get_top_lists(pid, cookie.as_deref()).await
    }

    pub async fn get_top_list_detail(
        &self,
        plugin_id: &str,
        extra_json: &str,
        page: u32,
    ) -> Result<Vec<Track>, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let cookie = self.get_builtin_platform_cookie(pid);
        self.platforms
            .get_top_list_detail(pid, extra_json, page, cookie.as_deref())
            .await
    }

    pub async fn get_recommend_sheet_tags(
        &self,
        plugin_id: &str,
    ) -> Result<Vec<RecommendTag>, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let cookie = self.get_builtin_platform_cookie(pid);
        self.platforms
            .get_recommend_sheet_tags(pid, cookie.as_deref())
            .await
    }

    pub async fn get_recommend_sheets(
        &self,
        plugin_id: &str,
        tag_id: Option<&str>,
        page: u32,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let cookie = self.get_builtin_platform_cookie(pid);
        self.platforms
            .get_recommend_sheets(pid, tag_id, page, cookie.as_deref())
            .await
    }

    /// Aggregates weighted-sampled hot chart tracks + rotating recommend sheets across every enabled built-in platform.
    pub async fn aggregate_home_feed(
        &self,
        track_limit: usize,
        sheet_limit: usize,
    ) -> Result<HomeFeed, WhaleError> {
        let platforms: Vec<StoredPlugin> = self
            .db
            .list_stored_plugins(true)?
            .into_iter()
            .filter(|p| is_builtin_platform(&p.id))
            .collect();
        if platforms.is_empty() {
            return Ok(HomeFeed::default());
        }

        let refresh_seq = HOME_FEED_REFRESH_SEQ.fetch_add(1, Ordering::Relaxed);
        let platform_count = platforms.len();
        let stream = futures::stream::iter(platforms.into_iter().enumerate().map(|(index, plugin)| {
            let engine = self.clone();
            async move {
                match tokio::time::timeout(
                    Duration::from_secs(10),
                    engine.collect_platform_feed(&plugin, refresh_seq),
                )
                .await
                {
                    Ok((pid, tracks, sheets, error)) => (index, pid, tracks, sheets, error),
                    Err(_) => (
                        index,
                        plugin.id.clone(),
                        Vec::new(),
                        Vec::new(),
                        Some("首页聚合超时 (10s)".to_string()),
                    ),
                }
            }
        }))
        .buffer_unordered(4);
        let mut stream = Box::pin(stream);

        let mut track_buckets: Vec<Vec<Track>> = vec![Vec::new(); platform_count];
        let mut sheet_buckets: Vec<Vec<MusicSheet>> = vec![Vec::new(); platform_count];

        while let Some((index, pid, tracks, sheets, error)) = stream.next().await {
            if let Some(err) = error {
                self.logs
                    .push(&pid, "warn", &format!("aggregate home feed: {err}"));
            }
            if let Some(bucket) = track_buckets.get_mut(index) {
                *bucket = tracks;
            }
            if let Some(bucket) = sheet_buckets.get_mut(index) {
                *bucket = sheets;
            }
        }

        // 基于多热榜/多歌单候选池做按排名衰减权重的无放回随机抽样，兼具高热度优先与刷新新鲜感。
        let tracks = weighted_sample_dedup(
            &track_buckets,
            dedup_track_key,
            track_limit.max(1),
            0.85,
        );
        let sheets = weighted_sample_dedup(
            &sheet_buckets,
            |sheet: &MusicSheet| normalize_dedup_text(&sheet.title),
            sheet_limit.max(1),
            0.55,
        );
        Ok(HomeFeed { tracks, sheets })
    }

    async fn collect_platform_feed(
        &self,
        plugin: &StoredPlugin,
        refresh_seq: u64,
    ) -> (String, Vec<Track>, Vec<MusicSheet>, Option<String>) {
        let (chart_result, sheets_result) = tokio::join!(
            self.fetch_platform_chart_tracks(plugin, refresh_seq),
            self.fetch_platform_recommend_sheets(plugin, refresh_seq),
        );

        let mut errors: Vec<String> = Vec::new();
        let tracks = match chart_result {
            Ok(list) => list,
            Err(err) => {
                errors.push(format!("top lists: {err}"));
                Vec::new()
            }
        };
        let sheets = match sheets_result {
            Ok(list) => list,
            Err(err) => {
                errors.push(format!("recommend sheets: {err}"));
                Vec::new()
            }
        };

        let error = if errors.is_empty() {
            None
        } else {
            Some(errors.join("; "))
        };
        (plugin.id.clone(), tracks, sheets, error)
    }

    /// 拉取单个平台最多 3 个热门榜单的曲目并按名次交织，构建高热度多榜候选池。
    async fn fetch_platform_chart_tracks(
        &self,
        plugin: &StoredPlugin,
        refresh_seq: u64,
    ) -> Result<Vec<Track>, WhaleError> {
        let groups = self.get_top_lists(&plugin.id).await?;
        let items: Vec<_> = groups.iter().flat_map(|group| group.items.iter()).collect();
        if items.is_empty() {
            return Ok(Vec::new());
        }

        // 在靠前热门榜单范围内按步长轮换选择（最多 12 榜、每批取 3 榜）：
        // 首次加载（refresh_seq = 0）优先取最热门前 3 榜，后续下拉刷新或上滑续载自动切入下一批不重叠热榜，保证曲池丰富不枯竭。
        let pool_len = items.len().min(12);
        let pick_count = pool_len.min(3);
        let start = ((refresh_seq as usize) * pick_count) % pool_len;
        let mut chosen = Vec::with_capacity(pick_count);
        for step in 0..pick_count {
            chosen.push(items[(start + step) % pool_len]);
        }

        let fetches = chosen.into_iter().map(|item| {
            let pid = plugin.id.clone();
            let extra = item.extra_json.clone();
            async move { self.get_top_list_detail(&pid, &extra, 1).await }
        });
        let results = futures::future::join_all(fetches).await;

        let mut per_chart: Vec<Vec<Track>> = Vec::new();
        let mut first_err: Option<WhaleError> = None;
        for res in results {
            match res {
                Ok(list) if !list.is_empty() => per_chart.push(list),
                Ok(_) => {}
                Err(err) => {
                    if first_err.is_none() {
                        first_err = Some(err);
                    }
                }
            }
        }
        if per_chart.is_empty() {
            if let Some(err) = first_err {
                return Err(err);
            }
            return Ok(Vec::new());
        }

        // 保持榜首排名优先的轮询交织，使 weighted_sample_dedup 中 rank 正确反映各榜热度名次。
        let max_len = per_chart.iter().map(Vec::len).max().unwrap_or(0);
        let mut interleaved = Vec::new();
        for rank in 0..max_len {
            for chart in &per_chart {
                if let Some(track) = chart.get(rank) {
                    interleaved.push(track.clone());
                }
            }
        }
        Ok(interleaved)
    }

    /// 拉取单个平台的热门推荐歌单：结合轮换页码与热门分类标签，失败或空页时自动回退首页第 1 页。
    async fn fetch_platform_recommend_sheets(
        &self,
        plugin: &StoredPlugin,
        refresh_seq: u64,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        let tags = self
            .get_recommend_sheet_tags(&plugin.id)
            .await
            .unwrap_or_default();
        let default_page = ((refresh_seq % 3) as u32) + 1;
        let mut queries: Vec<(Option<String>, u32)> = vec![(None, default_page)];
        if tags.len() > 1 {
            let cat_count = tags.len() - 1;
            let picked_tag = &tags[1 + ((refresh_seq as usize) % cat_count)];
            let tag_page = (((refresh_seq / 2) % 2) as u32) + 1;
            queries.push((Some(picked_tag.id.clone()), tag_page));
        } else if default_page != 2 {
            queries.push((None, 2));
        }

        let fetches = queries.into_iter().map(|(tag_id, page)| {
            let pid = plugin.id.clone();
            async move { self.get_recommend_sheets(&pid, tag_id.as_deref(), page).await }
        });
        let results = futures::future::join_all(fetches).await;

        let mut combined: Vec<Vec<MusicSheet>> = Vec::new();
        let mut first_err: Option<WhaleError> = None;
        for res in results {
            match res {
                Ok(list) if !list.is_empty() => combined.push(list),
                Ok(_) => {}
                Err(err) => {
                    if first_err.is_none() {
                        first_err = Some(err);
                    }
                }
            }
        }

        if combined.is_empty() {
            if default_page != 1 {
                if let Ok(fallback) = self.get_recommend_sheets(&plugin.id, None, 1).await {
                    return Ok(fallback);
                }
            }
            if let Some(err) = first_err {
                return Err(err);
            }
            return Ok(Vec::new());
        }

        let max_len = combined.iter().map(Vec::len).max().unwrap_or(0);
        let mut interleaved = Vec::new();
        for idx in 0..max_len {
            for bucket in &combined {
                if let Some(sheet) = bucket.get(idx) {
                    interleaved.push(sheet.clone());
                }
            }
        }
        Ok(interleaved)
    }

    pub async fn get_music_sheet_info(
        &self,
        plugin_id: &str,
        extra_json: &str,
        page: u32,
    ) -> Result<MusicSheet, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let cookie = self.get_builtin_platform_cookie(pid);
        self.platforms
            .get_music_sheet_info(pid, extra_json, page, cookie.as_deref())
            .await
    }

    pub async fn get_album_info(
        &self,
        plugin_id: &str,
        extra_json: &str,
        page: u32,
    ) -> Result<MusicSheet, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let cookie = self.get_builtin_platform_cookie(pid);
        self.platforms
            .get_album_info(pid, extra_json, page, cookie.as_deref())
            .await
    }

    pub async fn get_artist_works(
        &self,
        plugin_id: &str,
        extra_json: &str,
        page: u32,
    ) -> Result<MusicSheet, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let cookie = self.get_builtin_platform_cookie(pid);
        self.platforms
            .get_artist_works(pid, extra_json, page, cookie.as_deref())
            .await
    }

    pub async fn import_music_sheet(
        &self,
        plugin_id: &str,
        url_like: &str,
    ) -> Result<Playlist, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let cookie = self.get_builtin_platform_cookie(pid);
        let (title, tracks) = self
            .platforms
            .import_music_sheet(pid, url_like, cookie.as_deref())
            .await?;

        let top_cover = tracks
            .iter()
            .find_map(|t| t.artwork_url.as_deref().map(str::trim).filter(|s| !s.is_empty()));
        let pl = self.db.create_playlist(
            &Uuid::new_v4().to_string(),
            &title,
            top_cover,
            Some(url_like),
        )?;
        self.db.add_tracks_to_playlist(&pl.id, &tracks)?;
        let mut updated = pl;
        updated.track_count = tracks.len();
        Ok(updated)
    }

    // --- Playback Resolution & Lyrics ---

    pub async fn resolve_playable(
        &self,
        track: &Track,
        quality_pref: AudioQuality,
    ) -> Result<PlayableSource, WhaleError> {
        let settings = self.db.get_settings()?;
        // 1. Downloaded or scanned local copy takes top priority when enabled.
        if settings.prefer_local_playback {
            if let Some(local_src) = self.resolver.check_local_source(
                track,
                quality_pref,
                settings.fallback_policy,
            )? {
                return Ok(local_src);
            }
        }
        // 2. Transparent playback cache: reuse cached file offline when quality meets preference.
        let cached_hit = self.stream_cache.lookup(&track.uid, quality_pref);
        if let Some((ref cached_path, cached_quality)) = cached_hit {
            if cached_quality.rank() >= quality_pref.rank() {
                let opt = QualityOption::from_coarse(cached_quality);
                return Ok(PlayableSource {
                    uri: cached_path.to_string_lossy().to_string(),
                    is_local: true,
                    headers: std::collections::HashMap::new(),
                    quality: cached_quality,
                    quality_id: Some(opt.id),
                    quality_label: Some(opt.label),
                    mime_hint: None,
                    expires_at_ms: None,
                    resolved_plugin_id: Some("stream_cache".to_string()),
                    fallback_used: false,
                });
            }
        }
        // 3. Online resolution; fall back to lower-tier cached copy if offline.
        match self
            .resolver
            .resolve_playable(
                track,
                quality_pref,
                settings.fallback_policy,
                settings.prefer_local_playback,
            )
            .await
        {
            Ok(source) => {
                if !source.is_local {
                    let cache_mgr = self.stream_cache.clone();
                    let client = self.runtime.http_client().clone();
                    let uid = track.uid.clone();
                    let src_clone = source.clone();
                    let mode = settings.stream_cache_limit_mode;
                    let max_bytes = settings.stream_cache_max_bytes;
                    let max_tracks = settings.stream_cache_max_tracks;
                    tokio::spawn(async move {
                        // 公网流延后 2s 再启动静默缓存，优先把全部带宽让给播放器首帧缓冲（本地回环测试免延迟）
                        if !src_clone.uri.starts_with("http://127.0.0.1")
                            && !src_clone.uri.starts_with("http://localhost")
                        {
                            tokio::time::sleep(std::time::Duration::from_millis(2000)).await;
                        }
                        cache_mgr
                            .cache_remote_source(client, uid, src_clone, mode, max_bytes, max_tracks)
                            .await;
                    });
                }
                Ok(source)
            }
            Err(err) => {
                if let Some((cached_path, cached_quality)) = cached_hit {
                    let opt = QualityOption::from_coarse(cached_quality);
                    return Ok(PlayableSource {
                        uri: cached_path.to_string_lossy().to_string(),
                        is_local: true,
                        headers: std::collections::HashMap::new(),
                        quality: cached_quality,
                        quality_id: Some(opt.id),
                        quality_label: Some(opt.label),
                        mime_hint: None,
                        expires_at_ms: None,
                        resolved_plugin_id: Some("stream_cache".to_string()),
                        fallback_used: false,
                    });
                }
                Err(err)
            }
        }
    }

    /// Strict single-platform resolution used when the user manually turns off
    ///「自动换源」and locks playback onto a chosen matched source.
    pub async fn resolve_playable_for_source(
        &self,
        track: &Track,
        quality_pref: AudioQuality,
    ) -> Result<PlayableSource, WhaleError> {
        let settings = self.db.get_settings()?;
        self.resolver
            .resolve_playable_with_options(
                track,
                quality_pref,
                settings.fallback_policy,
                false,
                false,
            )
            .await
    }

    /// Returns deduplicated fine-grained audio quality tiers supported by currently enabled sources
    /// for `track`'s platform, sorted from highest to lowest.
    pub async fn get_available_qualities(
        &self,
        track: &Track,
    ) -> Result<Vec<QualityOption>, WhaleError> {
        self.resolver.get_available_qualities(track).await
    }

    /// Resolves `track` at an explicit fine-grained `quality_id` (e.g. `Some("flac24bit")`),
    /// or automatically starts from the highest supported quality (`None`) with seamless fallback.
    pub async fn resolve_playable_by_quality_id(
        &self,
        track: &Track,
        quality_id: Option<&str>,
        allow_cross_source: bool,
    ) -> Result<PlayableSource, WhaleError> {
        let settings = self.db.get_settings()?;
        let normalized_id = quality_id
            .map(str::trim)
            .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("auto"));
        let is_auto = normalized_id.is_none();
        // 常规播放会传入设置中的 4 档粗粒度默认音质（low/standard/high/super），此时同样允许直接命中本地已下载文件与播放缓存，
        // 仅在用户单曲手动指定超高清细分档位（如 flac24bit / master / hires）且本地不足时才跳过本地强制在线拉取。
        let is_coarse_pref = normalized_id
            .map(|id| {
                matches!(
                    id.to_ascii_lowercase().as_str(),
                    "low" | "standard" | "high" | "super"
                )
            })
            .unwrap_or(true);

        let target_coarse = normalized_id
            .and_then(QualityOption::from_raw_id)
            .map(|o| o.tier)
            .unwrap_or_else(|| AudioQuality::Super);

        if (is_auto || is_coarse_pref) && allow_cross_source && settings.prefer_local_playback {
            if let Some(local_src) = self.resolver.check_local_source(
                track,
                target_coarse,
                settings.fallback_policy,
            )? {
                if is_auto || local_src.quality.rank() >= target_coarse.rank() {
                    return Ok(local_src);
                }
            }
        }

        let cached_hit = if allow_cross_source {
            self.stream_cache.lookup(&track.uid, target_coarse)
        } else {
            None
        };
        if (is_auto || is_coarse_pref) && allow_cross_source {
            if let Some((ref cached_path, cached_quality)) = cached_hit {
                let cache_satisfies = if is_auto {
                    let max_avail = self
                        .resolver
                        .get_available_qualities(track)
                        .await
                        .ok()
                        .and_then(|list| list.first().map(|o| o.tier))
                        .unwrap_or(AudioQuality::High);
                    cached_quality.rank() >= max_avail.rank()
                } else {
                    cached_quality.rank() >= target_coarse.rank()
                };
                if cache_satisfies {
                    let opt = QualityOption::from_coarse(cached_quality);
                    return Ok(PlayableSource {
                        uri: cached_path.to_string_lossy().to_string(),
                        is_local: true,
                        headers: std::collections::HashMap::new(),
                        quality: cached_quality,
                        quality_id: Some(opt.id),
                        quality_label: Some(opt.label),
                        mime_hint: None,
                        expires_at_ms: None,
                        resolved_plugin_id: Some("stream_cache".to_string()),
                        fallback_used: false,
                    });
                }
            }
        }

        match self
            .resolver
            .resolve_playable_by_quality_id(
                track,
                normalized_id,
                settings.fallback_policy,
                settings.prefer_local_playback && is_auto && allow_cross_source,
                allow_cross_source,
            )
            .await
        {
            Ok(source) => {
                if !source.is_local {
                    let cache_mgr = self.stream_cache.clone();
                    let client = self.runtime.http_client().clone();
                    let uid = track.uid.clone();
                    let src_clone = source.clone();
                    let mode = settings.stream_cache_limit_mode;
                    let max_bytes = settings.stream_cache_max_bytes;
                    let max_tracks = settings.stream_cache_max_tracks;
                    tokio::spawn(async move {
                        // 公网流延后 2s 再启动静默缓存，优先把全部带宽让给播放器首帧缓冲（本地回环测试免延迟）
                        if !src_clone.uri.starts_with("http://127.0.0.1")
                            && !src_clone.uri.starts_with("http://localhost")
                        {
                            tokio::time::sleep(std::time::Duration::from_millis(2000)).await;
                        }
                        cache_mgr
                            .cache_remote_source(client, uid, src_clone, mode, max_bytes, max_tracks)
                            .await;
                    });
                }
                Ok(source)
            }
            Err(err) => {
                if is_auto || is_coarse_pref {
                    if let Some((cached_path, cached_quality)) = cached_hit {
                        let opt = QualityOption::from_coarse(cached_quality);
                        return Ok(PlayableSource {
                            uri: cached_path.to_string_lossy().to_string(),
                            is_local: true,
                            headers: std::collections::HashMap::new(),
                            quality: cached_quality,
                            quality_id: Some(opt.id),
                            quality_label: Some(opt.label),
                            mime_hint: None,
                            expires_at_ms: None,
                            resolved_plugin_id: Some("stream_cache".to_string()),
                            fallback_used: false,
                        });
                    }
                }
                Err(err)
            }
        }
    }

    /// Returns only enabled platforms that actually carry a matching copy of `track`.
    pub async fn find_track_sources(
        &self,
        track: &Track,
    ) -> Result<Vec<TrackSourceOption>, WhaleError> {
        self.resolver.find_track_sources(track).await
    }

    /// Marks `(track_uid, plugin_id)` as temporarily failing so subsequent playback
    /// retries immediately skip the faulty source and try the next candidate.
    pub fn report_playback_failure(&self, track_uid: &str, plugin_id: &str) {
        self.resolver.report_playback_failure(track_uid, plugin_id);
    }

    pub async fn get_lyric(&self, track: &Track) -> Result<LyricData, WhaleError> {
        let pid = canonical_platform_id(&track.plugin_id);
        if is_builtin_platform(pid) {
            let cookie = self.get_builtin_platform_cookie(pid);
            if let Ok((raw_lrc, translation)) =
                self.platforms.get_lyric(pid, track, cookie.as_deref()).await
            {
                if raw_lrc
                    .as_deref()
                    .map(|s| !s.trim().is_empty())
                    .unwrap_or(false)
                {
                    return Ok(merge_bilingual_lyrics(
                        raw_lrc.as_deref(),
                        translation.as_deref(),
                    ));
                }
            }
        }

        // Fall back to any enabled LX source declaring `lyric` capability for `pid`.
        if let Ok(enabled) = self.db.list_stored_plugins(true) {
            #[derive(Deserialize, Default)]
            #[serde(rename_all = "camelCase")]
            struct MetaCap {
                #[serde(default)]
                lx_sources: HashMap<String, LxPlatformCapability>,
            }
            for plugin in enabled {
                if is_builtin_platform(&plugin.id) {
                    continue;
                }
                let meta: MetaCap = serde_json::from_str(&plugin.meta_json).unwrap_or_default();
                let supports_lyric = meta
                    .lx_sources
                    .get(pid)
                    .map(|c| c.actions.iter().any(|a| a == "lyric"))
                    .unwrap_or(false);
                if !supports_lyric {
                    continue;
                }
                let music_info = build_lx_music_item(track);
                if let Ok(val) = self
                    .runtime
                    .invoke_lx_request(
                        &plugin.code,
                        pid,
                        "lyric",
                        serde_json::json!({ "musicInfo": music_info }),
                    )
                    .await
                {
                    if let Some(s) = val.as_str() {
                        if !s.trim().is_empty() {
                            return Ok(merge_bilingual_lyrics(Some(s), None));
                        }
                    } else if let Some(obj) = val.as_object() {
                        let raw = obj
                            .get("lyric")
                            .or_else(|| obj.get("lrc"))
                            .or_else(|| obj.get("rawLrc"))
                            .and_then(|v| v.as_str());
                        let trans = obj
                            .get("tlyric")
                            .or_else(|| obj.get("translation"))
                            .and_then(|v| v.as_str());
                        if raw.map(|s| !s.trim().is_empty()).unwrap_or(false) {
                            return Ok(merge_bilingual_lyrics(raw, trans));
                        }
                    }
                }
            }
        }

        Ok(merge_bilingual_lyrics(None, None))
    }

    // --- Library, Playlists, Favorites, Local Scanner ---

    pub fn toggle_favorite(&self, track: &Track) -> Result<bool, WhaleError> {
        self.db.toggle_favorite(track)
    }

    pub fn add_favorites_batch(&self, tracks: &[Track]) -> Result<usize, WhaleError> {
        self.db.add_favorites_batch(tracks)
    }

    pub fn remove_favorites_batch(&self, track_uids: &[String]) -> Result<usize, WhaleError> {
        self.db.remove_favorites_batch(track_uids)
    }

    pub fn list_favorites(&self) -> Result<Vec<Track>, WhaleError> {
        self.db.list_favorites()
    }

    pub fn record_play_history(&self, track: &Track) -> Result<(), WhaleError> {
        self.db.record_play_history(track)
    }

    pub fn list_play_history(&self, limit: usize) -> Result<Vec<Track>, WhaleError> {
        self.db.list_play_history(limit)
    }

    pub fn create_playlist(&self, name: &str) -> Result<Playlist, WhaleError> {
        if name.trim().is_empty() {
            return Err(WhaleError::InvalidArgument("歌单名称不能为空".to_string()));
        }
        self.db
            .create_playlist(&Uuid::new_v4().to_string(), name.trim(), None, None)
    }

    pub fn list_playlists(&self) -> Result<Vec<Playlist>, WhaleError> {
        self.db.list_playlists()
    }

    pub fn add_tracks_to_playlist(
        &self,
        playlist_id: &str,
        tracks: &[Track],
    ) -> Result<(), WhaleError> {
        self.db.add_tracks_to_playlist(playlist_id, tracks)
    }

    pub fn get_playlist_tracks(&self, playlist_id: &str) -> Result<Vec<Track>, WhaleError> {
        self.db.get_playlist_tracks(playlist_id)
    }

    pub fn remove_tracks_from_playlist(
        &self,
        playlist_id: &str,
        track_uids: &[String],
    ) -> Result<usize, WhaleError> {
        self.db.remove_tracks_from_playlist(playlist_id, track_uids)
    }

    pub fn delete_playlist(&self, playlist_id: &str) -> Result<(), WhaleError> {
        self.db.soft_delete_playlist(playlist_id)
    }

    pub fn get_track(&self, track_uid: &str) -> Result<Option<Track>, WhaleError> {
        self.db.get_track(track_uid)
    }

    pub fn scan_local_directory(&self, dir_path: &str) -> Result<Vec<LocalTrack>, WhaleError> {
        scanner::scan_directory(&self.db, dir_path, &self.event_tx)
    }

    pub fn list_local_tracks(&self) -> Result<Vec<LocalTrack>, WhaleError> {
        self.db.list_local_tracks()
    }

    /// 从本地曲库移除指定路径的记录；当 `delete_file` 为 true 时同步删除磁盘文件（忽略不存在或只读失败）。
    pub fn remove_local_track(&self, file_path: &str, delete_file: bool) -> Result<(), WhaleError> {
        self.db.delete_local_track_by_path(file_path)?;
        if delete_file && !file_path.trim().is_empty() {
            let _ = std::fs::remove_file(file_path);
        }
        Ok(())
    }

    // --- Downloads & Stream Cache ---

    pub async fn enqueue_download(
        &self,
        tracks: Vec<Track>,
        quality: AudioQuality,
        target_dir: Option<String>,
    ) -> Result<Vec<DownloadTask>, WhaleError> {
        self.downloader
            .enqueue_downloads(tracks, quality, target_dir)
            .await
    }

    pub async fn pause_download(&self, task_id: &str) -> Result<(), WhaleError> {
        self.downloader.pause_download(task_id).await
    }

    pub async fn resume_download(&self, task_id: &str) -> Result<(), WhaleError> {
        self.downloader.resume_download(task_id).await
    }

    pub async fn cancel_download(&self, task_id: &str) -> Result<(), WhaleError> {
        self.downloader.cancel_download(task_id).await
    }

    pub async fn delete_download_task(
        &self,
        task_id: &str,
        delete_file: bool,
    ) -> Result<(), WhaleError> {
        self.downloader
            .delete_download_task(task_id, delete_file)
            .await
    }

    pub fn list_downloads(&self) -> Result<Vec<DownloadTask>, WhaleError> {
        self.db.list_download_tasks()
    }

    pub fn stream_cache_size_bytes(&self) -> u64 {
        self.stream_cache.current_size_bytes()
    }

    pub fn stream_cache_track_count(&self) -> usize {
        self.stream_cache.current_track_count()
    }

    pub fn clear_stream_cache(&self) -> Result<(), WhaleError> {
        self.stream_cache.clear()
    }

    // --- Settings ---

    pub fn get_settings(&self) -> Result<AppSettings, WhaleError> {
        self.db.get_settings()
    }

    pub fn save_settings(&self, settings: &AppSettings) -> Result<(), WhaleError> {
        self.db.save_settings(settings)?;
        // Enforce updated cache cap immediately when user lowers max cache size or track count.
        let _ = self.stream_cache.enforce_limits(
            settings.stream_cache_limit_mode,
            settings.stream_cache_max_bytes,
            settings.stream_cache_max_tracks,
        );
        Ok(())
    }

    // --- LAN P2P Sync & Offline Backups ---

    pub async fn start_lan_sync_host(&self) -> Result<LanSyncHostInfo, WhaleError> {
        self.sync.start_lan_sync_host().await
    }

    pub async fn stop_lan_sync_host(&self) -> Result<(), WhaleError> {
        self.sync.stop_lan_sync_host().await
    }

    pub async fn sync_with_lan_peer(&self, pairing_payload: &str) -> Result<LanSyncResult, WhaleError> {
        self.sync.sync_with_lan_peer(pairing_payload).await
    }

    pub fn export_backup(
        &self,
        path: &str,
        passphrase: Option<&str>,
    ) -> Result<BackupSummary, WhaleError> {
        self.sync.export_backup(path, passphrase)
    }

    pub fn import_backup(
        &self,
        path: &str,
        passphrase: Option<&str>,
    ) -> Result<BackupSummary, WhaleError> {
        self.sync.import_backup(path, passphrase)
    }
}

fn normalize_plugin_id(platform: &str) -> String {
    let clean: String = platform
        .trim()
        .to_ascii_lowercase()
        .chars()
        .map(|c| if c.is_alphanumeric() { c } else { '_' })
        .collect();
    if clean.trim_matches('_').is_empty() {
        format!("lx_{}", &Uuid::new_v4().to_string()[..8])
    } else {
        clean
    }
}

fn looks_like_json_manifest(text: &str) -> bool {
    let trimmed = text.trim_start_matches('\u{feff}').trim();
    if trimmed.starts_with('{') {
        if let Ok(val) = serde_json::from_str::<serde_json::Value>(trimmed) {
            return val.get("plugins").and_then(|v| v.as_array()).is_some();
        }
    }
    if trimmed.starts_with('[') {
        if let Ok(val) = serde_json::from_str::<serde_json::Value>(trimmed) {
            return val.as_array().is_some();
        }
    }
    false
}

/// Normalizes a title for cross-source dedup.
fn normalize_dedup_text(input: &str) -> String {
    let mut out = String::new();
    let mut depth = 0u32;
    for ch in input.chars() {
        match ch {
            '(' | '（' | '[' | '【' | '{' => depth += 1,
            ')' | '）' | ']' | '】' | '}' => depth = depth.saturating_sub(1),
            _ if depth > 0 => {}
            _ => {
                if ch.is_alphanumeric() {
                    out.extend(ch.to_lowercase());
                }
            }
        }
    }
    out
}

/// Dedupes on the primary artist only.
fn normalize_dedup_artist(artist: &str) -> String {
    let primary = artist
        .split(|c| matches!(c, '/' | '&' | ',' | '，' | '、' | ';' | '；' | '+'))
        .next()
        .unwrap_or(artist)
        .trim();
    let lowered = primary.to_lowercase();
    let head = match lowered.find("feat.") {
        Some(idx) => &primary[..idx],
        None => primary,
    };
    normalize_dedup_text(head)
}

fn dedup_track_key(track: &Track) -> String {
    let title = normalize_dedup_text(&track.title);
    let artist = normalize_dedup_artist(&track.artist);
    if title.is_empty() && artist.is_empty() {
        return track.uid.clone();
    }
    format!("{title}|{artist}")
}

/// Deduplicates buckets either by placing bucket 0 first (`preferred_first = true`)
/// so a user-selected priority platform wins dedup and leads the list, or by
/// round-robin interleaving across all sources (`preferred_first = false`).
fn merge_dedup_sorted<T, F>(buckets: &[Vec<T>], key: F, preferred_first: bool) -> Vec<T>
where
    T: Clone,
    F: Fn(&T) -> String,
{
    let mut merged: Vec<T> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();

    let remaining = if preferred_first && !buckets.is_empty() {
        for item in &buckets[0] {
            let item_key = key(item);
            if item_key.is_empty() || seen.insert(item_key) {
                merged.push(item.clone());
            }
        }
        &buckets[1..]
    } else {
        buckets
    };

    let mut round = 0usize;
    loop {
        let mut progressed = false;
        for bucket in remaining {
            if let Some(item) = bucket.get(round) {
                progressed = true;
                let item_key = key(item);
                if item_key.is_empty() || seen.insert(item_key) {
                    merged.push(item.clone());
                }
            }
        }
        if !progressed {
            break;
        }
        round += 1;
    }
    merged
}

/// 使用 Efraimidis-Spirakis 算法进行按排名衰减加权的无放回抽样：
/// - 靠前热榜条目权重显著高于尾部（weight 随 rank 幂律衰减）；
/// - 同名条目跨平台/跨榜单重复出现时累加权重，自然强化全网高热歌曲的入选概率；
/// - 每次刷新生成独立随机 key（u^(1/weight)），确保不重样且兼具新鲜度。
fn weighted_sample_dedup<T, F>(
    buckets: &[Vec<T>],
    key: F,
    limit: usize,
    rank_decay: f64,
) -> Vec<T>
where
    T: Clone,
    F: Fn(&T) -> String,
{
    let mut candidates: Vec<(T, f64)> = Vec::new();
    let mut index_by_key: HashMap<String, usize> = HashMap::new();

    for bucket in buckets {
        for (rank, item) in bucket.iter().enumerate() {
            let item_key = key(item);
            let weight = 1.0 / ((rank as f64) + 4.0).powf(rank_decay);
            if item_key.is_empty() {
                candidates.push((item.clone(), weight));
            } else if let Some(&idx) = index_by_key.get(&item_key) {
                candidates[idx].1 += weight;
            } else {
                let idx = candidates.len();
                index_by_key.insert(item_key, idx);
                candidates.push((item.clone(), weight));
            }
        }
    }

    if candidates.is_empty() {
        return Vec::new();
    }

    let mut rng = rand::thread_rng();
    let mut scored: Vec<(f64, T)> = candidates
        .into_iter()
        .map(|(item, weight)| {
            let u: f64 = rng.gen::<f64>().clamp(1e-9, 1.0 - 1e-9);
            let score = u.powf(1.0 / weight.max(1e-6));
            (score, item)
        })
        .collect();
    scored.sort_by(|a, b| b.0.total_cmp(&a.0));
    scored.into_iter().take(limit).map(|(_, item)| item).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dummy_track(uid: &str, title: &str, artist: &str) -> Track {
        Track {
            uid: uid.to_string(),
            plugin_id: "tx".to_string(),
            raw_id: uid.to_string(),
            title: title.to_string(),
            artist: artist.to_string(),
            album: None,
            artwork_url: None,
            duration_sec: None,
            extra_json: "{}".to_string(),
        }
    }

    #[test]
    fn weighted_sample_dedup_combines_duplicates_and_respects_limit() {
        let b1 = vec![
            dummy_track("1", "晴天", "周杰伦"),
            dummy_track("2", "七里香", "周杰伦"),
            dummy_track("3", "夜曲", "周杰伦"),
        ];
        let b2 = vec![
            dummy_track("4", "晴天 (Live)", "周杰伦"),
            dummy_track("5", "稻香", "周杰伦"),
        ];
        let sampled = weighted_sample_dedup(&[b1, b2], dedup_track_key, 3, 0.85);
        assert_eq!(sampled.len(), 3);
        let keys: HashSet<String> = sampled.iter().map(dedup_track_key).collect();
        assert_eq!(keys.len(), 3);
    }

    #[test]
    fn weighted_sample_dedup_favors_top_ranks_over_tail() {
        let mut bucket = Vec::new();
        for i in 0..50 {
            bucket.push(dummy_track(&format!("id_{i}"), &format!("Song {i}"), "Artist"));
        }
        let mut head_hits = 0usize;
        let mut tail_hits = 0usize;
        for _ in 0..200 {
            let pick = weighted_sample_dedup(&[bucket.clone()], dedup_track_key, 5, 0.85);
            for t in pick {
                if t.uid == "id_0" {
                    head_hits += 1;
                } else if t.uid == "id_49" {
                    tail_hits += 1;
                }
            }
        }
        assert!(head_hits > tail_hits * 2, "head_hits={head_hits} vs tail_hits={tail_hits}");
    }
}
