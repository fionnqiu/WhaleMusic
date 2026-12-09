use crate::builtin::stored_builtin_by_id;
use crate::error::WhaleError;
use crate::models::{
    AppSettings, AudioQuality, DownloadState, DownloadTask, LocalTrack, Playlist, PluginMeta,
    SyncFavoriteRecord, SyncPlaylistRecord, SyncPlaylistTrackRecord, SyncPluginRecord,
    SyncSettingRecord, SyncSnapshot, Track,
};
use crate::platforms::{canonical_platform_id, is_builtin_platform};
use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use base64::Engine as _;
use chrono::Utc;
use rand::RngCore;
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::{Arc, Mutex};
use whale_plugin_runtime::{looks_like_lx_source, RawUserVariableSpec};

const TOMBSTONE_RETENTION_MS: i64 = 30 * 24 * 60 * 60 * 1000;
const ENC_USER_VARS_PREFIX: &str = "enc:v1:";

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
    pub priority: i32,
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
    /// Optional 256-bit AES-GCM key for encrypting sensitive `user_vars_json` (cookies/tokens) at rest.
    user_vars_cipher_key: Option<[u8; 32]>,
}

impl Database {
    pub fn open<P: AsRef<Path>>(path: P) -> Result<Self, WhaleError> {
        Self::open_with_secret_key(path, None)
    }

