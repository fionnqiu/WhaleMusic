use crate::error::{FallbackAttempt, WhaleError};
use crate::logging::RedactingLogBuffer;
use crate::models::{
    AudioQuality, FallbackPolicy, PlayableSource, QualityOption, SearchResult, Track,
    TrackSourceOption,
};
use crate::platforms::{canonical_platform_id, clean_cdn_url, is_builtin_platform, PlatformRegistry};
use crate::search_cache::SearchCache;
use crate::storage::{Database, StoredPlugin};
use chrono::Utc;
use serde::Deserialize;
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::sync::Semaphore;
use whale_plugin_runtime::{LxPlatformCapability, PluginRuntime};

const DIRECT_URL_CACHE_TTL: Duration = Duration::from_secs(5 * 60);
const FAILED_SOURCE_TTL: Duration = Duration::from_secs(3 * 60);
const CIRCUIT_BREAKER_THRESHOLD: u32 = 3;
const CIRCUIT_BREAKER_OPEN_DURATION: Duration = Duration::from_secs(5 * 60);
const CROSS_SOURCE_CONCURRENCY: usize = 4;
const BUILTIN_URL_TIMEOUT: Duration = Duration::from_millis(2000);
const LX_REQUEST_TIMEOUT: Duration = Duration::from_millis(2000);
const ENRICH_INFO_TIMEOUT: Duration = Duration::from_millis(1500);
/// 并发竞速时若低优先级音源率先返回有效直链，最多等待高优先级音源 250ms，避免被单个慢/超时源拖累起播。
const PRIORITY_GRACE_WINDOW: Duration = Duration::from_millis(250);
const CROSS_SOURCE_TIMEOUT: Duration = Duration::from_millis(2500);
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

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct StoredLxMeta {
    #[serde(default)]
    source_kind: Option<String>,
    #[serde(default)]
    lx_sources: HashMap<String, LxPlatformCapability>,
}

/// Deterministic 4-stage PlayableSource resolution pipeline (Pure LX Two-Layer Core):
/// 1) Local-first (completed downloads & scanned local files)
/// 2) Original platform resolution: 5-min cache -> enabled LX custom sources (priority order + failover) -> built-in platform direct URL
/// 3) Smart cross-platform fallback (search other built-in platforms, score >= 65, then LX sources -> built-in URL)
/// 4) Structured `FallbackExhausted` error
#[derive(Clone)]
pub struct PlayableResolver {
    db: Database,
    runtime: PluginRuntime,
    platforms: PlatformRegistry,
    logs: RedactingLogBuffer,
    cache: Arc<Mutex<HashMap<(String, String), CachedSource>>>,
    circuits: Arc<Mutex<HashMap<String, CircuitState>>>,
    failed_track_sources: Arc<Mutex<HashMap<(String, String), Instant>>>,
    inspected_lx_ids: Arc<Mutex<HashSet<String>>>,
    search_cache: SearchCache,
}

impl PlayableResolver {
    pub fn with_search_cache(
        db: Database,
        runtime: PluginRuntime,
        platforms: PlatformRegistry,
        logs: RedactingLogBuffer,
        search_cache: SearchCache,
    ) -> Self {
        Self {
            db,
            runtime,
            platforms,
            logs,
            cache: Arc::new(Mutex::new(HashMap::new())),
            circuits: Arc::new(Mutex::new(HashMap::new())),
            failed_track_sources: Arc::new(Mutex::new(HashMap::new())),
            inspected_lx_ids: Arc::new(Mutex::new(HashSet::new())),
            search_cache,
        }
    }

    /// Marks a `(track_uid, plugin_id)` pair as temporarily unplayable when the player
    /// fails to buffer/decode the resolved URL, evicting its cached source so the next
    /// resolve immediately skips to the next available source.
    pub fn report_playback_failure(&self, track_uid: &str, plugin_id: &str) {
        let trimmed_uid = track_uid.trim();
        let trimmed_pid = plugin_id.trim();
        if trimmed_uid.is_empty() {
            return;
        }
        if !trimmed_pid.is_empty() {
            if let Ok(mut guard) = self.failed_track_sources.lock() {
                guard.insert(
                    (trimmed_uid.to_string(), trimmed_pid.to_string()),
                    Instant::now(),
                );
            }
            self.record_failure(trimmed_pid);
        }
        if let Ok(mut cache) = self.cache.lock() {
            cache.retain(|(uid, _), entry| {
                if uid != trimmed_uid {
                    return true;
                }
                if trimmed_pid.is_empty() {
                    return false;
                }
                entry.source.resolved_plugin_id.as_deref() != Some(trimmed_pid)
            });
        }
    }

    fn is_track_source_failed(&self, track_uid: &str, plugin_id: &str) -> bool {
        let Ok(mut guard) = self.failed_track_sources.lock() else {
            return false;
        };
        let key = (track_uid.to_string(), plugin_id.to_string());
        if let Some(ts) = guard.get(&key) {
            if ts.elapsed() < FAILED_SOURCE_TTL {
                return true;
            }
            guard.remove(&key);
        }
        false
    }

    pub async fn resolve_playable(
        &self,
        track: &Track,
        quality_pref: AudioQuality,
        policy: FallbackPolicy,
        prefer_local: bool,
    ) -> Result<PlayableSource, WhaleError> {
        self.resolve_playable_with_options(track, quality_pref, policy, prefer_local, true)
            .await
    }

