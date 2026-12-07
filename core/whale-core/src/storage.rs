use crate::error::WhaleError;
use crate::models::{
    AppSettings, AudioQuality, DownloadState, DownloadTask, LocalTrack, Playlist, PluginMeta,
    Subscription, SyncFavoriteRecord, SyncPlaylistRecord, SyncPlaylistTrackRecord,
    SyncPluginRecord, SyncSettingRecord, SyncSnapshot, SyncSubscriptionRecord, Track,
};
use chrono::Utc;
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, Mutex};
use whale_plugin_runtime::RawUserVariableSpec;

const TOMBSTONE_RETENTION_MS: i64 = 30 * 24 * 60 * 60 * 1000;

#[derive(Debug, Clone)]
pub struct StoredPlugin {
    pub id: String,
    pub name: String,
    pub version: String,
    pub src_url: Option<String>,
    pub code: String,
    pub enabled: bool,
    pub user_vars: HashMap<String, String>,
    pub meta_json: String,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone)]
pub struct MergeCounts {
    pub plugins: usize,
    pub subscriptions: usize,
    pub playlists: usize,
    pub favorites: usize,
    pub settings: usize,
}

#[derive(Clone)]
pub struct Database {
    conn: Arc<Mutex<Connection>>,
}

impl Database {
    pub fn open<P: AsRef<Path>>(path: P) -> Result<Self, WhaleError> {
        if let Some(parent) = path.as_ref().parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| WhaleError::StorageError(format!("create db dir failed: {e}")))?;
            }
        }
        let conn = Connection::open(path)
            .map_err(|e| WhaleError::StorageError(format!("open sqlite failed: {e}")))?;
        let db = Self {
            conn: Arc::new(Mutex::new(conn)),
        };
        db.init_schema()?;
        Ok(db)
    }

    pub fn open_in_memory() -> Result<Self, WhaleError> {
        let conn = Connection::open_in_memory()
            .map_err(|e| WhaleError::StorageError(format!("open in-memory sqlite failed: {e}")))?;
        let db = Self {
            conn: Arc::new(Mutex::new(conn)),
        };
        db.init_schema()?;
        Ok(db)
    }

    fn init_schema(&self) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        conn.execute_batch(
            r#"
            PRAGMA journal_mode = WAL;
            PRAGMA foreign_keys = ON;

            CREATE TABLE IF NOT EXISTS plugins (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                version TEXT NOT NULL,
                src_url TEXT,
                code TEXT NOT NULL,
                enabled INTEGER NOT NULL DEFAULT 1,
                user_vars_json TEXT NOT NULL DEFAULT '{}',
                meta_json TEXT NOT NULL DEFAULT '{}',
                updated_at INTEGER NOT NULL,
                deleted_at INTEGER
            );

            CREATE TABLE IF NOT EXISTS subscriptions (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                url TEXT NOT NULL,
                last_synced_at INTEGER,
                updated_at INTEGER NOT NULL,
                deleted_at INTEGER
            );

            CREATE TABLE IF NOT EXISTS tracks (
                uid TEXT PRIMARY KEY,
                plugin_id TEXT NOT NULL,
                raw_id TEXT NOT NULL,
                title TEXT NOT NULL,
                artist TEXT NOT NULL,
                album TEXT,
                duration_sec REAL,
                artwork_url TEXT,
                extra_json TEXT NOT NULL DEFAULT '{}'
            );

            CREATE TABLE IF NOT EXISTS playlists (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                cover_url TEXT,
                source_url TEXT,
                sort_order INTEGER NOT NULL DEFAULT 0,
                updated_at INTEGER NOT NULL,
                deleted_at INTEGER
            );

            CREATE TABLE IF NOT EXISTS playlist_tracks (
                playlist_id TEXT NOT NULL,
                track_uid TEXT NOT NULL,
                position INTEGER NOT NULL DEFAULT 0,
                added_at INTEGER NOT NULL,
                deleted_at INTEGER,
                PRIMARY KEY (playlist_id, track_uid)
            );

            CREATE TABLE IF NOT EXISTS favorites (
                track_uid TEXT PRIMARY KEY,
                added_at INTEGER NOT NULL,
                deleted_at INTEGER
            );

            CREATE TABLE IF NOT EXISTS play_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_uid TEXT NOT NULL,
                played_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS local_tracks (
                id TEXT PRIMARY KEY,
                file_path TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                artist TEXT NOT NULL,
                album TEXT,
                duration_sec REAL,
                file_size INTEGER NOT NULL,
                mtime INTEGER NOT NULL,
                format TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS download_tasks (
                id TEXT PRIMARY KEY,
                track_uid TEXT NOT NULL,
                quality TEXT NOT NULL,
                state TEXT NOT NULL,
                received_bytes INTEGER NOT NULL DEFAULT 0,
                total_bytes INTEGER,
                temp_path TEXT NOT NULL,
                final_path TEXT,
                error_msg TEXT,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS settings (
                key TEXT PRIMARY KEY,
                value_json TEXT NOT NULL,
                updated_at INTEGER NOT NULL
            );
            "#,
        )
        .map_err(|e| WhaleError::StorageError(format!("schema init failed: {e}")))?;
        Ok(())
    }

    fn lock_conn(&self) -> Result<std::sync::MutexGuard<'_, Connection>, WhaleError> {
        self.conn
            .lock()
            .map_err(|_| WhaleError::StorageError("sqlite mutex poisoned".to_string()))
    }

    // --- Plugins ---

    pub fn upsert_plugin(&self, plugin: &StoredPlugin) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let user_vars_json = serde_json::to_string(&plugin.user_vars)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        conn.execute(
            r#"
            INSERT INTO plugins (id, name, version, src_url, code, enabled, user_vars_json, meta_json, updated_at, deleted_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                version = excluded.version,
                src_url = excluded.src_url,
                code = excluded.code,
                enabled = excluded.enabled,
                user_vars_json = excluded.user_vars_json,
                meta_json = excluded.meta_json,
                updated_at = excluded.updated_at,
                deleted_at = excluded.deleted_at
            "#,
            params![
                plugin.id,
                plugin.name,
                plugin.version,
                plugin.src_url,
                plugin.code,
                if plugin.enabled { 1i64 } else { 0i64 },
                user_vars_json,
                plugin.meta_json,
                plugin.updated_at,
                plugin.deleted_at,
            ],
        )
        .map_err(|e| WhaleError::StorageError(format!("upsert_plugin failed: {e}")))?;
        Ok(())
    }

    pub fn get_plugin(&self, id: &str) -> Result<Option<StoredPlugin>, WhaleError> {
        let conn = self.lock_conn()?;
        let row = conn
            .query_row(
                "SELECT id, name, version, src_url, code, enabled, user_vars_json, meta_json, updated_at, deleted_at FROM plugins WHERE id = ?1 AND deleted_at IS NULL",
                params![id],
                Self::map_stored_plugin,
            )
            .optional()
            .map_err(|e| WhaleError::StorageError(format!("get_plugin failed: {e}")))?;
        Ok(row)
    }

    pub fn list_stored_plugins(&self, only_enabled: bool) -> Result<Vec<StoredPlugin>, WhaleError> {
        let conn = self.lock_conn()?;
        let sql = if only_enabled {
            "SELECT id, name, version, src_url, code, enabled, user_vars_json, meta_json, updated_at, deleted_at FROM plugins WHERE deleted_at IS NULL AND enabled = 1 ORDER BY name ASC"
        } else {
            "SELECT id, name, version, src_url, code, enabled, user_vars_json, meta_json, updated_at, deleted_at FROM plugins WHERE deleted_at IS NULL ORDER BY name ASC"
        };
        let mut stmt = conn
            .prepare(sql)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let rows = stmt
            .query_map([], Self::map_stored_plugin)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut out = Vec::new();
        for item in rows {
            out.push(item.map_err(|e| WhaleError::StorageError(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn list_plugins_meta(&self) -> Result<Vec<PluginMeta>, WhaleError> {
        let stored = self.list_stored_plugins(false)?;
        Ok(stored.into_iter().map(Self::to_plugin_meta).collect())
    }

    pub fn set_plugin_enabled(&self, id: &str, enabled: bool) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let now = Utc::now().timestamp_millis();
        let changed = conn
            .execute(
                "UPDATE plugins SET enabled = ?2, updated_at = ?3 WHERE id = ?1 AND deleted_at IS NULL",
                params![id, if enabled { 1i64 } else { 0i64 }, now],
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        if changed == 0 {
            return Err(WhaleError::StorageError(format!("plugin not found: {id}")));
        }
        Ok(())
    }

    pub fn set_plugin_user_vars(
        &self,
        id: &str,
        vars: &HashMap<String, String>,
    ) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let now = Utc::now().timestamp_millis();
        let vars_json =
            serde_json::to_string(vars).map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let changed = conn
            .execute(
                "UPDATE plugins SET user_vars_json = ?2, updated_at = ?3 WHERE id = ?1 AND deleted_at IS NULL",
                params![id, vars_json, now],
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        if changed == 0 {
            return Err(WhaleError::StorageError(format!("plugin not found: {id}")));
        }
        Ok(())
    }

    pub fn soft_delete_plugin(&self, id: &str) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let now = Utc::now().timestamp_millis();
        conn.execute(
            "UPDATE plugins SET deleted_at = ?2, updated_at = ?2 WHERE id = ?1",
            params![id, now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    pub fn collect_all_user_var_secrets(&self) -> Vec<String> {
        let Ok(plugins) = self.list_stored_plugins(false) else {
            return Vec::new();
        };
        plugins
            .into_iter()
            .flat_map(|p| p.user_vars.into_values())
            .collect()
    }

    fn map_stored_plugin(row: &rusqlite::Row<'_>) -> rusqlite::Result<StoredPlugin> {
        let vars_str: String = row.get(6)?;
        let user_vars: HashMap<String, String> =
            serde_json::from_str(&vars_str).unwrap_or_default();
        let enabled_i: i64 = row.get(5)?;
        Ok(StoredPlugin {
            id: row.get(0)?,
            name: row.get(1)?,
            version: row.get(2)?,
            src_url: row.get(3)?,
            code: row.get(4)?,
            enabled: enabled_i != 0,
            user_vars,
            meta_json: row.get(7)?,
            updated_at: row.get(8)?,
            deleted_at: row.get(9)?,
        })
    }

    pub fn to_plugin_meta(p: StoredPlugin) -> PluginMeta {
        #[derive(serde::Deserialize, Default)]
        #[serde(rename_all = "camelCase")]
        struct StoredMetaJson {
            #[serde(default)]
            author: Option<String>,
            #[serde(default)]
            supported_search_type: Vec<String>,
            #[serde(default)]
            capabilities: Vec<String>,
            #[serde(default)]
            user_variables: Vec<RawUserVariableSpec>,
        }
        let parsed: StoredMetaJson = serde_json::from_str(&p.meta_json).unwrap_or_default();
        PluginMeta {
            id: p.id,
            name: p.name,
            version: p.version,
            author: parsed.author,
            src_url: p.src_url,
            enabled: p.enabled,
            supported_search_types: if parsed.supported_search_type.is_empty() {
                vec!["music".to_string()]
            } else {
                parsed.supported_search_type
            },
            capabilities: parsed.capabilities,
            user_variables: parsed
                .user_variables
                .into_iter()
                .map(|uv| crate::models::UserVariableSpec {
                    name: uv.name.unwrap_or_else(|| uv.key.clone()),
                    key: uv.key,
                    hint: uv.hint,
                    secret: uv.secret.unwrap_or(false),
                })
                .collect(),
            user_vars_values: p.user_vars,
            updated_at: p.updated_at,
        }
    }

    // --- Subscriptions ---

    pub fn upsert_subscription(&self, sub: &Subscription) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        conn.execute(
            r#"
            INSERT INTO subscriptions (id, name, url, last_synced_at, updated_at, deleted_at)
            VALUES (?1, ?2, ?3, ?4, ?5, NULL)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                url = excluded.url,
                last_synced_at = excluded.last_synced_at,
                updated_at = excluded.updated_at,
                deleted_at = NULL
            "#,
            params![sub.id, sub.name, sub.url, sub.last_synced_at, sub.updated_at],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    pub fn list_subscriptions(&self) -> Result<Vec<Subscription>, WhaleError> {
        let conn = self.lock_conn()?;
        let mut stmt = conn
            .prepare("SELECT id, name, url, last_synced_at, updated_at FROM subscriptions WHERE deleted_at IS NULL ORDER BY updated_at DESC")
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let rows = stmt
            .query_map([], |row| {
                Ok(Subscription {
                    id: row.get(0)?,
                    name: row.get(1)?,
                    url: row.get(2)?,
                    last_synced_at: row.get(3)?,
                    updated_at: row.get(4)?,
                })
            })
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r.map_err(|e| WhaleError::StorageError(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn soft_delete_subscription(&self, id: &str) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let now = Utc::now().timestamp_millis();
        conn.execute(
            "UPDATE subscriptions SET deleted_at = ?2, updated_at = ?2 WHERE id = ?1",
            params![id, now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    // --- Tracks ---

    pub fn upsert_track(&self, track: &Track) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        Self::upsert_track_with_conn(&conn, track)
    }

    fn upsert_track_with_conn(conn: &Connection, track: &Track) -> Result<(), WhaleError> {
        conn.execute(
            r#"
            INSERT INTO tracks (uid, plugin_id, raw_id, title, artist, album, duration_sec, artwork_url, extra_json)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
            ON CONFLICT(uid) DO UPDATE SET
                title = excluded.title,
                artist = excluded.artist,
                album = COALESCE(excluded.album, tracks.album),
                duration_sec = COALESCE(excluded.duration_sec, tracks.duration_sec),
                artwork_url = COALESCE(excluded.artwork_url, tracks.artwork_url),
                extra_json = CASE WHEN excluded.extra_json != '' AND excluded.extra_json != '{}' THEN excluded.extra_json ELSE tracks.extra_json END
            "#,
            params![
                track.uid,
                track.plugin_id,
                track.raw_id,
                track.title,
                track.artist,
                track.album,
                track.duration_sec,
                track.artwork_url,
                track.extra_json,
            ],
        )
        .map_err(|e| WhaleError::StorageError(format!("upsert_track failed: {e}")))?;
        Ok(())
    }

    pub fn get_track(&self, uid: &str) -> Result<Option<Track>, WhaleError> {
        let conn = self.lock_conn()?;
        conn.query_row(
            "SELECT uid, plugin_id, raw_id, title, artist, album, duration_sec, artwork_url, extra_json FROM tracks WHERE uid = ?1",
            params![uid],
            Self::map_track,
        )
        .optional()
        .map_err(|e| WhaleError::StorageError(e.to_string()))
    }

    fn map_track(row: &rusqlite::Row<'_>) -> rusqlite::Result<Track> {
        Ok(Track {
            uid: row.get(0)?,
            plugin_id: row.get(1)?,
            raw_id: row.get(2)?,
            title: row.get(3)?,
            artist: row.get(4)?,
            album: row.get(5)?,
            duration_sec: row.get(6)?,
            artwork_url: row.get(7)?,
            extra_json: row.get(8)?,
        })
    }

    // --- Favorites & Play History ---

    pub fn toggle_favorite(&self, track: &Track) -> Result<bool, WhaleError> {
        let conn = self.lock_conn()?;
        Self::upsert_track_with_conn(&conn, track)?;
        let now = Utc::now().timestamp_millis();
        let existing: Option<Option<i64>> = conn
            .query_row(
                "SELECT deleted_at FROM favorites WHERE track_uid = ?1",
                params![track.uid],
                |row| row.get(0),
            )
            .optional()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;

        let is_now_fav = match existing {
            None => {
                conn.execute(
                    "INSERT INTO favorites (track_uid, added_at, deleted_at) VALUES (?1, ?2, NULL)",
                    params![track.uid, now],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                true
            }
            Some(Some(_deleted)) => {
                conn.execute(
                    "UPDATE favorites SET added_at = ?2, deleted_at = NULL WHERE track_uid = ?1",
                    params![track.uid, now],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                true
            }
            Some(None) => {
                conn.execute(
                    "UPDATE favorites SET deleted_at = ?2 WHERE track_uid = ?1",
                    params![track.uid, now],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                false
            }
        };
        Ok(is_now_fav)
    }

    pub fn list_favorites(&self) -> Result<Vec<Track>, WhaleError> {
        let conn = self.lock_conn()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT t.uid, t.plugin_id, t.raw_id, t.title, t.artist, t.album, t.duration_sec, t.artwork_url, t.extra_json
                FROM favorites f
                JOIN tracks t ON t.uid = f.track_uid
                WHERE f.deleted_at IS NULL
                ORDER BY f.added_at DESC
                "#,
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let rows = stmt
            .query_map([], Self::map_track)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r.map_err(|e| WhaleError::StorageError(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn record_play_history(&self, track: &Track) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        Self::upsert_track_with_conn(&conn, track)?;
        let now = Utc::now().timestamp_millis();
        conn.execute(
            "INSERT INTO play_history (track_uid, played_at) VALUES (?1, ?2)",
            params![track.uid, now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    pub fn list_play_history(&self, limit: usize) -> Result<Vec<Track>, WhaleError> {
        let conn = self.lock_conn()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT t.uid, t.plugin_id, t.raw_id, t.title, t.artist, t.album, t.duration_sec, t.artwork_url, t.extra_json
                FROM play_history h
                JOIN tracks t ON t.uid = h.track_uid
                ORDER BY h.played_at DESC
                LIMIT ?1
                "#,
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let rows = stmt
            .query_map(params![limit as i64], Self::map_track)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r.map_err(|e| WhaleError::StorageError(e.to_string()))?);
        }
        Ok(out)
    }

    // --- Playlists ---

    pub fn create_playlist(
        &self,
        id: &str,
        name: &str,
        cover_url: Option<&str>,
        source_url: Option<&str>,
    ) -> Result<Playlist, WhaleError> {
        let conn = self.lock_conn()?;
        let now = Utc::now().timestamp_millis();
        let next_order: i64 = conn
            .query_row("SELECT COALESCE(MAX(sort_order), 0) + 1 FROM playlists", [], |r| r.get(0))
            .unwrap_or(1);
        conn.execute(
            "INSERT INTO playlists (id, name, cover_url, source_url, sort_order, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, NULL)",
            params![id, name, cover_url, source_url, next_order, now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(Playlist {
            id: id.to_string(),
            name: name.to_string(),
            cover_url: cover_url.map(String::from),
            source_url: source_url.map(String::from),
            sort_order: next_order,
            track_count: 0,
            updated_at: now,
        })
    }

    pub fn list_playlists(&self) -> Result<Vec<Playlist>, WhaleError> {
        let conn = self.lock_conn()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT p.id, p.name, p.cover_url, p.source_url, p.sort_order, p.updated_at,
                       (SELECT COUNT(*) FROM playlist_tracks pt WHERE pt.playlist_id = p.id AND pt.deleted_at IS NULL) AS cnt
                FROM playlists p
                WHERE p.deleted_at IS NULL
                ORDER BY p.sort_order ASC, p.updated_at DESC
                "#,
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let rows = stmt
            .query_map([], |row| {
                let cnt: i64 = row.get(6)?;
                Ok(Playlist {
                    id: row.get(0)?,
                    name: row.get(1)?,
                    cover_url: row.get(2)?,
                    source_url: row.get(3)?,
                    sort_order: row.get(4)?,
                    updated_at: row.get(5)?,
                    track_count: cnt.max(0) as usize,
                })
            })
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r.map_err(|e| WhaleError::StorageError(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn add_tracks_to_playlist(
        &self,
        playlist_id: &str,
        tracks: &[Track],
    ) -> Result<(), WhaleError> {
        let mut conn = self.lock_conn()?;
        let tx = conn
            .transaction()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let now = Utc::now().timestamp_millis();
        let mut pos: i64 = tx
            .query_row(
                "SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_tracks WHERE playlist_id = ?1 AND deleted_at IS NULL",
                params![playlist_id],
                |r| r.get(0),
            )
            .unwrap_or(0);
        for track in tracks {
            Self::upsert_track_with_conn(&tx, track)?;
            tx.execute(
                r#"
                INSERT INTO playlist_tracks (playlist_id, track_uid, position, added_at, deleted_at)
                VALUES (?1, ?2, ?3, ?4, NULL)
                ON CONFLICT(playlist_id, track_uid) DO UPDATE SET
                    position = excluded.position,
                    added_at = excluded.added_at,
                    deleted_at = NULL
                "#,
                params![playlist_id, track.uid, pos, now],
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            pos += 1;
        }
        tx.execute(
            "UPDATE playlists SET updated_at = ?2 WHERE id = ?1",
            params![playlist_id, now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        tx.commit()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    pub fn get_playlist_tracks(&self, playlist_id: &str) -> Result<Vec<Track>, WhaleError> {
        let conn = self.lock_conn()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT t.uid, t.plugin_id, t.raw_id, t.title, t.artist, t.album, t.duration_sec, t.artwork_url, t.extra_json
                FROM playlist_tracks pt
                JOIN tracks t ON t.uid = pt.track_uid
                WHERE pt.playlist_id = ?1 AND pt.deleted_at IS NULL
                ORDER BY pt.position ASC
                "#,
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let rows = stmt
            .query_map(params![playlist_id], Self::map_track)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r.map_err(|e| WhaleError::StorageError(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn soft_delete_playlist(&self, id: &str) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let now = Utc::now().timestamp_millis();
        conn.execute(
            "UPDATE playlists SET deleted_at = ?2, updated_at = ?2 WHERE id = ?1",
            params![id, now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    // --- Local Tracks ---

    pub fn upsert_local_track(&self, lt: &LocalTrack) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        conn.execute(
            r#"
            INSERT INTO local_tracks (id, file_path, title, artist, album, duration_sec, file_size, mtime, format)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
            ON CONFLICT(file_path) DO UPDATE SET
                title = excluded.title,
                artist = excluded.artist,
                album = excluded.album,
                duration_sec = excluded.duration_sec,
                file_size = excluded.file_size,
                mtime = excluded.mtime,
                format = excluded.format
            "#,
            params![
                lt.id,
                lt.file_path,
                lt.title,
                lt.artist,
                lt.album,
                lt.duration_sec,
                lt.file_size as i64,
                lt.mtime,
                lt.format,
            ],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    pub fn prune_missing_local_tracks_under(
        &self,
        dir_prefix: &str,
        present_paths: &[String],
    ) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let mut stmt = conn
            .prepare("SELECT id, file_path FROM local_tracks WHERE file_path LIKE ?1")
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let prefix_pattern = format!("{}%", dir_prefix);
        let rows = stmt
            .query_map(params![prefix_pattern], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut to_delete = Vec::new();
        for r in rows {
            let (id, path) = r.map_err(|e| WhaleError::StorageError(e.to_string()))?;
            if !present_paths.contains(&path) {
                to_delete.push(id);
            }
        }
        drop(stmt);
        for id in to_delete {
            conn.execute("DELETE FROM local_tracks WHERE id = ?1", params![id])
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        }
        Ok(())
    }

    pub fn list_local_tracks(&self) -> Result<Vec<LocalTrack>, WhaleError> {
        let conn = self.lock_conn()?;
        let mut stmt = conn
            .prepare("SELECT id, file_path, title, artist, album, duration_sec, file_size, mtime, format FROM local_tracks ORDER BY title ASC")
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let rows = stmt
            .query_map([], |row| {
                let sz: i64 = row.get(6)?;
                Ok(LocalTrack {
                    id: row.get(0)?,
                    file_path: row.get(1)?,
                    title: row.get(2)?,
                    artist: row.get(3)?,
                    album: row.get(4)?,
                    duration_sec: row.get(5)?,
                    file_size: sz.max(0) as u64,
                    mtime: row.get(7)?,
                    format: row.get(8)?,
                })
            })
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r.map_err(|e| WhaleError::StorageError(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn find_local_track_for(&self, title: &str, artist: &str) -> Result<Option<LocalTrack>, WhaleError> {
        let all = self.list_local_tracks()?;
        let t_norm = title.trim().to_ascii_lowercase();
        let a_norm = artist.trim().to_ascii_lowercase();
        Ok(all.into_iter().find(|lt| {
            lt.title.trim().to_ascii_lowercase() == t_norm
                && (a_norm.is_empty()
                    || lt.artist.trim().to_ascii_lowercase().contains(&a_norm)
                    || a_norm.contains(&lt.artist.trim().to_ascii_lowercase()))
        }))
    }

    // --- Download Tasks ---

    pub fn insert_download_task(&self, task: &DownloadTask) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        conn.execute(
            r#"
            INSERT INTO download_tasks (id, track_uid, quality, state, received_bytes, total_bytes, temp_path, final_path, error_msg, created_at, updated_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
            "#,
            params![
                task.id,
                task.track_uid,
                task.quality.as_str(),
                task.state.as_str(),
                task.received_bytes as i64,
                task.total_bytes.map(|b| b as i64),
                task.temp_path,
                task.final_path,
                task.error_msg,
                task.created_at,
                task.updated_at,
            ],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    pub fn update_download_task_progress(
        &self,
        id: &str,
        received_bytes: u64,
        total_bytes: Option<u64>,
    ) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let now = Utc::now().timestamp_millis();
        conn.execute(
            "UPDATE download_tasks SET received_bytes = ?2, total_bytes = COALESCE(?3, total_bytes), updated_at = ?4 WHERE id = ?1",
            params![id, received_bytes as i64, total_bytes.map(|b| b as i64), now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    pub fn update_download_task_state(
        &self,
        id: &str,
        state: DownloadState,
        final_path: Option<&str>,
        error_msg: Option<&str>,
    ) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let now = Utc::now().timestamp_millis();
        conn.execute(
            "UPDATE download_tasks SET state = ?2, final_path = COALESCE(?3, final_path), error_msg = ?4, updated_at = ?5 WHERE id = ?1",
            params![id, state.as_str(), final_path, error_msg, now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    pub fn get_download_task(&self, id: &str) -> Result<Option<DownloadTask>, WhaleError> {
        let conn = self.lock_conn()?;
        conn.query_row(
            r#"
            SELECT d.id, d.track_uid, COALESCE(t.title, ''), COALESCE(t.artist, ''), d.quality, d.state,
                   d.received_bytes, d.total_bytes, d.temp_path, d.final_path, d.error_msg, d.created_at, d.updated_at
            FROM download_tasks d
            LEFT JOIN tracks t ON t.uid = d.track_uid
            WHERE d.id = ?1
            "#,
            params![id],
            Self::map_download_task,
        )
        .optional()
        .map_err(|e| WhaleError::StorageError(e.to_string()))
    }

    pub fn list_download_tasks(&self) -> Result<Vec<DownloadTask>, WhaleError> {
        let conn = self.lock_conn()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT d.id, d.track_uid, COALESCE(t.title, ''), COALESCE(t.artist, ''), d.quality, d.state,
                       d.received_bytes, d.total_bytes, d.temp_path, d.final_path, d.error_msg, d.created_at, d.updated_at
                FROM download_tasks d
                LEFT JOIN tracks t ON t.uid = d.track_uid
                ORDER BY d.created_at DESC
                "#,
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let rows = stmt
            .query_map([], Self::map_download_task)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r.map_err(|e| WhaleError::StorageError(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn find_completed_download(&self, track_uid: &str) -> Result<Option<DownloadTask>, WhaleError> {
        let conn = self.lock_conn()?;
        conn.query_row(
            r#"
            SELECT d.id, d.track_uid, COALESCE(t.title, ''), COALESCE(t.artist, ''), d.quality, d.state,
                   d.received_bytes, d.total_bytes, d.temp_path, d.final_path, d.error_msg, d.created_at, d.updated_at
            FROM download_tasks d
            LEFT JOIN tracks t ON t.uid = d.track_uid
            WHERE d.track_uid = ?1 AND d.state = 'completed' AND d.final_path IS NOT NULL
            ORDER BY d.updated_at DESC
            LIMIT 1
            "#,
            params![track_uid],
            Self::map_download_task,
        )
        .optional()
        .map_err(|e| WhaleError::StorageError(e.to_string()))
    }

    pub fn has_active_or_completed_download(
        &self,
        track_uid: &str,
        quality: AudioQuality,
    ) -> Result<Option<DownloadTask>, WhaleError> {
        let conn = self.lock_conn()?;
        conn.query_row(
            r#"
            SELECT d.id, d.track_uid, COALESCE(t.title, ''), COALESCE(t.artist, ''), d.quality, d.state,
                   d.received_bytes, d.total_bytes, d.temp_path, d.final_path, d.error_msg, d.created_at, d.updated_at
            FROM download_tasks d
            LEFT JOIN tracks t ON t.uid = d.track_uid
            WHERE d.track_uid = ?1 AND d.quality = ?2 AND d.state IN ('pending', 'downloading', 'paused', 'completed')
            LIMIT 1
            "#,
            params![track_uid, quality.as_str()],
            Self::map_download_task,
        )
        .optional()
        .map_err(|e| WhaleError::StorageError(e.to_string()))
    }

    fn map_download_task(row: &rusqlite::Row<'_>) -> rusqlite::Result<DownloadTask> {
        let q_str: String = row.get(4)?;
        let st_str: String = row.get(5)?;
        let recv: i64 = row.get(6)?;
        let total: Option<i64> = row.get(7)?;
        Ok(DownloadTask {
            id: row.get(0)?,
            track_uid: row.get(1)?,
            title: row.get(2)?,
            artist: row.get(3)?,
            quality: AudioQuality::from_str_lossy(&q_str),
            state: DownloadState::from_str(&st_str),
            received_bytes: recv.max(0) as u64,
            total_bytes: total.map(|b| b.max(0) as u64),
            temp_path: row.get(8)?,
            final_path: row.get(9)?,
            error_msg: row.get(10)?,
            created_at: row.get(11)?,
            updated_at: row.get(12)?,
        })
    }

    // --- Settings ---

    pub fn get_settings(&self) -> Result<AppSettings, WhaleError> {
        let conn = self.lock_conn()?;
        let val: Option<String> = conn
            .query_row(
                "SELECT value_json FROM settings WHERE key = 'app_settings'",
                [],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        match val {
            Some(json) => Ok(serde_json::from_str(&json).unwrap_or_default()),
            None => Ok(AppSettings::default()),
        }
    }

    pub fn save_settings(&self, settings: &AppSettings) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let now = Utc::now().timestamp_millis();
        let json = serde_json::to_string(settings)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        conn.execute(
            r#"
            INSERT INTO settings (key, value_json, updated_at)
            VALUES ('app_settings', ?1, ?2)
            ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at
            "#,
            params![json, now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    // --- LAN Sync & Offline Backup Snapshot + LWW Tombstone Merge ---

    pub fn export_sync_snapshot(&self) -> Result<SyncSnapshot, WhaleError> {
        let conn = self.lock_conn()?;
        let now = Utc::now().timestamp_millis();
        let cutoff = now - TOMBSTONE_RETENTION_MS;

        let mut plugins = Vec::new();
        {
            let mut stmt = conn
                .prepare("SELECT id, name, version, src_url, code, enabled, user_vars_json, updated_at, deleted_at FROM plugins WHERE deleted_at IS NULL OR deleted_at >= ?1")
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map(params![cutoff], |r| {
                    Ok(SyncPluginRecord {
                        id: r.get(0)?,
                        name: r.get(1)?,
                        version: r.get(2)?,
                        src_url: r.get(3)?,
                        code: r.get(4)?,
                        enabled: r.get::<_, i64>(5)? != 0,
                        user_vars_json: r.get(6)?,
                        updated_at: r.get(7)?,
                        deleted_at: r.get(8)?,
                    })
                })
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for row in rows {
                plugins.push(row.map_err(|e| WhaleError::StorageError(e.to_string()))?);
            }
        }

        let mut subscriptions = Vec::new();
        {
            let mut stmt = conn
                .prepare("SELECT id, name, url, last_synced_at, updated_at, deleted_at FROM subscriptions WHERE deleted_at IS NULL OR deleted_at >= ?1")
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map(params![cutoff], |r| {
                    Ok(SyncSubscriptionRecord {
                        id: r.get(0)?,
                        name: r.get(1)?,
                        url: r.get(2)?,
                        last_synced_at: r.get(3)?,
                        updated_at: r.get(4)?,
                        deleted_at: r.get(5)?,
                    })
                })
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for row in rows {
                subscriptions.push(row.map_err(|e| WhaleError::StorageError(e.to_string()))?);
            }
        }

        let mut tracks = Vec::new();
        {
            let mut stmt = conn
                .prepare("SELECT uid, plugin_id, raw_id, title, artist, album, duration_sec, artwork_url, extra_json FROM tracks")
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map([], Self::map_track)
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for row in rows {
                tracks.push(row.map_err(|e| WhaleError::StorageError(e.to_string()))?);
            }
        }

        let mut playlists = Vec::new();
        {
            let mut stmt = conn
                .prepare("SELECT id, name, cover_url, source_url, sort_order, updated_at, deleted_at FROM playlists WHERE deleted_at IS NULL OR deleted_at >= ?1")
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map(params![cutoff], |r| {
                    Ok(SyncPlaylistRecord {
                        id: r.get(0)?,
                        name: r.get(1)?,
                        cover_url: r.get(2)?,
                        source_url: r.get(3)?,
                        sort_order: r.get(4)?,
                        updated_at: r.get(5)?,
                        deleted_at: r.get(6)?,
                    })
                })
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for row in rows {
                playlists.push(row.map_err(|e| WhaleError::StorageError(e.to_string()))?);
            }
        }

        let mut playlist_tracks = Vec::new();
        {
            let mut stmt = conn
                .prepare("SELECT playlist_id, track_uid, position, added_at, deleted_at FROM playlist_tracks WHERE deleted_at IS NULL OR deleted_at >= ?1")
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map(params![cutoff], |r| {
                    Ok(SyncPlaylistTrackRecord {
                        playlist_id: r.get(0)?,
                        track_uid: r.get(1)?,
                        position: r.get(2)?,
                        added_at: r.get(3)?,
                        deleted_at: r.get(4)?,
                    })
                })
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for row in rows {
                playlist_tracks.push(row.map_err(|e| WhaleError::StorageError(e.to_string()))?);
            }
        }

        let mut favorites = Vec::new();
        {
            let mut stmt = conn
                .prepare("SELECT track_uid, added_at, deleted_at FROM favorites WHERE deleted_at IS NULL OR deleted_at >= ?1")
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map(params![cutoff], |r| {
                    Ok(SyncFavoriteRecord {
                        track_uid: r.get(0)?,
                        added_at: r.get(1)?,
                        deleted_at: r.get(2)?,
                    })
                })
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for row in rows {
                favorites.push(row.map_err(|e| WhaleError::StorageError(e.to_string()))?);
            }
        }

        let mut settings = Vec::new();
        {
            let mut stmt = conn
                .prepare("SELECT key, value_json, updated_at FROM settings")
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map([], |r| {
                    Ok(SyncSettingRecord {
                        key: r.get(0)?,
                        value_json: r.get(1)?,
                        updated_at: r.get(2)?,
                    })
                })
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for row in rows {
                settings.push(row.map_err(|e| WhaleError::StorageError(e.to_string()))?);
            }
        }

        Ok(SyncSnapshot {
            schema_version: 1,
            generated_at_ms: now,
            plugins,
            subscriptions,
            tracks,
            playlists,
            playlist_tracks,
            favorites,
            settings,
        })
    }

    /// Atomically merges a remote snapshot using Last-Write-Wins (by `updated_at` /
    /// `max(added_at, deleted_at)`) and 30-day soft-delete tombstones.
    pub fn merge_sync_snapshot(&self, remote: &SyncSnapshot) -> Result<MergeCounts, WhaleError> {
        let mut conn = self.lock_conn()?;
        let tx = conn
            .transaction()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let now = Utc::now().timestamp_millis();
        let prune_before = now - TOMBSTONE_RETENTION_MS;
        let mut counts = MergeCounts {
            plugins: 0,
            subscriptions: 0,
            playlists: 0,
            favorites: 0,
            settings: 0,
        };

        for t in &remote.tracks {
            Self::upsert_track_with_conn(&tx, t)?;
        }

        for rp in &remote.plugins {
            let local_ts: Option<i64> = tx
                .query_row(
                    "SELECT MAX(updated_at, COALESCE(deleted_at, 0)) FROM plugins WHERE id = ?1",
                    params![rp.id],
                    |r| r.get(0),
                )
                .optional()
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let remote_ts = rp.updated_at.max(rp.deleted_at.unwrap_or(0));
            if local_ts.map(|l| remote_ts > l).unwrap_or(true) {
                tx.execute(
                    r#"
                    INSERT INTO plugins (id, name, version, src_url, code, enabled, user_vars_json, meta_json, updated_at, deleted_at)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, '{}', ?8, ?9)
                    ON CONFLICT(id) DO UPDATE SET
                        name = excluded.name,
                        version = excluded.version,
                        src_url = excluded.src_url,
                        code = excluded.code,
                        enabled = excluded.enabled,
                        user_vars_json = excluded.user_vars_json,
                        updated_at = excluded.updated_at,
                        deleted_at = excluded.deleted_at
                    "#,
                    params![
                        rp.id,
                        rp.name,
                        rp.version,
                        rp.src_url,
                        rp.code,
                        if rp.enabled { 1i64 } else { 0i64 },
                        rp.user_vars_json,
                        rp.updated_at,
                        rp.deleted_at,
                    ],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                counts.plugins += 1;
            }
        }

        for rs in &remote.subscriptions {
            let local_ts: Option<i64> = tx
                .query_row(
                    "SELECT MAX(updated_at, COALESCE(deleted_at, 0)) FROM subscriptions WHERE id = ?1",
                    params![rs.id],
                    |r| r.get(0),
                )
                .optional()
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let remote_ts = rs.updated_at.max(rs.deleted_at.unwrap_or(0));
            if local_ts.map(|l| remote_ts > l).unwrap_or(true) {
                tx.execute(
                    r#"
                    INSERT INTO subscriptions (id, name, url, last_synced_at, updated_at, deleted_at)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                    ON CONFLICT(id) DO UPDATE SET
                        name = excluded.name,
                        url = excluded.url,
                        last_synced_at = excluded.last_synced_at,
                        updated_at = excluded.updated_at,
                        deleted_at = excluded.deleted_at
                    "#,
                    params![
                        rs.id,
                        rs.name,
                        rs.url,
                        rs.last_synced_at,
                        rs.updated_at,
                        rs.deleted_at,
                    ],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                counts.subscriptions += 1;
            }
        }

        for rpl in &remote.playlists {
            let local_ts: Option<i64> = tx
                .query_row(
                    "SELECT MAX(updated_at, COALESCE(deleted_at, 0)) FROM playlists WHERE id = ?1",
                    params![rpl.id],
                    |r| r.get(0),
                )
                .optional()
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let remote_ts = rpl.updated_at.max(rpl.deleted_at.unwrap_or(0));
            if local_ts.map(|l| remote_ts > l).unwrap_or(true) {
                tx.execute(
                    r#"
                    INSERT INTO playlists (id, name, cover_url, source_url, sort_order, updated_at, deleted_at)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
                    ON CONFLICT(id) DO UPDATE SET
                        name = excluded.name,
                        cover_url = excluded.cover_url,
                        source_url = excluded.source_url,
                        sort_order = excluded.sort_order,
                        updated_at = excluded.updated_at,
                        deleted_at = excluded.deleted_at
                    "#,
                    params![
                        rpl.id,
                        rpl.name,
                        rpl.cover_url,
                        rpl.source_url,
                        rpl.sort_order,
                        rpl.updated_at,
                        rpl.deleted_at,
                    ],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                counts.playlists += 1;
            }
        }

        for rpt in &remote.playlist_tracks {
            let local_ts: Option<i64> = tx
                .query_row(
                    "SELECT MAX(added_at, COALESCE(deleted_at, 0)) FROM playlist_tracks WHERE playlist_id = ?1 AND track_uid = ?2",
                    params![rpt.playlist_id, rpt.track_uid],
                    |r| r.get(0),
                )
                .optional()
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let remote_ts = rpt.added_at.max(rpt.deleted_at.unwrap_or(0));
            if local_ts.map(|l| remote_ts > l).unwrap_or(true) {
                tx.execute(
                    r#"
                    INSERT INTO playlist_tracks (playlist_id, track_uid, position, added_at, deleted_at)
                    VALUES (?1, ?2, ?3, ?4, ?5)
                    ON CONFLICT(playlist_id, track_uid) DO UPDATE SET
                        position = excluded.position,
                        added_at = excluded.added_at,
                        deleted_at = excluded.deleted_at
                    "#,
                    params![
                        rpt.playlist_id,
                        rpt.track_uid,
                        rpt.position,
                        rpt.added_at,
                        rpt.deleted_at,
                    ],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            }
        }

        for rfav in &remote.favorites {
            let local_ts: Option<i64> = tx
                .query_row(
                    "SELECT MAX(added_at, COALESCE(deleted_at, 0)) FROM favorites WHERE track_uid = ?1",
                    params![rfav.track_uid],
                    |r| r.get(0),
                )
                .optional()
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let remote_ts = rfav.added_at.max(rfav.deleted_at.unwrap_or(0));
            if local_ts.map(|l| remote_ts > l).unwrap_or(true) {
                tx.execute(
                    r#"
                    INSERT INTO favorites (track_uid, added_at, deleted_at)
                    VALUES (?1, ?2, ?3)
                    ON CONFLICT(track_uid) DO UPDATE SET
                        added_at = excluded.added_at,
                        deleted_at = excluded.deleted_at
                    "#,
                    params![rfav.track_uid, rfav.added_at, rfav.deleted_at],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                counts.favorites += 1;
            }
        }

        for rset in &remote.settings {
            let local_ts: Option<i64> = tx
                .query_row(
                    "SELECT updated_at FROM settings WHERE key = ?1",
                    params![rset.key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            if local_ts.map(|l| rset.updated_at > l).unwrap_or(true) {
                tx.execute(
                    r#"
                    INSERT INTO settings (key, value_json, updated_at)
                    VALUES (?1, ?2, ?3)
                    ON CONFLICT(key) DO UPDATE SET
                        value_json = excluded.value_json,
                        updated_at = excluded.updated_at
                    "#,
                    params![rset.key, rset.value_json, rset.updated_at],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                counts.settings += 1;
            }
        }

        // Purge expired soft-delete tombstones (> 30 days old).
        tx.execute("DELETE FROM plugins WHERE deleted_at IS NOT NULL AND deleted_at < ?1", params![prune_before])
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        tx.execute("DELETE FROM subscriptions WHERE deleted_at IS NOT NULL AND deleted_at < ?1", params![prune_before])
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        tx.execute("DELETE FROM playlists WHERE deleted_at IS NOT NULL AND deleted_at < ?1", params![prune_before])
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        tx.execute("DELETE FROM playlist_tracks WHERE deleted_at IS NOT NULL AND deleted_at < ?1", params![prune_before])
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        tx.execute("DELETE FROM favorites WHERE deleted_at IS NOT NULL AND deleted_at < ?1", params![prune_before])
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;

        tx.commit()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(counts)
    }
}
