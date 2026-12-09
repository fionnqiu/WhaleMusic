use crate::error::WhaleError;
use crate::logging::RedactingLogBuffer;
use crate::models::{
    AudioQuality, DownloadState, DownloadTask, PlayableSource, StreamCacheLimitMode, Track,
    WhaleEvent,
};
use crate::platforms::{canonical_platform_id, is_builtin_platform, PlatformRegistry};
use crate::resolver::PlayableResolver;
use crate::storage::Database;
use crate::tagger;
use chrono::Utc;
use futures::StreamExt;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue, RANGE};
use reqwest::StatusCode;
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::str::FromStr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::io::AsyncWriteExt;
use tokio::sync::{broadcast, watch, Semaphore};
use uuid::Uuid;
use whale_plugin_runtime::PluginRuntime;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TaskControl {
    Run,
    Pause,
    Cancel,
}

/// Maps the 4 download quality tiers onto a strict ascending rank so higher-quality
/// downloads can recognize and supersede older lower-quality local files.
fn quality_rank(quality: AudioQuality) -> u8 {
    match quality {
        AudioQuality::Low => 0,
        AudioQuality::Standard => 1,
        AudioQuality::High => 2,
        AudioQuality::Super => 3,
    }
}

/// Persistent concurrent audio downloader with HTTP Range resume, magic-byte
/// validation, and automatic `lofty` metadata/artwork/lyrics embedding.
#[derive(Clone)]
pub struct DownloadManager {
    db: Database,
    resolver: PlayableResolver,
    runtime: PluginRuntime,
    platforms: PlatformRegistry,
    logs: RedactingLogBuffer,
    event_tx: broadcast::Sender<WhaleEvent>,
    default_download_dir: PathBuf,
    controls: Arc<Mutex<HashMap<String, watch::Sender<TaskControl>>>>,
    semaphore: Arc<Semaphore>,
}