    /// Resolves a playable URL with explicit control over local-first and
    /// cross-platform fallback (`allow_cross_source = false` enforces strict
    /// manual single-platform playback without jumping to another platform).
    pub async fn resolve_playable_with_options(
        &self,
        track: &Track,
        quality_pref: AudioQuality,
        policy: FallbackPolicy,
        prefer_local: bool,
        allow_cross_source: bool,
    ) -> Result<PlayableSource, WhaleError> {
        let mut attempts: Vec<FallbackAttempt> = Vec::new();

        // Stage 1: Local-first lookup (completed download or scanned local track).
        if prefer_local {
            if let Some(local_src) = self.check_local_source(track, quality_pref, policy)? {
                return Ok(local_src);
            }
        }

        // Stage 2: Memory cache (auto mode only) & original platform.
        if allow_cross_source {
            if let Some(cached) = self.get_cached(&track.uid, quality_pref.as_str()) {
                return Ok(cached);
            }
        }

        let orig_platform = canonical_platform_id(&track.plugin_id).to_string();
        let order = AudioQuality::fallback_order(quality_pref);

        match policy {
            FallbackPolicy::SameSourceQualityFirst => {
                if let Some(src) = self
                    .resolve_for_platform(&orig_platform, track, &order, false, &mut attempts)
                    .await
                {
                    if allow_cross_source {
                        self.put_cached(&track.uid, quality_pref.as_str(), src.clone());
                    }
                    return Ok(src);
                }
            }
            FallbackPolicy::LosslessOverOriginal => {
                let first_pass: &[AudioQuality] = if allow_cross_source {
                    &[quality_pref]
                } else {
                    &order
                };
                if let Some(src) = self
                    .resolve_for_platform(&orig_platform, track, first_pass, false, &mut attempts)
                    .await
                {
                    if allow_cross_source {
                        self.put_cached(&track.uid, quality_pref.as_str(), src.clone());
                    }
                    return Ok(src);
                }

                if allow_cross_source {
                    // Try cross-platform fallback at the preferred quality before downgrading.
                    if let Some(src) = self
                        .try_cross_source(track, &[quality_pref], &mut attempts)
                        .await?
                    {
                        self.put_cached(&track.uid, quality_pref.as_str(), src.clone());
                        return Ok(src);
                    }

                    let lower_qualities: Vec<AudioQuality> =
                        order.iter().copied().skip(1).collect();
                    if !lower_qualities.is_empty() {
                        if let Some(src) = self
                            .resolve_for_platform(
                                &orig_platform,
                                track,
                                &lower_qualities,
                                false,
                                &mut attempts,
                            )
                            .await
                        {
                            self.put_cached(&track.uid, quality_pref.as_str(), src.clone());
                            return Ok(src);
                        }
                    }
                }
            }
        }

        // Stage 3: Smart cross-platform fallback across other enabled built-in platforms.
        if allow_cross_source {
            if let Some(src) = self.try_cross_source(track, &order, &mut attempts).await? {
                self.put_cached(&track.uid, quality_pref.as_str(), src.clone());
                return Ok(src);
            }
        }

        // Stage 4: Exhausted.
        Err(WhaleError::FallbackExhausted { attempts })
    }

    /// Ensures enabled bundled LX scripts have run one-time QuickJS capability inspection
    /// so `lxSources[platform].qualitys` reflects real script-declared tiers (`hires`, `master`, `128k`, etc.).
    pub async fn ensure_enabled_lx_qualities_inspected(&self) {
        let Ok(enabled) = self.db.list_stored_plugins(true) else {
            return;
        };
        for mut plugin in enabled {
            if is_builtin_platform(&plugin.id) {
                continue;
            }
            if let Ok(guard) = self.inspected_lx_ids.lock() {
                if guard.contains(&plugin.id) {
                    continue;
                }
            }
            if !plugin.meta_json.contains("\"isBuiltinLx\":true")
                || plugin.meta_json.contains("\"lxQualitiesInspected\":true")
            {
                if let Ok(mut guard) = self.inspected_lx_ids.lock() {
                    guard.insert(plugin.id.clone());
                }
                continue;
            }
            if let Ok(lx_meta) = self.runtime.inspect_lx_source(&plugin.code).await {
                if let Ok(mut meta_val) = serde_json::from_str::<serde_json::Value>(&plugin.meta_json) {
                    if let Some(obj) = meta_val.as_object_mut() {
                        obj.insert("lxQualitiesInspected".to_string(), serde_json::json!(true));
                        if !lx_meta.sources.is_empty() {
                            let mut platforms: Vec<String> = lx_meta
                                .sources
                                .keys()
                                .filter(|k| k.as_str() != "local")
                                .cloned()
                                .collect();
                            platforms.sort();
                            obj.insert(
                                "lxSupportedPlatforms".to_string(),
                                serde_json::json!(platforms),
                            );
                            obj.insert("lxSources".to_string(), serde_json::json!(lx_meta.sources));
                        }
                    }
                    plugin.meta_json = meta_val.to_string();
                    let _ = self.db.upsert_plugin(&plugin);
                }
                if let Ok(mut guard) = self.inspected_lx_ids.lock() {
                    guard.insert(plugin.id.clone());
                }
            }
        }
    }

    /// Discovers every canonical fine-grained audio quality tier supported for `track`
    /// across enabled LX sources for its platform + enabled built-in official capability,
    /// sorted from highest to lowest.
    pub async fn get_available_qualities(
        &self,
        track: &Track,
    ) -> Result<Vec<QualityOption>, WhaleError> {
        if track.plugin_id == "local" {
            let lower = track.raw_id.to_ascii_lowercase();
            let is_lossless =
                lower.ends_with(".flac") || lower.ends_with(".wav") || lower.ends_with(".alac");
            return Ok(vec![QualityOption {
                id: "local".to_string(),
                label: if is_lossless { "本地无损" } else { "本地音频" }.to_string(),
                tier: if is_lossless {
                    AudioQuality::Super
                } else {
                    AudioQuality::High
                },
            }]);
        }

        self.ensure_enabled_lx_qualities_inspected().await;
        let platform_id = canonical_platform_id(&track.plugin_id);
        let mut seen: HashMap<String, QualityOption> = HashMap::new();

        let insert_raw = |map: &mut HashMap<String, QualityOption>, raw: &str| {
            if let Some(opt) = QualityOption::from_raw_id(raw) {
                map.entry(opt.id.clone()).or_insert(opt);
            }
        };

        for (_lx_plugin, cap) in self.find_lx_sources_for_platform(platform_id) {
            if cap.qualitys.is_empty() {
                for raw in ["128k", "320k", "flac"] {
                    insert_raw(&mut seen, raw);
                }
            } else {
                for raw in &cap.qualitys {
                    insert_raw(&mut seen, raw);
                }
            }
        }

        if let Ok(Some(builtin_row)) = self.db.get_plugin(platform_id) {
            if builtin_row.enabled && !self.is_circuit_open(platform_id) {
                let has_cookie = builtin_row
                    .user_vars
                    .get("cookie")
                    .map(|c| !c.trim().is_empty())
                    .unwrap_or(false);
                if has_cookie {
                    let tiers: &[&str] = if platform_id == "wy" || platform_id == "tx" {
                        &["128k", "192k", "320k", "flac"]
                    } else {
                        &["128k", "320k", "flac"]
                    };
                    for raw in tiers {
                        insert_raw(&mut seen, raw);
                    }
                } else {
                    insert_raw(&mut seen, "128k");
                    if platform_id == "wy" || platform_id == "kw" {
                        insert_raw(&mut seen, "320k");
                    }
                }
            }
        }

        if seen.is_empty() {
            insert_raw(&mut seen, "320k");
            insert_raw(&mut seen, "128k");
        }

        let mut list: Vec<QualityOption> = seen.into_values().collect();
        list.sort_by(|a, b| {
            QualityOption::rank_for_id(&b.id)
                .cmp(&QualityOption::rank_for_id(&a.id))
                .then_with(|| a.id.cmp(&b.id))
        });
        Ok(list)
    }

