use crate::downloader::{DownloadManager, StreamCacheManager};
use crate::error::WhaleError;
use crate::logging::RedactingLogBuffer;
use crate::lyrics::merge_bilingual_lyrics;
use crate::models::{
    AlbumItem, AppSettings, ArtistItem, AudioQuality, BackupSummary, DownloadTask, LanSyncHostInfo,
    LanSyncResult, LocalTrack, LyricData, MusicSheet, PlayableSource, Playlist, PluginDebugResult,
    PluginLogEntry, PluginMeta, RecommendTag, SearchResult, SearchType, Subscription, TopListGroup,
    Track, WhaleEvent,
};
use crate::resolver::{
    build_plugin_music_item, parse_search_tracks, parse_single_track, PlayableResolver,
};
use crate::scanner;
use crate::storage::{Database, StoredPlugin};
use crate::sync::SyncManager;
use chrono::Utc;
use serde::Deserialize;
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Instant;
use tokio::sync::broadcast;
use uuid::Uuid;
use whale_plugin_runtime::{PluginRuntime, RuntimeConfig};

#[derive(Debug, Clone)]
pub struct EngineConfig {
    pub db_path: PathBuf,
    pub default_download_dir: PathBuf,
    pub stream_cache_dir: PathBuf,
    pub runtime_config: RuntimeConfig,
}

impl EngineConfig {
    pub fn with_data_dir<P: Into<PathBuf>>(data_dir: P) -> Self {
        let dir = data_dir.into();
        Self {
            db_path: dir.join("whalemusic.db"),
            default_download_dir: dir.join("downloads"),
            stream_cache_dir: dir.join("stream_cache"),
            runtime_config: RuntimeConfig::default(),
        }
    }
}

/// Primary Facade exposed across macOS/Android (UniFFI) and HarmonyOS 7 (N-API).
#[derive(Clone)]
pub struct WhaleEngine {
    db: Database,
    runtime: PluginRuntime,
    resolver: PlayableResolver,
    downloader: DownloadManager,
    stream_cache: StreamCacheManager,
    sync: SyncManager,
    logs: RedactingLogBuffer,
    event_tx: broadcast::Sender<WhaleEvent>,
}