    /// Opens the SQLite database and optionally enables AES-256-GCM encryption for `user_vars_json`.
    pub fn open_with_secret_key<P: AsRef<Path>>(
        path: P,
        secret_key_hex: Option<&str>,
    ) -> Result<Self, WhaleError> {
        if let Some(parent) = path.as_ref().parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| WhaleError::StorageError(format!("create db dir failed: {e}")))?;
            }
        }
        let cipher_key = Self::parse_secret_key_hex(secret_key_hex)?;
        let conn = Connection::open(path)
            .map_err(|e| WhaleError::StorageError(format!("open sqlite failed: {e}")))?;
        let db = Self {
            conn: Arc::new(Mutex::new(conn)),
            user_vars_cipher_key: cipher_key,
        };
        db.init_schema()?;
        db.migrate_plaintext_user_vars()?;
        Ok(db)
    }

    pub fn open_in_memory() -> Result<Self, WhaleError> {
        Self::open_in_memory_with_secret_key(None)
    }

    pub fn open_in_memory_with_secret_key(
        secret_key_hex: Option<&str>,
    ) -> Result<Self, WhaleError> {
        let cipher_key = Self::parse_secret_key_hex(secret_key_hex)?;
        let conn = Connection::open_in_memory()
            .map_err(|e| WhaleError::StorageError(format!("open in-memory sqlite failed: {e}")))?;
        let db = Self {
            conn: Arc::new(Mutex::new(conn)),
            user_vars_cipher_key: cipher_key,
        };
        db.init_schema()?;
        Ok(db)
    }

    fn parse_secret_key_hex(secret_key_hex: Option<&str>) -> Result<Option<[u8; 32]>, WhaleError> {
        let Some(raw) = secret_key_hex.map(str::trim).filter(|s| !s.is_empty()) else {
            return Ok(None);
        };
        let bytes = hex::decode(raw)
            .map_err(|e| WhaleError::StorageError(format!("invalid secret_key_hex: {e}")))?;
        if bytes.len() != 32 {
            return Err(WhaleError::StorageError(format!(
                "secret_key_hex must decode to 32 bytes, got {}",
                bytes.len()
            )));
        }
        let mut key = [0u8; 32];
        key.copy_from_slice(&bytes);
        Ok(Some(key))
    }

    fn encode_user_vars_with_key(
        key: Option<&[u8; 32]>,
        vars: &HashMap<String, String>,
    ) -> Result<String, WhaleError> {
        let plain =
            serde_json::to_string(vars).map_err(|e| WhaleError::StorageError(e.to_string()))?;
        if vars.is_empty() {
            return Ok(plain);
        }
        let Some(key_bytes) = key else {
            return Ok(plain);
        };
        let cipher = Aes256Gcm::new_from_slice(key_bytes)
            .map_err(|e| WhaleError::StorageError(format!("cipher init failed: {e}")))?;
        let mut nonce_bytes = [0u8; 12];
        rand::thread_rng().fill_bytes(&mut nonce_bytes);
        let nonce = Nonce::from_slice(&nonce_bytes);
        let ciphertext = cipher
            .encrypt(nonce, plain.as_bytes())
            .map_err(|e| WhaleError::StorageError(format!("encrypt user_vars failed: {e}")))?;
        let mut combined = Vec::with_capacity(12 + ciphertext.len());
        combined.extend_from_slice(&nonce_bytes);
        combined.extend_from_slice(&ciphertext);
        let encoded = base64::engine::general_purpose::STANDARD.encode(&combined);
        Ok(format!("{ENC_USER_VARS_PREFIX}{encoded}"))
    }

    fn decode_user_vars_with_key(key: Option<&[u8; 32]>, raw: &str) -> HashMap<String, String> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return HashMap::new();
        }
        if let Some(payload) = trimmed.strip_prefix(ENC_USER_VARS_PREFIX) {
            let Some(key_bytes) = key else {
                return HashMap::new();
            };
            let Ok(combined) = base64::engine::general_purpose::STANDARD.decode(payload) else {
                return HashMap::new();
            };
            if combined.len() <= 12 {
                return HashMap::new();
            }
            let (nonce_bytes, ciphertext) = combined.split_at(12);
            let Ok(cipher) = Aes256Gcm::new_from_slice(key_bytes) else {
                return HashMap::new();
            };
            let Ok(plain) = cipher.decrypt(Nonce::from_slice(nonce_bytes), ciphertext) else {
                return HashMap::new();
            };
            return serde_json::from_slice(&plain).unwrap_or_default();
        }
        serde_json::from_str(trimmed).unwrap_or_default()
    }

    fn encode_user_vars(&self, vars: &HashMap<String, String>) -> Result<String, WhaleError> {
        Self::encode_user_vars_with_key(self.user_vars_cipher_key.as_ref(), vars)
    }

    /// Re-encrypts any legacy non-empty plaintext `user_vars_json` rows in place when a key is active.
    fn migrate_plaintext_user_vars(&self) -> Result<(), WhaleError> {
        let Some(key) = self.user_vars_cipher_key else {
            return Ok(());
        };
        let conn = self.lock_conn()?;
        let mut to_migrate: Vec<(String, String)> = Vec::new();
        {
            let mut stmt = conn
                .prepare("SELECT id, user_vars_json FROM plugins")
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for row in rows {
                let (id, raw) = row.map_err(|e| WhaleError::StorageError(e.to_string()))?;
                let trimmed = raw.trim();
                if !trimmed.is_empty()
                    && trimmed != "{}"
                    && !trimmed.starts_with(ENC_USER_VARS_PREFIX)
                {
                    let parsed: HashMap<String, String> =
                        serde_json::from_str(trimmed).unwrap_or_default();
                    if !parsed.is_empty() {
                        let enc = Self::encode_user_vars_with_key(Some(&key), &parsed)?;
                        to_migrate.push((id, enc));
                    }
                }
            }
        }
        for (id, enc) in to_migrate {
            conn.execute(
                "UPDATE plugins SET user_vars_json = ?2 WHERE id = ?1",
                params![id, enc],
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        }
        Ok(())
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
                priority INTEGER NOT NULL DEFAULT 100,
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

        Self::ensure_plugins_priority_column(&conn)?;
        self.migrate_legacy_musicfree_to_lx(&conn)?;
        Ok(())
    }

    fn ensure_plugins_priority_column(conn: &Connection) -> Result<(), WhaleError> {
        let mut stmt = conn
            .prepare("PRAGMA table_info(plugins)")
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let cols: Vec<String> = stmt
            .query_map([], |row| row.get::<_, String>(1))
            .map_err(|e| WhaleError::StorageError(e.to_string()))?
            .filter_map(Result::ok)
            .collect();
        if !cols.iter().any(|c| c == "priority") {
            conn.execute(
                "ALTER TABLE plugins ADD COLUMN priority INTEGER NOT NULL DEFAULT 100",
                [],
            )
            .map_err(|e| WhaleError::StorageError(format!("add priority column failed: {e}")))?;
        }
        Ok(())
    }

    /// Smoothly migrates legacy MusicFree-era records (`builtin_netease` /
    /// `builtin_qq` tracks, favorites, playlists, history, downloads) onto
    /// canonical LX platform ids (`wy` / `tx`), and soft-deletes legacy
    /// MusicFree JS plugins and subscriptions. Idempotent across restarts.
    fn migrate_legacy_musicfree_to_lx(&self, conn: &Connection) -> Result<(), WhaleError> {
        let now = Utc::now().timestamp_millis();
        conn.execute_batch("BEGIN IMMEDIATE;")
            .map_err(|e| WhaleError::StorageError(format!("migration begin failed: {e}")))?;

        let result = (|| -> Result<(), WhaleError> {
            // 1. Migrate legacy built-in plugin rows (`builtin_netease` -> `wy`, `builtin_qq` -> `tx`).
            for (old_id, new_id) in [("builtin_netease", "wy"), ("builtin_qq", "tx")] {
                let old_row = conn
                    .query_row(
                        "SELECT id, name, version, src_url, code, enabled, user_vars_json, meta_json, priority, updated_at, deleted_at FROM plugins WHERE id = ?1",
                        params![old_id],
                        |r| Self::map_stored_plugin_with_key(r, self.user_vars_cipher_key.as_ref()),
                    )
                    .optional()
                    .map_err(|e| WhaleError::StorageError(e.to_string()))?;

                if let Some(old_plugin) = old_row {
                    let has_new: bool = conn
                        .query_row(
                            "SELECT 1 FROM plugins WHERE id = ?1",
                            params![new_id],
                            |r| r.get::<_, i64>(0),
                        )
                        .optional()
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?
                        .is_some();

                    if !has_new {
                        if let Some(mut new_rec) = stored_builtin_by_id(new_id, now) {
                            new_rec.enabled = old_plugin.enabled;
                            new_rec.user_vars = old_plugin.user_vars;
                            new_rec.deleted_at = old_plugin.deleted_at;
                            let vars_json = Self::encode_user_vars_with_key(
                                self.user_vars_cipher_key.as_ref(),
                                &new_rec.user_vars,
                            )
                            .unwrap_or_else(|_| "{}".to_string());
                            conn.execute(
                                r#"
                                INSERT INTO plugins (id, name, version, src_url, code, enabled, user_vars_json, meta_json, priority, updated_at, deleted_at)
                                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
                                "#,
                                params![
                                    new_rec.id,
                                    new_rec.name,
                                    new_rec.version,
                                    new_rec.src_url,
                                    new_rec.code,
                                    if new_rec.enabled { 1i64 } else { 0i64 },
                                    vars_json,
                                    new_rec.meta_json,
                                    new_rec.priority,
                                    new_rec.updated_at,
                                    new_rec.deleted_at,
                                ],
                            )
                            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                        }
                    }
                    conn.execute("DELETE FROM plugins WHERE id = ?1", params![old_id])
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                }
            }

            // 2. Migrate legacy tracks & foreign-key-like track_uid references (`builtin_*` -> `wy`/`tx`).
            let legacy_tracks: Vec<Track> = {
                let mut stmt = conn
                    .prepare("SELECT uid, plugin_id, raw_id, title, artist, album, duration_sec, artwork_url, extra_json FROM tracks WHERE plugin_id IN ('builtin_netease', 'builtin_qq')")
                    .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                let rows = stmt
                    .query_map([], Self::map_track)
                    .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                let mut list = Vec::new();
                for r in rows {
                    list.push(r.map_err(|e| WhaleError::StorageError(e.to_string()))?);
                }
                list
            };

            for old_track in legacy_tracks {
                let new_pid = canonical_platform_id(&old_track.plugin_id).to_string();
                let new_uid = Track::compute_uid(&new_pid, &old_track.raw_id);
                let mut extra_obj = serde_json::from_str::<serde_json::Value>(&old_track.extra_json)
                    .ok()
                    .and_then(|v| v.as_object().cloned())
                    .unwrap_or_default();
                extra_obj.insert("source".to_string(), serde_json::json!(new_pid));
                extra_obj
                    .entry("id")
                    .or_insert_with(|| serde_json::json!(old_track.raw_id));
                extra_obj
                    .entry("songmid")
                    .or_insert_with(|| serde_json::json!(old_track.raw_id));
                extra_obj
                    .entry("name")
                    .or_insert_with(|| serde_json::json!(old_track.title));
                extra_obj
                    .entry("singer")
                    .or_insert_with(|| serde_json::json!(old_track.artist));

                let migrated_track = Track {
                    uid: new_uid.clone(),
                    plugin_id: new_pid,
                    raw_id: old_track.raw_id.clone(),
                    title: old_track.title.clone(),
                    artist: old_track.artist.clone(),
                    album: old_track.album.clone(),
                    duration_sec: old_track.duration_sec,
                    artwork_url: old_track.artwork_url.clone(),
                    extra_json: serde_json::Value::Object(extra_obj).to_string(),
                };
                Self::upsert_track_with_conn(conn, &migrated_track)?;

                // Migrate favorites without violating PRIMARY KEY(track_uid).
                let old_fav: Option<(i64, Option<i64>)> = conn
                    .query_row(
                        "SELECT added_at, deleted_at FROM favorites WHERE track_uid = ?1",
                        params![old_track.uid],
                        |r| Ok((r.get(0)?, r.get(1)?)),
                    )
                    .optional()
                    .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                if let Some((added_at, deleted_at)) = old_fav {
                    let has_new_fav: bool = conn
                        .query_row(
                            "SELECT 1 FROM favorites WHERE track_uid = ?1",
                            params![new_uid],
                            |r| r.get::<_, i64>(0),
                        )
                        .optional()
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?
                        .is_some();
                    if has_new_fav {
                        if deleted_at.is_none() {
                            conn.execute(
                                "UPDATE favorites SET deleted_at = NULL, added_at = MAX(added_at, ?2) WHERE track_uid = ?1",
                                params![new_uid, added_at],
                            )
                            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                        }
                        conn.execute(
                            "DELETE FROM favorites WHERE track_uid = ?1",
                            params![old_track.uid],
                        )
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                    } else {
                        conn.execute(
                            "UPDATE favorites SET track_uid = ?2 WHERE track_uid = ?1",
                            params![old_track.uid, new_uid],
                        )
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                    }
                }

                // Migrate playlist_tracks without violating PRIMARY KEY(playlist_id, track_uid).
                let pl_ids: Vec<String> = {
                    let mut stmt = conn
                        .prepare("SELECT playlist_id FROM playlist_tracks WHERE track_uid = ?1")
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                    let rows = stmt
                        .query_map(params![old_track.uid], |r| r.get::<_, String>(0))
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                    rows.filter_map(Result::ok).collect()
                };
                for pl_id in pl_ids {
                    let has_new_pt: bool = conn
                        .query_row(
                            "SELECT 1 FROM playlist_tracks WHERE playlist_id = ?1 AND track_uid = ?2",
                            params![pl_id, new_uid],
                            |r| r.get::<_, i64>(0),
                        )
                        .optional()
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?
                        .is_some();
                    if has_new_pt {
                        conn.execute(
                            "DELETE FROM playlist_tracks WHERE playlist_id = ?1 AND track_uid = ?2",
                            params![pl_id, old_track.uid],
                        )
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                    } else {
                        conn.execute(
                            "UPDATE playlist_tracks SET track_uid = ?3 WHERE playlist_id = ?1 AND track_uid = ?2",
                            params![pl_id, old_track.uid, new_uid],
                        )
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                    }
                }

                conn.execute(
                    "UPDATE play_history SET track_uid = ?2 WHERE track_uid = ?1",
                    params![old_track.uid, new_uid],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                conn.execute(
                    "UPDATE download_tasks SET track_uid = ?2 WHERE track_uid = ?1",
                    params![old_track.uid, new_uid],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                conn.execute(
                    "DELETE FROM tracks WHERE uid = ?1",
                    params![old_track.uid],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            }

            // 3. Soft-delete legacy MusicFree JS plugins and subscriptions.
            let active_plugins: Vec<(String, String, String)> = {
                let mut stmt = conn
                    .prepare("SELECT id, code, meta_json FROM plugins WHERE deleted_at IS NULL")
                    .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                let rows = stmt
                    .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
                    .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                rows.filter_map(Result::ok).collect()
            };
            for (id, code, meta_json) in active_plugins {
                if is_builtin_platform(&id) {
                    continue;
                }
                if !meta_json.contains("lx_source") && !looks_like_lx_source(&code) {
                    conn.execute(
                        "UPDATE plugins SET deleted_at = ?2, updated_at = ?2 WHERE id = ?1",
                        params![id, now],
                    )
                    .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                }
            }
            conn.execute(
                "UPDATE subscriptions SET deleted_at = ?1, updated_at = ?1 WHERE deleted_at IS NULL",
                params![now],
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;

            Ok(())
        })();

        match result {
            Ok(()) => conn
                .execute_batch("COMMIT;")
                .map_err(|e| WhaleError::StorageError(format!("migration commit failed: {e}"))),
            Err(err) => {
                let _ = conn.execute_batch("ROLLBACK;");
                Err(err)
            }
        }
    }

    fn lock_conn(&self) -> Result<std::sync::MutexGuard<'_, Connection>, WhaleError> {
        self.conn
            .lock()
            .map_err(|_| WhaleError::StorageError("sqlite mutex poisoned".to_string()))
    }

    // --- Plugins ---

    pub fn upsert_plugin(&self, plugin: &StoredPlugin) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        let user_vars_json = self.encode_user_vars(&plugin.user_vars)?;
        conn.execute(
            r#"
            INSERT INTO plugins (id, name, version, src_url, code, enabled, user_vars_json, meta_json, priority, updated_at, deleted_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                version = excluded.version,
                src_url = excluded.src_url,
                code = excluded.code,
                enabled = excluded.enabled,
                user_vars_json = excluded.user_vars_json,
                meta_json = excluded.meta_json,
                priority = excluded.priority,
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
                plugin.priority,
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
                "SELECT id, name, version, src_url, code, enabled, user_vars_json, meta_json, priority, updated_at, deleted_at FROM plugins WHERE id = ?1 AND deleted_at IS NULL",
                params![id],
                |r| Self::map_stored_plugin_with_key(r, self.user_vars_cipher_key.as_ref()),
            )
            .optional()
            .map_err(|e| WhaleError::StorageError(format!("get_plugin failed: {e}")))?;
        Ok(row)
    }

    pub fn list_stored_plugins(&self, only_enabled: bool) -> Result<Vec<StoredPlugin>, WhaleError> {
        let conn = self.lock_conn()?;
        let sql = if only_enabled {
            "SELECT id, name, version, src_url, code, enabled, user_vars_json, meta_json, priority, updated_at, deleted_at FROM plugins WHERE deleted_at IS NULL AND enabled = 1 ORDER BY priority ASC, name ASC"
        } else {
            "SELECT id, name, version, src_url, code, enabled, user_vars_json, meta_json, priority, updated_at, deleted_at FROM plugins WHERE deleted_at IS NULL ORDER BY priority ASC, name ASC"
        };
        let mut stmt = conn
            .prepare(sql)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let rows = stmt
            .query_map([], |r| {
                Self::map_stored_plugin_with_key(r, self.user_vars_cipher_key.as_ref())
            })
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut out = Vec::new();
        for item in rows {
            out.push(item.map_err(|e| WhaleError::StorageError(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn next_lx_priority(&self) -> Result<i32, WhaleError> {
        let conn = self.lock_conn()?;
        let max_p: Option<i32> = conn
            .query_row(
                "SELECT MAX(priority) FROM plugins WHERE deleted_at IS NULL AND id NOT IN ('wy', 'tx')",
                [],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?
            .flatten();
        Ok(max_p.map(|p| p.max(90) + 10).unwrap_or(100))
    }

    pub fn reorder_lx_sources(&self, ordered_ids: &[String]) -> Result<(), WhaleError> {
        let mut conn = self.lock_conn()?;
        let tx = conn
            .transaction()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let now = Utc::now().timestamp_millis();
        for (idx, id) in ordered_ids.iter().enumerate() {
            if is_builtin_platform(id) {
                continue;
            }
            let priority = 100 + (idx as i32) * 10;
            tx.execute(
                "UPDATE plugins SET priority = ?2, updated_at = ?3 WHERE id = ?1 AND deleted_at IS NULL",
                params![id, priority, now],
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        }
        tx.commit()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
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
        let vars_json = self.encode_user_vars(vars)?;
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

    /// Loads a plugin row including soft-deleted ones, or `None` if absent.
    ///
    /// Built-in source registration needs this distinction: a soft-deleted
    /// built-in counts as present (so it is not silently re-created on launch),
    /// while an absent one does not.
    pub fn get_plugin_any_state(&self, id: &str) -> Result<Option<StoredPlugin>, WhaleError> {
        let conn = self.lock_conn()?;
        let row = conn
            .query_row(
                "SELECT id, name, version, src_url, code, enabled, user_vars_json, meta_json, priority, updated_at, deleted_at FROM plugins WHERE id = ?1",
                params![id],
                |r| Self::map_stored_plugin_with_key(r, self.user_vars_cipher_key.as_ref()),
            )
            .optional()
            .map_err(|e| WhaleError::StorageError(format!("get_plugin_any_state failed: {e}")))?;
        Ok(row)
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

    fn map_stored_plugin_with_key(
        row: &rusqlite::Row<'_>,
        key: Option<&[u8; 32]>,
    ) -> rusqlite::Result<StoredPlugin> {
        let vars_str: String = row.get(6)?;
        let user_vars = Self::decode_user_vars_with_key(key, &vars_str);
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
            priority: row.get(8)?,
            updated_at: row.get(9)?,
            deleted_at: row.get(10)?,
        })
    }

    pub fn to_plugin_meta(p: StoredPlugin) -> PluginMeta {
        #[derive(serde::Deserialize, Default)]
        #[serde(rename_all = "camelCase")]
        struct StoredMetaJson {
            #[serde(default)]
            author: Option<String>,
            #[serde(default)]
            source_kind: Option<String>,
            #[serde(default)]
            lx_supported_platforms: Vec<String>,
            #[serde(default)]
            lx_sources: HashMap<String, serde_json::Value>,
            #[serde(default)]
            supported_search_type: Vec<String>,
            #[serde(default)]
            capabilities: Vec<String>,
            #[serde(default)]
            user_variables: Vec<RawUserVariableSpec>,
        }
        let parsed: StoredMetaJson = serde_json::from_str(&p.meta_json).unwrap_or_default();
        let source_kind = parsed.source_kind.unwrap_or_else(|| {
            if is_builtin_platform(&p.id) {
                "builtin_platform".to_string()
            } else {
                "lx_source".to_string()
            }
        });
        let lx_supported_platforms = if !parsed.lx_supported_platforms.is_empty() {
            parsed.lx_supported_platforms
        } else if !parsed.lx_sources.is_empty() {
            let mut keys: Vec<String> = parsed.lx_sources.keys().cloned().collect();
            keys.sort();
            keys
        } else if source_kind == "builtin_platform" {
            vec![canonical_platform_id(&p.id).to_string()]
        } else {
            Vec::new()
        };

        PluginMeta {
            id: p.id,
            name: p.name,
            version: p.version,
            author: parsed.author,
            src_url: p.src_url,
            enabled: p.enabled,
            source_kind,
            lx_supported_platforms,
            priority: p.priority,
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

    /// 批量收藏多首曲目：单事务写入以避免多选场景下逐首加锁/提交造成的卡顿。
    pub fn add_favorites_batch(&self, tracks: &[Track]) -> Result<usize, WhaleError> {
        if tracks.is_empty() {
            return Ok(0);
        }
        let conn = self.lock_conn()?;
        let tx = conn
            .unchecked_transaction()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let base_now = Utc::now().timestamp_millis();
        let mut added = 0usize;
        for (idx, track) in tracks.iter().enumerate() {
            Self::upsert_track_with_conn(&tx, track)?;
            // 为同批曲目保留插入相对顺序（越靠前 added_at 略大）
            let ts = base_now + (tracks.len().saturating_sub(idx) as i64);
            let existing: Option<Option<i64>> = tx
                .query_row(
                    "SELECT deleted_at FROM favorites WHERE track_uid = ?1",
                    params![track.uid],
                    |row| row.get(0),
                )
                .optional()
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            match existing {
                None => {
                    tx.execute(
                        "INSERT INTO favorites (track_uid, added_at, deleted_at) VALUES (?1, ?2, NULL)",
                        params![track.uid, ts],
                    )
                    .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                    added += 1;
                }
                Some(Some(_deleted)) => {
                    tx.execute(
                        "UPDATE favorites SET added_at = ?2, deleted_at = NULL WHERE track_uid = ?1",
                        params![track.uid, ts],
                    )
                    .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                    added += 1;
                }
                Some(None) => {}
            }
        }
        tx.commit()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(added)
    }

    /// 批量取消收藏：单事务软删除指定曲目 UID，兼容同步墓碑机制。
    pub fn remove_favorites_batch(&self, track_uids: &[String]) -> Result<usize, WhaleError> {
        if track_uids.is_empty() {
            return Ok(0);
        }
        let conn = self.lock_conn()?;
        let tx = conn
            .unchecked_transaction()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let now = Utc::now().timestamp_millis();
        let mut removed = 0usize;
        for uid in track_uids {
            let affected = tx
                .execute(
                    "UPDATE favorites SET deleted_at = ?2 WHERE track_uid = ?1 AND deleted_at IS NULL",
                    params![uid, now],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            removed += affected;
        }
        tx.commit()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(removed)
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

    /// Records playback of `track`, deduplicating by `track_uid` (keeping only the latest
    /// timestamp) and capping total history retention at 500 distinct tracks.
    pub fn record_play_history(&self, track: &Track) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        Self::upsert_track_with_conn(&conn, track)?;
        let now = Utc::now().timestamp_millis();
        conn.execute(
            "DELETE FROM play_history WHERE track_uid = ?1",
            params![track.uid],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        conn.execute(
            "INSERT INTO play_history (track_uid, played_at) VALUES (?1, ?2)",
            params![track.uid, now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        conn.execute(
            r#"
            DELETE FROM play_history
            WHERE id NOT IN (
                SELECT id FROM play_history ORDER BY played_at DESC, id DESC LIMIT 500
            )
            "#,
            [],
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
                FROM (
                    SELECT track_uid, MAX(played_at) AS last_played, MAX(id) AS last_id
                    FROM play_history
                    GROUP BY track_uid
                ) h
                JOIN tracks t ON t.uid = h.track_uid
                ORDER BY h.last_played DESC, h.last_id DESC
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

    /// Finds an active synced playlist by canonical `source_url` (or creates a new one),
    /// refreshes its metadata, and incrementally upserts the provided tracks without erasing local edits.
    pub fn upsert_synced_playlist(
        &self,
        source_url: &str,
        name: &str,
        cover_url: Option<&str>,
        tracks: &[Track],
    ) -> Result<Playlist, WhaleError> {
        let now = Utc::now().timestamp_millis();
        let playlist_id: String = {
            let conn = self.lock_conn()?;
            let existing: Option<String> = conn
                .query_row(
                    "SELECT id FROM playlists WHERE source_url = ?1 AND deleted_at IS NULL LIMIT 1",
                    params![source_url],
                    |r| r.get(0),
                )
                .ok();
            if let Some(pid) = existing {
                conn.execute(
                    "UPDATE playlists SET name = ?2, cover_url = COALESCE(?3, cover_url), updated_at = ?4 WHERE id = ?1",
                    params![pid, name, cover_url, now],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                pid
            } else {
                drop(conn);
                let new_id = format!("cloud_{}", uuid::Uuid::new_v4().simple());
                self.create_playlist(&new_id, name, cover_url, Some(source_url))?;
                new_id
            }
        };

        if !tracks.is_empty() {
            self.add_tracks_to_playlist(&playlist_id, tracks)?;
        }

        let playlists = self.list_playlists()?;
        playlists
            .into_iter()
            .find(|p| p.id == playlist_id)
            .ok_or_else(|| WhaleError::StorageError("synced playlist disappeared".to_string()))
    }

    pub fn list_playlists(&self) -> Result<Vec<Playlist>, WhaleError> {
        let conn = self.lock_conn()?;
        // 自定义创建与外部导入歌单统一优先选取最上方（第一首）有效曲目的封面，
        // 仅当歌单为空或无有效曲目封面时回退到存储的 cover_url；云端同步歌单保留其原封面并在缺省时兜底。
        let mut stmt = conn
            .prepare(
                r#"
                SELECT p.id,
                       p.name,
                       CASE
                           WHEN p.source_url IS NULL OR p.source_url NOT LIKE 'cloud:%' THEN
                               COALESCE(
                                   (
                                       SELECT t.artwork_url
                                       FROM playlist_tracks pt
                                       JOIN tracks t ON t.uid = pt.track_uid
                                       WHERE pt.playlist_id = p.id
                                         AND pt.deleted_at IS NULL
                                         AND t.artwork_url IS NOT NULL
                                         AND TRIM(t.artwork_url) != ''
                                       ORDER BY pt.position ASC, pt.rowid ASC
                                       LIMIT 1
                                   ),
                                   p.cover_url
                               )
                           ELSE
                               COALESCE(
                                   NULLIF(TRIM(p.cover_url), ''),
                                   (
                                       SELECT t.artwork_url
                                       FROM playlist_tracks pt
                                       JOIN tracks t ON t.uid = pt.track_uid
                                       WHERE pt.playlist_id = p.id
                                         AND pt.deleted_at IS NULL
                                         AND t.artwork_url IS NOT NULL
                                         AND TRIM(t.artwork_url) != ''
                                       ORDER BY pt.position ASC, pt.rowid ASC
                                       LIMIT 1
                                   )
                               )
                       END AS effective_cover_url,
                       p.source_url,
                       p.sort_order,
                       p.updated_at,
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

    /// 同步更新自建/导入歌单在数据库中的 cover_url，使其与最上方（第一首）有效曲目封面保持一致。
    fn sync_local_playlist_cover_with_conn(
        conn: &Connection,
        playlist_id: &str,
        now: i64,
    ) -> Result<(), WhaleError> {
        let source_url: Option<String> = conn
            .query_row(
                "SELECT source_url FROM playlists WHERE id = ?1",
                params![playlist_id],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?
            .flatten();
        let is_cloud_synced = source_url
            .as_deref()
            .map(|s| s.starts_with("cloud:"))
            .unwrap_or(false);
        if is_cloud_synced {
            conn.execute(
                "UPDATE playlists SET updated_at = ?2 WHERE id = ?1",
                params![playlist_id, now],
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            return Ok(());
        }

        let first_artwork: Option<String> = conn
            .query_row(
                r#"
                SELECT t.artwork_url
                FROM playlist_tracks pt
                JOIN tracks t ON t.uid = pt.track_uid
                WHERE pt.playlist_id = ?1
                  AND pt.deleted_at IS NULL
                  AND t.artwork_url IS NOT NULL
                  AND TRIM(t.artwork_url) != ''
                ORDER BY pt.position ASC, pt.rowid ASC
                LIMIT 1
                "#,
                params![playlist_id],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?
            .flatten();

        conn.execute(
            "UPDATE playlists SET cover_url = ?2, updated_at = ?3 WHERE id = ?1",
            params![playlist_id, first_artwork, now],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    /// 规范化歌曲标题或歌手字符串用于歌单内同曲去重：忽略首尾及多余空白、大小写与歌手分隔符差异。
    fn normalize_playlist_song_field(raw: &str, split_artists: bool) -> String {
        if split_artists {
            let parts: Vec<String> = raw
                .split(|c| matches!(c, '/' | '&' | ',' | '，' | '、' | ';' | '；' | '+'))
                .map(|seg| {
                    seg.split_whitespace()
                        .collect::<Vec<_>>()
                        .join(" ")
                        .to_lowercase()
                })
                .filter(|seg| !seg.is_empty())
                .collect();
            if !parts.is_empty() {
                return parts.join("|");
            }
        }
        raw.split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
            .to_lowercase()
    }

    /// 歌单内同曲判定键：歌名一致且歌手一致视为同一首歌（跨平台不同版本互为同一键）。
    fn playlist_track_dedup_key(title: &str, artist: &str) -> Option<String> {
        let norm_title = Self::normalize_playlist_song_field(title, false);
        let norm_artist = Self::normalize_playlist_song_field(artist, true);
        if norm_title.is_empty() || norm_artist.is_empty() {
            return None;
        }
        Some(format!("{norm_title}\u{0}{norm_artist}"))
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

        // 读取当前歌单内已存在的有效曲目及位次，按「歌名 + 歌手」建立索引以便跨平台同名曲目按最新添加覆盖。
        let mut existing_by_song: HashMap<String, (String, i64)> = HashMap::new();
        {
            let mut stmt = tx
                .prepare(
                    r#"
                    SELECT pt.track_uid, pt.position, t.title, t.artist
                    FROM playlist_tracks pt
                    JOIN tracks t ON t.uid = pt.track_uid
                    WHERE pt.playlist_id = ?1 AND pt.deleted_at IS NULL
                    ORDER BY pt.position ASC, pt.rowid ASC
                    "#,
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map(params![playlist_id], |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, i64>(1)?,
                        r.get::<_, String>(2)?,
                        r.get::<_, String>(3)?,
                    ))
                })
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for row in rows {
                let (uid, position, title, artist) =
                    row.map_err(|e| WhaleError::StorageError(e.to_string()))?;
                if let Some(key) = Self::playlist_track_dedup_key(&title, &artist) {
                    existing_by_song.entry(key).or_insert((uid, position));
                }
            }
        }

        let mut next_pos: i64 = tx
            .query_row(
                "SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_tracks WHERE playlist_id = ?1 AND deleted_at IS NULL",
                params![playlist_id],
                |r| r.get(0),
            )
            .unwrap_or(0);

        for track in tracks {
            Self::upsert_track_with_conn(&tx, track)?;
            let dedup_key = Self::playlist_track_dedup_key(&track.title, &track.artist);
            let target_pos = if let Some(ref key) = dedup_key {
                if let Some((old_uid, old_pos)) = existing_by_song.get(key).cloned() {
                    if old_uid != track.uid {
                        // 软删除旧平台版本，新版本继承原位次写入（保持歌单顺序并刷新封面）
                        tx.execute(
                            "UPDATE playlist_tracks SET deleted_at = ?3 WHERE playlist_id = ?1 AND track_uid = ?2",
                            params![playlist_id, old_uid, now],
                        )
                        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                    }
                    old_pos
                } else {
                    let p = next_pos;
                    next_pos += 1;
                    p
                }
            } else {
                let p = next_pos;
                next_pos += 1;
                p
            };

            tx.execute(
                r#"
                INSERT INTO playlist_tracks (playlist_id, track_uid, position, added_at, deleted_at)
                VALUES (?1, ?2, ?3, ?4, NULL)
                ON CONFLICT(playlist_id, track_uid) DO UPDATE SET
                    position = excluded.position,
                    added_at = excluded.added_at,
                    deleted_at = NULL
                "#,
                params![playlist_id, track.uid, target_pos, now],
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;

            if let Some(key) = dedup_key {
                existing_by_song.insert(key, (track.uid.clone(), target_pos));
            }
        }
        Self::sync_local_playlist_cover_with_conn(&tx, playlist_id, now)?;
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

    /// 从歌单中软删除指定曲目，并立即重算歌单封面（自动回落为新的首首有效封面或清空）。
    pub fn remove_tracks_from_playlist(
        &self,
        playlist_id: &str,
        track_uids: &[String],
    ) -> Result<usize, WhaleError> {
        if track_uids.is_empty() {
            return Ok(0);
        }
        let conn = self.lock_conn()?;
        let tx = conn
            .unchecked_transaction()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let now = Utc::now().timestamp_millis();
        let mut removed = 0usize;
        for uid in track_uids {
            let affected = tx
                .execute(
                    "UPDATE playlist_tracks SET deleted_at = ?3 WHERE playlist_id = ?1 AND track_uid = ?2 AND deleted_at IS NULL",
                    params![playlist_id, uid, now],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            removed += affected;
        }
        Self::sync_local_playlist_cover_with_conn(&tx, playlist_id, now)?;
        tx.commit()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(removed)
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
            SELECT d.id, d.track_uid, COALESCE(t.title, ''), COALESCE(t.artist, ''),
                   t.album, t.duration_sec, t.artwork_url, d.quality, d.state,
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
                SELECT d.id, d.track_uid, COALESCE(t.title, ''), COALESCE(t.artist, ''),
                       t.album, t.duration_sec, t.artwork_url, d.quality, d.state,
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
            SELECT d.id, d.track_uid, COALESCE(t.title, ''), COALESCE(t.artist, ''),
                   t.album, t.duration_sec, t.artwork_url, d.quality, d.state,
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

    pub fn delete_local_track_by_path(&self, file_path: &str) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        conn.execute(
            "DELETE FROM local_tracks WHERE file_path = ?1",
            params![file_path],
        )
        .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    pub fn list_completed_downloads_for_track(
        &self,
        track_uid: &str,
    ) -> Result<Vec<DownloadTask>, WhaleError> {
        let conn = self.lock_conn()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT d.id, d.track_uid, COALESCE(t.title, ''), COALESCE(t.artist, ''),
                       t.album, t.duration_sec, t.artwork_url, d.quality, d.state,
                       d.received_bytes, d.total_bytes, d.temp_path, d.final_path, d.error_msg, d.created_at, d.updated_at
                FROM download_tasks d
                LEFT JOIN tracks t ON t.uid = d.track_uid
                WHERE d.track_uid = ?1 AND d.state = 'completed'
                ORDER BY d.updated_at DESC
                "#,
            )
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let rows = stmt
            .query_map(params![track_uid], Self::map_download_task)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r.map_err(|e| WhaleError::StorageError(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn delete_download_task(&self, id: &str) -> Result<(), WhaleError> {
        let conn = self.lock_conn()?;
        conn.execute("DELETE FROM download_tasks WHERE id = ?1", params![id])
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        Ok(())
    }

    pub fn has_active_or_completed_download(
        &self,
        track_uid: &str,
        quality: AudioQuality,
    ) -> Result<Option<DownloadTask>, WhaleError> {
        let conn = self.lock_conn()?;
        conn.query_row(
            r#"
            SELECT d.id, d.track_uid, COALESCE(t.title, ''), COALESCE(t.artist, ''),
                   t.album, t.duration_sec, t.artwork_url, d.quality, d.state,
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
        let q_str: String = row.get(7)?;
        let st_str: String = row.get(8)?;
        let recv: i64 = row.get(9)?;
        let total: Option<i64> = row.get(10)?;
        Ok(DownloadTask {
            id: row.get(0)?,
            track_uid: row.get(1)?,
            title: row.get(2)?,
            artist: row.get(3)?,
            album: row.get(4)?,
            duration_sec: row.get(5)?,
            artwork_url: row.get(6)?,
            quality: AudioQuality::from_str_lossy(&q_str),
            state: DownloadState::from_str(&st_str),
            received_bytes: recv.max(0) as u64,
            total_bytes: total.map(|b| b.max(0) as u64),
            temp_path: row.get(11)?,
            final_path: row.get(12)?,
            error_msg: row.get(13)?,
            created_at: row.get(14)?,
            updated_at: row.get(15)?,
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
                .prepare("SELECT id, name, version, src_url, code, enabled, user_vars_json, meta_json, priority, updated_at, deleted_at FROM plugins WHERE deleted_at IS NULL OR deleted_at >= ?1")
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map(params![cutoff], |r| {
                    let raw_vars: String = r.get(6)?;
                    // 同步快照/备份导出保持标准 JSON，确保跨设备（macOS ↔ HarmonyOS）与加密备份通用互通
                    let decoded_vars = Self::decode_user_vars_with_key(
                        self.user_vars_cipher_key.as_ref(),
                        &raw_vars,
                    );
                    let plain_vars_json =
                        serde_json::to_string(&decoded_vars).unwrap_or_else(|_| "{}".to_string());
                    Ok(SyncPluginRecord {
                        id: r.get(0)?,
                        name: r.get(1)?,
                        version: r.get(2)?,
                        src_url: r.get(3)?,
                        code: r.get(4)?,
                        enabled: r.get::<_, i64>(5)? != 0,
                        user_vars_json: plain_vars_json,
                        meta_json: r.get(7)?,
                        priority: r.get(8)?,
                        updated_at: r.get(9)?,
                        deleted_at: r.get(10)?,
                    })
                })
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for row in rows {
                plugins.push(row.map_err(|e| WhaleError::StorageError(e.to_string()))?);
            }
        }

        let subscriptions = Vec::new();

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

        let mut uid_remap: HashMap<String, String> = HashMap::new();
        for t in &remote.tracks {
            let pid = canonical_platform_id(&t.plugin_id).to_string();
            let uid = Track::compute_uid(&pid, &t.raw_id);
            if uid != t.uid {
                uid_remap.insert(t.uid.clone(), uid.clone());
            }
            let normalized = Track {
                uid,
                plugin_id: pid,
                raw_id: t.raw_id.clone(),
                title: t.title.clone(),
                artist: t.artist.clone(),
                album: t.album.clone(),
                duration_sec: t.duration_sec,
                artwork_url: t.artwork_url.clone(),
                extra_json: t.extra_json.clone(),
            };
            Self::upsert_track_with_conn(&tx, &normalized)?;
        }

        let mut active_track_uids: HashSet<String> = HashSet::new();
        {
            let mut stmt = tx
                .prepare("SELECT uid FROM tracks")
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let rows = stmt
                .query_map([], |r| r.get::<_, String>(0))
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            for uid in rows.flatten() {
                active_track_uids.insert(uid);
            }
        }

        for rp in &remote.plugins {
            let mapped_id = canonical_platform_id(&rp.id);
            let is_builtin = is_builtin_platform(mapped_id);
            // Ignore legacy non-LX MusicFree plugins from old backups.
            if !is_builtin && !rp.meta_json.contains("lx_source") && !looks_like_lx_source(&rp.code) {
                continue;
            }
            let local_ts: Option<i64> = tx
                .query_row(
                    "SELECT MAX(updated_at, COALESCE(deleted_at, 0)) FROM plugins WHERE id = ?1",
                    params![mapped_id],
                    |r| r.get(0),
                )
                .optional()
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            let remote_ts = rp.updated_at.max(rp.deleted_at.unwrap_or(0));
            if local_ts.map(|l| remote_ts > l).unwrap_or(true) {
                let effective_meta = if is_builtin {
                    stored_builtin_by_id(mapped_id, rp.updated_at)
                        .map(|b| b.meta_json)
                        .unwrap_or_else(|| rp.meta_json.clone())
                } else if rp.meta_json.trim().is_empty() {
                    "{}".to_string()
                } else {
                    rp.meta_json.clone()
                };
                let effective_code = if is_builtin { String::new() } else { rp.code.clone() };
                let decoded_remote_vars = Self::decode_user_vars_with_key(
                    self.user_vars_cipher_key.as_ref(),
                    &rp.user_vars_json,
                );
                let stored_vars_json = self.encode_user_vars(&decoded_remote_vars)?;
                tx.execute(
                    r#"
                    INSERT INTO plugins (id, name, version, src_url, code, enabled, user_vars_json, meta_json, priority, updated_at, deleted_at)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
                    ON CONFLICT(id) DO UPDATE SET
                        name = excluded.name,
                        version = excluded.version,
                        src_url = excluded.src_url,
                        code = excluded.code,
                        enabled = excluded.enabled,
                        user_vars_json = excluded.user_vars_json,
                        meta_json = CASE WHEN excluded.meta_json != '{}' THEN excluded.meta_json ELSE plugins.meta_json END,
                        priority = excluded.priority,
                        updated_at = excluded.updated_at,
                        deleted_at = excluded.deleted_at
                    "#,
                    params![
                        mapped_id,
                        rp.name,
                        rp.version,
                        rp.src_url,
                        effective_code,
                        if rp.enabled { 1i64 } else { 0i64 },
                        stored_vars_json,
                        effective_meta,
                        rp.priority,
                        rp.updated_at,
                        rp.deleted_at,
                    ],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
                counts.plugins += 1;
            }
        }

        // Legacy MusicFree subscriptions in old backups are intentionally skipped.
        let _ = &remote.subscriptions;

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
            let target_uid = uid_remap
                .get(&rpt.track_uid)
                .cloned()
                .unwrap_or_else(|| rpt.track_uid.clone());
            if !active_track_uids.contains(&target_uid) {
                continue;
            }
            let local_ts: Option<i64> = tx
                .query_row(
                    "SELECT MAX(added_at, COALESCE(deleted_at, 0)) FROM playlist_tracks WHERE playlist_id = ?1 AND track_uid = ?2",
                    params![rpt.playlist_id, target_uid],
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
                        target_uid,
                        rpt.position,
                        rpt.added_at,
                        rpt.deleted_at,
                    ],
                )
                .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            }
        }

        for rfav in &remote.favorites {
            let target_uid = uid_remap
                .get(&rfav.track_uid)
                .cloned()
                .unwrap_or_else(|| rfav.track_uid.clone());
            if !active_track_uids.contains(&target_uid) {
                continue;
            }
            let local_ts: Option<i64> = tx
                .query_row(
                    "SELECT MAX(added_at, COALESCE(deleted_at, 0)) FROM favorites WHERE track_uid = ?1",
                    params![target_uid],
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
                    params![target_uid, rfav.added_at, rfav.deleted_at],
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

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_track(uid_suffix: &str, art: Option<&str>) -> Track {
        Track {
            uid: format!("tx:{uid_suffix}"),
            plugin_id: "tx".to_string(),
            raw_id: uid_suffix.to_string(),
            title: format!("Song {uid_suffix}"),
            artist: "Singer".to_string(),
            album: Some("Album".to_string()),
            duration_sec: Some(200.0),
            artwork_url: art.map(String::from),
            extra_json: "{}".to_string(),
        }
    }

    #[test]
    fn remove_tracks_from_playlist_updates_cover_and_counts() {
        let db = Database::open_in_memory().expect("open db");
        let pl = db
            .create_playlist("pl-1", "我的歌单", None, None)
            .expect("create playlist");
        let t1 = sample_track("1", Some("https://img/1.jpg"));
        let t2 = sample_track("2", Some("https://img/2.jpg"));
        db.add_tracks_to_playlist(&pl.id, &[t1.clone(), t2.clone()])
            .expect("add tracks");

        let removed = db
            .remove_tracks_from_playlist(&pl.id, &[t1.uid.clone()])
            .expect("remove first");
        assert_eq!(removed, 1);

        let left = db.get_playlist_tracks(&pl.id).expect("get tracks");
        assert_eq!(left.len(), 1);
        assert_eq!(left[0].uid, t2.uid);

        let pls = db.list_playlists().expect("list playlists");
        assert_eq!(pls[0].track_count, 1);
        assert_eq!(pls[0].cover_url.as_deref(), Some("https://img/2.jpg"));

        let removed2 = db
            .remove_tracks_from_playlist(&pl.id, &[t2.uid.clone()])
            .expect("remove second");
        assert_eq!(removed2, 1);
        let pls_empty = db.list_playlists().expect("list playlists");
        assert_eq!(pls_empty[0].track_count, 0);
        assert_eq!(pls_empty[0].cover_url, None);
    }

    #[test]
    fn batch_favorites_add_and_remove_are_idempotent() {
        let db = Database::open_in_memory().expect("open db");
        let t1 = sample_track("a", None);
        let t2 = sample_track("b", None);

        assert_eq!(db.add_favorites_batch(&[t1.clone(), t2.clone()]).unwrap(), 2);
        assert_eq!(db.add_favorites_batch(&[t1.clone(), t2.clone()]).unwrap(), 0);
        assert_eq!(db.list_favorites().unwrap().len(), 2);

        assert_eq!(
            db.remove_favorites_batch(&[t1.uid.clone(), "tx:missing".to_string()])
                .unwrap(),
            1
        );
        let remaining = db.list_favorites().unwrap();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].uid, t2.uid);

        // Re-adding soft-deleted favorite restores it cleanly.
        assert_eq!(db.add_favorites_batch(&[t1.clone()]).unwrap(), 1);
        assert_eq!(db.list_favorites().unwrap().len(), 2);
    }

    #[test]
    fn user_vars_encrypted_at_rest_and_migrated_on_open() {
        let dir = tempfile::tempdir().expect("temp dir");
        let db_path = dir.path().join("encrypted.db");
        let key_hex = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

        // 1. Simulate legacy plaintext DB without key.
        {
            let legacy_db = Database::open(&db_path).expect("open legacy db");
            legacy_db
                .upsert_plugin(&StoredPlugin {
                    id: "wy".to_string(),
                    name: "NetEase".to_string(),
                    version: "1.0.0".to_string(),
                    src_url: None,
                    code: String::new(),
                    enabled: true,
                    user_vars: HashMap::from([("cookie".to_string(), "MUSIC_U=secret_token_123".to_string())]),
                    meta_json: "{}".to_string(),
                    priority: 1,
                    updated_at: 1,
                    deleted_at: None,
                })
                .expect("upsert legacy plugin");
        }

        // 2. Reopen with encryption key; plaintext row should migrate in place.
        {
            let enc_db = Database::open_with_secret_key(&db_path, Some(key_hex)).expect("open encrypted db");
            let loaded = enc_db.get_plugin("wy").expect("get").expect("present");
            assert_eq!(
                loaded.user_vars.get("cookie").map(String::as_str),
                Some("MUSIC_U=secret_token_123")
            );

            // Verify raw column in SQLite does not contain plaintext cookie.
            let conn = enc_db.lock_conn().expect("lock");
            let raw_col: String = conn
                .query_row("SELECT user_vars_json FROM plugins WHERE id = 'wy'", [], |r| r.get(0))
                .expect("query raw");
            assert!(raw_col.starts_with(ENC_USER_VARS_PREFIX));
            assert!(!raw_col.contains("secret_token_123"));
        }
    }
}