impl DownloadManager {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        db: Database,
        resolver: PlayableResolver,
        runtime: PluginRuntime,
        platforms: PlatformRegistry,
        logs: RedactingLogBuffer,
        event_tx: broadcast::Sender<WhaleEvent>,
        default_download_dir: PathBuf,
        max_concurrency: usize,
    ) -> Self {
        let concurrency = max_concurrency.clamp(1, 5);
        Self {
            db,
            resolver,
            runtime,
            platforms,
            logs,
            event_tx,
            default_download_dir,
            controls: Arc::new(Mutex::new(HashMap::new())),
            semaphore: Arc::new(Semaphore::new(concurrency)),
        }
    }

    pub async fn enqueue_downloads(
        &self,
        tracks: Vec<Track>,
        quality: AudioQuality,
        target_dir: Option<String>,
    ) -> Result<Vec<DownloadTask>, WhaleError> {
        let settings = self.db.get_settings()?;
        let base_dir = target_dir
            .filter(|d| !d.trim().is_empty())
            .or_else(|| {
                if settings.download_dir.trim().is_empty() {
                    None
                } else {
                    Some(settings.download_dir.clone())
                }
            })
            .map(PathBuf::from)
            .unwrap_or_else(|| self.default_download_dir.clone());

        std::fs::create_dir_all(&base_dir).map_err(|e| {
            WhaleError::StorageError(format!(
                "cannot create download dir {}: {e}",
                base_dir.display()
            ))
        })?;

        let mut tasks = Vec::new();
        for track in tracks {
            self.db.upsert_track(&track)?;
            if let Some(existing) = self.db.has_active_or_completed_download(&track.uid, quality)? {
                tasks.push(existing);
                continue;
            }

            let now = Utc::now().timestamp_millis();
            let id = Uuid::new_v4().to_string();
            let temp_name = format!(
                "{}_{}.whale.part",
                tagger::sanitize_filename(&track.title),
                &id[..8]
            );
            let temp_path = base_dir.join(temp_name).to_string_lossy().into_owned();

            let task = DownloadTask {
                id: id.clone(),
                track_uid: track.uid.clone(),
                title: track.title.clone(),
                artist: track.artist.clone(),
                album: track.album.clone(),
                duration_sec: track.duration_sec,
                artwork_url: track.artwork_url.clone(),
                quality,
                state: DownloadState::Pending,
                received_bytes: 0,
                total_bytes: None,
                temp_path,
                final_path: None,
                error_msg: None,
                created_at: now,
                updated_at: now,
            };
            self.db.insert_download_task(&task)?;
            self.spawn_worker(task.clone(), base_dir.clone());
            tasks.push(task);
        }
        Ok(tasks)
    }

    pub async fn pause_download(&self, task_id: &str) -> Result<(), WhaleError> {
        if let Some(tx) = self
            .controls
            .lock()
            .ok()
            .and_then(|g| g.get(task_id).cloned())
        {
            let _ = tx.send(TaskControl::Pause);
        }
        self.db
            .update_download_task_state(task_id, DownloadState::Paused, None, None)?;
        let _ = self.event_tx.send(WhaleEvent::DownloadStateChanged {
            task_id: task_id.to_string(),
            state: DownloadState::Paused,
            local_path: None,
            error: None,
        });
        Ok(())
    }

    pub async fn resume_download(&self, task_id: &str) -> Result<(), WhaleError> {
        let task = self
            .db
            .get_download_task(task_id)?
            .ok_or_else(|| WhaleError::StorageError(format!("download task not found: {task_id}")))?;
        if task.state == DownloadState::Completed {
            return Ok(());
        }
        let target_dir = Path::new(&task.temp_path)
            .parent()
            .map(PathBuf::from)
            .unwrap_or_else(|| self.default_download_dir.clone());

        self.db
            .update_download_task_state(task_id, DownloadState::Pending, None, None)?;
        self.spawn_worker(task, target_dir);
        Ok(())
    }

    pub async fn cancel_download(&self, task_id: &str) -> Result<(), WhaleError> {
        if let Some(tx) = self
            .controls
            .lock()
            .ok()
            .and_then(|g| g.get(task_id).cloned())
        {
            let _ = tx.send(TaskControl::Cancel);
        }
        if let Some(task) = self.db.get_download_task(task_id)? {
            let _ = std::fs::remove_file(&task.temp_path);
        }
        self.db
            .update_download_task_state(task_id, DownloadState::Cancelled, None, None)?;
        let _ = self.event_tx.send(WhaleEvent::DownloadStateChanged {
            task_id: task_id.to_string(),
            state: DownloadState::Cancelled,
            local_path: None,
            error: None,
        });
        Ok(())
    }

    /// 删除下载任务记录；若任务仍在运行则先取消并清理临时文件。
    /// 当 `delete_file` 为 true 时同步删除已完成音频文件、同目录 `.lrc` 歌词及本地曲库关联记录，
    /// 保留 `tracks` 元数据行以免收藏或歌单引用断链。
    pub async fn delete_download_task(
        &self,
        task_id: &str,
        delete_file: bool,
    ) -> Result<(), WhaleError> {
        if let Some(tx) = self
            .controls
            .lock()
            .ok()
            .and_then(|mut g| g.remove(task_id))
        {
            let _ = tx.send(TaskControl::Cancel);
        }
        if let Some(task) = self.db.get_download_task(task_id)? {
            if !task.temp_path.trim().is_empty() {
                let _ = std::fs::remove_file(&task.temp_path);
            }
            if delete_file {
                if let Some(final_str) = task.final_path.as_deref() {
                    if !final_str.trim().is_empty() {
                        let final_path = Path::new(final_str);
                        let _ = std::fs::remove_file(final_path);
                        let lrc_path = final_path.with_extension("lrc");
                        let _ = std::fs::remove_file(lrc_path);
                        let _ = self.db.delete_local_track_by_path(final_str);
                    }
                }
            }
        }
        self.db.delete_download_task(task_id)?;
        let _ = self.event_tx.send(WhaleEvent::DownloadStateChanged {
            task_id: task_id.to_string(),
            state: DownloadState::Cancelled,
            local_path: None,
            error: None,
        });
        Ok(())
    }

    pub fn recover_unfinished_tasks(&self) -> Result<(), WhaleError> {
        for task in self.db.list_download_tasks()? {
            if matches!(task.state, DownloadState::Pending | DownloadState::Downloading) {
                let target_dir = Path::new(&task.temp_path)
                    .parent()
                    .map(PathBuf::from)
                    .unwrap_or_else(|| self.default_download_dir.clone());
                self.spawn_worker(task, target_dir);
            }
        }
        Ok(())
    }

    fn spawn_worker(&self, task: DownloadTask, target_dir: PathBuf) {
        let (ctrl_tx, ctrl_rx) = watch::channel(TaskControl::Run);
        if let Ok(mut guard) = self.controls.lock() {
            guard.insert(task.id.clone(), ctrl_tx);
        }
        let mgr = self.clone();
        tokio::spawn(async move {
            let _ = mgr.run_download_task(task, target_dir, ctrl_rx).await;
        });
    }

    async fn run_download_task(
        &self,
        task: DownloadTask,
        target_dir: PathBuf,
        mut ctrl_rx: watch::Receiver<TaskControl>,
    ) -> Result<(), WhaleError> {
        let _permit = self
            .semaphore
            .acquire()
            .await
            .map_err(|_| WhaleError::StorageError("download semaphore closed".to_string()))?;

        if *ctrl_rx.borrow() != TaskControl::Run {
            return Ok(());
        }

        let track = self
            .db
            .get_track(&task.track_uid)?
            .ok_or_else(|| WhaleError::StorageError(format!("track not found: {}", task.track_uid)))?;

        self.db
            .update_download_task_state(&task.id, DownloadState::Downloading, None, None)?;
        let _ = self.event_tx.send(WhaleEvent::DownloadStateChanged {
            task_id: task.id.clone(),
            state: DownloadState::Downloading,
            local_path: None,
            error: None,
        });

        let settings = self.db.get_settings()?;
        // Resolve direct download URL (skipping local-first so downloads fetch from network).
        let playable = match self
            .resolver
            .resolve_playable(&track, task.quality, settings.fallback_policy, false)
            .await
        {
            Ok(p) => p,
            Err(err) => {
                self.fail_task(&task.id, &err.to_string(), None);
                return Err(err);
            }
        };

        let temp_path = PathBuf::from(&task.temp_path);
        if let Some(parent) = temp_path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }

        let mut last_err: Option<WhaleError> = None;
        for attempt in 0..3u32 {
            if attempt > 0 {
                let backoff_ms = 300u64 * (1u64 << (attempt - 1));
                tokio::time::sleep(Duration::from_millis(backoff_ms)).await;
            }
            if *ctrl_rx.borrow() != TaskControl::Run {
                return Ok(());
            }

            match self
                .stream_with_resume(&task.id, &playable.uri, &playable.headers, &temp_path, &mut ctrl_rx)
                .await
            {
                Ok(StreamOutcome::Completed) => {
                    last_err = None;
                    break;
                }
                Ok(StreamOutcome::Paused) | Ok(StreamOutcome::Cancelled) => {
                    return Ok(());
                }
                Err(e) => {
                    last_err = Some(e);
                }
            }
        }

        if let Some(err) = last_err {
            self.fail_task(&task.id, &err.to_string(), None);
            return Err(err);
        }

        // Validate audio magic bytes before promoting `.whale.part` to final audio file.
        let detected_fmt = match tagger::validate_audio_magic(&temp_path) {
            Ok(fmt) => fmt,
            Err(err) => {
                let _ = std::fs::remove_file(&temp_path);
                self.fail_task(&task.id, &err.to_string(), None);
                return Err(err);
            }
        };

        let final_path = tagger::resolve_target_audio_path(
            &target_dir,
            &settings.filename_template,
            &track,
            detected_fmt.extension(),
        );

        if let Err(e) = std::fs::rename(&temp_path, &final_path) {
            // Fallback copy+remove if across mountpoints.
            if let Err(copy_err) = std::fs::copy(&temp_path, &final_path) {
                let msg = format!("failed moving downloaded file: {e}; copy failed: {copy_err}");
                self.fail_task(&task.id, &msg, None);
                return Err(WhaleError::StorageError(msg));
            }
            let _ = std::fs::remove_file(&temp_path);
        }

        // Best-effort cover art + lyrics fetch and tag embedding (failure does not fail download).
        let artwork_bytes = self.fetch_artwork_bytes(track.artwork_url.as_deref()).await;
        let lyrics_text = self.fetch_raw_lyric(&track).await;

        if let Err(tag_err) = tagger::write_audio_tags(
            &final_path,
            &track,
            artwork_bytes.as_deref(),
            lyrics_text.as_deref(),
        ) {
            self.logs.push(
                &track.plugin_id,
                "warn",
                &format!("tag write warning for {}: {tag_err}", final_path.display()),
            );
        }

        if settings.write_sibling_lrc {
            if let Some(lrc) = lyrics_text.as_deref() {
                if !lrc.trim().is_empty() {
                    let lrc_path = final_path.with_extension("lrc");
                    let _ = std::fs::write(&lrc_path, lrc);
                }
            }
        }

        let mut final_path = final_path;
        let mut final_str = final_path.to_string_lossy().into_owned();
        self.db.update_download_task_state(
            &task.id,
            DownloadState::Completed,
            Some(&final_str),
            None,
        )?;

        // 高音质下载完成后视为版本升级：清理同一曲目已下载的低音质本地文件与任务记录，
        // 避免保留重复低音质副本；若旧文件占用了默认无编号文件名，则将新文件平滑回迁至标准文件名。
        if let Ok(completed_tasks) = self.db.list_completed_downloads_for_track(&task.track_uid) {
            let new_rank = quality_rank(task.quality);
            let new_lrc_path = final_path.with_extension("lrc");
            let mut removed_any_lower = false;

            for old in completed_tasks {
                if old.id == task.id || quality_rank(old.quality) >= new_rank {
                    continue;
                }
                if let Some(old_path_str) = old.final_path.as_deref() {
                    if old_path_str != final_str {
                        let old_path = Path::new(old_path_str);
                        let _ = std::fs::remove_file(old_path);
                        let old_lrc = old_path.with_extension("lrc");
                        if old_lrc != new_lrc_path {
                            let _ = std::fs::remove_file(&old_lrc);
                        }
                        let _ = self.db.delete_local_track_by_path(old_path_str);
                    }
                }
                let _ = self.db.delete_download_task(&old.id);
                removed_any_lower = true;
            }

            if removed_any_lower {
                let clean_path = tagger::resolve_target_audio_path(
                    &target_dir,
                    &settings.filename_template,
                    &track,
                    detected_fmt.extension(),
                );
                if clean_path != final_path && !clean_path.exists() {
                    if std::fs::rename(&final_path, &clean_path).is_ok() {
                        if settings.write_sibling_lrc && new_lrc_path.exists() {
                            let clean_lrc = clean_path.with_extension("lrc");
                            if clean_lrc != new_lrc_path {
                                let _ = std::fs::rename(&new_lrc_path, &clean_lrc);
                            }
                        }
                        final_path = clean_path;
                        final_str = final_path.to_string_lossy().into_owned();
                        let _ = self.db.update_download_task_state(
                            &task.id,
                            DownloadState::Completed,
                            Some(&final_str),
                            None,
                        );
                    }
                }
            }
        }

        let _ = self.event_tx.send(WhaleEvent::DownloadStateChanged {
            task_id: task.id,
            state: DownloadState::Completed,
            local_path: Some(final_str),
            error: None,
        });
        Ok(())
    }

    async fn stream_with_resume(
        &self,
        task_id: &str,
        uri: &str,
        headers: &HashMap<String, String>,
        temp_path: &Path,
        ctrl_rx: &mut watch::Receiver<TaskControl>,
    ) -> Result<StreamOutcome, WhaleError> {
        let existing_len = std::fs::metadata(temp_path).map(|m| m.len()).unwrap_or(0);
        let mut req_headers = HeaderMap::new();
        for (k, v) in headers {
            if let (Ok(name), Ok(val)) = (HeaderName::from_str(k), HeaderValue::from_str(v)) {
                req_headers.insert(name, val);
            }
        }
        if existing_len > 0 {
            if let Ok(val) = HeaderValue::from_str(&format!("bytes={existing_len}-")) {
                req_headers.insert(RANGE, val);
            }
        }

        let resp = self
            .runtime
            .http_client()
            .get(uri)
            .headers(req_headers)
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("download GET failed: {e}")))?;

        let status = resp.status();
        if !status.is_success() {
            return Err(WhaleError::NetworkError(format!(
                "download server returned HTTP {}",
                status.as_u16()
            )));
        }

        let (append_mode, mut received_bytes, total_bytes) = if existing_len > 0
            && status == StatusCode::PARTIAL_CONTENT
        {
            let remaining = resp.content_length();
            (true, existing_len, remaining.map(|r| existing_len + r))
        } else {
            // Server returned 200 OK instead of 206 Partial Content: restart from byte 0.
            (false, 0u64, resp.content_length())
        };

        let mut file = if append_mode {
            tokio::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(temp_path)
                .await
                .map_err(|e| WhaleError::StorageError(e.to_string()))?
        } else {
            tokio::fs::OpenOptions::new()
                .create(true)
                .write(true)
                .truncate(true)
                .open(temp_path)
                .await
                .map_err(|e| WhaleError::StorageError(e.to_string()))?
        };

        let mut stream = resp.bytes_stream();
        let mut last_emit = Instant::now();
        let mut bytes_since_emit = 0u64;

        loop {
            tokio::select! {
                _ = ctrl_rx.changed() => {
                    file.flush().await.ok();
                    match *ctrl_rx.borrow() {
                        TaskControl::Pause => return Ok(StreamOutcome::Paused),
                        TaskControl::Cancel => return Ok(StreamOutcome::Cancelled),
                        TaskControl::Run => {}
                    }
                }
                chunk_opt = stream.next() => {
                    let Some(chunk_res) = chunk_opt else {
                        break;
                    };
                    let chunk = chunk_res
                        .map_err(|e| WhaleError::NetworkError(format!("stream read error: {e}")))?;
                    file.write_all(&chunk)
                        .await
                        .map_err(|e| WhaleError::StorageError(format!("file write error: {e}")))?;
                    received_bytes += chunk.len() as u64;
                    bytes_since_emit += chunk.len() as u64;

                    let elapsed = last_emit.elapsed();
                    if elapsed >= Duration::from_millis(200) {
                        let speed_bps = ((bytes_since_emit as f64) / elapsed.as_secs_f64().max(0.001)) as u64;
                        let _ = self.db.update_download_task_progress(task_id, received_bytes, total_bytes);
                        let _ = self.event_tx.send(WhaleEvent::DownloadProgress {
                            task_id: task_id.to_string(),
                            received_bytes,
                            total_bytes,
                            speed_bps,
                        });
                        last_emit = Instant::now();
                        bytes_since_emit = 0;
                    }
                }
            }
        }

        file.flush()
            .await
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        let _ = self
            .db
            .update_download_task_progress(task_id, received_bytes, total_bytes.or(Some(received_bytes)));
        let _ = self.event_tx.send(WhaleEvent::DownloadProgress {
            task_id: task_id.to_string(),
            received_bytes,
            total_bytes: total_bytes.or(Some(received_bytes)),
            speed_bps: 0,
        });
        Ok(StreamOutcome::Completed)
    }

    async fn fetch_artwork_bytes(&self, artwork_url: Option<&str>) -> Option<Vec<u8>> {
        let url = artwork_url?.trim();
        if url.is_empty() || !url.starts_with("http") {
            return None;
        }
        let resp = self.runtime.http_client().get(url).send().await.ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let bytes = resp.bytes().await.ok()?;
        if bytes.is_empty() {
            None
        } else {
            Some(bytes.to_vec())
        }
    }

    async fn fetch_raw_lyric(&self, track: &Track) -> Option<String> {
        let platform_id = canonical_platform_id(&track.plugin_id);
        if !is_builtin_platform(platform_id) {
            return None;
        }
        let cookie = self
            .db
            .get_plugin(platform_id)
            .ok()
            .flatten()
            .and_then(|p| p.user_vars.get("cookie").cloned());
        let (raw_lrc, _) = self
            .platforms
            .get_lyric(platform_id, track, cookie.as_deref())
            .await
            .ok()?;
        raw_lrc
    }

    fn fail_task(&self, task_id: &str, msg: &str, local_path: Option<String>) {
        let _ = self
            .db
            .update_download_task_state(task_id, DownloadState::Failed, local_path.as_deref(), Some(msg));
        let _ = self.event_tx.send(WhaleEvent::DownloadStateChanged {
            task_id: task_id.to_string(),
            state: DownloadState::Failed,
            local_path,
            error: Some(msg.to_string()),
        });
    }
}

