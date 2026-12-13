use crate::downloader::{DownloadManager, StreamCacheManager};
use crate::error::WhaleError;
use crate::logging::RedactingLogBuffer;
use crate::lyrics::merge_bilingual_lyrics;
use crate::models::{
    AlbumItem, AppSettings, ArtistItem, AudioQuality, BackupSummary, CloudPlaylistSyncResult,
    DownloadTask, HomeFeed, LanSyncHostInfo, LanSyncResult, LocalTrack, LyricData, MusicSheet,
    PlatformAccountInfo, PlatformLoginConfig, PlatformSourceScores, PlayableSource, Playlist,
    PluginDebugResult, PluginLogEntry, PluginMeta, QualityOption, RecommendTag, SearchResult,
    SearchType, TopListGroup, Track, TrackSourceOption, VerifyPlatformCookieResult, WhaleEvent,
};
use crate::platforms::{canonical_platform_id, is_builtin_platform, PlatformRegistry};
use crate::resolver::{build_lx_music_item, max_allowed_tier_for_request, PlayableResolver};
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
    /// Whether the built-in platforms (`wy`, `tx`, `kg`) are registered on start-up.
    pub register_builtins: bool,
    /// Whether the 17 bundled `pdone/lx-music-source` scripts are registered on start-up.
    pub register_builtin_lx_sources: bool,
    /// Optional 32-byte hex key used to encrypt sensitive plugin `user_vars_json` (e.g. cookies) at rest.
    pub secret_key_hex: Option<String>,
    /// Whether to run lightweight HTTP Range preflight checks on resolved remote URLs before returning to player.
    pub preflight_remote_urls: bool,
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
            preflight_remote_urls: true,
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

        let preflight_remote = config.preflight_remote_urls && custom_platforms.is_none();
        let platforms =
            custom_platforms.unwrap_or_else(|| PlatformRegistry::new(runtime.http_client().clone()));
        let settings = db.get_settings().unwrap_or_default();
        let search_cache = SearchCache::new();
        let resolver = PlayableResolver::with_options(
            db.clone(),
            runtime.clone(),
            platforms.clone(),
            logs.clone(),
            search_cache.clone(),
            preflight_remote,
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
        let mut lx_meta = self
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

        // 平台徽标和可解析能力使用同一份过滤结果。
        lx_meta.sources.retain(|id, cap| is_builtin_platform(id) && cap.source_type != "local");
        let mut supported_platforms: Vec<String> = lx_meta
            .sources
            .keys()
            .cloned()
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
        self.invalidate_source_routes();
        Ok(Database::to_plugin_meta(stored))
    }

    pub fn list_plugins(&self) -> Result<Vec<PluginMeta>, WhaleError> {
        let mut plugins = self.db.list_plugins_meta()?;
        // 历史脚本元数据也可能包含已经下线的平台。
        for plugin in &mut plugins {
            plugin.lx_supported_platforms.retain(|id| is_builtin_platform(id));
        }
        Ok(plugins)
    }

    // 配置变化后旧直链及尚在等待的缓存任务均失效，保留已经落盘的离线文件。
    fn invalidate_source_routes(&self) {
        self.stream_cache.cancel_in_flight_downloads();
        self.resolver.clear_direct_urls();
    }

    pub fn set_plugin_enabled(&self, plugin_id: &str, enabled: bool) -> Result<(), WhaleError> {
        let id = canonical_platform_id(plugin_id);
        self.db.set_plugin_enabled(id, enabled)?;
        self.invalidate_source_routes();
        Ok(())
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
        self.db.reorder_lx_sources(&ordered_ids)?;
        self.invalidate_source_routes();
        Ok(())
    }

    pub fn remove_plugin(&self, plugin_id: &str) -> Result<(), WhaleError> {
        let id = canonical_platform_id(plugin_id);
        self.db.soft_delete_plugin(id)?;
        self.invalidate_source_routes();
        Ok(())
    }

    /// Restores built-in platforms (`wy` / `tx` / `kg`) the user has deleted.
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
        existing: StoredPlugin,
    ) -> Option<(String, StoredPlugin)> {
        // 镜像返回的网页或不可执行脚本也算失败，继续尝试下一镜像。
        for url in crate::builtin_lx::builtin_lx_update_urls(&slug) {
            let Ok(code) = self.fetch_url_text(&url).await else {
                continue;
            };
            if looks_like_json_manifest(&code) || !code.contains("lx") {
                continue;
            }
            let Ok(mut lx_meta) = self.runtime.inspect_lx_source(&code).await else {
                continue;
            };
            lx_meta
                .sources
                .retain(|id, cap| is_builtin_platform(id) && cap.source_type != "local");
            if lx_meta.sources.is_empty() {
                continue;
            }
            let mut updated = existing;
            if !lx_meta.version.trim().is_empty() {
                updated.version = lx_meta.version.trim().to_string();
            }
            let mut metadata: serde_json::Value = serde_json::from_str(&updated.meta_json).ok()?;
            let obj = metadata.as_object_mut()?;
            let mut platforms: Vec<_> = lx_meta.sources.keys().collect();
            platforms.sort();
            obj.insert("version".into(), serde_json::json!(updated.version));
            obj.insert("srcUrl".into(), serde_json::json!(url));
            obj.insert("lxSupportedPlatforms".into(), serde_json::json!(platforms));
            obj.insert("lxSources".into(), serde_json::json!(lx_meta.sources));
            obj.insert("lxQualitiesInspected".into(), serde_json::json!(true));
            updated.meta_json = metadata.to_string();
            updated.src_url = Some(url);
            updated.updated_at = Utc::now().timestamp_millis();
            let previous_code = std::mem::replace(&mut updated.code, code);
            return Some((previous_code, updated));
        }
        None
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

        let results: Vec<_> = futures::stream::iter(active_defs)
            .map(|(slug, existing)| self.fetch_builtin_lx_update(slug, existing))
            .buffer_unordered(4)
            .collect()
            .await;
        self.apply_lx_updates(results)
    }

    /// 有可用响应但脚本未变化时返回零，所有镜像都失败时向端侧返回错误。
    fn apply_lx_updates(&self, results: Vec<Option<(String, StoredPlugin)>>) -> Result<usize, WhaleError> {
        let mut updated = 0usize;
        if results.iter().all(Option::is_none) {
            return Err(WhaleError::PluginError("全部内置音源更新失败，请稍后重试".into()));
        }
        for (previous_code, record) in results.into_iter().flatten() {
            if self.db.update_lx_script(&previous_code, &record)? {
                self.invalidate_source_routes();
                updated += 1;
            }
        }
        Ok(updated)
    }

    // --- Built-in Platform Account & Cloud Playlist Sync ---

    /// Returns the shared web-login configuration (entry URLs, cookie capture rules,
    /// auto-click helper script, and hints) for the requested platform or plugin.
    pub fn get_platform_login_config(&self, plugin_id: &str) -> PlatformLoginConfig {
        let pid = canonical_platform_id(plugin_id);
        let plugin = self.db.get_plugin(pid).ok().flatten();
        let name = plugin.as_ref().map(|p| p.name.as_str());
        let src_url = plugin.as_ref().and_then(|p| p.src_url.as_deref());
        crate::platform_login::login_config_for(pid, name, src_url)
    }

    /// Evaluates whether a captured WebView `Cookie` header satisfies the platform's
    /// required credential keys.
    pub fn is_platform_cookie_authenticated(&self, plugin_id: &str, cookie_header: &str) -> bool {
        crate::platform_login::is_cookie_authenticated(plugin_id, cookie_header)
    }

    /// 校验期间只把候选凭据传给本次请求，避免其它任务读到临时账号。
    pub async fn verify_and_save_platform_cookie(
        &self,
        plugin_id: &str,
        cookie: &str,
        force: bool,
    ) -> Result<VerifyPlatformCookieResult, WhaleError> {
        let pid = canonical_platform_id(plugin_id);
        let trimmed = cookie.trim();
        if trimmed.is_empty() {
            return Ok(VerifyPlatformCookieResult {
                verified: false,
                can_force: false,
                account: PlatformAccountInfo {
                    platform_id: pid.to_string(),
                    ..Default::default()
                },
                message: "请先粘贴完整 Cookie 字符串再验证".to_string(),
            });
        }

        let prev_vars = self
            .db
            .get_plugin(pid)?
            .map(|p| p.user_vars)
            .unwrap_or_default();
        self.logs.register_secrets([trimmed.to_string()]);
        let save = || {
            let mut vars = self.db.get_plugin(pid)?.ok_or_else(|| {
                WhaleError::PluginError("平台已移除".to_string())
            })?.user_vars;
            if vars.get("cookie") != prev_vars.get("cookie") {
                return Err(WhaleError::InvalidArgument("账号已变更，请重新登录".to_string()));
            }
            vars.insert("cookie".to_string(), trimmed.to_string());
            self.set_plugin_user_vars(pid, vars)
        };

        if force {
            save()?;
            // 兼容客户端用 verified 判断保存成功，实际登录状态仍需刷新。
            let account = PlatformAccountInfo {
                platform_id: pid.to_string(),
                ..Default::default()
            };
            return Ok(VerifyPlatformCookieResult {
                verified: true,
                can_force: false,
                account,
                message: "已保存 Cookie".to_string(),
            });
        }

        // 与 get_platform_account_info 共用暂停酷狗登录的限制。
        let candidate = if pid == "kg" {
            self.get_platform_account_info(pid).await
        } else {
            self.platforms.get_account_info(pid, Some(trimmed)).await
        };
        match candidate {
            Ok(account) if account.logged_in => {
                save()?;
                let message = match account
                    .nickname
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    Some(nick) => format!("验证成功：已登录「{nick}」"),
                    None => "验证成功：登录状态有效".to_string(),
                };
                Ok(VerifyPlatformCookieResult {
                    verified: true,
                    can_force: false,
                    account,
                    message,
                })
            }
            Ok(account) => {
                Ok(VerifyPlatformCookieResult {
                    verified: false,
                    can_force: true,
                    account,
                    message: "未检测到有效登录态，请检查 Cookie 或改用网页登录".to_string(),
                })
            }
            Err(err) => {
                Ok(VerifyPlatformCookieResult {
                    verified: false,
                    can_force: true,
                    account: PlatformAccountInfo {
                        platform_id: pid.to_string(),
                        ..Default::default()
                    },
                    message: format!("校验失败（{err}），可重试或点击「仍要保存」"),
                })
            }
        }
    }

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
                failed_sources += 1;
                self.logs
                    .push("search", "warn", &format!("aggregate search: {err}"));
                continue;
            }
            if let Some(bucket) = buckets.get_mut(index) {
                *bucket = result;
            }
        }

        // 全部失败不能当作空页。部分失败时通过 sources_failed 提供本页重试，
        // is_end 继续只表示成功平台是否还有下一页，避免永久失败导致无限翻页。
        if failed_sources as usize == plugin_count {
            return Err(WhaleError::NetworkError("所有平台搜索失败，请重试".into()));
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

        let mut failed_platforms = 0;
        while let Some((index, pid, tracks, sheets, error)) = stream.next().await {
            if let Some(err) = error {
                failed_platforms += 1;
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

        // 榜单和歌单分别请求，全部平台报错且对应候选池为空时保留客户端旧页。
        if failed_platforms == platform_count
            && (track_buckets.iter().all(Vec::is_empty)
                || (sheet_limit > 1 && sheet_buckets.iter().all(Vec::is_empty)))
        {
            return Err(WhaleError::NetworkError("平台推荐加载失败，请重试".into()));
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
        self.resolve_playback(track, Some(quality_pref.as_str()), true, true).await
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
        self.resolve_playback(track, quality_id, allow_cross_source, false).await
    }

    /// 旧粗档接口保留本地优先语义，桌面常规播放先尝试达到目标档位再回退。
    async fn resolve_playback(
        &self,
        track: &Track,
        quality_id: Option<&str>,
        allow_cross_source: bool,
        legacy_local_first: bool,
    ) -> Result<PlayableSource, WhaleError> {
        let settings = self.db.get_settings()?;
        // 切歌解析即刻中止上一首尚未完成的静默流缓存，防止大文件后台下载拖垮新歌首帧缓冲
        let cache_gen = self.stream_cache.cancel_in_flight_downloads();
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
        let max_cache_cap = max_allowed_tier_for_request(normalized_id);

        let allow_copies = is_coarse_pref && allow_cross_source;
        let mut offline = None;
        if allow_copies && settings.prefer_local_playback {
            if let Some(local) = self.resolver.check_local_source(track, target_coarse)? {
                if is_auto
                    || local.quality.rank() >= target_coarse.rank()
                    || (legacy_local_first
                        && settings.fallback_policy
                            == crate::models::FallbackPolicy::SameSourceQualityFirst)
                {
                    return Ok(local);
                }
                offline = Some(local);
            }
        }
        // 低档下载与缓存均可离线兜底。已上报坏副本时，即使文件删除失败也跳过。
        if allow_copies && !self.resolver.is_track_source_failed(&track.uid, "stream_cache") {
            if let Some((path, quality)) =
                self.stream_cache
                    .lookup_matching(&track.uid, target_coarse, max_cache_cap, Some(track))
            {
                let opt = QualityOption::from_coarse(quality);
                let cached = PlayableSource {
                    uri: path.to_string_lossy().into_owned(),
                    is_local: true,
                    headers: HashMap::new(),
                    quality,
                    quality_id: Some(opt.id),
                    quality_label: Some(opt.label),
                    mime_hint: None,
                    expires_at_ms: None,
                    resolved_plugin_id: Some("stream_cache".into()),
                    fallback_used: false,
                };
                let required = if is_auto {
                    self.resolver
                        .get_available_qualities(track)
                        .await
                        .ok()
                        .and_then(|list| list.first().map(|opt| opt.tier))
                        .unwrap_or(AudioQuality::High)
                } else {
                    target_coarse
                };
                if quality.rank() >= required.rank() {
                    return Ok(cached);
                }
                if offline
                    .as_ref()
                    .is_none_or(|local| quality.rank() > local.quality.rank())
                {
                    offline = Some(cached);
                }
            }
        }

        match self
            .resolver
            .resolve_playable_by_quality_id(
                track,
                normalized_id,
                settings.fallback_policy,
                false,
                allow_cross_source,
            )
            .await
        {
            Ok(source) => {
                if !source.is_local {
                    let cache_mgr = self.stream_cache.clone();
                    let client = self.runtime.http_client().clone();
                    let expected = track.clone();
                    let src_clone = source.clone();
                    let mode = settings.stream_cache_limit_mode;
                    let max_bytes = settings.stream_cache_max_bytes;
                    let max_tracks = settings.stream_cache_max_tracks;
                    tokio::spawn(async move {
                        // 公网流延后 4s 再启动静默缓存，优先把全部带宽让给播放器首帧缓冲（本地回环测试免延迟）
                        if !src_clone.uri.starts_with("http://127.0.0.1")
                            && !src_clone.uri.starts_with("http://localhost")
                        {
                            tokio::time::sleep(std::time::Duration::from_millis(4000)).await;
                        }
                        cache_mgr
                            .cache_stream(
                                client, &expected.uid, Some(&expected), src_clone, mode, max_bytes, max_tracks, cache_gen,
                            )
                            .await;
                    });
                }
                Ok(source)
            }
            Err(err) => offline.ok_or(err),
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
    /// 若失败的是本地播放缓存 (`stream_cache`)，同步清理损坏缓存文件以触发在线重拉自愈。
    pub fn report_playback_failure(&self, track_uid: &str, plugin_id: &str) {
        self.resolver.report_playback_failure(track_uid, plugin_id);
        // 断网时旧的低档缓存仍可离线兜底。仅在缓存本身失败时删除该曲副本。
        if plugin_id.trim() == "stream_cache" {
            self.stream_cache.invalidate_track(track_uid);
        } else {
            self.stream_cache.cancel_in_flight_downloads();
        }
    }

    /// 校验当前播放音源返回音频的实际时长是否与原曲一致，并同步更新该音源在对应平台上的准确度评分；
    /// 若严重不符则同时失效可能正在写入的流缓存并拉黑本轮坏源，返回 `false` 驱动自动换源。
    pub fn report_source_duration_check(
        &self,
        track_uid: &str,
        platform_id: Option<&str>,
        plugin_id: &str,
        expected_duration_sec: f64,
        actual_duration_sec: f64,
    ) -> bool {
        let valid = self.resolver.report_source_duration_check(
            track_uid,
            platform_id,
            plugin_id,
            expected_duration_sec,
            actual_duration_sec,
        );
        if !valid {
            if matches!(plugin_id.trim(), "local" | "local_download" | "local_library") {
                self.stream_cache.cancel_in_flight_downloads();
            } else {
                self.stream_cache.invalidate_track(track_uid);
            }
        }
        valid
    }

    /// 按 3 个内置平台返回各 LX 音源的动态评分排行（按总分降序）。
    pub fn list_platform_source_scores(&self) -> Result<Vec<PlatformSourceScores>, WhaleError> {
        self.resolver.list_platform_source_scores()
    }

    /// 重置全部或指定平台的音源动态评分统计。
    pub fn reset_source_scores(&self, platform_id: Option<&str>) -> Result<(), WhaleError> {
        self.resolver.reset_source_scores(platform_id)
    }

    /// 删除指定曲目的全部本地流缓存文件。
    pub fn invalidate_track_stream_cache(&self, track_uid: &str) -> usize {
        self.resolver.forget_track_urls(track_uid);
        self.stream_cache.invalidate_track(track_uid)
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
        // 删除失败时保留索引，让用户恢复授权后重试。
        if delete_file && !file_path.trim().is_empty() {
            crate::downloader::remove_if_present(std::path::Path::new(file_path))?;
        }
        self.db.delete_local_track_by_path(file_path)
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
        // clear 在与最终落盘共用的锁内递增下载代次。
        self.resolver.clear_direct_urls();
        self.stream_cache.clear()
    }

    // --- Settings ---

    pub fn get_settings(&self) -> Result<AppSettings, WhaleError> {
        self.db.get_settings()
    }

    pub fn save_settings(&self, settings: &AppSettings) -> Result<(), WhaleError> {
        let previous = self.db.get_settings()?;
        self.db.save_settings(settings)?;
        self.downloader.set_concurrency(settings.max_concurrent_downloads);
        // 已安排的静默任务持有旧上限，变更时即刻作废，避免裁剪后回填。
        if previous.stream_cache_limit_mode != settings.stream_cache_limit_mode
            || previous.stream_cache_max_bytes != settings.stream_cache_max_bytes
            || previous.stream_cache_max_tracks != settings.stream_cache_max_tracks
        {
            self.stream_cache.cancel_in_flight_downloads();
        }
        self.stream_cache.enforce_limits(
            settings.stream_cache_limit_mode,
            settings.stream_cache_max_bytes,
            settings.stream_cache_max_tracks,
        )
    }

    // --- LAN P2P Sync & Offline Backups ---

    /// 新端读取会话进度和事务明细，旧端仍可使用原有摘要接口。
    pub fn lan_host_progress(&self) -> Option<crate::sync::LanProgress> {
        self.sync.lan_host_progress()
    }

    pub async fn sync_with_lan_peer_report(
        &self,
        pairing_payload: &str,
    ) -> Result<crate::storage::MergeReport, WhaleError> {
        self.sync.sync_with_lan_peer_report(pairing_payload).await
    }

    pub fn import_backup_report(
        &self,
        path: &str,
        passphrase: Option<&str>,
    ) -> Result<crate::storage::MergeReport, WhaleError> {
        Ok(self.sync.import_backup_report(path, passphrase)?.1)
    }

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

    #[tokio::test]
    async fn aggregate_failure_preserves_credentials_and_reports_unavailable_pages() {
        // 只启用指向本地模拟服务的网易云，空响应模拟平台不可用。
        let server = wiremock::MockServer::start().await;
        let dir = tempfile::tempdir().unwrap();
        let mut config = EngineConfig::with_data_dir(dir.path());
        config.register_builtin_lx_sources = false;
        let platforms = PlatformRegistry::with_endpoints(
            reqwest::Client::new(), server.uri(), server.uri(), server.uri(),
        );
        let engine = WhaleEngine::with_platforms(config, platforms).unwrap();
        engine.set_plugin_enabled("tx", false).unwrap();
        engine.set_plugin_enabled("kg", false).unwrap();
        engine.set_plugin_user_vars("wy", HashMap::from([
            ("cookie".into(), "MUSIC_U=old".into()),
            ("other".into(), "preserve".into()),
        ])).unwrap();
        let failed = engine.verify_and_save_platform_cookie("wy", "MUSIC_U=new", false).await.unwrap();
        assert!(!failed.verified && failed.can_force);
        assert_eq!(engine.get_builtin_platform_cookie("wy").as_deref(), Some("MUSIC_U=old"));
        assert!(engine.search_all("测试", 2, SearchType::Music).await.is_err());
        assert!(engine.aggregate_home_feed(30, 30).await.is_err());
        assert!(engine.aggregate_home_feed(120, 1).await.is_err());

        let forced = engine.verify_and_save_platform_cookie("wy", "MUSIC_U=new", true).await.unwrap();
        assert!(forced.verified && !forced.account.logged_in);
        let vars = engine.db.get_plugin("wy").unwrap().unwrap().user_vars;
        assert_eq!(vars["cookie"], "MUSIC_U=new");
        assert_eq!(vars["other"], "preserve");
    }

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

#[cfg(test)]
mod resolver_regression {
    use super::*;
    use crate::models::{DownloadState, FallbackPolicy};
    use crate::resolver::score_candidate;
    use tempfile::TempDir;
    use wiremock::matchers::path;
    use wiremock::{Mock, MockServer, ResponseTemplate};

    // 每个用例独占临时库。不注册线上服务，跨平台用例显式注入回环端点。
    fn isolated_config(dir: &TempDir) -> EngineConfig {
        let mut config = EngineConfig::with_data_dir(dir.path());
        config.register_builtin_lx_sources = false;
        config.register_builtins = false;
        config
    }

    fn song() -> Track {
        Track {
            uid: "wy:123".into(),
            plugin_id: "wy".into(),
            raw_id: "123".into(),
            title: "测试曲".into(),
            artist: "测试歌手".into(),
            album: None,
            duration_sec: Some(272.0),
            artwork_url: None,
            extra_json: "{}".into(),
        }
    }

    async fn install_lx(engine: &WhaleEngine, url: &str) -> String {
        let code = r#"/**
 * @name ResolverFixture
 * @version 1.0.0
 */
const { EVENT_NAMES, on, send } = globalThis.lx;
on(EVENT_NAMES.request, async ({ source }) => 'AUDIO_URL');
const music = { name: '样本', type: 'music', actions: ['musicUrl'], qualitys: ['320k'] };
send(EVENT_NAMES.inited, { sources: { wy: music, tx: music, kw: music } });"#;
        let meta = engine
            .install_plugin_from_code(&code.replace("AUDIO_URL", url), None)
            .await
            .unwrap();
        assert_eq!(meta.lx_supported_platforms, ["tx", "wy"]);
        meta.id
    }

    #[test]
    fn conflicting_versions_never_pass_the_match_threshold() {
        let original = song();
        for version in [
            "Live",
            "伴奏",
            "纯音乐",
            "现场",
            "粤语版",
            "钢琴版",
            "Remix",
            "试听",
        ] {
            let mut other = original.clone();
            other.title = format!("测试曲（{version}）");
            other.duration_sec = Some(273.0);
            assert_eq!(score_candidate(&original, &other), 0, "{version}");
            assert_eq!(score_candidate(&other, &original), 0, "{version}");
            assert!(score_candidate(&other, &other) >= 65);
        }
    }

    #[tokio::test]
    async fn scanned_copy_requires_identity_duration_and_quality_and_can_be_bypassed() {
        let dir = TempDir::new().unwrap();
        let engine = WhaleEngine::new(isolated_config(&dir)).unwrap();
        let track = song();
        let file = dir.path().join("song.flac");
        std::fs::write(&file, b"fLaCfixture").unwrap();
        let mut local = LocalTrack {
            id: "scan".into(),
            file_path: file.to_string_lossy().into_owned(),
            title: track.title.clone(),
            artist: String::new(),
            album: None,
            duration_sec: track.duration_sec,
            file_size: 11,
            mtime: 1,
            format: "flac".into(),
        };
        for (artist, duration) in [("", 272.0), ("测试歌手甲", 272.0), ("测试歌手", 60.0)] {
            local.artist = artist.into();
            local.duration_sec = Some(duration);
            engine.db.upsert_local_track(&local).unwrap();
            assert!(engine
                .resolve_playable_by_quality_id(&track, Some("super"), true)
                .await
                .is_err());
        }
        local.duration_sec = track.duration_sec;
        engine.db.upsert_local_track(&local).unwrap();
        assert!(engine
            .resolve_playable_by_quality_id(&track, Some("standard"), true)
            .await
            .is_err());
        let src = engine
            .resolve_playable_by_quality_id(&track, Some("super"), true)
            .await
            .unwrap();
        assert_eq!(src.resolved_plugin_id.as_deref(), Some("local_library"));
        engine.report_playback_failure(&track.uid, "local_library");
        assert!(engine
            .resolve_playable_by_quality_id(&track, Some("super"), true)
            .await
            .is_err());
        assert!(file.exists());
    }

    #[tokio::test]
    async fn lower_download_survives_offline_and_failed_copy_is_skipped() {
        let dir = TempDir::new().unwrap();
        let engine = WhaleEngine::new(isolated_config(&dir)).unwrap();
        let track = song();
        let file = dir.path().join("download.mp3");
        engine.db.upsert_track(&track).unwrap();
        engine
            .db
            .insert_download_task(&DownloadTask {
                id: "offline".into(),
                track_uid: track.uid.clone(),
                title: track.title.clone(),
                artist: track.artist.clone(),
                album: None,
                duration_sec: track.duration_sec,
                artwork_url: None,
                quality: AudioQuality::Low,
                state: DownloadState::Completed,
                received_bytes: 10,
                total_bytes: Some(10),
                temp_path: String::new(),
                final_path: Some(file.to_string_lossy().into_owned()),
                error_msg: None,
                created_at: 1,
                updated_at: 1,
            })
            .unwrap();
        std::fs::write(&file, b"<html>404").unwrap();
        assert!(engine
            .resolve_playable_by_quality_id(&track, Some("high"), true)
            .await
            .is_err());
        std::fs::write(&file, b"ID3fixture").unwrap();
        let hit = engine
            .resolve_playable_by_quality_id(&track, Some("high"), true)
            .await
            .unwrap();
        assert_eq!(hit.quality, AudioQuality::Low);
        assert_eq!(hit.resolved_plugin_id.as_deref(), Some("local_download"));
        // 存量库可能同时有无损和标准两个副本。上限排除无损后仍应命中标准。
        let lossless = dir.path().join("higher.flac");
        std::fs::write(&lossless, b"fLaCfixture").unwrap();
        let mut higher = engine.db.find_completed_download(&track.uid).unwrap().unwrap();
        higher.id = "higher".into();
        higher.final_path = Some(lossless.to_string_lossy().into_owned());
        higher.quality = AudioQuality::Super;
        engine.db.insert_download_task(&higher).unwrap();
        let low = engine.resolve_playable_by_quality_id(&track, Some("low"), true).await.unwrap();
        assert_eq!(low.quality, AudioQuality::Low);
        engine.report_playback_failure(&track.uid, "local_download");
        assert!(engine
            .resolve_playable_by_quality_id(&track, Some("high"), true)
            .await
            .is_err());
        assert!(file.exists());
    }

    #[tokio::test]
    async fn three_http_preflight_failures_open_the_platform_circuit() {
        let dir = TempDir::new().unwrap();
        let engine = WhaleEngine::new(isolated_config(&dir)).unwrap();
        let server = MockServer::start().await;
        Mock::given(path("/dead"))
            .respond_with(ResponseTemplate::new(403))
            .expect(3)
            .mount(&server)
            .await;
        install_lx(&engine, &format!("{}/dead", server.uri())).await;
        for _ in 0..4 {
            assert!(engine
                .resolve_playable_by_quality_id(&song(), Some("320k"), true)
                .await
                .is_err());
        }
        let scores = engine.list_platform_source_scores().unwrap();
        assert!(scores.iter().find(|p| p.platform_id == "wy").unwrap().sources[0].in_cooldown);
        assert!(!scores.iter().find(|p| p.platform_id == "tx").unwrap().sources[0].in_cooldown);
    }

    #[tokio::test]
    async fn cross_platform_route_beats_lower_official_and_reports_to_actual_platform() {
        // 原平台仅有 128k，候选平台的 LX 能给 320k；坏源上报始终传原曲 UID。
        let dir = TempDir::new().unwrap();
        let server = MockServer::start().await;
        let mut config = isolated_config(&dir);
        config.register_builtins = true;
        let registry = PlatformRegistry::with_endpoints(
            reqwest::Client::new(),
            server.uri(),
            format!("{}/qq", server.uri()),
            server.uri(),
        );
        let engine = WhaleEngine::with_platforms(config, registry).unwrap();
        engine.set_plugin_enabled("kg", false).unwrap();
        let mut settings = engine.get_settings().unwrap();
        settings.fallback_policy = FallbackPolicy::LosslessOverOriginal;
        engine.save_settings(&settings).unwrap();
        Mock::given(path("/eapi/song/enhance/player/url"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "data": [{"url": "https://fixture.invalid/low.mp3", "type": "mp3", "br": 128000}]
            })))
            .mount(&server)
            .await;
        Mock::given(path("/qq"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "req_0": {"code": 0, "data": {
                    "body": {"song": {"list": [{"mid": "candidate", "name": "测试曲",
                        "singer": [{"name": "测试歌手"}], "interval": 272}]}},
                    "midurlinfo": []
                }}
            })))
            .mount(&server)
            .await;
        let id = install_lx(&engine, "https://fixture.invalid/high.mp3").await;
        let track = song();
        engine.report_playback_failure(&track.uid, &id);
        let selected = engine
            .resolve_playable_by_quality_id(&track, Some("high"), true)
            .await
            .unwrap();
        assert!(selected.fallback_used);
        assert_eq!(selected.quality, AudioQuality::High);
        assert_eq!(selected.resolved_plugin_id.as_deref(), Some(id.as_str()));
        // 从内存再次命中后，仍需使用跨平台候选的标识和评分分区。
        engine
            .resolve_playable_by_quality_id(&track, Some("high"), true)
            .await
            .unwrap();
        assert!(!engine.report_source_duration_check(&track.uid, Some("wy"), &id, 272.0, 45.0));
        engine.report_playback_failure(&track.uid, &id);
        let scores = engine.list_platform_source_scores().unwrap();
        let tx = &scores.iter().find(|p| p.platform_id == "tx").unwrap().sources[0];
        let wy = &scores.iter().find(|p| p.platform_id == "wy").unwrap().sources[0];
        assert!(tx.accuracy_score < wy.accuracy_score);
        assert!(tx.retry_rate > 0.0);
        let retried = engine
            .resolve_playable_by_quality_id(&track, Some("high"), true)
            .await
            .unwrap();
        assert_eq!(retried.quality, AudioQuality::Low);
        assert_eq!(retried.resolved_plugin_id.as_deref(), Some("wy"));
    }

    #[tokio::test]
    async fn cache_failure_clear_and_disable_discard_direct_urls() {
        let dir = TempDir::new().unwrap();
        let engine = WhaleEngine::new(isolated_config(&dir)).unwrap();
        let server = MockServer::start().await;
        // 禁止落盘，只计每次真正选路产生的预检请求。
        let mut settings = engine.get_settings().unwrap();
        settings.stream_cache_limit_mode = crate::models::StreamCacheLimitMode::Bytes;
        settings.stream_cache_max_bytes = 0;
        engine.save_settings(&settings).unwrap();
        Mock::given(path("/audio"))
            .respond_with(ResponseTemplate::new(200).set_body_bytes(vec![0xff; 8192]))
            .expect(3)
            .mount(&server)
            .await;
        let id = install_lx(&engine, &format!("{}/audio", server.uri())).await;
        let track = song();
        for _ in 0..2 {
            engine
                .resolve_playable_by_quality_id(&track, Some("high"), true)
                .await
                .unwrap();
        }
        let generation = engine.stream_cache.current_generation();
        assert!(!engine.report_source_duration_check(&track.uid, Some("wy"), "stream_cache", 272.0, 45.0));
        assert!(engine.stream_cache.current_generation() > generation);
        assert!(engine.resolver.is_track_source_failed(&track.uid, "stream_cache"));
        engine
            .resolve_playable_by_quality_id(&track, Some("high"), true)
            .await
            .unwrap();
        engine.clear_stream_cache().unwrap();
        engine
            .resolve_playable_by_quality_id(&track, Some("high"), true)
            .await
            .unwrap();
        engine.set_plugin_enabled(&id, false).unwrap();
        assert!(engine
            .resolve_playable_by_quality_id(&track, Some("high"), true)
            .await
            .is_err());
    }

    #[tokio::test]
    async fn update_and_inspection_preserve_last_user_choice() {
        let dir = TempDir::new().unwrap();
        let engine = WhaleEngine::new(isolated_config(&dir)).unwrap();
        let id = install_lx(&engine, "https://fixture.invalid/song").await;
        let previous = engine.db.get_plugin(&id).unwrap().unwrap();
        engine.set_plugin_enabled(&id, false).unwrap();
        let mut next = previous.clone();
        next.code.push_str("\n// 新版");
        next.version = "2".into();
        assert!(engine.apply_lx_updates(vec![None, None]).is_err());
        assert_eq!(
            engine
                .apply_lx_updates(vec![None, Some((previous.code.clone(), next.clone()))])
                .unwrap(),
            1
        );
        engine.db.update_lx_capabilities(&previous, "{}").unwrap();
        let current = engine.db.get_plugin(&id).unwrap().unwrap();
        assert!(!current.enabled);
        assert_eq!(current.meta_json, next.meta_json);
        assert_eq!(
            engine
                .apply_lx_updates(vec![Some((next.code.clone(), next.clone()))])
                .unwrap(),
            0
        );
        engine.remove_plugin(&id).unwrap();
        assert!(!engine.db.update_lx_script(&next.code, &previous).unwrap());
        engine.db.update_lx_capabilities(&current, "{}").unwrap();
        assert!(engine.db.get_plugin(&id).unwrap().is_none());
    }
}
