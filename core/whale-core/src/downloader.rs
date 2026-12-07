use crate::error::WhaleError;
use crate::logging::RedactingLogBuffer;
use crate::models::{AudioQuality, DownloadState, DownloadTask, Track, WhaleEvent};
use crate::resolver::{build_plugin_music_item, PlayableResolver};
use crate::storage::Database;
use crate::tagger;
use chrono::Utc;
use futures::StreamExt;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue, RANGE};
use reqwest::StatusCode;
use std::collections::HashMap;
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

/// Persistent concurrent audio downloader with HTTP Range resume, magic-byte
/// validation, and automatic `lofty` metadata/artwork/lyrics embedding.
#[derive(Clone)]
pub struct DownloadManager {
    db: Database,
    resolver: PlayableResolver,
    runtime: PluginRuntime,
    logs: RedactingLogBuffer,
    event_tx: broadcast::Sender<WhaleEvent>,
    default_download_dir: PathBuf,
    controls: Arc<Mutex<HashMap<String, watch::Sender<TaskControl>>>>,
    semaphore: Arc<Semaphore>,
}

impl DownloadManager {
    pub fn new(
        db: Database,
        resolver: PlayableResolver,
        runtime: PluginRuntime,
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

        let final_str = final_path.to_string_lossy().into_owned();
        self.db.update_download_task_state(
            &task.id,
            DownloadState::Completed,
            Some(&final_str),
            None,
        )?;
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
        let plugin = self.db.get_plugin(&track.plugin_id).ok()??;
        let item = build_plugin_music_item(track);
        let val = self
            .runtime
            .invoke_method(&plugin.code, &plugin.user_vars, "getLyric", vec![item])
            .await
            .ok()?;
        val.get("rawLrc")
            .and_then(|v| v.as_str())
            .map(String::from)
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
#[derive(Clone)]
pub struct StreamCacheManager {
    cache_dir: PathBuf,
}

impl StreamCacheManager {
    pub fn new(cache_dir: PathBuf) -> Self {
        let _ = std::fs::create_dir_all(&cache_dir);
        Self { cache_dir }
    }

    pub fn dir(&self) -> &Path {
        &self.cache_dir
    }

    pub fn current_size_bytes(&self) -> u64 {
        let Ok(entries) = std::fs::read_dir(&self.cache_dir) else {
            return 0;
        };
        entries
            .flatten()
            .filter_map(|e| e.metadata().ok())
            .filter(|m| m.is_file())
            .map(|m| m.len())
            .sum()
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
        if !self.cache_dir.exists() {
            return Ok(());
        }
        let mut files: Vec<(PathBuf, u64, std::time::SystemTime)> = Vec::new();
        let mut total = 0u64;
        for entry in std::fs::read_dir(&self.cache_dir)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?
            .flatten()
        {
            if let Ok(meta) = entry.metadata() {
                if meta.is_file() {
                    let sz = meta.len();
                    total += sz;
                    let ts = meta
                        .accessed()
                        .or_else(|_| meta.modified())
                        .unwrap_or(std::time::UNIX_EPOCH);
                    files.push((entry.path(), sz, ts));
                }
            }
        }
        if total <= max_bytes {
            return Ok(());
        }
        files.sort_by_key(|f| f.2);
        for (path, sz, _) in files {
            if total <= max_bytes {
                break;
            }
            if std::fs::remove_file(path).is_ok() {
                total = total.saturating_sub(sz);
            }
        }
        Ok(())
    }
}
