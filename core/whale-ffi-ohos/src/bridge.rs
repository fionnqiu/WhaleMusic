use serde::Serialize;
use std::collections::HashMap;
use std::sync::{Arc, OnceLock};
use whale_core::{
    AppSettings, AudioQuality, EngineConfig, SearchType, Track, WhaleEngine, WhaleError,
    WhaleEvent,
};

static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
static ENGINE: OnceLock<Arc<WhaleEngine>> = OnceLock::new();

pub fn runtime() -> &'static tokio::runtime::Runtime {
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .expect("tokio runtime for whale-ffi-ohos")
    })
}

#[derive(Serialize)]
struct OhosErrorEnvelope {
    kind: String,
    message: String,
}

fn err_to_string(err: WhaleError) -> String {
    let env = OhosErrorEnvelope {
        kind: err.kind().to_string(),
        message: err.to_string(),
    };
    serde_json::to_string(&env).unwrap_or_else(|_| err.to_string())
}

fn get_engine() -> Result<Arc<WhaleEngine>, String> {
    ENGINE.get().cloned().ok_or_else(|| {
        err_to_string(WhaleError::StorageError(
            "WhaleEngine not initialized; call initEngine(dataDir) first".to_string(),
        ))
    })
}

pub fn init_engine(data_dir: &str) -> Result<String, String> {
    if let Some(existing) = ENGINE.get() {
        return Ok(existing.version().to_string());
    }
    let _guard = runtime().enter();
    let engine = WhaleEngine::new(EngineConfig::with_data_dir(data_dir)).map_err(err_to_string)?;
    let ver = engine.version().to_string();
    let _ = ENGINE.set(Arc::new(engine));
    Ok(ver)
}

pub fn ping() -> String {
    ENGINE
        .get()
        .map(|e| e.ping().to_string())
        .unwrap_or_else(|| "pong".to_string())
}

pub fn version() -> String {
    ENGINE
        .get()
        .map(|e| e.version().to_string())
        .unwrap_or_else(|| env!("CARGO_PKG_VERSION").to_string())
}

pub fn subscribe_events() -> Result<tokio::sync::broadcast::Receiver<WhaleEvent>, String> {
    Ok(get_engine()?.subscribe_events())
}

