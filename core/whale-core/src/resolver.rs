use crate::error::{FallbackAttempt, WhaleError};
use crate::logging::RedactingLogBuffer;
use crate::models::{AudioQuality, FallbackPolicy, PlayableSource, Track};
use crate::storage::{Database, StoredPlugin};
use chrono::Utc;
use serde::Deserialize;
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::sync::Semaphore;
use whale_plugin_runtime::PluginRuntime;

const DIRECT_URL_CACHE_TTL: Duration = Duration::from_secs(5 * 60);
const CIRCUIT_BREAKER_THRESHOLD: u32 = 3;
const CIRCUIT_BREAKER_OPEN_DURATION: Duration = Duration::from_secs(5 * 60);
const CROSS_SOURCE_CONCURRENCY: usize = 4;
const CROSS_SOURCE_TIMEOUT: Duration = Duration::from_secs(6);
const MATCH_SCORE_THRESHOLD: u8 = 65;

#[derive(Clone)]
struct CachedSource {
    source: PlayableSource,
    cached_at: Instant,
}

#[derive(Default)]
struct CircuitState {
    consecutive_failures: u32,
    open_until: Option<Instant>,
}

/// Deterministic 4-stage PlayableSource resolution pipeline (Spec 3.2):
/// 1) Local-first (completed downloads & scanned local files)
/// 2) Original plugin direct URL + 5-min memory cache + quality fallback
/// 3) Smart cross-source fallback with candidate scoring (>= 65/100) & circuit breaker
/// 4) Structured `FallbackExhausted` error
#[derive(Clone)]
pub struct PlayableResolver {
    db: Database,
    runtime: PluginRuntime,
    logs: RedactingLogBuffer,
    cache: Arc<Mutex<HashMap<(String, AudioQuality), CachedSource>>>,
    circuits: Arc<Mutex<HashMap<String, CircuitState>>>,
}

