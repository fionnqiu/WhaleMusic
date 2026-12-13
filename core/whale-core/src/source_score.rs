//! 三平台独立动态音源评分引擎（满分 100 分）。
//!
//! 按 `(platform_id, source_id)` 维度独立统计每个音源在网易云(`wy`)、QQ(`tx`)、
//! 酷狗(`kg`)三个平台上的运行表现，从以下 5 个加权维度动态计算得分：
//! - 错误率 / 可用性（权重 30%）：接口报错、超时、假直链及播放器播放失败；
//! - 内容命中率（权重 20%）：能否成功获取到有效完整音频内容（过滤空地址与试听片段）；
//! - 匹配准确度（权重 20%）：返回音频真实时长与原曲时长是否一致（防止 4:32 曲目匹配到 1:00 片段）；
//! - 响应延迟（权重 20%）：获取可用直链的平滑耗时；
//! - 重试率 / 稳定性（权重 10%）：交付播放后是否发生异常重选与回退。
//!
//! 引入滑动指数衰减（EWMA）+ 贝叶斯先验平滑 + 时间半衰期自愈，既保证故障音源
//! 迅速降权排后，又避免偶发波动归零或上游恢复后永久被雪藏。

use crate::error::WhaleError;
use crate::models::SourceScoreItem;
use crate::platforms::canonical_platform_id;
use crate::storage::{Database, StoredSourceScore};
use chrono::Utc;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

pub const WEIGHT_ERROR: f64 = 0.30;
pub const WEIGHT_HIT: f64 = 0.20;
pub const WEIGHT_ACCURACY: f64 = 0.20;
pub const WEIGHT_LATENCY: f64 = 0.20;
pub const WEIGHT_RETRY: f64 = 0.10;

/// 每次事件对历史滑动窗口的衰减系数（约等效最近 12~20 次请求）。
const DECAY_LAMBDA: f64 = 0.92;
/// 贝叶斯先验虚拟样本数与基准值，避免冷启动首条样本引发分数剧烈抖动。
const PRIOR_N: f64 = 3.0;
const PRIOR_ERRORS: f64 = 0.24;
const PRIOR_EMPTY: f64 = 0.24;
const PRIOR_ACCURACY_ERRORS: f64 = 0.12;
const PRIOR_RETRIES: f64 = 0.18;
const PRIOR_LATENCY_MS: f64 = 750.0;
/// 延迟 EWMA 平滑系数（新样本占比 30%）。
const LATENCY_ALPHA: f64 = 0.30;
/// 超时事件惩罚延迟（毫秒）。
const TIMEOUT_PENALTY_LATENCY_MS: f64 = 2500.0;
/// 长时间未调度时的半衰期自愈时长（小时），让已修复的上游音源能逐步回暖。
const SELF_HEAL_HALF_LIFE_HOURS: f64 = 12.0;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum DurationMatchVerdict {
    /// 目标时长缺失或过短（<=15s）无法可靠判断，按有效放行处理。
    Inconclusive,
    /// 时长处于严格容差范围内（如 ±10%，限制在 8~20s）。
    Exact,
    /// 存在轻微版本偏差（如不同剪辑版），给予轻微准确度扣分但允许继续播放。
    MinorDrift,
    /// 时长严重不符（如原曲 4:32 匹配到 1:00 片段/试听/错歌），绝不视为有效匹配并触发自动换源。
    Mismatch,
}

impl DurationMatchVerdict {
    pub fn is_valid_match(self) -> bool {
        !matches!(self, Self::Mismatch)
    }
}

/// 校验播放实测音频时长与曲目预期时长是否吻合，识别同歌名同歌手但时长明显不对（如 4:32 vs 1:00）的错误匹配。
pub fn evaluate_duration_match(expected_sec: f64, actual_sec: f64) -> DurationMatchVerdict {
    if !expected_sec.is_finite() || !actual_sec.is_finite() || expected_sec <= 15.0 || actual_sec <= 0.0 {
        return DurationMatchVerdict::Inconclusive;
    }
    // 标准长度歌曲（>=90s）却只拿到 <=75s 的试听/短视频切片，直接判为无效匹配
    if expected_sec >= 90.0 && actual_sec <= 75.0 {
        return DurationMatchVerdict::Mismatch;
    }
    let delta = (actual_sec - expected_sec).abs();
    let strict_tol = (expected_sec * 0.10).clamp(8.0, 20.0);
    let hard_limit = (strict_tol * 2.0).max(30.0);
    if delta <= strict_tol {
        DurationMatchVerdict::Exact
    } else if delta <= hard_limit {
        DurationMatchVerdict::MinorDrift
    } else {
        DurationMatchVerdict::Mismatch
    }
}