    /// Resolves `track` at an optional exact fine-grained `quality_id` (e.g. `Some("flac24bit")`),
    /// or automatically starts from the highest supported quality (`None`) and gracefully downgrades.
    pub async fn resolve_playable_by_quality_id(
        &self,
        track: &Track,
        quality_id: Option<&str>,
        policy: FallbackPolicy,
        prefer_local: bool,
        allow_cross_source: bool,
    ) -> Result<PlayableSource, WhaleError> {
        let mut attempts: Vec<FallbackAttempt> = Vec::new();
        let available = self.get_available_qualities(track).await?;
        let target_ladder = build_resolution_ladder(&available, quality_id);
        let top_coarse = target_ladder
            .first()
            .map(|o| o.tier)
            .unwrap_or(AudioQuality::Super);

        // Stage 1: Local-first lookup when auto-resolving.
        if prefer_local && quality_id.is_none() {
            if let Some(local_src) = self.check_local_source(track, top_coarse, policy)? {
                return Ok(local_src);
            }
        }

        let cache_key = quality_id
            .and_then(QualityOption::canonical_id)
            .unwrap_or("auto");
        if allow_cross_source {
            if let Some(cached) = self.get_cached(&track.uid, cache_key) {
                return Ok(cached);
            }
        }

        let orig_platform = canonical_platform_id(&track.plugin_id).to_string();

        match policy {
            FallbackPolicy::SameSourceQualityFirst => {
                if let Some(src) = self
                    .resolve_for_platform_exact(
                        &orig_platform,
                        track,
                        &target_ladder,
                        false,
                        &mut attempts,
                    )
                    .await
                {
                    if allow_cross_source {
                        self.put_cached(&track.uid, cache_key, src.clone());
                    }
                    return Ok(src);
                }
            }
            FallbackPolicy::LosslessOverOriginal => {
                let first_pass: Vec<QualityOption> = if allow_cross_source {
                    target_ladder.iter().take(1).cloned().collect()
                } else {
                    target_ladder.clone()
                };
                if let Some(src) = self
                    .resolve_for_platform_exact(
                        &orig_platform,
                        track,
                        &first_pass,
                        false,
                        &mut attempts,
                    )
                    .await
                {
                    if allow_cross_source {
                        self.put_cached(&track.uid, cache_key, src.clone());
                    }
                    return Ok(src);
                }

                if allow_cross_source {
                    if let Some(src) = self
                        .try_cross_source(track, &[top_coarse], &mut attempts)
                        .await?
                    {
                        self.put_cached(&track.uid, cache_key, src.clone());
                        return Ok(src);
                    }
                    let rest: Vec<QualityOption> = target_ladder.iter().skip(1).cloned().collect();
                    if !rest.is_empty() {
                        if let Some(src) = self
                            .resolve_for_platform_exact(
                                &orig_platform,
                                track,
                                &rest,
                                false,
                                &mut attempts,
                            )
                            .await
                        {
                            self.put_cached(&track.uid, cache_key, src.clone());
                            return Ok(src);
                        }
                    }
                }
            }
        }

        if allow_cross_source {
            let mut coarse_order: Vec<AudioQuality> = Vec::new();
            for opt in &target_ladder {
                if !coarse_order.contains(&opt.tier) {
                    coarse_order.push(opt.tier);
                }
            }
            if let Some(src) = self
                .try_cross_source(track, &coarse_order, &mut attempts)
                .await?
            {
                self.put_cached(&track.uid, cache_key, src.clone());
                return Ok(src);
            }
        }

        Err(WhaleError::FallbackExhausted { attempts })
    }

    /// Probes all enabled built-in platforms and returns ONLY those that carry
    /// a matching copy of `track` (`score >= MATCH_SCORE_THRESHOLD`), keeping the
    /// highest-scoring candidate per platform for the Now Playing manual source list.
    pub async fn find_track_sources(
        &self,
        track: &Track,
    ) -> Result<Vec<TrackSourceOption>, WhaleError> {
        let orig_platform = canonical_platform_id(&track.plugin_id).to_string();
        let enabled = self.db.list_stored_plugins(true)?;
        let mut options: Vec<TrackSourceOption> = Vec::new();

        if let Some(orig_plugin) = enabled
            .iter()
            .find(|p| is_builtin_platform(&p.id) && canonical_platform_id(&p.id) == orig_platform)
        {
            options.push(TrackSourceOption {
                plugin_id: canonical_platform_id(&orig_plugin.id).to_string(),
                plugin_name: orig_plugin.name.clone(),
                score: 100,
                is_original: true,
                track: track.clone(),
            });
        }

        let candidates = self.search_candidate_platforms(track, None, None).await?;
        let mut best_by_platform: HashMap<String, (u8, i32, TrackSourceOption)> = HashMap::new();
        for (score, plugin, cand) in candidates {
            let pid = canonical_platform_id(&plugin.id).to_string();
            let replace = best_by_platform
                .get(&pid)
                .map(|(best_score, _, _)| score > *best_score)
                .unwrap_or(true);
            if replace {
                let opt = TrackSourceOption {
                    plugin_id: pid.clone(),
                    plugin_name: plugin.name.clone(),
                    score,
                    is_original: false,
                    track: cand,
                };
                best_by_platform.insert(pid, (score, plugin.priority, opt));
            }
        }

        let mut others: Vec<(u8, i32, TrackSourceOption)> = best_by_platform.into_values().collect();
        others.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
        options.extend(others.into_iter().map(|(_, _, opt)| opt));
        Ok(options)
    }

