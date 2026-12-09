//! Short-lived in-memory cache for plugin search results.
//!
//! Why it exists: every plugin call runs in a fresh QuickJS context, so a
//! plugin cannot remember anything between calls. Some sources rate-limit
//! repeated searches (QQ Music answers `2001` for a burst of requests), and
//! one user action fans out into many identical searches — the aggregate
//! search, the home feed and the cross-source resolver each search the same
//! keywords. Caching at the core keeps those from hitting the network again.
//!
//! Only successful results are cached. A failed or rate-limited search is not
//! remembered, so a later attempt can retry once the limit has lifted.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// How long a cached search stays valid.
const SEARCH_CACHE_TTL: Duration = Duration::from_secs(120);
/// Upper bound on entries so the cache cannot grow without limit.
const SEARCH_CACHE_MAX_ENTRIES: usize = 400;

/// Thread-safe TTL cache keyed by (plugin, query, page, search type).
#[derive(Clone, Default)]
pub struct SearchCache {
    entries: Arc<Mutex<HashMap<String, (Instant, String)>>>,
}

impl SearchCache {
    pub fn new() -> Self {
        Self::default()
    }

    fn key(plugin_id: &str, query: &str, page: u32, search_type: &str) -> String {
        // Query is normalized so "晴天", "晴天 " and "晴天\n" share an entry.
        let normalized_query = query.trim().to_lowercase();
        format!("{plugin_id}\u{1}{normalized_query}\u{1}{page}\u{1}{search_type}")
    }

    /// Returns the cached serialized result if present and still fresh.
    pub fn get(&self, key: &str) -> Option<String> {
        let mut entries = self.entries.lock().ok()?;
        match entries.get(key) {
            Some((inserted_at, value)) if inserted_at.elapsed() < SEARCH_CACHE_TTL => {
                Some(value.clone())
            }
            // Expired: drop it now rather than letting it linger.
            Some(_) => {
                entries.remove(key);
                None
            }
            None => None,
        }
    }

    pub fn put(&self, key: String, value: String) {
        let Ok(mut entries) = self.entries.lock() else {
            return;
        };
        // Evict expired entries first; if still full, drop the oldest entry.
        if entries.len() >= SEARCH_CACHE_MAX_ENTRIES {
            let now = Instant::now();
            entries.retain(|_, (at, _)| now.duration_since(*at) < SEARCH_CACHE_TTL);
            if entries.len() >= SEARCH_CACHE_MAX_ENTRIES {
                if let Some(oldest_key) = entries
                    .iter()
                    .min_by_key(|(_, (at, _))| *at)
                    .map(|(k, _)| k.clone())
                {
                    entries.remove(&oldest_key);
                }
            }
        }
        entries.insert(key, (Instant::now(), value));
    }

    pub fn build_key(plugin_id: &str, query: &str, page: u32, search_type: &str) -> String {
        Self::key(plugin_id, query, page, search_type)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_query_different_spelling_shares_an_entry() {
        let cache = SearchCache::new();
        let a = SearchCache::build_key("p", "晴天", 1, "music");
        let b = SearchCache::build_key("p", " 晴天\n", 1, "music");
        assert_eq!(a, b);

        cache.put(a.clone(), "result".to_string());
        assert_eq!(cache.get(&b).as_deref(), Some("result"));
    }

    #[test]
    fn pages_and_types_are_distinct_entries() {
        let page1 = SearchCache::build_key("p", "晴天", 1, "music");
        let page2 = SearchCache::build_key("p", "晴天", 2, "music");
        let album = SearchCache::build_key("p", "晴天", 1, "album");
        assert_ne!(page1, page2);
        assert_ne!(page1, album);
    }

    #[test]
    fn missing_entries_are_none() {
        let cache = SearchCache::new();
        assert!(cache.get("absent").is_none());
    }
}