#[derive(Debug, Clone, Copy)]
struct ComputedBreakdown {
    total_score: f64,
    error_score: f64,
    hit_score: f64,
    accuracy_score: f64,
    latency_score: f64,
    retry_score: f64,
    avg_latency_ms: u32,
    error_rate: f64,
    hit_rate: f64,
    accuracy_rate: f64,
    retry_rate: f64,
}

#[derive(Clone)]
pub struct SourceScoreEngine {
    db: Database,
    cache: Arc<Mutex<HashMap<(String, String), StoredSourceScore>>>,
}

impl SourceScoreEngine {
    /// 初始化评分引擎并从 SQLite 预热全部 `(platform_id, source_id)` 评分记录。
    pub fn new(db: Database) -> Self {
        let mut map = HashMap::new();
        if let Ok(rows) = db.load_all_source_scores() {
            for row in rows {
                map.insert((row.platform_id.clone(), row.source_id.clone()), row);
            }
        }
        Self {
            db,
            cache: Arc::new(Mutex::new(map)),
        }
    }

    /// 构造某 `(platform_id, source_id)` 的默认冷启动基准记录。
    fn default_record(platform_id: &str, source_id: &str) -> StoredSourceScore {
        let mut rec = StoredSourceScore {
            platform_id: platform_id.to_string(),
            source_id: source_id.to_string(),
            decayed_requests: 0.0,
            decayed_errors: 0.0,
            decayed_empty: 0.0,
            decayed_retries: 0.0,
            decayed_accuracy_checks: 0.0,
            decayed_accuracy_errors: 0.0,
            ewma_latency_ms: PRIOR_LATENCY_MS,
            total_requests: 0,
            consecutive_failures: 0,
            total_score: 0.0,
            updated_at: 0,
        };
        rec.total_score = compute_breakdown(&rec, 0).total_score;
        rec
    }

    /// 记录一次直链解析成功（包含有效内容与响应耗时）。
    pub fn record_success(&self, platform_id: &str, source_id: &str, latency_ms: u64) {
        let pid = canonical_platform_id(platform_id);
        if source_id.trim().is_empty() {
            return;
        }
        let now_ms = Utc::now().timestamp_millis();
        self.mutate_record(pid, source_id, now_ms, |rec| {
            decay_by_event(rec);
            rec.decayed_requests += 1.0;
            let clamped_lat = (latency_ms as f64).clamp(10.0, 5000.0);
            rec.ewma_latency_ms =
                (1.0 - LATENCY_ALPHA) * rec.ewma_latency_ms + LATENCY_ALPHA * clamped_lat;
            rec.total_requests = rec.total_requests.saturating_add(1);
            rec.consecutive_failures = 0;
        });
    }

    /// 记录一次「无法获取到内容」（接口返回空地址、无效链接或仅试听片段）。
    pub fn record_empty(&self, platform_id: &str, source_id: &str, latency_ms: u64) {
        let pid = canonical_platform_id(platform_id);
        if source_id.trim().is_empty() {
            return;
        }
        let now_ms = Utc::now().timestamp_millis();
        self.mutate_record(pid, source_id, now_ms, |rec| {
            decay_by_event(rec);
            rec.decayed_requests += 1.0;
            rec.decayed_empty += 1.0;
            let clamped_lat = (latency_ms as f64).clamp(10.0, 5000.0);
            rec.ewma_latency_ms =
                (1.0 - LATENCY_ALPHA * 0.5) * rec.ewma_latency_ms + (LATENCY_ALPHA * 0.5) * clamped_lat;
            rec.total_requests = rec.total_requests.saturating_add(1);
        });
    }

