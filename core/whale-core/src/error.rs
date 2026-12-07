use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Summary of an individual attempt during PlayableResolver execution.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FallbackAttempt {
    pub plugin_id: String,
    pub plugin_name: String,
    pub quality: String,
    pub score: Option<u8>,
    pub reason: String,
}

/// Unified cross-platform error model matching Spec section 5.1.
#[derive(Debug, Error)]
pub enum WhaleError {
    #[error("plugin error: {0}")]
    PluginError(String),

    #[error("all playable sources exhausted after {} attempts", attempts.len())]
    FallbackExhausted { attempts: Vec<FallbackAttempt> },

    #[error("network error: {0}")]
    NetworkError(String),

    #[error("corrupt media detected: {0}")]
    CorruptMedia(String),

    #[error("storage error: {0}")]
    StorageError(String),

    #[error("sync error: {0}")]
    SyncError(String),

    #[error("invalid argument: {0}")]
    InvalidArgument(String),
}

impl WhaleError {
    pub fn kind(&self) -> &'static str {
        match self {
            WhaleError::PluginError(_) => "PluginError",
            WhaleError::FallbackExhausted { .. } => "FallbackExhausted",
            WhaleError::NetworkError(_) => "NetworkError",
            WhaleError::CorruptMedia(_) => "CorruptMedia",
            WhaleError::StorageError(_) => "StorageError",
            WhaleError::SyncError(_) => "SyncError",
            WhaleError::InvalidArgument(_) => "InvalidArgument",
        }
    }
}