    /// 优先级加权并发竞速：同时发起官方直链（可选，idx = 0）与当前档位全部健康 LX 音源（idx = 1..），
    /// - 最高优先级源成功时 0ms 立即返回；
    /// - 低优先级源率先返回有效直链时仅给高优先级源 250ms 宽限窗，超时即立刻采纳并取消其余慢请求，
    ///   避免单个超时/限流源把起播拖至 3~10 秒。
    #[allow(clippy::too_many_arguments)]
    async fn race_tier_sources(
        &self,
        platform_id: &str,
        builtin_name: &str,
        builtin_cookie: Option<&str>,
        include_builtin: bool,
        builtin_min_rank: Option<u8>,
        track: &Track,
        quality_label_for_attempt: &str,
        quality_tier: AudioQuality,
        lx_targets: Vec<(StoredPlugin, String)>,
        music_info: Option<serde_json::Value>,
        fallback_used: bool,
        attempts: &mut Vec<FallbackAttempt>,
        timed_out_lx_ids: &mut HashSet<String>,
        failed_lx_ids: Option<&mut HashSet<String>>,
        builtin_fallback_out: &mut Option<PlayableSource>,
    ) -> Option<PlayableSource> {
        enum RaceMsg {
            Builtin {
                outcome: Result<Option<PlayableSource>, (String, bool)>,
            },
            Lx {
                idx: usize,
                plugin_id: String,
                plugin_name: String,
                outcome: Result<Option<PlayableSource>, (String, bool)>,
            },
        }

        let offset: usize = if include_builtin { 1 } else { 0 };
        let total = offset + lx_targets.len();
        if total == 0 {
            return None;
        }

        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<RaceMsg>();
        let mut handles: Vec<tokio::task::JoinHandle<()>> = Vec::with_capacity(total);

        if include_builtin {
            let platforms = self.platforms.clone();
            let pid = platform_id.to_string();
            let tr = track.clone();
            let cookie = builtin_cookie.map(String::from);
            let tx_b = tx.clone();
            handles.push(tokio::spawn(async move {
                let outcome = match tokio::time::timeout(
                    BUILTIN_URL_TIMEOUT,
                    platforms.get_media_url(&pid, &tr, quality_tier, cookie.as_deref()),
                )
                .await
                {
                    Ok(Ok(Some(src))) => Ok(Some(src)),
                    Ok(Ok(None)) => Ok(None),
                    Ok(Err(err)) => Err((err.to_string(), false)),
                    Err(_) => Err(("内置平台直链响应超时".to_string(), true)),
                };
                let _ = tx_b.send(RaceMsg::Builtin { outcome });
            }));
        }

        if !lx_targets.is_empty() {
            // 若调用方尚未预取 music_info，则由共享任务与官方直链并行完成 enrich_music_info（仅 QQ 缺 media_mid 时触发网络）
            let shared_info = Arc::new(tokio::sync::OnceCell::<serde_json::Value>::new());
            if let Some(prefetched) = music_info {
                let _ = shared_info.set(prefetched);
            }
            for (i, (lx_plugin, lx_tier)) in lx_targets.into_iter().enumerate() {
                let idx = offset + i;
                let resolver = self.clone();
                let pid = platform_id.to_string();
                let tr = track.clone();
                let cookie = builtin_cookie.map(String::from);
                let info_cell = shared_info.clone();
                let tx_lx = tx.clone();
                let plugin_id = lx_plugin.id.clone();
                let plugin_name = lx_plugin.name.clone();
                handles.push(tokio::spawn(async move {
                    let info = info_cell
                        .get_or_init(|| async {
                            tokio::time::timeout(
                                ENRICH_INFO_TIMEOUT,
                                resolver
                                    .platforms
                                    .enrich_music_info(&pid, &tr, cookie.as_deref()),
                            )
                            .await
                            .ok()
                            .and_then(|r| r.ok())
                            .unwrap_or_else(|| build_lx_music_item(&tr))
                        })
                        .await
                        .clone();
                    let outcome = match tokio::time::timeout(
                        LX_REQUEST_TIMEOUT,
                        resolver.fetch_from_lx_source(&lx_plugin, &pid, &lx_tier, info, quality_tier),
                    )
                    .await
                    {
                        Ok(Ok(Some(src))) => Ok(Some(src)),
                        Ok(Ok(None)) => Ok(None),
                        Ok(Err(err)) => Err((err.to_string(), false)),
                        Err(_) => Err(("LX 音源响应超时（>2s）".to_string(), true)),
                    };
                    let _ = tx_lx.send(RaceMsg::Lx {
                        idx,
                        plugin_id,
                        plugin_name,
                        outcome,
                    });
                }));
            }
        }
        drop(tx);

        let mut finished = vec![false; total];
        let mut remaining = total;
        let mut best_win: Option<(usize, PlayableSource)> = None;
        let mut grace_deadline: Option<tokio::time::Instant> = None;
        let mut failed_lx_mut = failed_lx_ids;

        let all_higher_done = |done: &[bool], winner_idx: usize| -> bool {
            done.iter().take(winner_idx).all(|&d| d)
        };

        while remaining > 0 {
            let next_msg = if let Some(deadline) = grace_deadline {
                tokio::select! {
                    msg = rx.recv() => msg,
                    _ = tokio::time::sleep_until(deadline) => None,
                }
            } else {
                rx.recv().await
            };

            let Some(msg) = next_msg else {
                break;
            };
            remaining -= 1;

            match msg {
                RaceMsg::Builtin { outcome } => {
                    finished[0] = true;
                    match outcome {
                        Ok(Some(mut src)) => {
                            self.record_success(platform_id);
                            src.fallback_used = fallback_used;
                            let meets_target = builtin_min_rank
                                .map(|min_r| src.quality.rank() >= min_r)
                                .unwrap_or(true);
                            if meets_target {
                                best_win = Some((0, src));
                                break;
                            } else {
                                *builtin_fallback_out = Some(src);
                            }
                        }
                        Ok(None) => {
                            attempts.push(FallbackAttempt {
                                plugin_id: platform_id.to_string(),
                                plugin_name: builtin_name.to_string(),
                                quality: quality_label_for_attempt.to_string(),
                                score: None,
                                reason: "内置平台未返回完整直链（VIP 限制或仅试听片段）".to_string(),
                            });
                        }
                        Err((reason, _timed_out)) => {
                            self.record_failure(platform_id);
                            attempts.push(FallbackAttempt {
                                plugin_id: platform_id.to_string(),
                                plugin_name: builtin_name.to_string(),
                                quality: quality_label_for_attempt.to_string(),
                                score: None,
                                reason,
                            });
                        }
                    }
                }
                RaceMsg::Lx {
                    idx,
                    plugin_id,
                    plugin_name,
                    outcome,
                } => {
                    finished[idx] = true;
                    match outcome {
                        Ok(Some(mut src)) => {
                            src.fallback_used = fallback_used;
                            let replace = best_win
                                .as_ref()
                                .map(|(best_idx, _)| idx < *best_idx)
                                .unwrap_or(true);
                            if replace {
                                best_win = Some((idx, src));
                            }
                        }
                        Ok(None) => {
                            if let Some(ref mut set) = failed_lx_mut {
                                set.insert(plugin_id.clone());
                            }
                            attempts.push(FallbackAttempt {
                                plugin_id,
                                plugin_name,
                                quality: quality_label_for_attempt.to_string(),
                                score: None,
                                reason: "LX 音源返回空地址".to_string(),
                            });
                        }
                        Err((reason, timed_out)) => {
                            if timed_out {
                                timed_out_lx_ids.insert(plugin_id.clone());
                                self.record_failure(&plugin_id);
                            }
                            if let Some(ref mut set) = failed_lx_mut {
                                set.insert(plugin_id.clone());
                            }
                            attempts.push(FallbackAttempt {
                                plugin_id,
                                plugin_name,
                                quality: quality_label_for_attempt.to_string(),
                                score: None,
                                reason,
                            });
                        }
                    }
                }
            }

            if let Some((best_idx, _)) = &best_win {
                if all_higher_done(&finished, *best_idx) {
                    break;
                }
                if grace_deadline.is_none() {
                    grace_deadline = Some(tokio::time::Instant::now() + PRIORITY_GRACE_WINDOW);
                }
            }
        }

        for h in handles {
            h.abort();
        }
        best_win.map(|(_, src)| src)
    }