impl WhaleEngine {
    pub fn new(config: EngineConfig) -> Result<Self, WhaleError> {
        let db = Database::open(&config.db_path)?;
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

        let settings = db.get_settings().unwrap_or_default();
        let resolver = PlayableResolver::new(db.clone(), runtime.clone(), logs.clone());
        let downloader = DownloadManager::new(
            db.clone(),
            resolver.clone(),
            runtime.clone(),
            logs.clone(),
            event_tx.clone(),
            config.default_download_dir,
            settings.max_concurrent_downloads,
        );
        let stream_cache = StreamCacheManager::new(config.stream_cache_dir);
        let sync = SyncManager::new(db.clone(), runtime.http_client().clone(), logs.clone());

        let _ = downloader.recover_unfinished_tasks();

        Ok(Self {
            db,
            runtime,
            resolver,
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

    // --- Plugin & Subscription Management ---

    pub async fn install_plugin_from_url(&self, url: &str) -> Result<PluginMeta, WhaleError> {
        let resp = self
            .runtime
            .http_client()
            .get(url)
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("failed fetching plugin URL: {e}")))?;
        if !resp.status().is_success() {
            return Err(WhaleError::NetworkError(format!(
                "plugin URL returned HTTP {}",
                resp.status().as_u16()
            )));
        }
        let code = resp
            .text()
            .await
            .map_err(|e| WhaleError::NetworkError(e.to_string()))?;
        self.install_plugin_from_code(&code, Some(url.to_string()))
            .await
    }

    pub async fn install_plugin_from_code(
        &self,
        code: &str,
        src_url: Option<String>,
    ) -> Result<PluginMeta, WhaleError> {
        let empty = HashMap::new();
        let raw_meta = self
            .runtime
            .inspect_plugin(code, &empty)
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;
        if raw_meta.platform.trim().is_empty() {
            return Err(WhaleError::PluginError(
                "plugin must export a non-empty `platform` string".to_string(),
            ));
        }

        let id = normalize_plugin_id(&raw_meta.platform);
        let existing_vars = self
            .db
            .get_plugin(&id)?
            .map(|p| p.user_vars)
            .unwrap_or_default();
        let meta_json =
            serde_json::to_string(&raw_meta).map_err(|e| WhaleError::PluginError(e.to_string()))?;
        let now = Utc::now().timestamp_millis();

        let stored = StoredPlugin {
            id: id.clone(),
            name: raw_meta.platform,
            version: if raw_meta.version.is_empty() {
                "0.1.0".to_string()
            } else {
                raw_meta.version
            },
            src_url: src_url.or(raw_meta.src_url),
            code: code.to_string(),
            enabled: true,
            user_vars: existing_vars,
            meta_json,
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
        self.db.set_plugin_enabled(plugin_id, enabled)
    }

    pub fn set_plugin_user_vars(
        &self,
        plugin_id: &str,
        vars: HashMap<String, String>,
    ) -> Result<(), WhaleError> {
        self.logs.register_secrets(vars.values().cloned());
        self.db.set_plugin_user_vars(plugin_id, &vars)
    }

    pub fn remove_plugin(&self, plugin_id: &str) -> Result<(), WhaleError> {
        self.db.soft_delete_plugin(plugin_id)
    }

    pub fn add_subscription(&self, name: &str, url: &str) -> Result<Subscription, WhaleError> {
        let now = Utc::now().timestamp_millis();
        let sub = Subscription {
            id: Uuid::new_v4().to_string(),
            name: if name.trim().is_empty() {
                url.to_string()
            } else {
                name.trim().to_string()
            },
            url: url.trim().to_string(),
            last_synced_at: None,
            updated_at: now,
        };
        self.db.upsert_subscription(&sub)?;
        Ok(sub)
    }

    pub fn list_subscriptions(&self) -> Result<Vec<Subscription>, WhaleError> {
        self.db.list_subscriptions()
    }

    pub fn remove_subscription(&self, subscription_id: &str) -> Result<(), WhaleError> {
        self.db.soft_delete_subscription(subscription_id)
    }

    pub async fn sync_subscriptions(&self) -> Result<Vec<PluginMeta>, WhaleError> {
        #[derive(Deserialize)]
        struct SubManifest {
            #[serde(default)]
            plugins: Vec<SubPluginEntry>,
        }
        #[derive(Deserialize)]
        struct SubPluginEntry {
            #[serde(default)]
            name: Option<String>,
            url: String,
        }

        let subs = self.db.list_subscriptions()?;
        let mut installed = Vec::new();
        for mut sub in subs {
            let resp = self
                .runtime
                .http_client()
                .get(&sub.url)
                .send()
                .await
                .map_err(|e| WhaleError::NetworkError(format!("subscription fetch failed: {e}")))?;
            if !resp.status().is_success() {
                return Err(WhaleError::NetworkError(format!(
                    "subscription {} returned HTTP {}",
                    sub.url,
                    resp.status().as_u16()
                )));
            }
            let manifest: SubManifest = resp
                .json()
                .await
                .map_err(|e| WhaleError::PluginError(format!("invalid subscription JSON: {e}")))?;

            for entry in manifest.plugins {
                let _ = &entry.name;
                let meta = self.install_plugin_from_url(&entry.url).await?;
                installed.push(meta);
            }
            let now = Utc::now().timestamp_millis();
            sub.last_synced_at = Some(now);
            sub.updated_at = now;
            self.db.upsert_subscription(&sub)?;
        }
        Ok(installed)
    }

    /// Single-step diagnostic invocation for the UI Plugin Debug Console.
    pub async fn debug_plugin(
        &self,
        plugin_id: &str,
        method: &str,
        args_json: &str,
    ) -> Result<PluginDebugResult, WhaleError> {
        let plugin = self
            .db
            .get_plugin(plugin_id)?
            .ok_or_else(|| WhaleError::PluginError(format!("plugin not found: {plugin_id}")))?;
        let args: Vec<serde_json::Value> = serde_json::from_str(args_json).map_err(|e| {
            WhaleError::InvalidArgument(format!("debug args_json must be a JSON array: {e}"))
        })?;
        let started = Instant::now();
        match self
            .runtime
            .invoke_method(&plugin.code, &plugin.user_vars, method, args)
            .await
        {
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
                self.logs.push(plugin_id, "error", &redacted);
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

    // --- Search & Discovery ---

    pub async fn search(
        &self,
        plugin_id: &str,
        query: &str,
        page: u32,
        search_type: SearchType,
    ) -> Result<SearchResult, WhaleError> {
        let plugin = self
            .db
            .get_plugin(plugin_id)?
            .ok_or_else(|| WhaleError::PluginError(format!("plugin not found: {plugin_id}")))?;
        let val = self
            .runtime
            .invoke_method(
                &plugin.code,
                &plugin.user_vars,
                "search",
                vec![
                    serde_json::json!(query),
                    serde_json::json!(page),
                    serde_json::json!(search_type.as_str()),
                ],
            )
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;

        let is_end = val.get("isEnd").and_then(|v| v.as_bool()).unwrap_or(true);
        let data = val
            .get("data")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        let mut out = SearchResult {
            is_end,
            tracks: Vec::new(),
            artists: Vec::new(),
            albums: Vec::new(),
            sheets: Vec::new(),
        };

        match search_type {
            SearchType::Music => {
                out.tracks = parse_search_tracks(plugin_id, val);
            }
            SearchType::Artist => {
                for item in data {
                    if let Some(id) = item_id(&item) {
                        out.artists.push(ArtistItem {
                            plugin_id: plugin_id.to_string(),
                            raw_id: id,
                            name: item
                                .get("name")
                                .and_then(|v| v.as_str())
                                .unwrap_or("Unknown")
                                .to_string(),
                            avatar_url: item.get("avatar").and_then(|v| v.as_str()).map(String::from),
                            works_num: item
                                .get("worksNum")
                                .and_then(|v| v.as_u64())
                                .map(|n| n as u32),
                            extra_json: serde_json::to_string(&item).unwrap_or_default(),
                        });
                    }
                }
            }
            SearchType::Album => {
                for item in data {
                    if let Some(id) = item_id(&item) {
                        out.albums.push(AlbumItem {
                            plugin_id: plugin_id.to_string(),
                            raw_id: id,
                            title: item
                                .get("title")
                                .and_then(|v| v.as_str())
                                .unwrap_or("Unknown")
                                .to_string(),
                            artist: item.get("artist").and_then(|v| v.as_str()).map(String::from),
                            artwork_url: item.get("artwork").and_then(|v| v.as_str()).map(String::from),
                            date: item.get("date").and_then(|v| v.as_str()).map(String::from),
                            extra_json: serde_json::to_string(&item).unwrap_or_default(),
                        });
                    }
                }
            }
            SearchType::Sheet => {
                for item in data {
                    if let Some(id) = item_id(&item) {
                        out.sheets.push(MusicSheet {
                            plugin_id: plugin_id.to_string(),
                            raw_id: id,
                            title: item
                                .get("title")
                                .and_then(|v| v.as_str())
                                .unwrap_or("Untitled")
                                .to_string(),
                            artist: item.get("artist").and_then(|v| v.as_str()).map(String::from),
                            cover_url: item
                                .get("coverImg")
                                .or_else(|| item.get("artwork"))
                                .and_then(|v| v.as_str())
                                .map(String::from),
                            description: item.get("description").and_then(|v| v.as_str()).map(String::from),
                            play_count: item.get("playCount").and_then(|v| v.as_u64()),
                            tracks: Vec::new(),
                            extra_json: serde_json::to_string(&item).unwrap_or_default(),
                        });
                    }
                }
            }
        }
        Ok(out)
    }

    pub async fn get_top_lists(&self, plugin_id: &str) -> Result<Vec<TopListGroup>, WhaleError> {
        let plugin = self
            .db
            .get_plugin(plugin_id)?
            .ok_or_else(|| WhaleError::PluginError(format!("plugin not found: {plugin_id}")))?;
        let val = self
            .runtime
            .invoke_method(&plugin.code, &plugin.user_vars, "getTopLists", vec![])
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;

        let arr = val.as_array().cloned().unwrap_or_default();
        let mut groups = Vec::new();
        for g in arr {
            let title = g
                .get("title")
                .and_then(|v| v.as_str())
                .unwrap_or("Charts")
                .to_string();
            let items = g
                .get("data")
                .and_then(|v| v.as_array())
                .cloned()
                .unwrap_or_default()
                .into_iter()
                .filter_map(|item| {
                    let id = item_id(&item)?;
                    Some(crate::models::TopListItem {
                        plugin_id: plugin_id.to_string(),
                        raw_id: id,
                        title: item
                            .get("title")
                            .and_then(|v| v.as_str())
                            .unwrap_or("Top List")
                            .to_string(),
                        cover_url: item
                            .get("coverImg")
                            .or_else(|| item.get("artwork"))
                            .and_then(|v| v.as_str())
                            .map(String::from),
                        description: item.get("description").and_then(|v| v.as_str()).map(String::from),
                        extra_json: serde_json::to_string(&item).unwrap_or_default(),
                    })
                })
                .collect();
            groups.push(TopListGroup { title, items });
        }
        Ok(groups)
    }

    pub async fn get_top_list_detail(
        &self,
        plugin_id: &str,
        extra_json: &str,
        page: u32,
    ) -> Result<Vec<Track>, WhaleError> {
        let plugin = self
            .db
            .get_plugin(plugin_id)?
            .ok_or_else(|| WhaleError::PluginError(format!("plugin not found: {plugin_id}")))?;
        let item_val: serde_json::Value =
            serde_json::from_str(extra_json).unwrap_or_else(|_| serde_json::json!({}));
        let val = self
            .runtime
            .invoke_method(
                &plugin.code,
                &plugin.user_vars,
                "getTopListDetail",
                vec![item_val, serde_json::json!(page)],
            )
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;

        let music_list = val
            .get("musicList")
            .and_then(|v| v.as_array())
            .or_else(|| val.get("data").and_then(|v| v.as_array()))
            .cloned()
            .unwrap_or_default();
        Ok(music_list
            .into_iter()
            .filter_map(|item| parse_single_track(plugin_id, item))
            .collect())
    }

    pub async fn get_recommend_sheet_tags(
        &self,
        plugin_id: &str,
    ) -> Result<Vec<RecommendTag>, WhaleError> {
        let plugin = self
            .db
            .get_plugin(plugin_id)?
            .ok_or_else(|| WhaleError::PluginError(format!("plugin not found: {plugin_id}")))?;
        let val = self
            .runtime
            .invoke_method(
                &plugin.code,
                &plugin.user_vars,
                "getRecommendSheetTags",
                vec![],
            )
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;

        let mut tags = Vec::new();
        if let Some(pinned) = val.get("pinned").and_then(|v| v.as_array()) {
            for t in pinned {
                if let (Some(id), Some(title)) = (item_id(t), t.get("title").and_then(|v| v.as_str()))
                {
                    tags.push(RecommendTag {
                        id,
                        title: title.to_string(),
                    });
                }
            }
        }
        if let Some(data) = val.get("data").and_then(|v| v.as_array()) {
            for group in data {
                if let Some(group_data) = group.get("data").and_then(|v| v.as_array()) {
                    for t in group_data {
                        if let (Some(id), Some(title)) =
                            (item_id(t), t.get("title").and_then(|v| v.as_str()))
                        {
                            if !tags.iter().any(|e| e.id == id) {
                                tags.push(RecommendTag {
                                    id,
                                    title: title.to_string(),
                                });
                            }
                        }
                    }
                }
            }
        }
        Ok(tags)
    }

    pub async fn get_recommend_sheets(
        &self,
        plugin_id: &str,
        tag_id: Option<&str>,
        page: u32,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        let plugin = self
            .db
            .get_plugin(plugin_id)?
            .ok_or_else(|| WhaleError::PluginError(format!("plugin not found: {plugin_id}")))?;
        let tag_arg = match tag_id {
            Some(id) if !id.is_empty() => serde_json::json!({ "id": id, "title": id }),
            _ => serde_json::json!({ "id": "", "title": "" }),
        };
        let val = self
            .runtime
            .invoke_method(
                &plugin.code,
                &plugin.user_vars,
                "getRecommendSheetsByTag",
                vec![tag_arg, serde_json::json!(page)],
            )
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;

        let arr = val
            .get("data")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        Ok(arr
            .into_iter()
            .filter_map(|item| {
                let id = item_id(&item)?;
                Some(MusicSheet {
                    plugin_id: plugin_id.to_string(),
                    raw_id: id,
                    title: item
                        .get("title")
                        .and_then(|v| v.as_str())
                        .unwrap_or("Recommended")
                        .to_string(),
                    artist: item.get("artist").and_then(|v| v.as_str()).map(String::from),
                    cover_url: item
                        .get("coverImg")
                        .or_else(|| item.get("artwork"))
                        .and_then(|v| v.as_str())
                        .map(String::from),
                    description: item.get("description").and_then(|v| v.as_str()).map(String::from),
                    play_count: item.get("playCount").and_then(|v| v.as_u64()),
                    tracks: Vec::new(),
                    extra_json: serde_json::to_string(&item).unwrap_or_default(),
                })
            })
            .collect())
    }

    pub async fn get_music_sheet_info(
        &self,
        plugin_id: &str,
        extra_json: &str,
        page: u32,
    ) -> Result<MusicSheet, WhaleError> {
        let plugin = self
            .db
            .get_plugin(plugin_id)?
            .ok_or_else(|| WhaleError::PluginError(format!("plugin not found: {plugin_id}")))?;
        let sheet_val: serde_json::Value =
            serde_json::from_str(extra_json).unwrap_or_else(|_| serde_json::json!({}));
        let val = self
            .runtime
            .invoke_method(
                &plugin.code,
                &plugin.user_vars,
                "getMusicSheetInfo",
                vec![sheet_val.clone(), serde_json::json!(page)],
            )
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;

        let music_list = val
            .get("musicList")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let tracks = music_list
            .into_iter()
            .filter_map(|m| parse_single_track(plugin_id, m))
            .collect();
        let sheet_item = val.get("sheetItem").unwrap_or(&sheet_val);
        Ok(MusicSheet {
            plugin_id: plugin_id.to_string(),
            raw_id: item_id(sheet_item).unwrap_or_default(),
            title: sheet_item
                .get("title")
                .and_then(|v| v.as_str())
                .unwrap_or("Playlist")
                .to_string(),
            artist: sheet_item.get("artist").and_then(|v| v.as_str()).map(String::from),
            cover_url: sheet_item
                .get("coverImg")
                .or_else(|| sheet_item.get("artwork"))
                .and_then(|v| v.as_str())
                .map(String::from),
            description: sheet_item.get("description").and_then(|v| v.as_str()).map(String::from),
            play_count: sheet_item.get("playCount").and_then(|v| v.as_u64()),
            tracks,
            extra_json: serde_json::to_string(sheet_item).unwrap_or_default(),
        })
    }

    pub async fn import_music_sheet(
        &self,
        plugin_id: &str,
        url_like: &str,
    ) -> Result<Playlist, WhaleError> {
        let plugin = self
            .db
            .get_plugin(plugin_id)?
            .ok_or_else(|| WhaleError::PluginError(format!("plugin not found: {plugin_id}")))?;
        let val = self
            .runtime
            .invoke_method(
                &plugin.code,
                &plugin.user_vars,
                "importMusicSheet",
                vec![serde_json::json!(url_like)],
            )
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;

        let raw_list = val.as_array().cloned().unwrap_or_default();
        let tracks: Vec<Track> = raw_list
            .into_iter()
            .filter_map(|item| parse_single_track(plugin_id, item))
            .collect();
        let pl = self.db.create_playlist(
            &Uuid::new_v4().to_string(),
            &format!("Imported ({})", plugin.name),
            tracks.first().and_then(|t| t.artwork_url.as_deref()),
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
        self.resolver
            .resolve_playable(
                track,
                quality_pref,
                settings.fallback_policy,
                settings.prefer_local_playback,
            )
            .await
    }

    pub async fn get_lyric(&self, track: &Track) -> Result<LyricData, WhaleError> {
        let plugin = self
            .db
            .get_plugin(&track.plugin_id)?
            .ok_or_else(|| WhaleError::PluginError(format!("plugin not found: {}", track.plugin_id)))?;
        let item = build_plugin_music_item(track);
        let val = self
            .runtime
            .invoke_method(&plugin.code, &plugin.user_vars, "getLyric", vec![item])
            .await
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;

        let raw_lrc = val.get("rawLrc").and_then(|v| v.as_str());
        let translation = val.get("translation").and_then(|v| v.as_str());
        Ok(merge_bilingual_lyrics(raw_lrc, translation))
    }

    // --- Library, Playlists, Favorites, Local Scanner ---

    pub fn toggle_favorite(&self, track: &Track) -> Result<bool, WhaleError> {
        self.db.toggle_favorite(track)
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
            return Err(WhaleError::InvalidArgument("playlist name cannot be empty".to_string()));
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

    pub fn delete_playlist(&self, playlist_id: &str) -> Result<(), WhaleError> {
        self.db.soft_delete_playlist(playlist_id)
    }

    pub fn scan_local_directory(&self, dir_path: &str) -> Result<Vec<LocalTrack>, WhaleError> {
        scanner::scan_directory(&self.db, dir_path, &self.event_tx)
    }

    pub fn list_local_tracks(&self) -> Result<Vec<LocalTrack>, WhaleError> {
        self.db.list_local_tracks()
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

    pub fn list_downloads(&self) -> Result<Vec<DownloadTask>, WhaleError> {
        self.db.list_download_tasks()
    }

    pub fn stream_cache_size_bytes(&self) -> u64 {
        self.stream_cache.current_size_bytes()
    }

    pub fn clear_stream_cache(&self) -> Result<(), WhaleError> {
        self.stream_cache.clear()
    }

    // --- Settings ---

    pub fn get_settings(&self) -> Result<AppSettings, WhaleError> {
        self.db.get_settings()
    }

    pub fn save_settings(&self, settings: &AppSettings) -> Result<(), WhaleError> {
        self.db.save_settings(settings)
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
        format!("plugin_{}", &Uuid::new_v4().to_string()[..8])
    } else {
        clean
    }
}

fn item_id(val: &serde_json::Value) -> Option<String> {
    val.get("id")
        .map(|v| match v {
            serde_json::Value::String(s) => s.clone(),
            other => other.to_string(),
        })
        .filter(|s| !s.is_empty())
}
