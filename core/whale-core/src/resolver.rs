use crate::error::{FallbackAttempt, WhaleError};
use crate::logging::RedactingLogBuffer;
use crate::models::{
    AudioQuality, FallbackPolicy, PlatformSourceScores, PlayableSource, QualityOption,
    SearchResult, SourceScoreItem, Track, TrackSourceOption,
};
use crate::platforms::{canonical_platform_id, clean_cdn_url, is_builtin_platform, PlatformRegistry};
use crate::search_cache::SearchCache;
use crate::source_score::SourceScoreEngine;
use crate::storage::{Database, StoredPlugin};
use crate::tagger;
use chrono::Utc;
use futures::StreamExt;
use lofty::file::AudioFile;
use reqwest::header::{HeaderName, HeaderValue, RANGE, REFERER, USER_AGENT};
use serde::Deserialize;
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::str::FromStr;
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
const PREFLIGHT_TIMEOUT: Duration = Duration::from_millis(1200);
/// 并发竞速时若低优先级音源率先返回有效直链，最多等待高优先级音源 250ms，避免被单个慢/超时源拖累起播。
const PRIORITY_GRACE_WINDOW: Duration = Duration::from_millis(250);
const CROSS_SOURCE_TIMEOUT: Duration = Duration::from_millis(2500);
pub(crate) const MATCH_SCORE_THRESHOLD: u8 = 65;
const DEFAULT_PLAYBACK_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36";

const PLATFORM_DISPLAY_ORDER: &[(&str, &str)] = &[
    ("wy", "网易云音乐"),
    ("tx", "QQ 音乐"),
    ("kg", "酷狗音乐"),
];

#[derive(Clone)]
struct PlaybackRoute {
    uid: String,
    platform: String,
}

#[derive(Clone)]
struct CachedSource {
    route: PlaybackRoute,
    source: PlayableSource,
    cached_at: Instant,
}

impl CachedSource {
    fn new(track: &Track, source: PlayableSource) -> Self {
        Self {
            route: PlaybackRoute {
                uid: track.uid.clone(),
                platform: canonical_platform_id(&track.plugin_id).to_owned(),
            },
            source,
            cached_at: Instant::now(),
        }
    }
}

#[derive(Default)]
struct RoutingState {
    // 清缓存、切换音源后，尚未返回的旧请求也不能写回旧直链。
    generation: u64,
    urls: HashMap<(String, String), CachedSource>,
    // 播放归因独立于直链寿命，下载解析不改变正在播放的来源。
    playback_request: u64,
    playback: HashMap<(String, String), PlaybackRoute>,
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

/// 按音质回退策略选择原平台或跨平台候选，各平台内并发预检官方和 LX 直链。
#[derive(Clone)]
pub struct PlayableResolver {
    db: Database,
    runtime: PluginRuntime,
    platforms: PlatformRegistry,
    logs: RedactingLogBuffer,
    routes: Arc<Mutex<RoutingState>>,
    /// 按 `(platform_id, source_id)` 独立隔离的熔断状态，防止单平台异常误伤其他平台。
    circuits: Arc<Mutex<HashMap<(String, String), CircuitState>>>,
    failed_track_sources: Arc<Mutex<HashMap<(String, String), Instant>>>,
    search_cache: SearchCache,
    score_engine: SourceScoreEngine,
    preflight_remote_urls: bool,
}

impl PlayableResolver {
    pub fn with_search_cache(
        db: Database,
        runtime: PluginRuntime,
        platforms: PlatformRegistry,
        logs: RedactingLogBuffer,
        search_cache: SearchCache,
    ) -> Self {
        Self::with_options(db, runtime, platforms, logs, search_cache, true)
    }

    pub fn with_options(
        db: Database,
        runtime: PluginRuntime,
        platforms: PlatformRegistry,
        logs: RedactingLogBuffer,
        search_cache: SearchCache,
        preflight_remote_urls: bool,
    ) -> Self {
        let score_engine = SourceScoreEngine::new(db.clone());
        Self {
            db,
            runtime,
            platforms,
            logs,
            routes: Arc::new(Mutex::new(RoutingState::default())),
            circuits: Arc::new(Mutex::new(HashMap::new())),
            failed_track_sources: Arc::new(Mutex::new(HashMap::new())),
            search_cache,
            score_engine,
            preflight_remote_urls,
        }
    }

    pub fn score_engine(&self) -> &SourceScoreEngine {
        &self.score_engine
    }

    /// 列出 3 个内置平台（网易云、QQ、酷狗）各自支持的全部 LX 音源动态评分（按总分降序排列，严格按平台隔离）。
    pub fn list_platform_source_scores(&self) -> Result<Vec<PlatformSourceScores>, WhaleError> {
        let all_plugins = self.db.list_stored_plugins(false)?;
        let mut lx_entries: Vec<(StoredPlugin, StoredLxMeta)> = Vec::new();
        for p in all_plugins {
            if is_builtin_platform(&p.id) {
                continue;
            }
            let parsed: StoredLxMeta = serde_json::from_str(&p.meta_json).unwrap_or_default();
            if parsed.source_kind.as_deref() == Some("builtin_platform") {
                continue;
            }
            lx_entries.push((p, parsed));
        }

        let mut groups = Vec::with_capacity(PLATFORM_DISPLAY_ORDER.len());
        for &(pid, pname) in PLATFORM_DISPLAY_ORDER {
            let mut items: Vec<(i32, SourceScoreItem)> = Vec::new();
            for (plugin, meta) in &lx_entries {
                let supports_platform = meta
                    .lx_sources
                    .get(pid)
                    .map(|cap| cap.actions.is_empty() || cap.actions.iter().any(|a| a == "musicUrl"))
                    .unwrap_or(false);
                if !supports_platform {
                    continue;
                }
                let in_cooldown = self.is_circuit_open(pid, &plugin.id);
                let item = self.score_engine.snapshot(
                    pid,
                    &plugin.id,
                    &plugin.name,
                    plugin.enabled,
                    in_cooldown,
                );
                items.push((plugin.priority, item));
            }
            items.sort_by(|a, b| {
                b.1.total_score
                    .total_cmp(&a.1.total_score)
                    .then_with(|| b.1.enabled.cmp(&a.1.enabled))
                    .then_with(|| a.0.cmp(&b.0))
            });
            groups.push(PlatformSourceScores {
                platform_id: pid.to_string(),
                platform_name: pname.to_string(),
                sources: items.into_iter().map(|(_, item)| item).collect(),
            });
        }
        Ok(groups)
    }

