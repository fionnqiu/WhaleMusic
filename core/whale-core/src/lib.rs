pub mod downloader;
pub mod engine;
pub mod error;
pub mod logging;
pub mod lyrics;
pub mod models;
pub mod resolver;
pub mod scanner;
pub mod storage;
pub mod sync;
pub mod tagger;

pub use engine::{EngineConfig, WhaleEngine};
pub use error::{FallbackAttempt, WhaleError};
pub use models::*;
pub use whale_plugin_runtime::RuntimeConfig;