    /// Resolves a playable URL on `platform_id` across `qualities`:
    /// races official built-in direct URL (rejecting VIP/trial-only clips) concurrently with enabled LX custom sources.
    async fn resolve_for_platform(
        &self,
        platform_id: &str,
        track: &Track,
        qualities: &[AudioQuality],
        fallback_used: bool,
        attempts: &mut Vec<FallbackAttempt>,
    ) -> Option<PlayableSource> {
        let builtin_row = self.db.get_plugin(platform_id).ok().flatten();
        let builtin_enabled = builtin_row.as_ref().map(|p| p.enabled).unwrap_or(false);
        let builtin_name = builtin_row
            .as_ref()
            .map(|p| p.name.clone())
            .unwrap_or_else(|| platform_id.to_string());
        let builtin_cookie = builtin_row
            .as_ref()
            .and_then(|p| p.user_vars.get("cookie"))
            .map(String::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from);

        let lx_candidates = self.find_lx_sources_for_platform(platform_id);
        let mut failed_lx_ids: HashSet<String> = HashSet::new();
        let mut timed_out_lx_ids: HashSet<String> = HashSet::new();
        let mut builtin_tried = false;
        let mut builtin_fallback: Option<PlayableSource> = None;

        for &q in qualities {
            let try_builtin = !builtin_tried
                && is_builtin_platform(platform_id)
                && builtin_enabled
                && !self.is_circuit_open(platform_id)
                && !self.is_track_source_failed(&track.uid, platform_id);
            if try_builtin {
                builtin_tried = true;
            }

            let lx_targets: Vec<(StoredPlugin, String)> = lx_candidates
                .iter()
                .filter(|(p, _)| {
                    !failed_lx_ids.contains(&p.id)
                        && !timed_out_lx_ids.contains(&p.id)
                        && !self.is_track_source_failed(&track.uid, &p.id)
                })
                .filter_map(|(p, cap)| {
                    pick_lx_quality_for_tier(q, &cap.qualitys)
                        .map(|tier| (p.clone(), tier.to_string()))
                })
                .collect();

            if let Some(src) = self
                .race_tier_sources(
                    platform_id,
                    &builtin_name,
                    builtin_cookie.as_deref(),
                    try_builtin,
                    None,
                    track,
                    q.as_str(),
                    q,
                    lx_targets,
                    None,
                    fallback_used,
                    attempts,
                    &mut timed_out_lx_ids,
                    Some(&mut failed_lx_ids),
                    &mut builtin_fallback,
                )
                .await
            {
                return Some(src);
            }
        }

        builtin_fallback
    }

    /// Fine-grained platform resolver walking exact quality IDs (`master`, `flac24bit`, `flac`, `320k`, `128k`).
    /// Races official direct URL and eligible LX sources concurrently per tier while respecting priority.
    async fn resolve_for_platform_exact(
        &self,
        platform_id: &str,
        track: &Track,
        ladder: &[QualityOption],
        fallback_used: bool,
        attempts: &mut Vec<FallbackAttempt>,
    ) -> Option<PlayableSource> {
        if ladder.is_empty() {
            return None;
        }
        let builtin_row = self.db.get_plugin(platform_id).ok().flatten();
        let builtin_enabled = builtin_row.as_ref().map(|p| p.enabled).unwrap_or(false);
        let builtin_name = builtin_row
            .as_ref()
            .map(|p| p.name.clone())
            .unwrap_or_else(|| platform_id.to_string());
        let builtin_cookie = builtin_row
            .as_ref()
            .and_then(|p| p.user_vars.get("cookie"))
            .map(String::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from);

        let lx_candidates = self.find_lx_sources_for_platform(platform_id);
        let mut timed_out_lx_ids: HashSet<String> = HashSet::new();
        let mut builtin_fallback: Option<PlayableSource> = None;
        let mut builtin_tried = false;

        for (step_idx, opt) in ladder.iter().enumerate() {
            if let Some(ref bf) = builtin_fallback {
                if bf.quality.rank() >= opt.tier.rank() {
                    return builtin_fallback;
                }
            }

            let try_builtin = step_idx == 0
                && !builtin_tried
                && is_builtin_platform(platform_id)
                && builtin_enabled
                && !self.is_circuit_open(platform_id)
                && !self.is_track_source_failed(&track.uid, platform_id);
            if try_builtin {
                builtin_tried = true;
            }

            let lx_targets: Vec<(StoredPlugin, String)> = lx_candidates
                .iter()
                .filter(|(p, _)| {
                    !timed_out_lx_ids.contains(&p.id)
                        && !self.is_track_source_failed(&track.uid, &p.id)
                })
                .filter_map(|(p, cap)| {
                    pick_lx_tier_exact(&opt.id, &cap.qualitys).map(|tier| (p.clone(), tier))
                })
                .collect();

            if let Some(mut src) = self
                .race_tier_sources(
                    platform_id,
                    &builtin_name,
                    builtin_cookie.as_deref(),
                    try_builtin,
                    Some(opt.tier.rank()),
                    track,
                    &opt.id,
                    opt.tier,
                    lx_targets,
                    None,
                    fallback_used,
                    attempts,
                    &mut timed_out_lx_ids,
                    None,
                    &mut builtin_fallback,
                )
                .await
            {
                if src.resolved_plugin_id.as_deref() != Some(platform_id) {
                    src.quality = opt.tier;
                    src.quality_id = Some(opt.id.clone());
                    src.quality_label = Some(opt.label.clone());
                }
                return Some(src);
            }
        }

        builtin_fallback
    }