impl PlayableResolver {
    pub fn new(db: Database, runtime: PluginRuntime, logs: RedactingLogBuffer) -> Self {
        Self {
            db,
            runtime,
            logs,
            cache: Arc::new(Mutex::new(HashMap::new())),
            circuits: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub async fn resolve_playable(
        &self,
        track: &Track,
        quality_pref: AudioQuality,
        policy: FallbackPolicy,
        prefer_local: bool,
    ) -> Result<PlayableSource, WhaleError> {
        let mut attempts: Vec<FallbackAttempt> = Vec::new();

        // Stage 1: Local-first lookup (completed download or scanned local track).
        if prefer_local {
            if let Some(local_src) = self.check_local_source(track, quality_pref, policy)? {
                return Ok(local_src);
            }
        }

        // Stage 2: Cache & original source plugin.
        if let Some(cached) = self.get_cached(&track.uid, quality_pref) {
            return Ok(cached);
        }

        let orig_plugin = self.db.get_plugin(&track.plugin_id)?;
        let order = AudioQuality::fallback_order(quality_pref);

        if let Some(plugin) = orig_plugin.as_ref().filter(|p| p.enabled) {
            match policy {
                FallbackPolicy::SameSourceQualityFirst => {
                    for &q in &order {
                        match self.fetch_from_plugin(plugin, track, q).await {
                            Ok(Some(mut src)) => {
                                src.fallback_used = false;
                                src.resolved_plugin_id = Some(plugin.id.clone());
                                self.put_cached(&track.uid, quality_pref, src.clone());
                                return Ok(src);
                            }
                            Ok(None) => attempts.push(FallbackAttempt {
                                plugin_id: plugin.id.clone(),
                                plugin_name: plugin.name.clone(),
                                quality: q.as_str().to_string(),
                                score: None,
                                reason: "empty url returned".to_string(),
                            }),
                            Err(err) => attempts.push(FallbackAttempt {
                                plugin_id: plugin.id.clone(),
                                plugin_name: plugin.name.clone(),
                                quality: q.as_str().to_string(),
                                score: None,
                                reason: err.to_string(),
                            }),
                        }
                    }
                }
                FallbackPolicy::LosslessOverOriginal => {
                    // First try target quality on original plugin.
                    match self.fetch_from_plugin(plugin, track, quality_pref).await {
                        Ok(Some(mut src)) => {
                            src.fallback_used = false;
                            src.resolved_plugin_id = Some(plugin.id.clone());
                            self.put_cached(&track.uid, quality_pref, src.clone());
                            return Ok(src);
                        }
                        Ok(None) => attempts.push(FallbackAttempt {
                            plugin_id: plugin.id.clone(),
                            plugin_name: plugin.name.clone(),
                            quality: quality_pref.as_str().to_string(),
                            score: None,
                            reason: "preferred quality unavailable on original source".to_string(),
                        }),
                        Err(err) => attempts.push(FallbackAttempt {
                            plugin_id: plugin.id.clone(),
                            plugin_name: plugin.name.clone(),
                            quality: quality_pref.as_str().to_string(),
                            score: None,
                            reason: err.to_string(),
                        }),
                    }

                    // Try cross-source fallback for preferred quality before downgrading on original.
                    if let Some(src) = self
                        .try_cross_source(track, &[quality_pref], &mut attempts)
                        .await?
                    {
                        self.put_cached(&track.uid, quality_pref, src.clone());
                        return Ok(src);
                    }

                    // Fallback down qualities on original plugin.
                    for &q in order.iter().skip(1) {
                        if let Ok(Some(mut src)) = self.fetch_from_plugin(plugin, track, q).await {
                            src.fallback_used = false;
                            src.resolved_plugin_id = Some(plugin.id.clone());
                            self.put_cached(&track.uid, quality_pref, src.clone());
                            return Ok(src);
                        }
                    }
                }
            }
        } else {
            attempts.push(FallbackAttempt {
                plugin_id: track.plugin_id.clone(),
                plugin_name: track.plugin_id.clone(),
                quality: quality_pref.as_str().to_string(),
                score: None,
                reason: "original plugin missing or disabled".to_string(),
            });
        }

        // Stage 3: Smart cross-source fallback across enabled plugins.
        if let Some(src) = self.try_cross_source(track, &order, &mut attempts).await? {
            self.put_cached(&track.uid, quality_pref, src.clone());
            return Ok(src);
        }

        // Stage 4: Exhausted.
        Err(WhaleError::FallbackExhausted { attempts })
    }

    /// Resolves specifically via a chosen plugin without local-first shortcut (used by manual source switch or tests).
    pub async fn fetch_from_plugin(
        &self,
        plugin: &StoredPlugin,
        track: &Track,
        quality: AudioQuality,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        if self.is_circuit_open(&plugin.id) {
            return Err(WhaleError::PluginError(format!(
                "plugin {} circuit breaker is open",
                plugin.name
            )));
        }

        let item_val = build_plugin_music_item(track);
        let res = self
            .runtime
            .invoke_method(
                &plugin.code,
                &plugin.user_vars,
                "getMediaSource",
                vec![item_val, serde_json::json!(quality.as_str())],
            )
            .await;

        match res {
            Ok(val) => {
                if let Some(parsed) = parse_media_source_value(val, quality, &plugin.id) {
                    self.record_success(&plugin.id);
                    Ok(Some(parsed))
                } else {
                    // Empty URL means quality unavailable rather than transport crash, still keep circuit healthy.
                    Ok(None)
                }
            }
            Err(err) => {
                self.record_failure(&plugin.id);
                self.logs.push(&plugin.id, "warn", &format!("getMediaSource failed: {err}"));
                Err(WhaleError::PluginError(err.to_string()))
            }
        }
    }

    async fn try_cross_source(
        &self,
        track: &Track,
        qualities: &[AudioQuality],
        attempts: &mut Vec<FallbackAttempt>,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        let enabled = self.db.list_stored_plugins(true)?;
        let candidates_plugins: Vec<StoredPlugin> = enabled
            .into_iter()
            .filter(|p| p.id != track.plugin_id && !self.is_circuit_open(&p.id))
            .filter(|p| plugin_supports_music_search(p))
            .collect();

        if candidates_plugins.is_empty() {
            return Ok(None);
        }

        let query = if track.artist.trim().is_empty() {
            track.title.clone()
        } else {
            format!("{} {}", track.title, track.artist)
        };

        let sem = Arc::new(Semaphore::new(CROSS_SOURCE_CONCURRENCY));
        let mut handles = Vec::with_capacity(candidates_plugins.len());

        for plugin in candidates_plugins {
            let sem = sem.clone();
            let runtime = self.runtime.clone();
            let logs = self.logs.clone();
            let query = query.clone();
            let circuits = self.circuits.clone();

            handles.push(tokio::spawn(async move {
                let Ok(_permit) = sem.acquire().await else {
                    return (plugin, Err("semaphore closed".to_string()));
                };
                let fut = runtime.invoke_method(
                    &plugin.code,
                    &plugin.user_vars,
                    "search",
                    vec![
                        serde_json::json!(query),
                        serde_json::json!(1),
                        serde_json::json!("music"),
                    ],
                );
                match tokio::time::timeout(CROSS_SOURCE_TIMEOUT, fut).await {
                    Ok(Ok(val)) => {
                        record_success_map(&circuits, &plugin.id);
                        let tracks = parse_search_tracks(&plugin.id, val);
                        (plugin, Ok(tracks))
                    }
                    Ok(Err(e)) => {
                        record_failure_map(&circuits, &plugin.id);
                        logs.push(&plugin.id, "warn", &format!("cross-source search error: {e}"));
                        (plugin, Err(e.to_string()))
                    }
                    Err(_) => {
                        record_failure_map(&circuits, &plugin.id);
                        logs.push(&plugin.id, "warn", "cross-source search timed out (6s)");
                        (plugin, Err("search timeout".to_string()))
                    }
                }
            }));
        }

        let mut scored_candidates: Vec<(u8, StoredPlugin, Track)> = Vec::new();
        for handle in handles {
            let Ok((plugin, res)) = handle.await else {
                continue;
            };
            match res {
                Ok(found_tracks) => {
                    for cand in found_tracks {
                        let score = score_candidate(track, &cand);
                        if score >= MATCH_SCORE_THRESHOLD {
                            scored_candidates.push((score, plugin.clone(), cand));
                        }
                    }
                }
                Err(reason) => {
                    attempts.push(FallbackAttempt {
                        plugin_id: plugin.id,
                        plugin_name: plugin.name,
                        quality: qualities.first().map(|q| q.as_str()).unwrap_or("standard").to_string(),
                        score: None,
                        reason,
                    });
                }
            }
        }

        // Highest match score first.
        scored_candidates.sort_by(|a, b| b.0.cmp(&a.0));

        for (score, plugin, cand) in scored_candidates {
            for &q in qualities {
                match self.fetch_from_plugin(&plugin, &cand, q).await {
                    Ok(Some(mut src)) => {
                        src.fallback_used = true;
                        src.resolved_plugin_id = Some(plugin.id.clone());
                        return Ok(Some(src));
                    }
                    Ok(None) => attempts.push(FallbackAttempt {
                        plugin_id: plugin.id.clone(),
                        plugin_name: plugin.name.clone(),
                        quality: q.as_str().to_string(),
                        score: Some(score),
                        reason: "candidate returned empty url".to_string(),
                    }),
                    Err(err) => attempts.push(FallbackAttempt {
                        plugin_id: plugin.id.clone(),
                        plugin_name: plugin.name.clone(),
                        quality: q.as_str().to_string(),
                        score: Some(score),
                        reason: err.to_string(),
                    }),
                }
            }
        }

        Ok(None)
    }

    fn check_local_source(
        &self,
        track: &Track,
        quality_pref: AudioQuality,
        policy: FallbackPolicy,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        if let Some(dl) = self.db.find_completed_download(&track.uid)? {
            if let Some(path_str) = dl.final_path {
                let p = Path::new(&path_str);
                if p.is_file() && std::fs::metadata(p).map(|m| m.len() > 0).unwrap_or(false) {
                    // Only bypass local if user explicitly prioritized lossless over local lossy file.
                    let upgrade_needed = policy == FallbackPolicy::LosslessOverOriginal
                        && quality_pref == AudioQuality::Super
                        && dl.quality != AudioQuality::Super;
                    if !upgrade_needed {
                        return Ok(Some(PlayableSource {
                            uri: format!("file://{path_str}"),
                            is_local: true,
                            headers: HashMap::new(),
                            quality: dl.quality,
                            mime_hint: mime_from_ext(p),
                            resolved_plugin_id: Some("local_download".to_string()),
                            fallback_used: false,
                            expires_at_ms: None,
                        }));
                    }
                }
            }
        }

        if let Some(lt) = self.db.find_local_track_for(&track.title, &track.artist)? {
            let p = Path::new(&lt.file_path);
            if p.is_file() && std::fs::metadata(p).map(|m| m.len() > 0).unwrap_or(false) {
                let local_q = if lt.format == "flac" || lt.format == "wav" || lt.format == "alac" {
                    AudioQuality::Super
                } else {
                    AudioQuality::High
                };
                let upgrade_needed = policy == FallbackPolicy::LosslessOverOriginal
                    && quality_pref == AudioQuality::Super
                    && local_q != AudioQuality::Super;
                if !upgrade_needed {
                    return Ok(Some(PlayableSource {
                        uri: format!("file://{}", lt.file_path),
                        is_local: true,
                        headers: HashMap::new(),
                        quality: local_q,
                        mime_hint: mime_from_ext(p),
                        resolved_plugin_id: Some("local_library".to_string()),
                        fallback_used: false,
                        expires_at_ms: None,
                    }));
                }
            }
        }

        Ok(None)
    }

    fn get_cached(&self, uid: &str, quality: AudioQuality) -> Option<PlayableSource> {
        let mut guard = self.cache.lock().ok()?;
        let key = (uid.to_string(), quality);
        if let Some(entry) = guard.get(&key) {
            if entry.cached_at.elapsed() < DIRECT_URL_CACHE_TTL {
                return Some(entry.source.clone());
            }
            guard.remove(&key);
        }
        None
    }

    fn put_cached(&self, uid: &str, quality: AudioQuality, source: PlayableSource) {
        if let Ok(mut guard) = self.cache.lock() {
            guard.insert(
                (uid.to_string(), quality),
                CachedSource {
                    source,
                    cached_at: Instant::now(),
                },
            );
        }
    }

    fn is_circuit_open(&self, plugin_id: &str) -> bool {
        let Ok(mut guard) = self.circuits.lock() else {
            return false;
        };
        if let Some(st) = guard.get_mut(plugin_id) {
            if let Some(until) = st.open_until {
                if Instant::now() < until {
                    return true;
                }
                st.open_until = None;
                st.consecutive_failures = 0;
            }
        }
        false
    }

    fn record_success(&self, plugin_id: &str) {
        record_success_map(&self.circuits, plugin_id);
    }

    fn record_failure(&self, plugin_id: &str) {
        record_failure_map(&self.circuits, plugin_id);
    }
}

fn record_success_map(circuits: &Arc<Mutex<HashMap<String, CircuitState>>>, plugin_id: &str) {
    if let Ok(mut guard) = circuits.lock() {
        let st = guard.entry(plugin_id.to_string()).or_default();
        st.consecutive_failures = 0;
        st.open_until = None;
    }
}

fn record_failure_map(circuits: &Arc<Mutex<HashMap<String, CircuitState>>>, plugin_id: &str) {
    if let Ok(mut guard) = circuits.lock() {
        let st = guard.entry(plugin_id.to_string()).or_default();
        st.consecutive_failures += 1;
        if st.consecutive_failures >= CIRCUIT_BREAKER_THRESHOLD {
            st.open_until = Some(Instant::now() + CIRCUIT_BREAKER_OPEN_DURATION);
        }
    }
}

fn plugin_supports_music_search(p: &StoredPlugin) -> bool {
    #[derive(Deserialize, Default)]
    #[serde(rename_all = "camelCase")]
    struct MetaCheck {
        #[serde(default)]
        supported_search_type: Vec<String>,
        #[serde(default)]
        capabilities: Vec<String>,
    }
    let parsed: MetaCheck = serde_json::from_str(&p.meta_json).unwrap_or_default();
    let has_search = parsed.capabilities.is_empty() || parsed.capabilities.iter().any(|c| c == "search");
    let has_music = parsed.supported_search_type.is_empty()
        || parsed.supported_search_type.iter().any(|t| t == "music");
    has_search && has_music
}

/// Scores a candidate track against the target track on a 0..=100 scale (Spec 3.2):
/// - Title match (up to 50 pts) with version-tag discrimination (`Live`, `Remix`, `DJ`, etc.)
/// - Artist set intersection (up to 30 pts)
/// - Duration delta (up to 20 pts; >15s incurs penalty)
pub fn score_candidate(target: &Track, cand: &Track) -> u8 {
    let mut score: i32 = 0;

    // 1. Title score (max 50)
    let t_base = strip_version_parens(&target.title);
    let c_base = strip_version_parens(&cand.title);
    let t_tags = extract_version_tags(&target.title);
    let c_tags = extract_version_tags(&cand.title);

    if !t_base.is_empty() && t_base == c_base {
        score += 50;
    } else if !t_base.is_empty() && (c_base.contains(&t_base) || t_base.contains(&c_base)) {
        score += 36;
    } else {
        score += (token_jaccard(&t_base, &c_base) * 35.0).round() as i32;
    }

    // Penalize mismatched version qualifiers (e.g. Studio vs Live / Remix / Instrumental).
    if t_tags != c_tags {
        score -= 28;
    }

    // 2. Artist set intersection (max 30)
    let t_artists = split_artists(&target.artist);
    let c_artists = split_artists(&cand.artist);
    if !t_artists.is_empty() && !c_artists.is_empty() {
        let inter = t_artists.intersection(&c_artists).count();
        let union = t_artists.union(&c_artists).count().max(1);
        if inter > 0 {
            let ratio = inter as f64 / union as f64;
            score += (15.0 + 15.0 * ratio).round() as i32;
        } else {
            // Check substring containment for combined artist strings.
            let t_joined = target.artist.to_ascii_lowercase();
            let c_joined = cand.artist.to_ascii_lowercase();
            if t_joined.contains(&c_joined) || c_joined.contains(&t_joined) {
                score += 20;
            }
        }
    }

    // 3. Duration delta (max 20)
    match (target.duration_sec, cand.duration_sec) {
        (Some(d1), Some(d2)) if d1 > 0.0 && d2 > 0.0 => {
            let delta = (d1 - d2).abs();
            if delta <= 3.0 {
                score += 20;
            } else if delta <= 8.0 {
                let decayed = 20.0 - ((delta - 3.0) / 5.0) * 14.0;
                score += decayed.round() as i32;
            } else if delta <= 15.0 {
                score += 0;
            } else {
                score -= 15;
            }
        }
        _ => {
            // Neutral partial credit when duration metadata is missing on one side.
            score += 8;
        }
    }

    score.clamp(0, 100) as u8
}

fn strip_version_parens(s: &str) -> String {
    let lower = s.to_ascii_lowercase();
    let mut out = String::with_capacity(lower.len());
    let mut depth = 0i32;
    for ch in lower.chars() {
        match ch {
            '(' | '（' | '[' | '【' => depth += 1,
            ')' | '）' | ']' | '】' => {
                if depth > 0 {
                    depth -= 1;
                }
            }
            c if depth == 0 && (c.is_alphanumeric() || !c.is_ascii_punctuation()) => {
                if !c.is_whitespace() {
                    out.push(c);
                }
            }
            _ => {}
        }
    }
    out
}

fn extract_version_tags(s: &str) -> HashSet<&'static str> {
    let lower = s.to_ascii_lowercase();
    let keywords = [
        ("live", "live"),
        ("现场", "live"),
        ("remix", "remix"),
        ("dj", "dj"),
        ("伴奏", "inst"),
        ("instrumental", "inst"),
        ("acoustic", "acoustic"),
        ("cover", "cover"),
        ("翻唱", "cover"),
    ];
    let mut out = HashSet::new();
    for (needle, tag) in keywords {
        if lower.contains(needle) {
            out.insert(tag);
        }
    }
    out
}

fn split_artists(raw: &str) -> HashSet<String> {
    raw.split(['/', '&', ',', '、', ';'])
        .flat_map(|part| part.split(" feat."))
        .flat_map(|part| part.split(" ft."))
        .map(|s| s.trim().to_ascii_lowercase())
        .filter(|s| !s.is_empty())
        .collect()
}

fn token_jaccard(a: &str, b: &str) -> f64 {
    let sa: HashSet<char> = a.chars().collect();
    let sb: HashSet<char> = b.chars().collect();
    if sa.is_empty() || sb.is_empty() {
        return 0.0;
    }
    let inter = sa.intersection(&sb).count() as f64;
    let union = sa.union(&sb).count() as f64;
    inter / union
}

fn mime_from_ext(path: &Path) -> Option<String> {
    let ext = path.extension()?.to_str()?.to_ascii_lowercase();
    let mime = match ext.as_str() {
        "mp3" => "audio/mpeg",
        "flac" => "audio/flac",
        "m4a" | "mp4" => "audio/mp4",
        "ogg" | "opus" => "audio/ogg",
        "wav" => "audio/wav",
        _ => return None,
    };
    Some(mime.to_string())
}

pub fn build_plugin_music_item(track: &Track) -> serde_json::Value {
    let mut obj = serde_json::from_str::<serde_json::Value>(&track.extra_json)
        .ok()
        .and_then(|v| v.as_object().cloned())
        .unwrap_or_default();

    obj.entry("id")
        .or_insert_with(|| serde_json::Value::String(track.raw_id.clone()));
    obj.entry("title")
        .or_insert_with(|| serde_json::Value::String(track.title.clone()));
    obj.entry("artist")
        .or_insert_with(|| serde_json::Value::String(track.artist.clone()));
    if let Some(alb) = &track.album {
        obj.entry("album")
            .or_insert_with(|| serde_json::Value::String(alb.clone()));
    }
    if let Some(dur) = track.duration_sec {
        obj.entry("duration").or_insert_with(|| serde_json::json!(dur));
    }
    if let Some(art) = &track.artwork_url {
        obj.entry("artwork")
            .or_insert_with(|| serde_json::Value::String(art.clone()));
    }
    serde_json::Value::Object(obj)
}

pub fn parse_media_source_value(
    val: serde_json::Value,
    quality: AudioQuality,
    plugin_id: &str,
) -> Option<PlayableSource> {
    if val.is_null() {
        return None;
    }
    let url = val.get("url").and_then(|v| v.as_str())?.trim().to_string();
    if url.is_empty() {
        return None;
    }

    let mut headers = HashMap::new();
    if let Some(obj) = val.get("headers").and_then(|v| v.as_object()) {
        for (k, v) in obj {
            if let Some(vs) = v.as_str() {
                headers.insert(k.clone(), vs.to_string());
            }
        }
    }
    if let Some(ua) = val.get("userAgent").and_then(|v| v.as_str()) {
        headers.entry("User-Agent".to_string()).or_insert_with(|| ua.to_string());
    }

    Some(PlayableSource {
        uri: url,
        is_local: false,
        headers,
        quality,
        mime_hint: val.get("mimeType").and_then(|v| v.as_str()).map(String::from),
        resolved_plugin_id: Some(plugin_id.to_string()),
        fallback_used: false,
        expires_at_ms: Some(Utc::now().timestamp_millis() + 5 * 60 * 1000),
    })
}

pub fn parse_search_tracks(plugin_id: &str, val: serde_json::Value) -> Vec<Track> {
    let arr = val
        .get("data")
        .and_then(|d| d.as_array())
        .or_else(|| val.as_array())
        .cloned()
        .unwrap_or_default();

    arr.into_iter()
        .filter_map(|item| parse_single_track(plugin_id, item))
        .collect()
}

pub fn parse_single_track(plugin_id: &str, item: serde_json::Value) -> Option<Track> {
    let raw_id = item
        .get("id")
        .map(|v| match v {
            serde_json::Value::String(s) => s.clone(),
            other => other.to_string(),
        })
        .filter(|s| !s.is_empty())?;

    let title = item
        .get("title")
        .and_then(|v| v.as_str())
        .unwrap_or("Unknown")
        .to_string();
    let artist = item
        .get("artist")
        .and_then(|v| v.as_str())
        .unwrap_or("Unknown")
        .to_string();
    let album = item.get("album").and_then(|v| v.as_str()).map(String::from);
    let duration_sec = item.get("duration").and_then(|v| v.as_f64());
    let artwork_url = item
        .get("artwork")
        .or_else(|| item.get("coverImg"))
        .and_then(|v| v.as_str())
        .map(String::from);

    let extra_json = serde_json::to_string(&item).unwrap_or_else(|_| "{}".to_string());

    Some(Track {
        uid: Track::compute_uid(plugin_id, &raw_id),
        plugin_id: plugin_id.to_string(),
        raw_id,
        title,
        artist,
        album,
        duration_sec,
        artwork_url,
        extra_json,
    })
}
