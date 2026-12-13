//! Bundled 16 LX Music (`globalThis.lx`) custom audio sources curated from
//! `pdone/lx-music-source` (`latest.js`).
//!
//! All 16 sources are pre-packaged offline into the Rust core and enabled by
//! default so dynamic per-platform scoring can immediately evaluate and rank
//! every built-in source while still letting users toggle individual sources.

use crate::error::WhaleError;
use crate::storage::{Database, StoredPlugin};
use chrono::Utc;
use std::collections::HashMap;

pub struct BuiltinLxDef {
    pub slug: &'static str,
    pub id: &'static str,
    pub name: &'static str,
    pub version: &'static str,
    pub author: &'static str,
    pub default_enabled: bool,
    pub priority: i32,
    pub platforms: &'static [&'static str],
    pub code: &'static str,
}

const ALL_THREE: &[&str] = &["wy", "tx", "kg"];
const WY_TX: &[&str] = &["wy", "tx"];
const TX_ONLY: &[&str] = &["tx"];

/// Ordered by upstream availability & platform coverage; all 16 bundled sources default enabled.
pub const BUILTIN_LX_DEFS: &[BuiltinLxDef] = &[
    BuiltinLxDef {
        slug: "qingliang",
        id: "lx_builtin_qingliang",
        name: "轻量音源（三平台并行）",
        version: "2.1.0",
        author: "pdone / 本地定制",
        default_enabled: true,
        priority: 100,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/qingliang.js"),
    },
    BuiltinLxDef {
        slug: "xinglan",
        id: "lx_builtin_xinglan",
        name: "星澜聚合音源",
        version: "4.0.2",
        author: "星澜团队",
        default_enabled: true,
        priority: 101,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/xinglan.js"),
    },
    BuiltinLxDef {
        slug: "qdy",
        id: "lx_builtin_qdy",
        name: "全豆要聚合音源",
        version: "9.3",
        author: "全豆要",
        default_enabled: true,
        priority: 102,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/qdy.js"),
    },
    BuiltinLxDef {
        slug: "xinghai",
        id: "lx_builtin_xinghai",
        name: "星海音乐源",
        version: "3.2.22",
        author: "万去了了 / 科学大魔王",
        default_enabled: true,
        priority: 103,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/xinghai.js"),
    },
    BuiltinLxDef {
        slug: "changqing",
        id: "lx_builtin_changqing",
        name: "长青 SVIP 音源",
        version: "1.3.0",
        author: "元力菌",
        default_enabled: true,
        priority: 105,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/changqing.js"),
    },
    BuiltinLxDef {
        slug: "feichangdao",
        id: "lx_builtin_feichangdao",
        name: "非常刀聚合音源",
        version: "v5",
        author: "pdone 收录",
        default_enabled: true,
        priority: 106,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/feichangdao.js"),
    },
    BuiltinLxDef {
        slug: "fish",
        id: "lx_builtin_fish",
        name: "Fish Music 音源",
        version: "1.9.0",
        author: "大鱼吃小鱼",
        default_enabled: true,
        priority: 107,
        platforms: TX_ONLY,
        code: include_str!("../assets/lx-sources/fish.js"),
    },
    BuiltinLxDef {
        slug: "helloworld",
        id: "lx_builtin_helloworld",
        name: "HelloWorld 音源",
        version: "260925",
        author: "hello world",
        default_enabled: true,
        priority: 108,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/helloworld.js"),
    },
    BuiltinLxDef {
        slug: "huanyin",
        id: "lx_builtin_huanyin",
        name: "幻音音源",
        version: "v3",
        author: "竹佀",
        default_enabled: true,
        priority: 109,
        platforms: WY_TX,
        code: include_str!("../assets/lx-sources/huanyin.js"),
    },
    BuiltinLxDef {
        slug: "hyw",
        id: "lx_builtin_hyw",
        name: "HYW 公益音源",
        version: "1.2.0",
        author: "Ryn",
        default_enabled: true,
        priority: 110,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/hyw.js"),
    },
    BuiltinLxDef {
        slug: "suyin",
        id: "lx_builtin_suyin",
        name: "溯音音源",
        version: "v1",
        author: "竹佀",
        default_enabled: true,
        priority: 111,
        platforms: WY_TX,
        code: include_str!("../assets/lx-sources/suyin.js"),
    },
    BuiltinLxDef {
        slug: "yuningxi",
        id: "lx_builtin_yuningxi",
        name: "玉宁熙 Pro 音源",
        version: "1.2.5",
        author: "ynx",
        default_enabled: true,
        priority: 112,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/yuningxi.js"),
    },
    BuiltinLxDef {
        slug: "flower",
        id: "lx_builtin_flower",
        name: "野花音源",
        version: "1.0.0",
        author: "pdone 收录",
        default_enabled: true,
        priority: 113,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/flower.js"),
    },
    BuiltinLxDef {
        slug: "grass",
        id: "lx_builtin_grass",
        name: "野草音源",
        version: "1.0.0",
        author: "pdone 收录",
        default_enabled: true,
        priority: 114,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/grass.js"),
    },
    BuiltinLxDef {
        slug: "huibq",
        id: "lx_builtin_huibq",
        name: "Huibq 落雪音源",
        version: "1.2.0",
        author: "Huibq",
        default_enabled: true,
        priority: 115,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/huibq.js"),
    },
    BuiltinLxDef {
        slug: "juhe",
        id: "lx_builtin_juhe",
        name: "聚合 API 接口 (CF)",
        version: "3.0.0",
        author: "lerd",
        default_enabled: true,
        priority: 116,
        platforms: ALL_THREE,
        code: include_str!("../assets/lx-sources/juhe.js"),
    },
];