    /// 重置全部或指定平台的音源动态评分并同时解除对应熔断保护。
    pub fn reset_source_scores(&self, platform_id: Option<&str>) -> Result<(), WhaleError> {
        self.score_engine.reset(platform_id)?;
        if let Ok(mut guard) = self.circuits.lock() {
            if let Some(pid) = platform_id.map(canonical_platform_id) {
                guard.retain(|(p, _), _| p != pid);
            } else {
                guard.clear();
            }
        }
        Ok(())
    }

    // 客户端持有原曲 UID，实际取流可能来自另一平台的另一首候选。
    fn playback_route(&self, uid: &str, plugin: &str, platform: Option<&str>) -> PlaybackRoute {
        if let Ok(state) = self.routes.lock() {
            if let Some(route) = state.playback.get(&(uid.into(), plugin.into())) {
                return route.clone();
            }
            // 兼容直接使用粗档解析器的调用方，优先采用最近解析的同曲同源记录。
            if let Some(entry) = state
                .urls
                .iter()
                .filter(|((original, _), entry)| {
                    original == uid && entry.source.resolved_plugin_id.as_deref() == Some(plugin)
                })
                .map(|(_, entry)| entry)
                .max_by_key(|entry| entry.cached_at)
            {
                return entry.route.clone();
            }
        }
        let platform = platform
            .into_iter()
            .chain(uid.split(':').take(1))
            .map(canonical_platform_id)
            .find(|id| is_builtin_platform(id))
            .unwrap_or("wy");
        PlaybackRoute {
            uid: uid.into(),
            platform: platform.into(),
        }
    }

    pub(crate) fn clear_direct_urls(&self) {
        if let Ok(mut state) = self.routes.lock() {
            state.generation = state.generation.wrapping_add(1);
            state.urls.clear();
        }
    }

    pub(crate) fn forget_track_urls(&self, uid: &str) {
        if let Ok(mut state) = self.routes.lock() {
            state.generation = state.generation.wrapping_add(1);
            state
                .urls
                .retain(|(original, _), entry| original != uid && entry.route.uid != uid);
        }
    }

    fn reject_route(&self, original: &str, plugin: &str, route: &PlaybackRoute) {
        if !plugin.is_empty() {
            if let Ok(mut failed) = self.failed_track_sources.lock() {
                failed.retain(|_, at| at.elapsed() < FAILED_SOURCE_TTL);
                failed.insert((route.uid.clone(), plugin.into()), Instant::now());
            }
            if !is_local_marker(plugin) {
                self.record_failure(&route.platform, plugin);
            }
        }
        // 本地缓存已丢失原始插件名，按原曲清理所有档位，避免又复用旧链接。
        self.forget_track_urls(original);
        if original != route.uid {
            self.forget_track_urls(&route.uid);
        }
    }

    pub fn report_playback_failure(&self, track_uid: &str, plugin_id: &str) {
        let uid = track_uid.trim();
        let plugin = plugin_id.trim();
        if uid.is_empty() {
            return;
        }
        let route = self.playback_route(uid, plugin, None);
        self.reject_route(uid, plugin, &route);
        if !plugin.is_empty() && !is_local_marker(plugin) && !is_builtin_platform(plugin) {
            self.score_engine.record_playback_failure(&route.platform, plugin);
        }
    }

    /// 只有实际提供音频的 LX 来源参与评分。本地副本失败只触发临时绕过。
    pub fn report_source_duration_check(
        &self,
        track_uid: &str,
        platform_id: Option<&str>,
        plugin_id: &str,
        expected_duration_sec: f64,
        actual_duration_sec: f64,
    ) -> bool {
        let uid = track_uid.trim();
        let plugin = plugin_id.trim();
        let route = self.playback_route(uid, plugin, platform_id);
        let valid = if !plugin.is_empty() && !is_local_marker(plugin) && !is_builtin_platform(plugin) {
            self.score_engine.record_accuracy(
                &route.platform,
                plugin,
                expected_duration_sec,
                actual_duration_sec,
            )
        } else {
            crate::source_score::evaluate_duration_match(expected_duration_sec, actual_duration_sec)
                .is_valid_match()
        };
        if !valid && !uid.is_empty() {
            self.reject_route(uid, plugin, &route);
        }
        valid
    }