    /// Invokes a specific LX source or built-in platform directly (used by tests/diagnostics).
    pub async fn fetch_from_plugin(
        &self,
        plugin: &StoredPlugin,
        track: &Track,
        quality: AudioQuality,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        let platform_id = canonical_platform_id(&track.plugin_id);
        if is_builtin_platform(&plugin.id) {
            let pid = canonical_platform_id(&plugin.id);
            let cookie = plugin.user_vars.get("cookie").map(String::as_str);
            return self.platforms.get_media_url(pid, track, quality, cookie).await;
        }
        let parsed: StoredLxMeta = serde_json::from_str(&plugin.meta_json).unwrap_or_default();
        let target_source = if parsed.lx_sources.contains_key(platform_id) {
            platform_id.to_string()
        } else {
            parsed
                .lx_sources
                .keys()
                .next()
                .cloned()
                .unwrap_or_else(|| platform_id.to_string())
        };
        let declared = parsed
            .lx_sources
            .get(&target_source)
            .map(|c| c.qualitys.clone())
            .unwrap_or_default();
        let tier = pick_lx_quality_for_tier(quality, &declared).unwrap_or("128k");
        let info = build_lx_music_item(track);
        self.fetch_from_lx_source(plugin, &target_source, tier, info, quality)
            .await
    }

    async fn fetch_from_lx_source(
        &self,
        lx_plugin: &StoredPlugin,
        platform_id: &str,
        lx_quality_tier: &str,
        music_info: serde_json::Value,
        quality: AudioQuality,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        if self.is_circuit_open(&lx_plugin.id) {
            return Err(WhaleError::PluginError(format!(
                "音源 {} 熔断保护中，请稍后再试",
                lx_plugin.name
            )));
        }

        let res = self
            .runtime
            .invoke_lx_request(
                &lx_plugin.code,
                platform_id,
                "musicUrl",
                serde_json::json!({
                    "type": lx_quality_tier,
                    "musicInfo": music_info,
                }),
            )
            .await;

        match res {
            Ok(val) => {
                if let Some(parsed) = parse_lx_media_source_value(
                    val,
                    platform_id,
                    quality,
                    lx_quality_tier,
                    &lx_plugin.id,
                ) {
                    self.record_success(&lx_plugin.id);
                    Ok(Some(parsed))
                } else {
                    Ok(None)
                }
            }
            Err(err) => {
                self.record_failure(&lx_plugin.id);
                self.logs
                    .push(&lx_plugin.id, "warn", &format!("musicUrl failed: {err}"));
                Err(WhaleError::PluginError(err.to_string()))
            }
        }
    }

    fn find_lx_sources_for_platform(
        &self,
        platform_id: &str,
    ) -> Vec<(StoredPlugin, LxPlatformCapability)> {
        let Ok(all_enabled) = self.db.list_stored_plugins(true) else {
            return Vec::new();
        };
        let mut out = Vec::new();
        for p in all_enabled {
            if is_builtin_platform(&p.id) || self.is_circuit_open(&p.id) {
                continue;
            }
            let parsed: StoredLxMeta = serde_json::from_str(&p.meta_json).unwrap_or_default();
            if parsed.source_kind.as_deref() == Some("builtin_platform") {
                continue;
            }
            if let Some(cap) = parsed.lx_sources.get(platform_id) {
                if cap.actions.is_empty() || cap.actions.iter().any(|a| a == "musicUrl") {
                    out.push((p, cap.clone()));
                }
            }
        }
        out
    }

    async fn try_cross_source(
        &self,
        track: &Track,
        qualities: &[AudioQuality],
        attempts: &mut Vec<FallbackAttempt>,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        let mut scored_candidates = self
            .search_candidate_platforms(
                track,
                Some(attempts),
                qualities.first().copied(),
            )
            .await?;

        scored_candidates.sort_by(|a, b| b.0.cmp(&a.0));

        for (score, plugin, cand) in scored_candidates {
            let target_pid = canonical_platform_id(&plugin.id);
            let before_len = attempts.len();
            if let Some(src) = self
                .resolve_for_platform(target_pid, &cand, qualities, true, attempts)
                .await
            {
                return Ok(Some(src));
            }
            for att in attempts.iter_mut().skip(before_len) {
                if att.score.is_none() {
                    att.score = Some(score);
                }
            }
        }

        Ok(None)
    }