    /// 记录一次解析报错、网络超时或直链预检拦截失败。
    pub fn record_error(
        &self,
        platform_id: &str,
        source_id: &str,
        latency_ms: u64,
        timed_out: bool,
    ) {
        let pid = canonical_platform_id(platform_id);
        if source_id.trim().is_empty() {
            return;
        }
        let now_ms = Utc::now().timestamp_millis();
        self.mutate_record(pid, source_id, now_ms, |rec| {
            decay_by_event(rec);
            rec.decayed_requests += 1.0;
            rec.decayed_errors += 1.0;
            let effective_lat = if timed_out {
                (latency_ms as f64).max(TIMEOUT_PENALTY_LATENCY_MS)
            } else {
                (latency_ms as f64).clamp(100.0, 5000.0)
            };
            rec.ewma_latency_ms =
                (1.0 - LATENCY_ALPHA) * rec.ewma_latency_ms + LATENCY_ALPHA * effective_lat;
            rec.total_requests = rec.total_requests.saturating_add(1);
            rec.consecutive_failures = rec.consecutive_failures.saturating_add(1);
        });
    }

    /// 记录一次播放器端实际播控失败或缓冲超时重选（同时扣减错误率与重试率维度）。
    pub fn record_playback_failure(&self, platform_id: &str, source_id: &str) {
        let pid = canonical_platform_id(platform_id);
        if source_id.trim().is_empty() {
            return;
        }
        let now_ms = Utc::now().timestamp_millis();
        self.mutate_record(pid, source_id, now_ms, |rec| {
            decay_by_event(rec);
            rec.decayed_requests += 1.0;
            // 交付播放后仍无法出声对听感伤害最大，错误惩罚权重 1.2 并计入一次重试
            rec.decayed_errors += 1.2;
            rec.decayed_retries += 1.0;
            rec.total_requests = rec.total_requests.saturating_add(1);
            rec.consecutive_failures = rec.consecutive_failures.saturating_add(1);
        });
    }

    /// 记录一次实测时长与曲目预期时长的准确度校验结果。
    /// 返回是否视为有效匹配（`Mismatch` 返回 `false`，不仅扣减准确度分，还联动计入无效内容与重试惩罚）。
    pub fn record_accuracy(
        &self,
        platform_id: &str,
        source_id: &str,
        expected_sec: f64,
        actual_sec: f64,
    ) -> bool {
        let verdict = evaluate_duration_match(expected_sec, actual_sec);
        let pid = canonical_platform_id(platform_id);
        let sid = source_id.trim();
        if sid.is_empty() || matches!(verdict, DurationMatchVerdict::Inconclusive) {
            return true;
        }
        let now_ms = Utc::now().timestamp_millis();
        self.mutate_record(pid, sid, now_ms, |rec| {
            rec.decayed_accuracy_checks = rec.decayed_accuracy_checks * DECAY_LAMBDA + 1.0;
            rec.decayed_accuracy_errors *= DECAY_LAMBDA;
            match verdict {
                DurationMatchVerdict::Inconclusive | DurationMatchVerdict::Exact => {}
                DurationMatchVerdict::MinorDrift => {
                    rec.decayed_accuracy_errors += 0.35;
                }
                DurationMatchVerdict::Mismatch => {
                    // 严重时长不符（如 4:32 播成 1:00）视为无效匹配：重罚准确度、降低命中率并触发重试统计
                    rec.decayed_accuracy_errors += 1.35;
                    rec.decayed_empty += 0.8;
                    rec.decayed_retries += 0.5;
                    rec.consecutive_failures = rec.consecutive_failures.saturating_add(1);
                }
            }
        });
        verdict.is_valid_match()
    }

    /// 读取 `(platform_id, source_id)` 当前带时间自愈后的有效综合总分（0.0 ~ 100.0）。
    pub fn effective_score(&self, platform_id: &str, source_id: &str) -> f64 {
        let pid = canonical_platform_id(platform_id);
        let now_ms = Utc::now().timestamp_millis();
        let rec = self
            .cache
            .lock()
            .ok()
            .and_then(|g| g.get(&(pid.to_string(), source_id.to_string())).cloned())
            .unwrap_or_else(|| Self::default_record(pid, source_id));
        compute_breakdown(&rec, now_ms).total_score
    }

