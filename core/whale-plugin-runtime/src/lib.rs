pub mod http_bridge;
pub mod sandbox;

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::Arc;
use thiserror::Error;

pub use http_bridge::{HttpBridge, HttpBridgeRequest, HttpBridgeResponse};
pub use sandbox::PluginRuntime;

/// Default maximum JS execution duration per plugin call (15 seconds per spec 3.1).
pub const DEFAULT_PLUGIN_TIMEOUT_MS: u64 = 15_000;
/// Default QuickJS heap memory cap (64 MB per spec 3.1).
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
    #[error("plugin syntax or runtime error: {0}")]
    Execution(String),
    #[error("plugin execution timed out after {0} ms")]
    Timeout(u64),
    #[error("plugin HTTP bridge error: {0}")]
    Http(String),
    #[error("plugin serialization error: {0}")]
    Serialization(String),
}

/// Callback invoked whenever a plugin calls `console.log/info/warn/error/debug`.
pub type PluginLogCallback = Arc<dyn Fn(&str, &str) + Send + Sync>;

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

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RawPluginMeta {
    pub platform: String,
    #[serde(default)]
    pub version: String,
    #[serde(default)]
    pub author: Option<String>,
    #[serde(default)]
    pub src_url: Option<String>,
    #[serde(default)]
    pub primary_key: Vec<String>,
    #[serde(default)]
    pub supported_search_type: Vec<String>,
    #[serde(default)]
    pub user_variables: Vec<RawUserVariableSpec>,
    #[serde(default)]
    pub hints: Option<serde_json::Value>,
    #[serde(default)]
    pub whale_ext: Option<serde_json::Value>,
    #[serde(default)]
    pub capabilities: Vec<String>,
}

/// Helper to prepare user variables map for plugin loading.
pub fn empty_user_vars() -> HashMap<String, String> {
    HashMap::new()
}
