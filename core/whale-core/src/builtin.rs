//! Built-in platform registry rows stored inside SQLite (`wy`, `tx`, `kg`, `kw`).
//!
//! Built-in platforms are implemented natively in Rust (`crate::platforms`),
//! while still keeping a lightweight row in `plugins` so users can toggle them
//! on/off, supply optional platform cookies via `userVariables`, or delete/restore
//! them cleanly.

use crate::error::WhaleError;
use crate::platforms::{PLATFORM_KG, PLATFORM_KW, PLATFORM_TX, PLATFORM_WY};
use crate::storage::{Database, StoredPlugin};
use chrono::Utc;
use std::collections::HashMap;

pub const BUILTIN_WY_ID: &str = PLATFORM_WY;
pub const BUILTIN_TX_ID: &str = PLATFORM_TX;
pub const BUILTIN_KG_ID: &str = PLATFORM_KG;
pub const BUILTIN_KW_ID: &str = PLATFORM_KW;

pub fn builtin_ids() -> [&'static str; 4] {
    [BUILTIN_TX_ID, BUILTIN_WY_ID, BUILTIN_KG_ID, BUILTIN_KW_ID]
}

pub fn is_builtin(plugin_id: &str) -> bool {
    matches!(
        plugin_id.trim(),
        BUILTIN_WY_ID
            | BUILTIN_TX_ID
            | BUILTIN_KG_ID
            | BUILTIN_KW_ID
            | "builtin_netease"
            | "builtin_qq"
    )
}

struct BuiltinDef {
    id: &'static str,
    name: &'static str,
    version: &'static str,
    src_url: &'static str,
    priority: i32,
}

const DEFS: [BuiltinDef; 4] = [
    BuiltinDef {
        id: BUILTIN_TX_ID,
        name: "QQ 音乐",
        version: "2.2.0",
        src_url: "https://y.qq.com",
        priority: 0,
    },
    BuiltinDef {
        id: BUILTIN_WY_ID,
        name: "网易云音乐",
        version: "2.2.0",
        src_url: "https://music.163.com",
        priority: 1,
    },
    BuiltinDef {
        id: BUILTIN_KG_ID,
        name: "酷狗音乐",
        version: "2.2.0",
        src_url: "https://www.kugou.com",
        priority: 2,
    },
    BuiltinDef {
        id: BUILTIN_KW_ID,
        name: "酷我音乐",
        version: "2.2.0",
        src_url: "https://www.kuwo.cn",
        priority: 3,
    },
];

pub fn stored_builtin_by_id(id: &str, now: i64) -> Option<StoredPlugin> {
    DEFS.iter()
        .find(|d| d.id == id)
        .map(|def| stored_builtin(def, now))
}

/// Builds the stored metadata row for a built-in Rust platform.
fn stored_builtin(def: &BuiltinDef, now: i64) -> StoredPlugin {
    let meta_json = serde_json::json!({
        "platform": def.name,
        "version": def.version,
        "author": "WhaleMusic 内置",
        "srcUrl": def.src_url,
        "sourceKind": "builtin_platform",
        "lxSupportedPlatforms": [def.id],
        "supportedSearchType": ["music", "artist", "album", "sheet"],
        "capabilities": [
            "search",
            "getMediaSource",
            "getLyric",
            "getTopLists",
            "getTopListDetail",
            "getRecommendSheetTags",
            "getRecommendSheetsByTag",
            "getMusicSheetInfo",
            "getAlbumInfo",
            "getArtistWorks",
            "importMusicSheet"
        ],
        "userVariables": [
            {
                "key": "cookie",
                "name": "平台 Cookie（可选）",
                "hint": "填入本人账号登录后 Cookie 可解锁更高音质与账号权益，留空则仅访问公开免费接口",
                "secret": true
            }
        ]
    })
    .to_string();

    StoredPlugin {
        id: def.id.to_string(),
        name: def.name.to_string(),
        version: def.version.to_string(),
        src_url: Some(def.src_url.to_string()),
        code: String::new(),
        enabled: true,
        user_vars: HashMap::new(),
        meta_json,
        priority: def.priority,
        updated_at: now,
        deleted_at: None,
    }
}

/// Restores every built-in platform the user has deleted without touching disabled ones.
pub fn restore_builtins(db: &Database) -> Result<Vec<&'static str>, WhaleError> {
    let now = Utc::now().timestamp_millis();
    let mut restored = Vec::new();
    for def in &DEFS {
        let Some(existing) = db.get_plugin_any_state(def.id)? else {
            continue;
        };
        if existing.deleted_at.is_none() {
            continue;
        }
        let mut record = stored_builtin(def, now);
        record.enabled = existing.enabled;
        record.user_vars = existing.user_vars;
        db.upsert_plugin(&record)?;
        restored.push(def.id);
    }
    Ok(restored)
}

/// Registers built-in platforms if absent (and refreshes metadata on active rows
/// while preserving user-edited `enabled` / `user_vars`).
pub fn register_builtins(db: &Database) -> Result<(), WhaleError> {
    let now = Utc::now().timestamp_millis();
    for def in &DEFS {
        if let Some(existing) = db.get_plugin_any_state(def.id)? {
            if existing.deleted_at.is_some() {
                continue;
            }
            if existing.version == def.version
                && existing.meta_json.contains("builtin_platform")
                && existing.meta_json.contains("\"artist\"")
            {
                continue;
            }
            // Upgrade existing built-in metadata (e.g. adding `"artist"` search
            // and album/artist detail capabilities) while preserving user toggles/cookies.
            let mut upgraded = stored_builtin(def, now);
            upgraded.enabled = existing.enabled;
            upgraded.user_vars = existing.user_vars;
            db.upsert_plugin(&upgraded)?;
            continue;
        }
        db.upsert_plugin(&stored_builtin(def, now))?;
    }
    Ok(())
}
