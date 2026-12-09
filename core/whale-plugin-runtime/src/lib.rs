pub mod http_bridge;
pub mod sandbox;

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::Arc;
use thiserror::Error;

pub use http_bridge::{HttpBridge, HttpBridgeRequest, HttpBridgeResponse};
pub use sandbox::PluginRuntime;

/// Default maximum JS execution duration per LX source call (15 seconds).
pub const DEFAULT_PLUGIN_TIMEOUT_MS: u64 = 15_000;
/// Default QuickJS heap memory cap (64 MB).
pub const DEFAULT_PLUGIN_MEMORY_LIMIT_BYTES: usize = 64 * 1024 * 1024;
/// Default QuickJS stack size limit (2 MB).
pub const DEFAULT_PLUGIN_STACK_LIMIT_BYTES: usize = 2 * 1024 * 1024;

#[derive(Debug, Clone)]
pub struct RuntimeConfig {
    pub timeout_ms: u64,
    pub memory_limit_bytes: usize,
    pub max_stack_bytes: usize,
}

impl Default for RuntimeConfig {
    fn default() -> Self {
        Self {
            timeout_ms: DEFAULT_PLUGIN_TIMEOUT_MS,
            memory_limit_bytes: DEFAULT_PLUGIN_MEMORY_LIMIT_BYTES,
            max_stack_bytes: DEFAULT_PLUGIN_STACK_LIMIT_BYTES,
        }
    }
}

#[derive(Debug, Error)]
pub enum RuntimeError {
    #[error("LX 音源语法或运行时错误: {0}")]
    Execution(String),
    #[error("LX 音源执行超时（{0} ms）")]
    Timeout(u64),
    #[error("LX 音源网络桥接错误: {0}")]
    Http(String),
    #[error("LX 音源序列化错误: {0}")]
    Serialization(String),
}

/// Callback invoked whenever an LX script calls `console.log/info/warn/error/debug`.
pub type PluginLogCallback = Arc<dyn Fn(&str, &str) + Send + Sync>;

/// User-configurable variable descriptor (used by built-in platforms such as optional cookies).
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RawUserVariableSpec {
    pub key: String,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub hint: Option<String>,
    #[serde(default)]
    pub secret: Option<bool>,
}

/// Declared capability of one platform inside an LX Music custom source `inited` payload.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LxPlatformCapability {
    #[serde(default)]
    pub name: String,
    #[serde(default, rename = "type")]
    pub source_type: String,
    #[serde(default)]
    pub actions: Vec<String>,
    #[serde(default)]
    pub qualitys: Vec<String>,
}

/// Metadata extracted after evaluating an LX custom source and receiving `EVENT_NAMES.inited`.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LxSourceMeta {
    pub name: String,
    #[serde(default)]
    pub version: String,
    #[serde(default)]
    pub author: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub homepage: Option<String>,
    #[serde(default)]
    pub sources: HashMap<String, LxPlatformCapability>,
}

/// Heuristic check used during database migration to distinguish LX scripts from legacy MusicFree plugins.
pub fn looks_like_lx_source(code: &str) -> bool {
    code.contains("EVENT_NAMES")
        || code.contains("globalThis.lx")
        || code.contains("window.lx")
        || code.contains("self.lx")
}

/// Helper to prepare an empty variable map.
pub fn empty_user_vars() -> HashMap<String, String> {
    HashMap::new()
}