    /// 生成供前端展示的完整五维度评分快照。
    pub fn snapshot(
        &self,
        platform_id: &str,
        source_id: &str,
        source_name: &str,
        enabled: bool,
        in_cooldown: bool,
    ) -> SourceScoreItem {
        let pid = canonical_platform_id(platform_id);
        let now_ms = Utc::now().timestamp_millis();
        let rec = self
            .cache
            .lock()
            .ok()
            .and_then(|g| g.get(&(pid.to_string(), source_id.to_string())).cloned())
            .unwrap_or_else(|| Self::default_record(pid, source_id));
        let bd = compute_breakdown(&rec, now_ms);
        SourceScoreItem {
            platform_id: pid.to_string(),
            source_id: source_id.to_string(),
            source_name: source_name.to_string(),
            enabled,
            total_score: bd.total_score,
            error_score: bd.error_score,
            hit_score: bd.hit_score,
            accuracy_score: bd.accuracy_score,
            latency_score: bd.latency_score,
            retry_score: bd.retry_score,
            avg_latency_ms: bd.avg_latency_ms,
            error_rate: bd.error_rate,
            hit_rate: bd.hit_rate,
            accuracy_rate: bd.accuracy_rate,
            retry_rate: bd.retry_rate,
            total_requests: rec.total_requests,
            consecutive_failures: rec.consecutive_failures,
            in_cooldown,
            updated_at: rec.updated_at,
        }
    }

    /// 清空全部或指定平台的动态评分统计（内存 + SQLite 同步复位）。
    pub fn reset(&self, platform_id: Option<&str>) -> Result<(), WhaleError> {
        let norm_pid = platform_id.map(canonical_platform_id);
        self.db.clear_source_scores(norm_pid)?;
        if let Ok(mut guard) = self.cache.lock() {
            if let Some(pid) = norm_pid {
                guard.retain(|(p, _), _| p != pid);
            } else {
                guard.clear();
            }
        }
        Ok(())
    }

    fn mutate_record<F>(&self, platform_id: &str, source_id: &str, now_ms: i64, mutator: F)
    where
        F: FnOnce(&mut StoredSourceScore),
    {
        let key = (platform_id.to_string(), source_id.to_string());
        let updated = {
            let Ok(mut guard) = self.cache.lock() else {
                return;
            };
            let entry = guard
                .entry(key)
                .or_insert_with(|| Self::default_record(platform_id, source_id));
            // 写入新事件前先按距上次更新时间做半衰期自愈，避免陈旧历史长期锁死当前状态
            apply_time_healing_in_place(entry, now_ms);
            mutator(entry);
            entry.updated_at = now_ms;
            entry.total_score = compute_breakdown(entry, now_ms).total_score;
            entry.clone()
        };
        let _ = self.db.upsert_source_score(&updated);
    }
}

fn decay_by_event(rec: &mut StoredSourceScore) {
    rec.decayed_requests *= DECAY_LAMBDA;
    rec.decayed_errors *= DECAY_LAMBDA;
    rec.decayed_empty *= DECAY_LAMBDA;
    rec.decayed_retries *= DECAY_LAMBDA;
    rec.decayed_accuracy_checks *= DECAY_LAMBDA;
    rec.decayed_accuracy_errors *= DECAY_LAMBDA;
}

/// 时间半衰期自愈：闲置越久，历史负样本权重越趋近 0、平滑延迟越回归中性先验。
fn apply_time_healing_in_place(rec: &mut StoredSourceScore, now_ms: i64) {
    if rec.updated_at <= 0 || now_ms <= rec.updated_at {
        return;
    }
    let elapsed_hours = ((now_ms - rec.updated_at) as f64) / 3_600_000.0;
    if elapsed_hours < 0.25 {
        return;
    }
    let factor = 0.5_f64.powf(elapsed_hours / SELF_HEAL_HALF_LIFE_HOURS);
    rec.decayed_requests *= factor;
    rec.decayed_errors *= factor;
    rec.decayed_empty *= factor;
    rec.decayed_retries *= factor;
    rec.decayed_accuracy_checks *= factor;
    rec.decayed_accuracy_errors *= factor;
    rec.ewma_latency_ms =
        rec.ewma_latency_ms * factor + PRIOR_LATENCY_MS * (1.0 - factor);
    if elapsed_hours >= 2.0 {
        rec.consecutive_failures = 0;
    }
}