pub async fn dispatch_async(op: &str, payload_json: &str) -> Result<String, String> {
    let eng = get_engine()?;
    let val: serde_json::Value = if payload_json.trim().is_empty() {
        serde_json::json!({})
    } else {
        serde_json::from_str(payload_json).map_err(|e| format!("invalid JSON payload: {e}"))?
    };

    match op {
        "installPluginFromUrl" => {
            let url = str_field(&val, "url")?;
            to_json(eng.install_plugin_from_url(&url).await.map_err(err_to_string)?)
        }
        "installPluginFromCode" => {
            let code = str_field(&val, "code")?;
            let src_url = opt_str_field(&val, "srcUrl");
            to_json(
                eng.install_plugin_from_code(&code, src_url)
                    .await
                    .map_err(err_to_string)?,
            )
        }
        "listPlugins" => to_json(eng.list_plugins().map_err(err_to_string)?),
        "setPluginEnabled" => {
            let id = str_field(&val, "pluginId")?;
            let enabled = val.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
            eng.set_plugin_enabled(&id, enabled).map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "setPluginUserVars" => {
            let id = str_field(&val, "pluginId")?;
            let vars: HashMap<String, String> = val
                .get("vars")
                .cloned()
                .map(serde_json::from_value)
                .transpose()
                .map_err(|e| e.to_string())?
                .unwrap_or_default();
            eng.set_plugin_user_vars(&id, vars).map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "removePlugin" => {
            let id = str_field(&val, "pluginId")?;
            eng.remove_plugin(&id).map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "addSubscription" => {
            let name = val.get("name").and_then(|v| v.as_str()).unwrap_or("");
            let url = str_field(&val, "url")?;
            to_json(eng.add_subscription(name, &url).map_err(err_to_string)?)
        }
        "listSubscriptions" => to_json(eng.list_subscriptions().map_err(err_to_string)?),
        "removeSubscription" => {
            let id = str_field(&val, "subscriptionId")?;
            eng.remove_subscription(&id).map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "syncSubscriptions" => {
            to_json(eng.sync_subscriptions().await.map_err(err_to_string)?)
        }
        "debugPlugin" => {
            let id = str_field(&val, "pluginId")?;
            let method = str_field(&val, "method")?;
            let args_json = val
                .get("argsJson")
                .and_then(|v| v.as_str())
                .unwrap_or("[]");
            to_json(
                eng.debug_plugin(&id, &method, args_json)
                    .await
                    .map_err(err_to_string)?,
            )
        }
        "listLogs" => {
            let pid = opt_str_field(&val, "pluginId");
            let limit = val.get("limit").and_then(|v| v.as_u64()).unwrap_or(100) as usize;
            to_json(eng.list_logs(pid.as_deref(), limit))
        }
        "search" => {
            let id = str_field(&val, "pluginId")?;
            let query = str_field(&val, "query")?;
            let page = val.get("page").and_then(|v| v.as_u64()).unwrap_or(1) as u32;
            let st_str = val.get("searchType").and_then(|v| v.as_str()).unwrap_or("music");
            let st = match st_str {
                "artist" => SearchType::Artist,
                "album" => SearchType::Album,
                "sheet" => SearchType::Sheet,
                _ => SearchType::Music,
            };
            to_json(eng.search(&id, &query, page, st).await.map_err(err_to_string)?)
        }
        "getTopLists" => {
            let id = str_field(&val, "pluginId")?;
            to_json(eng.get_top_lists(&id).await.map_err(err_to_string)?)
        }
        "getTopListDetail" => {
            let id = str_field(&val, "pluginId")?;
            let extra = val.get("extraJson").and_then(|v| v.as_str()).unwrap_or("{}");
            let page = val.get("page").and_then(|v| v.as_u64()).unwrap_or(1) as u32;
            to_json(
                eng.get_top_list_detail(&id, extra, page)
                    .await
                    .map_err(err_to_string)?,
            )
        }
        "getRecommendSheetTags" => {
            let id = str_field(&val, "pluginId")?;
            to_json(eng.get_recommend_sheet_tags(&id).await.map_err(err_to_string)?)
        }
        "getRecommendSheets" => {
            let id = str_field(&val, "pluginId")?;
            let tag_id = opt_str_field(&val, "tagId");
            let page = val.get("page").and_then(|v| v.as_u64()).unwrap_or(1) as u32;
            to_json(
                eng.get_recommend_sheets(&id, tag_id.as_deref(), page)
                    .await
                    .map_err(err_to_string)?,
            )
        }
        "getMusicSheetInfo" => {
            let id = str_field(&val, "pluginId")?;
            let extra = val.get("extraJson").and_then(|v| v.as_str()).unwrap_or("{}");
            let page = val.get("page").and_then(|v| v.as_u64()).unwrap_or(1) as u32;
            to_json(
                eng.get_music_sheet_info(&id, extra, page)
                    .await
                    .map_err(err_to_string)?,
            )
        }
        "importMusicSheet" => {
            let id = str_field(&val, "pluginId")?;
            let url_like = str_field(&val, "urlLike")?;
            to_json(
                eng.import_music_sheet(&id, &url_like)
                    .await
                    .map_err(err_to_string)?,
            )
        }
        "resolvePlayable" => {
            let track: Track = serde_json::from_value(
                val.get("track").cloned().ok_or("missing track")?,
            )
            .map_err(|e| e.to_string())?;
            let q = AudioQuality::from_str_lossy(
                val.get("qualityPref")
                    .and_then(|v| v.as_str())
                    .unwrap_or("high"),
            );
            to_json(eng.resolve_playable(&track, q).await.map_err(err_to_string)?)
        }
        "getLyric" => {
            let track: Track = serde_json::from_value(
                val.get("track").cloned().ok_or("missing track")?,
            )
            .map_err(|e| e.to_string())?;
            to_json(eng.get_lyric(&track).await.map_err(err_to_string)?)
        }
        "toggleFavorite" => {
            let track: Track = serde_json::from_value(
                val.get("track").cloned().ok_or("missing track")?,
            )
            .map_err(|e| e.to_string())?;
            to_json(eng.toggle_favorite(&track).map_err(err_to_string)?)
        }
        "listFavorites" => to_json(eng.list_favorites().map_err(err_to_string)?),
        "recordPlayHistory" => {
            let track: Track = serde_json::from_value(
                val.get("track").cloned().ok_or("missing track")?,
            )
            .map_err(|e| e.to_string())?;
            eng.record_play_history(&track).map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "listPlayHistory" => {
            let limit = val.get("limit").and_then(|v| v.as_u64()).unwrap_or(50) as usize;
            to_json(eng.list_play_history(limit).map_err(err_to_string)?)
        }
        "createPlaylist" => {
            let name = str_field(&val, "name")?;
            to_json(eng.create_playlist(&name).map_err(err_to_string)?)
        }
        "listPlaylists" => to_json(eng.list_playlists().map_err(err_to_string)?),
        "addTracksToPlaylist" => {
            let pid = str_field(&val, "playlistId")?;
            let tracks: Vec<Track> = serde_json::from_value(
                val.get("tracks").cloned().ok_or("missing tracks")?,
            )
            .map_err(|e| e.to_string())?;
            eng.add_tracks_to_playlist(&pid, &tracks).map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "getPlaylistTracks" => {
            let pid = str_field(&val, "playlistId")?;
            to_json(eng.get_playlist_tracks(&pid).map_err(err_to_string)?)
        }
        "deletePlaylist" => {
            let pid = str_field(&val, "playlistId")?;
            eng.delete_playlist(&pid).map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "scanLocalDirectory" => {
            let dir = str_field(&val, "dirPath")?;
            to_json(eng.scan_local_directory(&dir).map_err(err_to_string)?)
        }
        "listLocalTracks" => to_json(eng.list_local_tracks().map_err(err_to_string)?),
        "enqueueDownload" => {
            let tracks: Vec<Track> = serde_json::from_value(
                val.get("tracks").cloned().ok_or("missing tracks")?,
            )
            .map_err(|e| e.to_string())?;
            let q = AudioQuality::from_str_lossy(
                val.get("quality")
                    .and_then(|v| v.as_str())
                    .unwrap_or("super"),
            );
            let target_dir = opt_str_field(&val, "targetDir");
            to_json(
                eng.enqueue_download(tracks, q, target_dir)
                    .await
                    .map_err(err_to_string)?,
            )
        }
        "pauseDownload" => {
            let id = str_field(&val, "taskId")?;
            eng.pause_download(&id).await.map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "resumeDownload" => {
            let id = str_field(&val, "taskId")?;
            eng.resume_download(&id).await.map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "cancelDownload" => {
            let id = str_field(&val, "taskId")?;
            eng.cancel_download(&id).await.map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "listDownloads" => to_json(eng.list_downloads().map_err(err_to_string)?),
        "streamCacheSizeBytes" => to_json(eng.stream_cache_size_bytes()),
        "clearStreamCache" => {
            eng.clear_stream_cache().map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "getSettings" => to_json(eng.get_settings().map_err(err_to_string)?),
        "saveSettings" => {
            let settings: AppSettings = serde_json::from_value(
                val.get("settings").cloned().ok_or("missing settings")?,
            )
            .map_err(|e| e.to_string())?;
            eng.save_settings(&settings).map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "startLanSyncHost" => to_json(eng.start_lan_sync_host().await.map_err(err_to_string)?),
        "stopLanSyncHost" => {
            eng.stop_lan_sync_host().await.map_err(err_to_string)?;
            Ok("true".to_string())
        }
        "syncWithLanPeer" => {
            let payload = str_field(&val, "pairingPayload")?;
            to_json(eng.sync_with_lan_peer(&payload).await.map_err(err_to_string)?)
        }
        "exportBackup" => {
            let path = str_field(&val, "path")?;
            let pass = opt_str_field(&val, "passphrase");
            to_json(
                eng.export_backup(&path, pass.as_deref())
                    .map_err(err_to_string)?,
            )
        }
        "importBackup" => {
            let path = str_field(&val, "path")?;
            let pass = opt_str_field(&val, "passphrase");
            to_json(
                eng.import_backup(&path, pass.as_deref())
                    .map_err(err_to_string)?,
            )
        }
        _ => Err(format!("unknown bridge operation: {op}")),
    }
}

fn str_field(val: &serde_json::Value, key: &str) -> Result<String, String> {
    val.get(key)
        .and_then(|v| v.as_str())
        .map(String::from)
        .ok_or_else(|| format!("missing string field: {key}"))
}

fn opt_str_field(val: &serde_json::Value, key: &str) -> Option<String> {
    val.get(key).and_then(|v| v.as_str()).map(String::from)
}

fn to_json<T: Serialize>(v: T) -> Result<String, String> {
    serde_json::to_string(&v).map_err(|e| e.to_string())
}