pub fn is_builtin_lx_id(id: &str) -> bool {
    BUILTIN_LX_DEFS.iter().any(|d| d.id == id)
}

pub fn builtin_lx_update_urls(slug: &str) -> [String; 2] {
    [
        format!("https://gh-proxy.org/raw.githubusercontent.com/pdone/lx-music-source/main/{slug}/latest.js"),
        format!("https://raw.githubusercontent.com/pdone/lx-music-source/main/{slug}/latest.js"),
    ]
}

fn stored_builtin_lx(def: &BuiltinLxDef, now: i64) -> StoredPlugin {
    let mut lx_sources_map = serde_json::Map::new();
    for &p in def.platforms {
        lx_sources_map.insert(
            p.to_string(),
            serde_json::json!({
                "name": p,
                "type": "music",
                "actions": ["musicUrl"],
                "qualitys": ["128k", "320k", "flac"]
            }),
        );
    }

    let meta_json = serde_json::json!({
        "platform": def.name,
        "version": def.version,
        "author": format!("内置 LX · {}", def.author),
        "srcUrl": format!("https://raw.githubusercontent.com/pdone/lx-music-source/main/{}/latest.js", def.slug),
        "sourceKind": "lx_source",
        "isBuiltinLx": true,
        "defaultEnabledV2": true,
        "lxSlug": def.slug,
        "lxSupportedPlatforms": def.platforms,
        "lxSources": lx_sources_map,
        "supportedSearchType": [],
        "capabilities": ["getMediaSource"],
        "userVariables": []
    })
    .to_string();

    StoredPlugin {
        id: def.id.to_string(),
        name: def.name.to_string(),
        version: def.version.to_string(),
        src_url: Some(format!(
            "https://raw.githubusercontent.com/pdone/lx-music-source/main/{}/latest.js",
            def.slug
        )),
        code: def.code.to_string(),
        enabled: def.default_enabled,
        user_vars: HashMap::new(),
        meta_json,
        priority: def.priority,
        updated_at: now,
        deleted_at: None,
    }
}