fn latency_to_score(latency_ms: f64) -> f64 {
    if latency_ms <= 200.0 {
        100.0
    } else if latency_ms <= 800.0 {
        100.0 - 25.0 * ((latency_ms - 200.0) / 600.0)
    } else if latency_ms <= 1800.0 {
        75.0 - 45.0 * ((latency_ms - 800.0) / 1000.0)
    } else if latency_ms <= 3000.0 {
        30.0 - 30.0 * ((latency_ms - 1800.0) / 1200.0)
    } else {
        0.0
    }
}

fn round1(v: f64) -> f64 {
    (v.clamp(0.0, 100.0) * 10.0).round() / 10.0
}

fn round3(v: f64) -> f64 {
    (v.clamp(0.0, 1.0) * 1000.0).round() / 1000.0
}

fn compute_breakdown(raw: &StoredSourceScore, now_ms: i64) -> ComputedBreakdown {
    let mut rec = raw.clone();
    if now_ms > 0 {
        apply_time_healing_in_place(&mut rec, now_ms);
    }

    let denom = rec.decayed_requests + PRIOR_N;
    let smoothed_err_rate = ((rec.decayed_errors + PRIOR_ERRORS) / denom).clamp(0.0, 1.0);
    let smoothed_empty_rate = ((rec.decayed_empty + PRIOR_EMPTY) / denom).clamp(0.0, 1.0);
    let smoothed_retry_rate = ((rec.decayed_retries + PRIOR_RETRIES) / denom).clamp(0.0, 1.0);
    let acc_denom = rec.decayed_accuracy_checks + PRIOR_N;
    let smoothed_acc_err_rate =
        ((rec.decayed_accuracy_errors + PRIOR_ACCURACY_ERRORS) / acc_denom).clamp(0.0, 1.0);

    let streak_penalty = if rec.consecutive_failures >= 2 {
        ((rec.consecutive_failures - 1) as f64 * 6.0).min(20.0)
    } else {
        0.0
    };

    let error_score = (100.0 * (1.0 - (smoothed_err_rate * 1.25).min(1.0)) - streak_penalty)
        .clamp(0.0, 100.0);
    let hit_score = (100.0 * (1.0 - (smoothed_empty_rate * 1.15).min(1.0))).clamp(0.0, 100.0);
    let accuracy_score = (100.0 * (1.0 - (smoothed_acc_err_rate * 1.35).min(1.0))).clamp(0.0, 100.0);
    let latency_score = latency_to_score(rec.ewma_latency_ms).clamp(0.0, 100.0);
    let retry_score = (100.0 * (1.0 - (smoothed_retry_rate * 1.40).min(1.0))).clamp(0.0, 100.0);

    let total_score = (WEIGHT_ERROR * error_score
        + WEIGHT_HIT * hit_score
        + WEIGHT_ACCURACY * accuracy_score
        + WEIGHT_LATENCY * latency_score
        + WEIGHT_RETRY * retry_score)
        .clamp(0.0, 100.0);

    // 面向界面展示的真实观测比率：尚无真实样本时展示 0% 错误/重试、100% 命中与准确度，由 UI 结合 total_requests == 0 显示「默认基准」
    let (obs_err_rate, obs_hit_rate, obs_retry_rate) = if rec.total_requests == 0 || rec.decayed_requests <= 0.001 {
        (0.0, 1.0, 0.0)
    } else {
        let er = (rec.decayed_errors / rec.decayed_requests).clamp(0.0, 1.0);
        let hr = (1.0 - (rec.decayed_empty / rec.decayed_requests)).clamp(0.0, 1.0);
        let rr = (rec.decayed_retries / rec.decayed_requests).clamp(0.0, 1.0);
        (er, hr, rr)
    };
    let obs_accuracy_rate = if rec.decayed_accuracy_checks <= 0.001 {
        1.0
    } else {
        (1.0 - (rec.decayed_accuracy_errors / rec.decayed_accuracy_checks)).clamp(0.0, 1.0)
    };

    ComputedBreakdown {
        total_score: round1(total_score),
        error_score: round1(error_score),
        hit_score: round1(hit_score),
        accuracy_score: round1(accuracy_score),
        latency_score: round1(latency_score),
        retry_score: round1(retry_score),
        avg_latency_ms: rec.ewma_latency_ms.round().clamp(0.0, 9999.0) as u32,
        error_rate: round3(obs_err_rate),
        hit_rate: round3(obs_hit_rate),
        accuracy_rate: round3(obs_accuracy_rate),
        retry_rate: round3(obs_retry_rate),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scores_are_platform_isolated_and_react_dynamically() {
        let db = Database::open_in_memory().unwrap();
        let engine = SourceScoreEngine::new(db.clone());

        let base_wy = engine.effective_score("wy", "lx_a");
        let base_tx = engine.effective_score("tx", "lx_a");
        assert!((base_wy - base_tx).abs() < 0.01);
        assert!(base_wy > 80.0 && base_wy < 92.0);

        // 网易云发生错误与空内容后降分，但 QQ 平台分数保持不变
        engine.record_error("wy", "lx_a", 2100, true);
        engine.record_empty("wy", "lx_a", 500);
        let after_wy = engine.effective_score("wy", "lx_a");
        let after_tx = engine.effective_score("tx", "lx_a");
        assert!(after_wy < base_wy - 10.0, "wy score should drop sharply: {after_wy}");
        assert!((after_tx - base_tx).abs() < 0.01, "tx score must remain isolated");

        // 播放失败应同时扣减错误率与重试率维度
        let before_play_fail = engine.snapshot("tx", "lx_b", "B", true, false);
        engine.record_playback_failure("tx", "lx_b");
        let after_play_fail = engine.snapshot("tx", "lx_b", "B", true, false);
        assert!(after_play_fail.error_score < before_play_fail.error_score);
        assert!(after_play_fail.retry_score < before_play_fail.retry_score);
        assert!(after_play_fail.total_score < before_play_fail.total_score);

        // 连续多次快速成功后分数回升且超过初始基准
        for _ in 0..8 {
            engine.record_success("tx", "lx_fast", 180);
        }
        assert!(engine.effective_score("tx", "lx_fast") > base_tx + 3.0);

        // 重新构造引擎应从 SQLite 恢复持久化评分
        let reloaded = SourceScoreEngine::new(db);
        assert!((reloaded.effective_score("wy", "lx_a") - after_wy).abs() < 0.2);

        // 重置单个平台不影响其他平台
        reloaded.reset(Some("wy")).unwrap();
        assert!((reloaded.effective_score("wy", "lx_a") - base_wy).abs() < 0.2);
        assert!(reloaded.effective_score("tx", "lx_fast") > base_tx + 3.0);
    }

    #[test]
    fn duration_mismatch_penalizes_accuracy_and_rejects_invalid_match() {
        let db = Database::open_in_memory().unwrap();
        let engine = SourceScoreEngine::new(db);

        // 先模拟两家音源都能快速返回直链
        for _ in 0..3 {
            engine.record_success("wy", "lx_accurate", 150);
            engine.record_success("wy", "lx_short_clip", 150);
        }

        // 原曲时长 4:32 (272s)：lx_accurate 返回 4:31 (271s) 判为有效匹配；
        // lx_short_clip 返回 1:00 (60s) 虽同歌名同歌手但时长严重不符，判为无效并重罚准确度。
        assert!(engine.record_accuracy("wy", "lx_accurate", 272.0, 271.0));
        assert!(!engine.record_accuracy("wy", "lx_short_clip", 272.0, 60.0));

        let good = engine.snapshot("wy", "lx_accurate", "Good", true, false);
        let bad = engine.snapshot("wy", "lx_short_clip", "ShortClip", true, false);
        assert!(
            good.accuracy_score > bad.accuracy_score + 20.0,
            "accuracy_score should sharply separate exact vs 60s mismatch: good={}, bad={}",
            good.accuracy_score,
            bad.accuracy_score
        );
        assert!(
            good.total_score > bad.total_score + 10.0,
            "total_score should favor accurate source: good={}, bad={}",
            good.total_score,
            bad.total_score
        );
        assert!(bad.accuracy_rate < 0.5);
    }
}