    pub(crate) fn is_track_source_failed(&self, track_uid: &str, plugin_id: &str) -> bool {
        self.failed_track_sources.lock().ok().is_some_and(|failed| {
            failed
                .get(&(track_uid.into(), plugin_id.into()))
                .is_some_and(|at| at.elapsed() < FAILED_SOURCE_TTL)
        })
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
        let offline = if prefer_local {
            self.check_local_source(track, quality_pref)?
        } else {
            None
        };
        let offline = match offline {
            Some(local)
                if policy == FallbackPolicy::SameSourceQualityFirst
                    || local.quality.rank() >= quality_pref.rank() =>
            {
                return Ok(local)
            }
            lower => lower,
        };
        // 下载调用仍使用粗档入口，复用同一档位顺序和失败记录，不覆盖播放归因。
        let options: Vec<_> = AudioQuality::fallback_order(quality_pref)
            .into_iter()
            .map(QualityOption::from_coarse)
            .collect();
        let ladder = build_resolution_ladder(&options, Some(quality_pref.as_str()));
        match self
            .resolve_remote(track, &ladder, policy, allow_cross_source, quality_pref.as_str())
            .await
        {
            Ok(result) => Ok(result.source),
            Err(err) => offline.ok_or(err),
        }
    }

    /// Ensures enabled bundled LX scripts have run one-time QuickJS capability inspection
    /// so `lxSources[platform].qualitys` reflects real script-declared tiers (`hires`, `master`, `128k`, etc.).
    pub async fn ensure_enabled_lx_qualities_inspected(&self) {
        let Ok(enabled) = self.db.list_stored_plugins(true) else {
            return;
        };
        for plugin in enabled {
            // 以数据库中的探测标志为准，同 ID 重新安装后也能识别新脚本。
            if is_builtin_platform(&plugin.id) || !plugin.meta_json.contains("isBuiltinLx") {
                continue;
            }
            let Ok(mut meta) = serde_json::from_str::<serde_json::Value>(&plugin.meta_json) else {
                continue;
            };
            if meta["isBuiltinLx"] != true || meta["lxQualitiesInspected"] == true {
                continue;
            }
            let Ok(mut lx_meta) = self.runtime.inspect_lx_source(&plugin.code).await else {
                continue;
            };
            if lx_meta.sources.is_empty() {
                continue;
            }
            let Some(obj) = meta.as_object_mut() else { continue };
            lx_meta
                .sources
                .retain(|id, cap| is_builtin_platform(id) && cap.source_type != "local");
            let mut platforms: Vec<_> = lx_meta.sources.keys().collect();
            platforms.sort();
            obj.insert("lxQualitiesInspected".into(), serde_json::json!(true));
            obj.insert("lxSupportedPlatforms".into(), serde_json::json!(platforms));
            obj.insert("lxSources".into(), serde_json::json!(lx_meta.sources));
            let _ = self.db.update_lx_capabilities(&plugin, &meta.to_string());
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
            if builtin_row.enabled && !self.is_circuit_open(platform_id, platform_id) {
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
                    if platform_id == "wy" {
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
        // 同曲切音质时，旧请求可能更晚完成，不能覆盖最新请求的播放归因。
        let request = {
            let mut state = self
                .routes
                .lock()
                .map_err(|_| WhaleError::PluginError("音源缓存不可用".into()))?;
            state.playback_request = state.playback_request.wrapping_add(1);
            state.playback_request
        };
        let available = self.get_available_qualities(track).await?;
        let ladder = build_resolution_ladder(&available, quality_id);
        if prefer_local && quality_id.is_none() {
            if let Some(local) = self.check_local_source(track, ladder[0].tier)? {
                return Ok(local);
            }
        }
        let key = quality_id.and_then(QualityOption::canonical_id).unwrap_or("auto");
        let resolved = self
            .resolve_remote(track, &ladder, policy, allow_cross_source, key)
            .await?;
        if let Some(plugin) = &resolved.source.resolved_plugin_id {
            if let Ok(mut state) = self.routes.lock() {
                // 在直链缓存命中时也恢复归因，避免上一档的候选影响本次上报。
                if state.playback_request == request {
                    state.playback.retain(|(uid, _), _| uid == &track.uid);
                    state
                        .playback
                        .insert((track.uid.clone(), plugin.clone()), resolved.route);
                }
            }
        }
        Ok(resolved.source)
    }

    /// 原平台与跨平台统一使用细分音质。首轮同档策略暂存较低档官方直链，
    /// 让其他平台的同档资源先参与选择，全部缺失时再允许降档。
    async fn resolve_remote(
        &self,
        track: &Track,
        ladder: &[QualityOption],
        policy: FallbackPolicy,
        allow_cross: bool,
        quality_key: &str,
    ) -> Result<CachedSource, WhaleError> {
        let key = (track.uid.clone(), format!("{policy:?}:{quality_key}"));
        let generation = {
            let mut state = self
                .routes
                .lock()
                .map_err(|_| WhaleError::PluginError("音源缓存不可用".into()))?;
            let now = Utc::now().timestamp_millis();
            state.urls.retain(|_, entry| {
                entry.cached_at.elapsed() < DIRECT_URL_CACHE_TTL
                    && entry.source.expires_at_ms.is_none_or(|expires| expires > now)
            });
            if allow_cross {
                if let Some(hit) = state.urls.get(&key) {
                    return Ok(hit.clone());
                }
            }
            state.generation
        };
        let mut attempts = Vec::new();
        let platform = canonical_platform_id(&track.plugin_id);
        let cap = max_allowed_tier_for_request(Some(quality_key)).map(|q| q.rank());
        let same_tier = allow_cross && policy == FallbackPolicy::LosslessOverOriginal;
        let first = if same_tier { &ladder[..1] } else { ladder };
        let mut original = self
            .resolve_for_platform_exact(platform, track, first, cap, false, &mut attempts)
            .await;
        let mut selected = None;
        if same_tier
            && !original
                .as_ref()
                .is_some_and(|src| meets_quality(src, &first[0].id))
        {
            selected = self
                .try_cross_source(track, first, cap, true, &mut attempts)
                .await?;
            if selected.is_none() && ladder.len() > 1 {
                let lower = self
                    .resolve_for_platform_exact(platform, track, &ladder[1..], cap, false, &mut attempts)
                    .await;
                if lower.as_ref().is_some_and(|next| {
                    original
                        .as_ref()
                        .is_none_or(|previous| source_rank(next) > source_rank(previous))
                }) {
                    original = lower;
                }
            }
        }
        if selected.is_none() {
            selected = original.map(|src| CachedSource::new(track, src));
        }
        if selected.is_none() && allow_cross {
            selected = self
                .try_cross_source(track, ladder, cap, false, &mut attempts)
                .await?;
        }
        let selected = selected.ok_or(WhaleError::FallbackExhausted { attempts })?;
        let changed = {
            let mut state = self
                .routes
                .lock()
                .map_err(|_| WhaleError::PluginError("音源缓存不可用".into()))?;
            if allow_cross && state.generation == generation {
                state.urls.insert(key, selected.clone());
            }
            state.generation != generation
        };
        // 用户可能在竞速过程中删除或停用候选。仅在代次变化时重新查库，
        // 避免旧请求在缓存已被清除后仍把失效地址交给播放器。
        if changed {
            if let Some(plugin) = selected.source.resolved_plugin_id.as_deref() {
                if self.is_track_source_failed(&selected.route.uid, plugin)
                    || !self.db.get_plugin(plugin)?.is_some_and(|p| p.enabled)
                    || (selected.source.fallback_used
                        && !self
                            .db
                            .get_plugin(&selected.route.platform)?
                            .is_some_and(|p| p.enabled))
                {
                    return Err(WhaleError::PluginError("当前音源已不可用，请重新播放".into()));
                }
            }
        }
        Ok(selected)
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

    /// 评分加权并发竞速：同时发起官方直链（可选，idx = 0）与当前档位按平台评分降序排列的健康 LX 音源（idx = 1..），
    /// - 最高分源成功时 0ms 立即返回；
    /// - 较低分源率先返回有效直链时仅给更高分源 250ms 宽限窗，超时即立刻采纳并取消其余慢请求（主动取消不计错误）；
    /// - 对所有实际返回结果的 LX 音源按 `(platform_id, plugin_id)` 实时回写延迟、命中率与错误率评分。
    #[allow(clippy::too_many_arguments)]
    async fn race_tier_sources(
        &self,
        platform_id: &str,
        builtin_name: &str,
        builtin_cookie: Option<&str>,
        include_builtin: bool,
        max_allowed_rank: Option<u8>,
        track: &Track,
        quality_label_for_attempt: &str,
        quality_tier: AudioQuality,
        lx_targets: Vec<(StoredPlugin, String)>,
        music_info: Option<serde_json::Value>,
        fallback_used: bool,
        attempts: &mut Vec<FallbackAttempt>,
        timed_out_lx_ids: &mut HashSet<String>,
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
                latency_ms: u64,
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
            let resolver = self.clone();
            let pid = platform_id.to_string();
            let tr = track.clone();
            let cookie = builtin_cookie.map(String::from);
            let tx_b = tx.clone();
            handles.push(tokio::spawn(async move {
                let outcome = match tokio::time::timeout(
                    BUILTIN_URL_TIMEOUT,
                    resolver
                        .platforms
                        .get_media_url(&pid, &tr, quality_tier, cookie.as_deref()),
                )
                .await
                {
                    Ok(Ok(Some(mut src))) => {
                        ensure_default_playback_headers(&pid, &mut src);
                        // 严禁官方直链在用户选择非无损档位时越级返回无损 FLAC，避免高码率异常导致无法播放
                        if max_allowed_rank
                            .map(|max_r| src.quality.rank() > max_r)
                            .unwrap_or(false)
                        {
                            Ok(None)
                        } else if resolver.preflight_remote_urls {
                            match resolver.preflight_remote_source(&src).await {
                                Ok(()) => Ok(Some(src)),
                                Err(reason) => Err((format!("官方直链预检失败: {reason}"), false)),
                            }
                        } else {
                            Ok(Some(src))
                        }
                    }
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
                    let started = Instant::now();
                    let outcome = match tokio::time::timeout(
                        LX_REQUEST_TIMEOUT,
                        resolver.fetch_from_lx_source(&lx_plugin, &pid, &lx_tier, info, quality_tier),
                    )
                    .await
                    {
                        Ok(Ok(Some(mut src))) => {
                            ensure_default_playback_headers(&pid, &mut src);
                            if resolver.preflight_remote_urls {
                                match resolver.preflight_remote_source(&src).await {
                                    Ok(()) => Ok(Some(src)),
                                    Err(reason) => {
                                        resolver.record_failure(&pid, &plugin_id);
                                        Err((format!("直链预检不可用: {reason}"), false))
                                    }
                                }
                            } else {
                                Ok(Some(src))
                            }
                        }
                        Ok(Ok(None)) => Ok(None),
                        Ok(Err(err)) => Err((err.to_string(), false)),
                        Err(_) => Err(("LX 音源响应超时（>2s）".to_string(), true)),
                    };
                    let latency_ms = started.elapsed().as_millis() as u64;
                    let _ = tx_lx.send(RaceMsg::Lx {
                        idx,
                        plugin_id,
                        plugin_name,
                        latency_ms,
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
                            self.record_success(platform_id, platform_id);
                            src.fallback_used = fallback_used;
                            if meets_quality(&src, quality_label_for_attempt) {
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
                                reason: "内置平台未返回匹配档位完整直链".to_string(),
                            });
                        }
                        Err((reason, _timed_out)) => {
                            self.record_failure(platform_id, platform_id);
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
                    latency_ms,
                    outcome,
                } => {
                    finished[idx] = true;
                    match outcome {
                        Ok(Some(mut src)) => {
                            // 网址可解析不代表可播放，只有预检通过才重置连续失败次数。
                            self.record_success(platform_id, &plugin_id);
                            self.score_engine.record_success(platform_id, &plugin_id, latency_ms);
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
                            self.score_engine
                                .record_empty(platform_id, &plugin_id, latency_ms);
                            attempts.push(FallbackAttempt {
                                plugin_id,
                                plugin_name,
                                quality: quality_label_for_attempt.to_string(),
                                score: None,
                                reason: "LX 音源返回空地址".to_string(),
                            });
                        }
                        Err((reason, timed_out)) => {
                            self.score_engine
                                .record_error(platform_id, &plugin_id, latency_ms, timed_out);
                            if timed_out {
                                timed_out_lx_ids.insert(plugin_id.clone());
                                self.record_failure(platform_id, &plugin_id);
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

    /// 轻量远端直链预检（Range: bytes=0-63，超时 1.2s）：
    /// 提前拦截 HTTP 4xx/5xx、HTML/JSON 伪装错误页以及极小空响应，避免把坏直链交给 AVPlayer 造成播放卡死。
    async fn preflight_remote_source(&self, src: &PlayableSource) -> Result<(), String> {
        if src.is_local {
            return Ok(());
        }
        let lower_uri = src.uri.to_ascii_lowercase();
        if !(lower_uri.starts_with("http://") || lower_uri.starts_with("https://")) {
            return Err("非法音频协议".to_string());
        }
        // 本地代理也可能返回错误页，预检统一由 preflight_remote_urls 控制。
        let client = self.runtime.http_client();
        let mut req = client.get(&src.uri).timeout(PREFLIGHT_TIMEOUT);
        for (k, v) in &src.headers {
            if let (Ok(hn), Ok(hv)) = (HeaderName::from_str(k), HeaderValue::from_str(v)) {
                req = req.header(hn, hv);
            }
        }
        req = req.header(RANGE, HeaderValue::from_static("bytes=0-63"));

        let resp = req
            .send()
            .await
            .map_err(|e| format!("连接预检失败({e})"))?;
        let status = resp.status();
        // 部分 CDN 不支持 Range 会返回 416，放行交由播放器直接 GET；4xx/5xx 则明确不可播
        if status.as_u16() == 416 {
            return Ok(());
        }
        if !status.is_success() {
            return Err(format!("HTTP {}", status.as_u16()));
        }

        if let Some(ct) = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
        {
            let ct_low = ct.to_ascii_lowercase();
            if ct_low.starts_with("text/")
                || ct_low.contains("application/json")
                || ct_low.contains("application/xml")
                || ct_low.contains("javascript")
            {
                return Err(format!("非音频响应类型({ct})"));
            }
        }

        // 从 Content-Range 或非 206 响应的 Content-Length 校验整文件长度，过滤 <4KB 的假音频占位文件
        if let Some(cr) = resp
            .headers()
            .get(reqwest::header::CONTENT_RANGE)
            .and_then(|v| v.to_str().ok())
        {
            if let Some(total_str) = cr.rsplit('/').next() {
                if let Ok(total_len) = total_str.trim().parse::<u64>() {
                    if total_len < 4096 {
                        return Err(format!("音频体过小({total_len}B)"));
                    }
                }
            }
        } else if status == reqwest::StatusCode::OK {
            if let Some(cl) = resp.content_length() {
                if cl < 4096 {
                    return Err(format!("音频体过小({cl}B)"));
                }
            }
        }

        // 仅读取首块少量字节做魔数校验后立刻释放流，不拉取完整文件
        let mut stream = resp.bytes_stream();
        if let Ok(Some(Ok(chunk))) =
            tokio::time::timeout(Duration::from_millis(600), stream.next()).await
        {
            if chunk.len() >= 12 && tagger::detect_magic_bytes(&chunk).is_err() {
                let first = chunk.iter().copied().find(|b| !b.is_ascii_whitespace());
                if matches!(first, Some(b'<') | Some(b'{') | Some(b'[')) {
                    return Err("响应体为文本/网页错误页".to_string());
                }
            }
        }
        Ok(())
    }

    /// Fine-grained platform resolver walking exact quality IDs (`master`, `flac24bit`, `flac`, `320k`, `128k`).
    /// Races official direct URL and eligible LX sources concurrently per tier while respecting per-platform score ranking.
    async fn resolve_for_platform_exact(
        &self,
        platform_id: &str,
        track: &Track,
        ladder: &[QualityOption],
        max_allowed_rank: Option<u8>,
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

        for (step_idx, opt) in ladder.iter().enumerate() {
            if let Some(ref bf) = builtin_fallback {
                if source_rank(bf) >= QualityOption::rank_for_id(&opt.id) {
                    return builtin_fallback;
                }
            }

            let try_builtin = step_idx == 0
                && is_builtin_platform(platform_id)
                && builtin_enabled
                && !self.is_circuit_open(platform_id, platform_id)
                && !self.is_track_source_failed(&track.uid, platform_id);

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
                    max_allowed_rank,
                    track,
                    &opt.id,
                    opt.tier,
                    lx_targets,
                    None,
                    fallback_used,
                    attempts,
                    &mut timed_out_lx_ids,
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

        if let Some(bf) = builtin_fallback {
            return Some(bf);
        }
        // 避免全部候选因熔断/未启用/不支持档位被跳过时出现 `0 attempts` 空诊断
        if attempts.is_empty() {
            attempts.push(FallbackAttempt {
                plugin_id: platform_id.to_string(),
                plugin_name: builtin_name,
                quality: ladder
                    .first()
                    .map(|q| q.id.as_str())
                    .unwrap_or("standard")
                    .to_string(),
                score: None,
                reason: "当前平台无可用官方直链或健康 LX 音源".to_string(),
            });
        }
        None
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
        if self.is_circuit_open(platform_id, &lx_plugin.id) {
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
                    Ok(Some(parsed))
                } else {
                    Ok(None)
                }
            }
            Err(err) => {
                self.record_failure(platform_id, &lx_plugin.id);
                self.logs
                    .push(&lx_plugin.id, "warn", &format!("musicUrl failed: {err}"));
                Err(WhaleError::PluginError(err.to_string()))
            }
        }
    }

    /// 查找指定平台支持的已启用 LX 音源，并严格按该平台实时动态总分由高到低排列（同分按原优先级兜底）。
    fn find_lx_sources_for_platform(
        &self,
        platform_id: &str,
    ) -> Vec<(StoredPlugin, LxPlatformCapability)> {
        let Ok(all_enabled) = self.db.list_stored_plugins(true) else {
            return Vec::new();
        };
        let mut out: Vec<(f64, StoredPlugin, LxPlatformCapability)> = Vec::new();
        for p in all_enabled {
            if is_builtin_platform(&p.id) || self.is_circuit_open(platform_id, &p.id) {
                continue;
            }
            let parsed: StoredLxMeta = serde_json::from_str(&p.meta_json).unwrap_or_default();
            if parsed.source_kind.as_deref() == Some("builtin_platform") {
                continue;
            }
            if let Some(cap) = parsed.lx_sources.get(platform_id) {
                if cap.actions.is_empty() || cap.actions.iter().any(|a| a == "musicUrl") {
                    let score = self.score_engine.effective_score(platform_id, &p.id);
                    out.push((score, p, cap.clone()));
                }
            }
        }
        out.sort_by(|a, b| {
            b.0.total_cmp(&a.0)
                .then_with(|| a.1.priority.cmp(&b.1.priority))
        });
        out.into_iter().map(|(_, p, cap)| (p, cap)).collect()
    }

    async fn try_cross_source(
        &self,
        track: &Track,
        ladder: &[QualityOption],
        cap: Option<u8>,
        require_target: bool,
        attempts: &mut Vec<FallbackAttempt>,
    ) -> Result<Option<CachedSource>, WhaleError> {
        let mut scored_candidates = self
            .search_candidate_platforms(track, Some(attempts), ladder.first().map(|opt| opt.tier))
            .await?;

        scored_candidates.sort_by(|a, b| b.0.cmp(&a.0));

        for (score, plugin, cand) in scored_candidates {
            let target_pid = canonical_platform_id(&plugin.id);
            let before_len = attempts.len();
            if let Some(src) = self
                .resolve_for_platform_exact(target_pid, &cand, ladder, cap, true, attempts)
                .await
            {
                if !require_target || meets_quality(&src, &ladder[0].id) {
                    return Ok(Some(CachedSource::new(&cand, src)));
                }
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
            .filter(|p| {
                let pid = canonical_platform_id(&p.id);
                !self.is_circuit_open(pid, pid)
            })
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
                        record_success_map(&circuits, &pid, &pid);
                        (plugin, Ok(tracks))
                    }
                    Ok(Err(e)) => {
                        record_failure_map(&circuits, &pid, &pid);
                        logs.push(&plugin.id, "warn", &format!("cross-source search error: {e}"));
                        (plugin, Err(e.to_string()))
                    }
                    Err(_) => {
                        record_failure_map(&circuits, &pid, &pid);
                        logs.push(&plugin.id, "warn", "cross-source search timed out (6s)");
                        (plugin, Err("search timeout".to_string()))
                    }
                }
            }));
        }

        let mut scored_candidates: Vec<(u8, StoredPlugin, Track)> = Vec::new();
        let before_count = scored_candidates.len();
        for handle in handles {
            let Ok((plugin, res)) = handle.await else {
                continue;
            };
            match res {
                Ok(found_tracks) => {
                    let mut matched_in_platform = 0usize;
                    for cand in found_tracks {
                        let score = score_candidate(track, &cand);
                        if score >= MATCH_SCORE_THRESHOLD {
                            matched_in_platform += 1;
                            scored_candidates.push((score, plugin.clone(), cand));
                        }
                    }
                    if matched_in_platform == 0 {
                        if let Some(att_vec) = attempts.as_deref_mut() {
                            att_vec.push(FallbackAttempt {
                                plugin_id: plugin.id,
                                plugin_name: plugin.name,
                                quality: default_quality
                                    .map(|q| q.as_str())
                                    .unwrap_or("standard")
                                    .to_string(),
                                score: None,
                                reason: "跨平台搜索未匹配到歌名、歌手与时长一致的完整曲目".to_string(),
                            });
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
        let _ = before_count;

        Ok(scored_candidates)
    }

    /// 只筛选可用且不越级的副本，是否等待在线解析失败再降档由入口决定。
    pub(crate) fn check_local_source(
        &self,
        track: &Track,
        quality_pref: AudioQuality,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        let cap = max_allowed_tier_for_request(Some(quality_pref.as_str())).unwrap_or(quality_pref);
        let mut best = None;
        // 允许同曲的多个下载副本共存，优先使用正确档位。不能因为最高档越界就漏掉低档副本。
        let downloads = self.db.list_completed_downloads_for_track(&track.uid)?;
        if !self.is_track_source_failed(&track.uid, "local_download") {
            let candidate = downloads.iter()
                .filter(|dl| dl.quality.rank() <= cap.rank())
                .filter(|dl| dl.final_path.as_deref().is_some_and(valid_local_audio))
                .max_by_key(|dl| (dl.quality == quality_pref, dl.quality.rank(), dl.updated_at));
            if let Some(dl) = candidate {
                if let Some(path) = &dl.final_path {
                    let source = local_source(path, dl.quality, "local_download");
                    if dl.quality.rank() >= quality_pref.rank() {
                        return Ok(Some(source));
                    }
                    best = Some(source);
                }
            }
        }
        if self.is_track_source_failed(&track.uid, "local_library") {
            return Ok(best);
        }
        if let Some(local) = self.db.find_local_track_for(&track.title, &track.artist)? {
            // 下载文件也会进入扫描表，同一路径不能绕过失败标记或改用推测的音质。
            if downloads.iter().any(|dl| dl.final_path.as_ref() == Some(&local.file_path)) {
                return Ok(best);
            }
            if let (Some(expected), Some(actual)) = (track.duration_sec, local.duration_sec) {
                if expected > 0.0 && actual > 0.0 && (expected - actual).abs() > 8.0 {
                    return Ok(best);
                }
            }
            let quality = match local.format.to_ascii_lowercase().as_str() {
                "flac" | "wav" | "alac" | "ape" | "aiff" => AudioQuality::Super,
                // 扫描库未持久化码率。只在歌曲匹配后探测候选，低码率 MP3 可用于标准档离线播放。
                "mp3" => {
                    let bitrate = lofty::read_from_path(&local.file_path).ok()
                        .and_then(|audio| audio.properties().audio_bitrate());
                    mp3_quality(bitrate)
                }
                _ => AudioQuality::High,
            };
            if quality.rank() <= cap.rank()
                && best
                    .as_ref()
                    .is_none_or(|src| quality.rank() > src.quality.rank())
                && valid_local_audio(&local.file_path)
            {
                best = Some(local_source(&local.file_path, quality, "local_library"));
            }
        }
        Ok(best)
    }

    fn is_circuit_open(&self, platform_id: &str, source_id: &str) -> bool {
        let Ok(mut guard) = self.circuits.lock() else {
            return false;
        };
        let key = (
            canonical_platform_id(platform_id).to_string(),
            source_id.to_string(),
        );
        if let Some(st) = guard.get_mut(&key) {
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

    fn record_success(&self, platform_id: &str, source_id: &str) {
        record_success_map(&self.circuits, platform_id, source_id);
    }

    fn record_failure(&self, platform_id: &str, source_id: &str) {
        record_failure_map(&self.circuits, platform_id, source_id);
    }
}

// 高解析度细分档都属于 Super，单看粗档会把普通 FLAC 当作母带。
fn source_rank(source: &PlayableSource) -> i32 {
    source
        .quality_id
        .as_deref()
        .and_then(QualityOption::canonical_id)
        .map(QualityOption::rank_for_id)
        .unwrap_or(i32::from(source.quality.rank()))
}

fn meets_quality(source: &PlayableSource, id: &str) -> bool {
    // 192k 的上限放宽到 320k，但同档候选仍应先于替补档位。
    source_rank(source) == QualityOption::rank_for_id(id)
}

/// 同一份 MP3 在下载校验和本地匹配时使用一致的码率边界。
pub(crate) fn mp3_quality(bitrate: Option<u32>) -> AudioQuality {
    match bitrate {
        Some(1..=150) => AudioQuality::Low,
        Some(151..=239) => AudioQuality::Standard,
        _ => AudioQuality::High,
    }
}

fn valid_local_audio(path: &str) -> bool {
    let file = Path::new(path);
    if !file.is_file() {
        return false;
    }
    // 扫描器还支持 AIFF，下载器的魔数表未覆盖这种本地容器。
    if file
        .extension()
        .is_some_and(|ext| ext.eq_ignore_ascii_case("aiff"))
    {
        return lofty::read_from_path(file).is_ok();
    }
    tagger::validate_audio_magic(file).is_ok()
}

fn local_source(path: &str, quality: AudioQuality, marker: &str) -> PlayableSource {
    let opt = QualityOption::from_coarse(quality);
    PlayableSource {
        uri: format!("file://{path}"),
        is_local: true,
        headers: HashMap::new(),
        quality,
        quality_id: Some(opt.id),
        quality_label: Some(opt.label),
        mime_hint: mime_from_ext(Path::new(path)),
        resolved_plugin_id: Some(marker.into()),
        fallback_used: false,
        expires_at_ms: None,
    }
}

fn is_local_marker(plugin: &str) -> bool {
    matches!(
        plugin,
        "stream_cache" | "local" | "local_download" | "local_library"
    )
}

/// 根据请求的音质档位计算允许返回的最高粗粒度上限：
/// - `low` / `128k`：最高 `Low`（标准 128k）；
/// - `standard` / `192k`（高品质）：允许非无损范围内向上使用 `320k`（`High`），严禁越级跳无损 `Super`；
/// - `high` / `320k`（极高）：最高 `High`（320k），严禁越级跳无损 `Super`；
/// - `super` / `flac` 及更高细粒度：允许 `Super`。
pub(crate) fn max_allowed_tier_for_request(quality_id: Option<&str>) -> Option<AudioQuality> {
    let raw = quality_id
        .map(str::trim)
        .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("auto"))?;
    let canon = QualityOption::canonical_id(raw)?;
    match canon {
        "128k" => Some(AudioQuality::Low),
        "192k" | "320k" => Some(AudioQuality::High),
        _ => Some(AudioQuality::Super),
    }
}

/// 为远端直链补充默认 User-Agent 与平台 Referer，避免部分音乐 CDN 因缺少请求头返回 403 拒绝播放。
fn ensure_default_playback_headers(platform_id: &str, src: &mut PlayableSource) {
    if src.is_local {
        return;
    }
    let has_ua = src
        .headers
        .keys()
        .any(|k| k.eq_ignore_ascii_case(USER_AGENT.as_str()));
    if !has_ua {
        src.headers
            .insert("User-Agent".to_string(), DEFAULT_PLAYBACK_UA.to_string());
    }
    let has_referer = src
        .headers
        .keys()
        .any(|k| k.eq_ignore_ascii_case(REFERER.as_str()));
    if !has_referer {
        let lower = src.uri.to_ascii_lowercase();
        let default_ref = match canonical_platform_id(platform_id) {
            "wy" if lower.contains("126.net") || lower.contains("163.com") => {
                Some("https://music.163.com/")
            }
            "tx" if lower.contains("qqmusic.qq.com") || lower.contains("y.qq.com") => {
                Some("https://y.qq.com/")
            }
            "kg" if lower.contains("kugou.com") => Some("https://www.kugou.com/"),
            _ => None,
        };
        if let Some(r) = default_ref {
            src.headers.insert("Referer".to_string(), r.to_string());
        }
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
        let is_standard_pref = req_opt.id == "192k";
        push_unique_opt(&mut ladder, req_opt);
        // 方案 A：设置「高品质（192k）」时多数 LX 音源未声明 192k，允许在非无损范围内先试 320k 再回退 128k，严禁跳无损 flac
        if is_standard_pref {
            if let Some(hq) = QualityOption::from_raw_id("320k") {
                push_unique_opt(&mut ladder, hq);
            }
        }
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
        // 方案 A：高品质优先 192k，缺失时允许在非无损范围内使用 320k 再回退 128k
        AudioQuality::Standard => &["192k", "320k", "128k"],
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

fn record_success_map(
    circuits: &Arc<Mutex<HashMap<(String, String), CircuitState>>>,
    platform_id: &str,
    source_id: &str,
) {
    if let Ok(mut guard) = circuits.lock() {
        let key = (
            canonical_platform_id(platform_id).to_string(),
            source_id.to_string(),
        );
        let st = guard.entry(key).or_default();
        st.consecutive_failures = 0;
        st.open_until = None;
    }
}

fn record_failure_map(
    circuits: &Arc<Mutex<HashMap<(String, String), CircuitState>>>,
    platform_id: &str,
    source_id: &str,
) {
    if let Ok(mut guard) = circuits.lock() {
        let key = (
            canonical_platform_id(platform_id).to_string(),
            source_id.to_string(),
        );
        let st = guard.entry(key).or_default();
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

    // 版本冲突是身份冲突，同歌手和相近时长不能抵消。两个不同现场等
    // 同类别录音还需比较括号内的场次或版本名称。
    if t_base.is_empty() || c_base.is_empty() || t_tags != c_tags {
        return 0;
    }
    if (!t_tags.is_empty() || target.title.contains('版') || cand.title.contains('版'))
        && version_detail(&target.title) != version_detail(&cand.title)
    {
        return 0;
    }

    let t_artists = split_artists(&target.artist);
    let c_artists = split_artists(&cand.artist);
    if !t_artists.is_empty() && !c_artists.is_empty() {
        let inter = t_artists.intersection(&c_artists).count();
        let union = t_artists.union(&c_artists).count().max(1);
        if inter > 0 {
            let ratio = inter as f64 / union as f64;
            score += (15.0 + 15.0 * ratio).round() as i32;
        } else {
            return 0;
        }
    }

    match (target.duration_sec, cand.duration_sec) {
        (Some(d1), Some(d2)) if d1 > 0.0 && d2 > 0.0 => {
            let delta = (d1 - d2).abs();
            let ratio = delta / d1.max(d2).max(1.0);
            // 严禁 4:32 曲目匹配 1:00 试听/错误剪辑：双方均为完整时长且差值过大直接淘汰（score=0）
            if ((d1 >= 90.0 && d2 <= 75.0) || (d2 >= 90.0 && d1 <= 75.0))
                || (d1 > 15.0 && d2 > 15.0 && delta > 25.0 && ratio > 0.15)
            {
                return 0;
            }
            if delta <= 3.0 {
                score += 20;
            } else if delta <= 8.0 {
                let decayed = 20.0 - ((delta - 3.0) / 5.0) * 14.0;
                score += decayed.round() as i32;
            } else if delta <= 15.0 {
                score += 0;
            } else {
                score -= 25;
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

// 保留标题中的版本限定语，忽略空白、标点及全半角括号的排版差异。
fn version_detail(title: &str) -> String {
    title
        .to_ascii_lowercase()
        .chars()
        .filter(|c| c.is_alphanumeric())
        .collect()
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
        ("inst", "inst"),
        ("ktv", "inst"),
        ("纯音乐", "inst"),
        ("纯享版", "pure"),
        ("无人声", "inst"),
        ("卡拉ok", "inst"),
        ("karaoke", "inst"),
        ("钢琴", "piano"),
        ("piano", "piano"),
        ("吉他版", "guitar"),
        ("演唱会", "live"),
        ("重制", "remaster"),
        ("remaster", "remaster"),
        ("混音", "remix"),
        ("加速", "fast"),
        ("慢速", "slow"),
        ("降速", "slow"),
        ("片段", "clip"),
        ("试听", "clip"),
        ("demo", "demo"),
        ("edit", "edit"),
        ("acoustic", "acoustic"),
        ("不插电", "acoustic"),
        ("cover", "cover"),
        ("翻唱", "cover"),
    ];
    let mut out = HashSet::new();
    for (needle, tag) in keywords {
        let matched = if matches!(needle, "live" | "dj" | "cover" | "edit" | "inst" | "ktv") {
            lower
                .split(|c: char| !c.is_ascii_alphanumeric())
                .any(|word| word == needle)
        } else {
            lower.contains(needle)
        };
        if matched {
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