enum StreamOutcome {
    Completed,
    Paused,
    Cancelled,
}

/// Separate LRU cache manager for online preview streams, strictly isolated from user downloads.
///
/// Tracks played online are transparently cached under `stream_cache/` using deterministic
/// `<sha256_prefix>_<quality>.<ext>` filenames so subsequent plays work offline without network.
#[derive(Clone)]
pub struct StreamCacheManager {
    cache_dir: PathBuf,
    in_flight: Arc<Mutex<HashSet<String>>>,
}

impl StreamCacheManager {
    const MIN_VALID_CACHE_BYTES: u64 = 8 * 1024;

    pub fn new(cache_dir: PathBuf) -> Self {
        let _ = std::fs::create_dir_all(&cache_dir);
        Self {
            cache_dir,
            in_flight: Arc::new(Mutex::new(HashSet::new())),
        }
    }

    pub fn dir(&self) -> &Path {
        &self.cache_dir
    }

    fn track_hash(track_uid: &str) -> String {
        let mut hasher = Sha256::new();
        hasher.update(track_uid.as_bytes());
        let digest = hasher.finalize();
        hex::encode(&digest[..8])
    }

    fn is_completed_cache_file(path: &Path) -> bool {
        if !path.is_file() {
            return false;
        }
        let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
            return false;
        };
        if name.ends_with(".tmp") || name.starts_with('.') {
            return false;
        }
        path.metadata()
            .map(|m| m.len() >= Self::MIN_VALID_CACHE_BYTES)
            .unwrap_or(false)
    }

    fn parse_quality_from_filename(name: &str, hash_prefix: &str) -> Option<AudioQuality> {
        let rest = name.strip_prefix(hash_prefix)?.strip_prefix('_')?;
        let stem = rest.split('.').next()?;
        match stem {
            "super" => Some(AudioQuality::Super),
            "high" => Some(AudioQuality::High),
            "standard" => Some(AudioQuality::Standard),
            "low" => Some(AudioQuality::Low),
            _ => None,
        }
    }

    fn guess_audio_ext(url: &str, content_type: Option<&str>) -> &'static str {
        if let Some(ct) = content_type {
            let lower = ct.to_ascii_lowercase();
            if lower.contains("flac") {
                return "flac";
            }
            if lower.contains("mp4") || lower.contains("m4a") || lower.contains("aac") {
                return "m4a";
            }
            if lower.contains("ogg") {
                return "ogg";
            }
            if lower.contains("wav") {
                return "wav";
            }
            if lower.contains("mpeg") || lower.contains("mp3") {
                return "mp3";
            }
        }
        let path_part = url.split('?').next().unwrap_or(url).to_ascii_lowercase();
        for ext in ["flac", "m4a", "mp3", "ogg", "wav", "aac"] {
            if path_part.ends_with(&format!(".{ext}")) {
                return ext;
            }
        }
        "mp3"
    }

    /// Looks up a previously cached audio file for `track_uid`.
    /// Prefers cached copies at or above `preferred` quality, falling back to the
    /// highest available cached quality for offline playback.
    pub fn lookup(&self, track_uid: &str, preferred: AudioQuality) -> Option<(PathBuf, AudioQuality)> {
        let Ok(entries) = std::fs::read_dir(&self.cache_dir) else {
            return None;
        };
        let hash_prefix = Self::track_hash(track_uid);
        let mut matches: Vec<(PathBuf, AudioQuality)> = Vec::new();
        for entry in entries.flatten() {
            let path = entry.path();
            if !Self::is_completed_cache_file(&path) {
                continue;
            }
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if let Some(q) = Self::parse_quality_from_filename(name, &hash_prefix) {
                matches.push((path, q));
            }
        }
        if matches.is_empty() {
            return None;
        }
        // Prefer exact match, then lowest tier >= preferred, otherwise highest available tier.
        if let Some(exact) = matches.iter().find(|(_, q)| *q == preferred) {
            return Some(exact.clone());
        }
        let mut above: Vec<(PathBuf, AudioQuality)> = matches
            .iter()
            .filter(|(_, q)| q.rank() >= preferred.rank())
            .cloned()
            .collect();
        if !above.is_empty() {
            above.sort_by_key(|(_, q)| q.rank());
            return above.into_iter().next();
        }
        matches.sort_by(|a, b| b.1.rank().cmp(&a.1.rank()));
        matches.into_iter().next()
    }

    pub fn current_size_bytes(&self) -> u64 {
        let Ok(entries) = std::fs::read_dir(&self.cache_dir) else {
            return 0;
        };
        entries
            .flatten()
            .filter(|e| Self::is_completed_cache_file(&e.path()))
            .filter_map(|e| e.metadata().ok())
            .map(|m| m.len())
            .sum()
    }

    pub fn current_track_count(&self) -> usize {
        let Ok(entries) = std::fs::read_dir(&self.cache_dir) else {
            return 0;
        };
        entries
            .flatten()
            .filter(|e| Self::is_completed_cache_file(&e.path()))
            .count()
    }

    pub fn clear(&self) -> Result<(), WhaleError> {
        if self.cache_dir.exists() {
            for entry in std::fs::read_dir(&self.cache_dir)
                .map_err(|e| WhaleError::StorageError(e.to_string()))?
                .flatten()
            {
                if entry.path().is_file() {
                    let _ = std::fs::remove_file(entry.path());
                }
            }
        }
        Ok(())
    }

    pub fn enforce_lru_limit(&self, max_bytes: u64) -> Result<(), WhaleError> {
        self.enforce_limits(StreamCacheLimitMode::Bytes, max_bytes, usize::MAX)
    }

    /// Evicts least-recently-used cached streams according to either total bytes or track count.
    pub fn enforce_limits(
        &self,
        mode: StreamCacheLimitMode,
        max_bytes: u64,
        max_tracks: usize,
    ) -> Result<(), WhaleError> {
        if !self.cache_dir.exists() {
            return Ok(());
        }
        let mut files: Vec<(PathBuf, u64, std::time::SystemTime)> = Vec::new();
        let mut total = 0u64;
        for entry in std::fs::read_dir(&self.cache_dir)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?
            .flatten()
        {
            let path = entry.path();
            if !Self::is_completed_cache_file(&path) {
                continue;
            }
            if let Ok(meta) = entry.metadata() {
                let sz = meta.len();
                total += sz;
                let ts = meta
                    .accessed()
                    .or_else(|_| meta.modified())
                    .unwrap_or(std::time::UNIX_EPOCH);
                files.push((path, sz, ts));
            }
        }
        files.sort_by_key(|f| f.2);
        let mut count = files.len();
        for (path, sz, _) in files {
            let over_limit = match mode {
                StreamCacheLimitMode::Bytes => total > max_bytes,
                StreamCacheLimitMode::Count => count > max_tracks,
            };
            if !over_limit {
                break;
            }
            if std::fs::remove_file(path).is_ok() {
                total = total.saturating_sub(sz);
                count = count.saturating_sub(1);
            }
        }
        Ok(())
    }

    /// Silently downloads a remote playable stream into `stream_cache/` in the background so
    /// subsequent plays of `track_uid` succeed offline without network access.
    pub async fn cache_remote_source(
        &self,
        client: reqwest::Client,
        track_uid: String,
        source: PlayableSource,
        mode: StreamCacheLimitMode,
        max_bytes: u64,
        max_tracks: usize,
    ) {
        if source.is_local
            || !(source.uri.starts_with("http://") || source.uri.starts_with("https://"))
        {
            return;
        }
        // Respect explicit zero-cache configuration.
        match mode {
            StreamCacheLimitMode::Bytes if max_bytes == 0 => return,
            StreamCacheLimitMode::Count if max_tracks == 0 => return,
            _ => {}
        }
        let hash_prefix = Self::track_hash(&track_uid);
        let dedup_key = format!("{}_{}", hash_prefix, source.quality.as_str());
        if let Some((_, existing_q)) = self.lookup(&track_uid, source.quality) {
            if existing_q == source.quality {
                return;
            }
        }
        {
            let Ok(mut guard) = self.in_flight.lock() else {
                return;
            };
            if !guard.insert(dedup_key.clone()) {
                return;
            }
        }

        let _ = std::fs::create_dir_all(&self.cache_dir);
        let tmp_path = self.cache_dir.join(format!("{dedup_key}.tmp"));

        let cache_result: Result<(), ()> = async {
            let mut req = client.get(&source.uri).timeout(Duration::from_secs(90));
            for (k, v) in &source.headers {
                if let (Ok(hn), Ok(hv)) = (HeaderName::from_str(k), HeaderValue::from_str(v)) {
                    req = req.header(hn, hv);
                }
            }
            let resp = req.send().await.map_err(|_| ())?;
            if !resp.status().is_success() {
                return Err(());
            }
            let content_type = resp
                .headers()
                .get(reqwest::header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .map(str::to_string);
            let ext = Self::guess_audio_ext(&source.uri, content_type.as_deref());
            let final_path = self.cache_dir.join(format!("{dedup_key}.{ext}"));

            let mut file = tokio::fs::File::create(&tmp_path).await.map_err(|_| ())?;
            let mut stream = resp.bytes_stream();
            let mut written = 0u64;
            while let Some(chunk_res) = stream.next().await {
                let chunk = chunk_res.map_err(|_| ())?;
                written += chunk.len() as u64;
                if matches!(mode, StreamCacheLimitMode::Bytes) && written > max_bytes {
                    return Err(());
                }
                file.write_all(&chunk).await.map_err(|_| ())?;
            }
            file.flush().await.map_err(|_| ())?;
            drop(file);
            if written < Self::MIN_VALID_CACHE_BYTES {
                return Err(());
            }
            std::fs::rename(&tmp_path, &final_path).map_err(|_| ())?;
            let _ = self.enforce_limits(mode, max_bytes, max_tracks);
            Ok(())
        }
        .await;

        if cache_result.is_err() {
            let _ = std::fs::remove_file(&tmp_path);
        }
        if let Ok(mut guard) = self.in_flight.lock() {
            guard.remove(&dedup_key);
        }
    }
}