/// 已下线需要从存量数据库一并移除的旧内置音源 ID。
const RETIRED_BUILTIN_LX_IDS: &[&str] = &["lx_builtin_jiexiang"];

/// Inserts missing bundled `pdone/lx-music-source` rows without clobbering user
/// enable toggles, priority edits, online-updated scripts, or deletions.
pub fn register_builtin_lx_sources(db: &Database) -> Result<(), WhaleError> {
    // 若本地历史数据库仍保留已下线内置音源（如杰翔），启动时自动软删移出。
    for retired_id in RETIRED_BUILTIN_LX_IDS {
        if let Some(existing) = db.get_plugin_any_state(retired_id)? {
            if existing.deleted_at.is_none() {
                db.soft_delete_plugin(retired_id)?;
            }
        }
    }
    let now = Utc::now().timestamp_millis();
    for def in BUILTIN_LX_DEFS {
        if let Some(existing) = db.get_plugin_any_state(def.id)? {
            if existing.deleted_at.is_some() {
                continue;
            }
            if existing.meta_json.contains("isBuiltinLx") {
                // 存量数据库平滑迁移：一次性开启全部内置 LX 音源并剔除已下线酷我平台标签，之后尊重用户手动开关状态
                let needs_default_enable = !existing.meta_json.contains("defaultEnabledV2");
                let needs_kw_cleanup = existing.meta_json.contains("\"kw\"")
                    || (def.slug == "qingliang" && existing.name.contains("四平台"));
                if needs_default_enable || needs_kw_cleanup {
                    let mut migrated = existing.clone();
                    if needs_default_enable {
                        migrated.enabled = true;
                    }
                    if def.slug == "qingliang" {
                        migrated.name = def.name.to_string();
                    }
                    if let Ok(mut meta_val) =
                        serde_json::from_str::<serde_json::Value>(&migrated.meta_json)
                    {
                        if let Some(obj) = meta_val.as_object_mut() {
                            obj.insert("defaultEnabledV2".to_string(), serde_json::json!(true));
                            if needs_kw_cleanup {
                                obj.insert(
                                    "lxSupportedPlatforms".to_string(),
                                    serde_json::json!(def.platforms),
                                );
                            }
                        }
                        migrated.meta_json = meta_val.to_string();
                    }
                    db.upsert_plugin(&migrated)?;
                }
                continue;
            }
            let mut upgraded = stored_builtin_lx(def, now);
            upgraded.enabled = existing.enabled;
            upgraded.priority = existing.priority;
            upgraded.user_vars = existing.user_vars;
            if !existing.code.trim().is_empty() {
                upgraded.code = existing.code;
            }
            db.upsert_plugin(&upgraded)?;
            continue;
        }
        db.upsert_plugin(&stored_builtin_lx(def, now))?;
    }
    Ok(())
}

/// Revives soft-deleted bundled LX sources while leaving disabled ones untouched.
pub fn restore_builtin_lx_sources(db: &Database) -> Result<Vec<&'static str>, WhaleError> {
    let now = Utc::now().timestamp_millis();
    let mut restored = Vec::new();
    for def in BUILTIN_LX_DEFS {
        match db.get_plugin_any_state(def.id)? {
            Some(existing) if existing.deleted_at.is_some() => {
                let mut rec = stored_builtin_lx(def, now);
                // 恢复时若属于旧版本未迁移过的条目，按新版默认全部开启规则激活
                rec.enabled = if existing.meta_json.contains("defaultEnabledV2") {
                    existing.enabled
                } else {
                    true
                };
                rec.priority = existing.priority;
                rec.user_vars = existing.user_vars;
                db.upsert_plugin(&rec)?;
                restored.push(def.id);
            }
            None => {
                db.upsert_plugin(&stored_builtin_lx(def, now))?;
                restored.push(def.id);
            }
            _ => {}
        }
    }
    Ok(restored)
}