    /// Concurrently searches enabled built-in platforms (excluding `track`'s original
    /// platform) and scores candidates against `track`, keeping matches >= 65.
    async fn search_candidate_platforms(
        &self,
        track: &Track,
        mut attempts: Option<&mut Vec<FallbackAttempt>>,
        default_quality: Option<AudioQuality>,
    ) -> Result<Vec<(u8, StoredPlugin, Track)>, WhaleError> {
        let orig_platform = canonical_platform_id(&track.plugin_id);
        let enabled = self.db.list_stored_plugins(true)?;
        let candidate_platforms: Vec<StoredPlugin> = enabled
            .into_iter()
            .filter(|p| is_builtin_platform(&p.id) && canonical_platform_id(&p.id) != orig_platform)
            .filter(|p| !self.is_circuit_open(&p.id))
            .collect();

        if candidate_platforms.is_empty() {
            return Ok(Vec::new());
        }

        let query = if track.artist.trim().is_empty() {
            track.title.clone()
        } else {
            format!("{} {}", track.title, track.artist)
        };

        let sem = Arc::new(Semaphore::new(CROSS_SOURCE_CONCURRENCY));
        let mut handles = Vec::with_capacity(candidate_platforms.len());

        for plugin in candidate_platforms {
            let sem = sem.clone();
            let platforms = self.platforms.clone();
            let logs = self.logs.clone();
            let query = query.clone();
            let circuits = self.circuits.clone();
            let search_cache = self.search_cache.clone();

            handles.push(tokio::spawn(async move {
                let Ok(_permit) = sem.acquire().await else {
                    return (plugin, Err("semaphore closed".to_string()));
                };
                let pid = canonical_platform_id(&plugin.id).to_string();
                let cookie = plugin.user_vars.get("cookie").cloned();
                let cache_key = SearchCache::build_key(&pid, &query, 1, "music");
                // Reuse unified `SearchResult` entries shared with `engine::search`.
                let cached = search_cache.get(&cache_key).and_then(|raw| {
                    serde_json::from_str::<SearchResult>(&raw)
                        .map(|r| r.tracks)
                        .or_else(|_| serde_json::from_str::<Vec<Track>>(&raw))
                        .ok()
                });

                let fut = async {
                    match cached {
                        Some(tracks) => Ok(tracks),
                        None => {
                            let res = platforms
                                .search(&pid, &query, 1, crate::models::SearchType::Music, cookie.as_deref())
                                .await?;
                            if let Ok(serialized) = serde_json::to_string(&res) {
                                search_cache.put(cache_key.clone(), serialized);
                            }
                            Ok::<Vec<Track>, WhaleError>(res.tracks)
                        }
                    }
                };

                match tokio::time::timeout(CROSS_SOURCE_TIMEOUT, fut).await {
                    Ok(Ok(tracks)) => {
                        record_success_map(&circuits, &plugin.id);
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
                    if let Some(att_vec) = attempts.as_deref_mut() {
                        att_vec.push(FallbackAttempt {
                            plugin_id: plugin.id,
                            plugin_name: plugin.name,
                            quality: default_quality
                                .map(|q| q.as_str())
                                .unwrap_or("standard")
                                .to_string(),
                            score: None,
                            reason,
                        });
                    }
                }
            }
        }

        Ok(scored_candidates)
    }

    pub(crate) fn check_local_source(
        &self,
        track: &Track,
        quality_pref: AudioQuality,
        policy: FallbackPolicy,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        if let Some(dl) = self.db.find_completed_download(&track.uid)? {
            if let Some(path_str) = dl.final_path {
                let p = Path::new(&path_str);
                if p.is_file() && std::fs::metadata(p).map(|m| m.len() > 0).unwrap_or(false) {
                    let upgrade_needed = policy == FallbackPolicy::LosslessOverOriginal
                        && quality_pref == AudioQuality::Super
                        && dl.quality != AudioQuality::Super;
                    if !upgrade_needed {
                        let opt = QualityOption::from_coarse(dl.quality);
                        return Ok(Some(PlayableSource {
                            uri: format!("file://{path_str}"),
                            is_local: true,
                            headers: HashMap::new(),
                            quality: dl.quality,
                            quality_id: Some(opt.id),
                            quality_label: Some(opt.label),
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
                    let opt = QualityOption::from_coarse(local_q);
                    return Ok(Some(PlayableSource {
                        uri: format!("file://{}", lt.file_path),
                        is_local: true,
                        headers: HashMap::new(),
                        quality: local_q,
                        quality_id: Some(opt.id),
                        quality_label: Some(opt.label),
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

    fn get_cached(&self, uid: &str, quality_key: &str) -> Option<PlayableSource> {
        let mut guard = self.cache.lock().ok()?;
        let key = (uid.to_string(), quality_key.to_string());
        if let Some(entry) = guard.get(&key) {
            if entry.cached_at.elapsed() < DIRECT_URL_CACHE_TTL {
                return Some(entry.source.clone());
            }
            guard.remove(&key);
        }
        None
    }

    fn put_cached(&self, uid: &str, quality_key: &str, source: PlayableSource) {
        if let Ok(mut guard) = self.cache.lock() {
            guard.insert(
                (uid.to_string(), quality_key.to_string()),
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

fn push_unique_opt(ladder: &mut Vec<QualityOption>, opt: QualityOption) {
    if !ladder.iter().any(|existing| existing.id == opt.id) {
        ladder.push(opt);
    }
}

fn build_resolution_ladder(
    available: &[QualityOption],
    requested_id: Option<&str>,
) -> Vec<QualityOption> {
    let mut ladder: Vec<QualityOption> = Vec::new();

    if let Some(req_opt) = requested_id.and_then(QualityOption::from_raw_id) {
        let req_rank = QualityOption::rank_for_id(&req_opt.id);
        push_unique_opt(&mut ladder, req_opt);
        for opt in available {
            if QualityOption::rank_for_id(&opt.id) < req_rank {
                push_unique_opt(&mut ladder, opt.clone());
            }
        }
        if let Some(low) = QualityOption::from_raw_id("128k") {
            push_unique_opt(&mut ladder, low);
        }
        return ladder;
    }

    // Auto highest mode: pick at most one ultra-tier above `flac` (so we don't stall on 5 sequential
    // ultra-tier retries before reaching `flac`), followed by `flac -> 320k -> 192k -> 128k`.
    let mut picked_ultra = false;
    let flac_rank = QualityOption::rank_for_id("flac");
    for opt in available {
        let r = QualityOption::rank_for_id(&opt.id);
        if r > flac_rank {
            if !picked_ultra {
                picked_ultra = true;
                push_unique_opt(&mut ladder, opt.clone());
            }
        } else {
            push_unique_opt(&mut ladder, opt.clone());
        }
    }
    if ladder.is_empty() {
        for raw in ["flac", "320k", "128k"] {
            if let Some(opt) = QualityOption::from_raw_id(raw) {
                push_unique_opt(&mut ladder, opt);
            }
        }
    }
    ladder
}

fn pick_lx_tier_exact(canonical_id: &str, declared: &[String]) -> Option<String> {
    if declared.is_empty() {
        return Some(canonical_id.to_string());
    }
    for d in declared {
        if QualityOption::canonical_id(d) == Some(canonical_id) {
            return Some(d.clone());
        }
    }
    None
}

fn pick_lx_quality_for_tier(quality: AudioQuality, declared: &[String]) -> Option<&'static str> {
    let candidates: &[&str] = match quality {
        AudioQuality::Super => &["flac24bit", "flac", "hires", "atmos", "master"],
        AudioQuality::High => &["320k"],
        AudioQuality::Standard => &["192k", "128k"],
        AudioQuality::Low => &["128k"],
    };
    if declared.is_empty() {
        return candidates.first().copied();
    }
    for &c in candidates {
        if declared.iter().any(|d| d.eq_ignore_ascii_case(c)) {
            return Some(c);
        }
    }
    None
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

/// Scores a candidate track against the target track on a 0..=100 scale:
/// - Title match (up to 50 pts) with version-tag discrimination (`Live`, `Remix`, `DJ`, etc.)
/// - Artist set intersection (up to 30 pts; zero overlap rejects outright)
/// - Duration delta (up to 20 pts; >15s incurs penalty)
pub fn score_candidate(target: &Track, cand: &Track) -> u8 {
    let mut score: i32 = 0;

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

    if t_tags != c_tags {
        score -= 28;
    }

    let t_artists = split_artists(&target.artist);
    let c_artists = split_artists(&cand.artist);
    if !t_artists.is_empty() && !c_artists.is_empty() {
        let inter = t_artists.intersection(&c_artists).count();
        let union = t_artists.union(&c_artists).count().max(1);
        let t_joined = target.artist.to_lowercase();
        let c_joined = cand.artist.to_lowercase();
        let substring_match = t_joined.contains(&c_joined) || c_joined.contains(&t_joined);
        if inter > 0 {
            let ratio = inter as f64 / union as f64;
            score += (15.0 + 15.0 * ratio).round() as i32;
        } else if substring_match {
            score += 20;
        } else {
            return 0;
        }
    }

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

/// Constructs an LX-standard `musicInfo` payload from a `Track` and its `extra_json`.
pub fn build_lx_music_item(track: &Track) -> serde_json::Value {
    let mut obj = serde_json::from_str::<serde_json::Value>(&track.extra_json)
        .ok()
        .and_then(|v| v.as_object().cloned())
        .unwrap_or_default();

    let source = canonical_platform_id(&track.plugin_id);
    obj.entry("source")
        .or_insert_with(|| serde_json::Value::String(source.to_string()));
    obj.entry("id")
        .or_insert_with(|| serde_json::Value::String(track.raw_id.clone()));
    obj.entry("songmid")
        .or_insert_with(|| serde_json::Value::String(track.raw_id.clone()));
    obj.entry("name")
        .or_insert_with(|| serde_json::Value::String(track.title.clone()));
    obj.entry("title")
        .or_insert_with(|| serde_json::Value::String(track.title.clone()));
    obj.entry("singer")
        .or_insert_with(|| serde_json::Value::String(track.artist.clone()));
    obj.entry("artist")
        .or_insert_with(|| serde_json::Value::String(track.artist.clone()));
    if let Some(alb) = &track.album {
        obj.entry("albumName")
            .or_insert_with(|| serde_json::Value::String(alb.clone()));
        obj.entry("album")
            .or_insert_with(|| serde_json::Value::String(alb.clone()));
    }
    if let Some(dur) = track.duration_sec {
        obj.entry("duration").or_insert_with(|| serde_json::json!(dur));
        if !obj.contains_key("interval") {
            let sec = dur.round().max(0.0) as u64;
            obj.insert(
                "interval".to_string(),
                serde_json::Value::String(format!("{:02}:{:02}", sec / 60, sec % 60)),
            );
        }
    }
    if let Some(art) = &track.artwork_url {
        obj.entry("pic")
            .or_insert_with(|| serde_json::Value::String(art.clone()));
    }
    serde_json::Value::Object(obj)
}

pub fn parse_lx_media_source_value(
    val: serde_json::Value,
    platform_id: &str,
    quality: AudioQuality,
    lx_quality_tier: &str,
    lx_source_id: &str,
) -> Option<PlayableSource> {
    if val.is_null() {
        return None;
    }
    let (raw_url, obj_ref) = if let Some(s) = val.as_str() {
        (s.trim().to_string(), None)
    } else if let Some(obj) = val.as_object() {
        let u = obj
            .get("url")
            .or_else(|| obj.get("link"))
            .or_else(|| obj.get("data"))
            .and_then(|v| v.as_str())?
            .trim()
            .to_string();
        (u, Some(obj))
    } else {
        return None;
    };

    if raw_url.is_empty() {
        return None;
    }
    let clean_url = clean_cdn_url(platform_id, &raw_url);

    let mut headers = HashMap::new();
    let mut mime_hint = None;
    if let Some(obj) = obj_ref {
        if let Some(hobj) = obj.get("headers").and_then(|v| v.as_object()) {
            for (k, v) in hobj {
                if let Some(vs) = v.as_str() {
                    headers.insert(k.clone(), vs.to_string());
                }
            }
        }
        if let Some(ua) = obj.get("userAgent").and_then(|v| v.as_str()) {
            headers
                .entry("User-Agent".to_string())
                .or_insert_with(|| ua.to_string());
        }
        mime_hint = obj
            .get("mimeType")
            .and_then(|v| v.as_str())
            .map(String::from);
    }

    let resolved_opt = QualityOption::from_raw_id(lx_quality_tier)
        .unwrap_or_else(|| QualityOption::from_coarse(quality));
    Some(PlayableSource {
        uri: clean_url,
        is_local: false,
        headers,
        quality: resolved_opt.tier,
        quality_id: Some(resolved_opt.id),
        quality_label: Some(resolved_opt.label),
        mime_hint,
        resolved_plugin_id: Some(lx_source_id.to_string()),
        fallback_used: false,
        expires_at_ms: Some(Utc::now().timestamp_millis() + 5 * 60 * 1000),
    })
}
