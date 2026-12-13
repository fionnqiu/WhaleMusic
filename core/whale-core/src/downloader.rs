use crate::error::WhaleError;
use crate::logging::RedactingLogBuffer;
use crate::models::{
    AudioQuality, DownloadState, DownloadTask, PlayableSource, StreamCacheLimitMode, Track,
    WhaleEvent,
};
use crate::platforms::{canonical_platform_id, is_builtin_platform, PlatformRegistry};
use crate::resolver::{score_candidate, PlayableResolver, MATCH_SCORE_THRESHOLD};
use crate::storage::Database;
use crate::tagger;
use chrono::Utc;
use futures::StreamExt;
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::tag::Accessor;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue, RANGE};
use reqwest::header::{ACCEPT_ENCODING, CONTENT_RANGE, ETAG, IF_RANGE};
use reqwest::StatusCode;
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::str::FromStr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::io::AsyncWriteExt;
use tokio::sync::{broadcast, watch};
use uuid::Uuid;
use whale_plugin_runtime::PluginRuntime;

fn disk_error(error: std::io::Error) -> WhaleError {
    WhaleError::StorageError(error.to_string())
}

/// 文件已经移走也可完成清理；权限等错误必须保留可重试的记录。
pub(crate) fn remove_if_present(path: &Path) -> Result<(), WhaleError> {
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(WhaleError::StorageError(format!(
            "无法删除 {}：{e}",
            path.display()
        ))),
    }
}

// 同一把锁内判断名额和占用，降低上限只阻止新任务，不打断已经开始的下载。
#[derive(Clone)]
struct DownloadSlots {
    state: watch::Sender<(usize, usize)>,
}

impl DownloadSlots {
    fn new(limit: usize) -> Self {
        Self {
            state: watch::channel((limit.clamp(1, 5), 0)).0,
        }
    }

    async fn acquire(&self) -> Slot {
        let mut changes = self.state.subscribe();
        loop {
            if self.state.send_if_modified(|(limit, active)| {
                if *active >= *limit {
                    return false;
                }
                *active += 1;
                true
            }) {
                return Slot(self.clone());
            }
            changes.changed().await.expect("下载管理器持有发送端");
        }
    }
}

struct Slot(DownloadSlots);
impl Drop for Slot {
    fn drop(&mut self) {
        self.0.state.send_modify(|(_, active)| *active -= 1);
    }
}

/// 仅在同一资源、档位、强实体标签及总长度都有依据时允许续写。
#[derive(Clone)]
struct ResumeInfo {
    identity: String,
    final_url: String,
    etag: HeaderValue,
    total: u64,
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
    commands: Arc<tokio::sync::Mutex<()>>,
    controls: Arc<Mutex<HashMap<String, watch::Sender<bool>>>>,
    resume: Arc<Mutex<HashMap<String, ResumeInfo>>>,
    slots: DownloadSlots,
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
        Self {
            db,
            resolver,
            runtime,
            platforms,
            logs,
            event_tx,
            default_download_dir,
            controls: Arc::new(Mutex::new(HashMap::new())),
            commands: Arc::new(tokio::sync::Mutex::new(())),
            resume: Arc::new(Mutex::new(HashMap::new())),
            slots: DownloadSlots::new(max_concurrency),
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

        // 同批和并行提交共用去重边界，复用时返回原任务 ID。
        let _command = self.commands.lock().await;
        let mut tasks = Vec::new();
        for track in tracks {
            self.db.upsert_track(&track)?;
            if let Some(existing) = self
                .db
                .has_active_or_completed_download(&track.uid, quality)?
            {
                tasks.push(existing);
                continue;
            }

            let now = Utc::now().timestamp_millis();
            let id = Uuid::new_v4().to_string();
            let temp_name = format!(
                "{}_{}.whale.part",
                tagger::sanitize_filename(&track.title),
                &id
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

    pub(crate) fn set_concurrency(&self, limit: usize) {
        self.slots
            .state
            .send_modify(|(max, _)| *max = limit.clamp(1, 5));
    }

    // 停止信号与成品提交互斥，等待接收端退出后才允许复用或清理临时文件。
    async fn stop_worker(&self, id: &str) {
        let sender = self.controls.lock().unwrap().remove(id);
        if let Some(sender) = sender {
            sender.send_replace(true);
            sender.closed().await;
        }
    }

    fn change_state(&self, id: &str, state: DownloadState) -> Result<(), WhaleError> {
        self.db.update_download_task_state(id, state, None, None)?;
        let _ = self.event_tx.send(WhaleEvent::DownloadStateChanged {
            task_id: id.to_owned(),
            state,
            local_path: None,
            error: None,
        });
        Ok(())
    }

    pub async fn pause_download(&self, task_id: &str) -> Result<(), WhaleError> {
        let _command = self.commands.lock().await;
        self.stop_worker(task_id).await;
        if let Some(task) = self.db.get_download_task(task_id)? {
            if matches!(
                task.state,
                DownloadState::Pending | DownloadState::Downloading
            ) {
                let bytes = std::fs::metadata(&task.temp_path).map_or(0, |m| m.len());
                self.db
                    .update_download_task_progress(task_id, bytes, task.total_bytes)?;
                self.change_state(task_id, DownloadState::Paused)?;
            }
        }
        Ok(())
    }

    pub async fn resume_download(&self, task_id: &str) -> Result<(), WhaleError> {
        let _command = self.commands.lock().await;
        let task = self
            .db
            .get_download_task(task_id)?
            .ok_or_else(|| WhaleError::StorageError("找不到下载任务".into()))?;
        if !matches!(
            task.state,
            DownloadState::Paused | DownloadState::Failed | DownloadState::Cancelled
        ) {
            return Ok(());
        }
        if self
            .db
            .has_active_or_completed_download(&task.track_uid, task.quality)?
            .is_some_and(|other| other.id != task_id)
        {
            return Ok(());
        }
        let dir = Path::new(&task.temp_path)
            .parent()
            .map(PathBuf::from)
            .unwrap_or_else(|| self.default_download_dir.clone());
        self.change_state(task_id, DownloadState::Pending)?;
        self.spawn_worker(task, dir);
        Ok(())
    }

    pub async fn cancel_download(&self, task_id: &str) -> Result<(), WhaleError> {
        let _command = self.commands.lock().await;
        self.stop_worker(task_id).await;
        if let Some(task) = self.db.get_download_task(task_id)? {
            if task.final_path.is_some() || task.state == DownloadState::Cancelled {
                return Ok(());
            }
            self.resume.lock().unwrap().remove(task_id);
            if let Err(e) = remove_if_present(Path::new(&task.temp_path)) {
                self.fail_task(task_id, &e.to_string(), None);
                return Err(e);
            }
            self.db.update_download_task_progress(task_id, 0, None)?;
            self.change_state(task_id, DownloadState::Cancelled)?;
        }
        Ok(())
    }

    pub async fn delete_download_task(
        &self,
        task_id: &str,
        delete_file: bool,
    ) -> Result<(), WhaleError> {
        let _command = self.commands.lock().await;
        self.stop_worker(task_id).await;
        self.resume.lock().unwrap().remove(task_id);
        // 防止另一任务在删除索引前占用刚释放的同名路径。
        let _publish = self.controls.lock().unwrap();
        if let Some(task) = self.db.get_download_task(task_id)? {
            if let Err(e) = remove_if_present(Path::new(&task.temp_path)) {
                if task.final_path.is_none() {
                    self.fail_task(task_id, &e.to_string(), None);
                }
                return Err(e);
            }
            if delete_file {
                if let Some(path) = task.final_path.as_deref().filter(|p| !p.is_empty()) {
                    self.remove_audio(path)?;
                }
            }
            self.db.delete_download_task(task_id)?;
            let _ = self.event_tx.send(WhaleEvent::DownloadStateChanged {
                task_id: task_id.to_owned(),
                state: DownloadState::Cancelled,
                local_path: None,
                error: None,
            });
        }
        Ok(())
    }

    fn remove_audio(&self, path: &str) -> Result<(), WhaleError> {
        remove_if_present(Path::new(path))?;
        remove_if_present(&Path::new(path).with_extension("lrc"))?;
        self.db.delete_local_track_by_path(path)
    }

    pub fn recover_unfinished_tasks(&self) -> Result<(), WhaleError> {
        for task in self.db.list_download_tasks()? {
            if matches!(
                task.state,
                DownloadState::Pending | DownloadState::Downloading
            ) {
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
        let (sender, mut stop) = watch::channel(false);
        let mut controls = self.controls.lock().unwrap();
        if controls.contains_key(&task.id) {
            return;
        }
        controls.insert(task.id.clone(), sender);
        let mgr = self.clone();
        tokio::spawn(async move {
            // 排队、解析、退避、取封面和歌词均可被立即打断。
            let result = tokio::select! {
                biased;
                _ = stop.changed() => return,
                result = mgr.run_download_task(&task, &target_dir) => result,
            };
            let mut controls = mgr.controls.lock().unwrap();
            if controls.remove(&task.id).is_some() {
                mgr.resume.lock().unwrap().remove(&task.id);
                if let Err(e) = result {
                    if matches!(e, WhaleError::CorruptMedia(_)) {
                        let _ = remove_if_present(Path::new(&task.temp_path));
                    }
                    mgr.fail_task(&task.id, &e.to_string(), None);
                }
            }
        });
    }

    async fn run_download_task(
        &self,
        task: &DownloadTask,
        target_dir: &Path,
    ) -> Result<(), WhaleError> {
        let _slot = self.slots.acquire().await;
        let track = self
            .db
            .get_track(&task.track_uid)?
            .ok_or_else(|| WhaleError::StorageError("找不到曲目".into()))?;
        self.change_state(&task.id, DownloadState::Downloading)?;
        let settings = self.db.get_settings()?;
        let playable = self
            .resolver
            .resolve_playable(&track, task.quality, settings.fallback_policy, false)
            .await?;
        std::fs::create_dir_all(target_dir).map_err(disk_error)?;
        for attempt in 0..3 {
            match self.stream_with_resume(task, &playable).await {
                Ok(()) => break,
                Err(WhaleError::NetworkError(_)) if attempt < 2 => {
                    tokio::time::sleep(Duration::from_millis(300 << attempt)).await;
                }
                Err(e) => return Err(e),
            }
        }
        self.resume.lock().unwrap().remove(&task.id);
        let temp = Path::new(&task.temp_path);
        let format = tagger::validate_audio_magic(temp)?;
        let artwork = self.fetch_artwork_bytes(track.artwork_url.as_deref()).await;
        let lyrics = self.fetch_raw_lyric(&track).await;

        // lofty 依据扩展名识别格式。写标签期间文件仍属临时区，取消后只清理本次产物。
        let staged = temp.with_extension(format!("part.{}", format.extension()));
        std::fs::rename(temp, &staged).map_err(disk_error)?;
        let _cleanup = StagedFile(staged.clone());
        let media = inspect_audio(&staged, &track, playable.quality)?;
        tagger::write_audio_tags(&staged, &track, artwork.as_deref(), lyrics.as_deref())?;
        // 标签写入后再次解析，确保不会用损坏的成品替换可播放旧版。
        let tagged = inspect_audio(&staged, &track, media.quality)?;
        if (tagged.duration - media.duration).abs() > 1.0 || tagged.quality != media.quality {
            return Err(WhaleError::CorruptMedia("标签写入后音频校验失败".into()));
        }
        let controls = self.controls.lock().unwrap();
        if !controls.contains_key(&task.id) {
            return Ok(());
        }
        let old_tasks = self
            .db
            .list_completed_downloads_for_track(&task.track_uid)?;
        let final_path = tagger::resolve_target_audio_path(
            target_dir,
            &settings.filename_template,
            &track,
            format.extension(),
        );
        let final_str = final_path.to_string_lossy();
        // 同目录硬链接以排他方式发布，避免覆盖同名文件；数据库失败时仅回滚新文件。
        publish_file(&staged, &final_path)?;
        let lrc_path = final_path.with_extension("lrc");
        let mut wrote_lrc = false;
        let result = (|| {
            if let Some(text) = lyrics
                .as_deref()
                .filter(|text| settings.write_sibling_lrc && !text.trim().is_empty())
            {
                if !lrc_path.exists() {
                    let mut file = std::fs::File::create_new(&lrc_path).map_err(disk_error)?;
                    wrote_lrc = true;
                    file.write_all(text.as_bytes()).map_err(disk_error)?;
                }
            }
            self.db
                .complete_download(&task.id, media.quality, &final_str)
        })();
        if let Err(err) = result {
            remove_if_present(&final_path)?;
            if wrote_lrc {
                remove_if_present(&lrc_path)?;
            }
            return Err(err);
        }

        // 降档、跨源或版本存疑时保留旧副本。清理失败保留可重试的旧任务。
        let mut published = final_path.clone();
        if media.quality.rank() >= task.quality.rank() && !playable.fallback_used && media.matches {
            for old in old_tasks {
                let Some(path) = old.final_path.as_deref() else {
                    continue;
                };
                let old_path = Path::new(path);
                if old.quality.rank() >= media.quality.rank()
                    || old_path.parent() != Some(target_dir)
                    || old_path == final_path
                    || !media.can_replace(old_path, &track)
                {
                    continue;
                }
                let cleanup = (|| {
                    remove_if_present(old_path)?;
                    if old_path.with_extension("lrc") != lrc_path {
                        remove_if_present(&old_path.with_extension("lrc"))?;
                    }
                    self.db.delete_local_track_by_path(path)?;
                    self.db.delete_download_task(&old.id)
                })();
                if let Err(e) = cleanup {
                    self.logs
                        .push(&track.plugin_id, "warn", &format!("旧版清理失败：{e}"));
                    continue;
                }
                // 同格式升级恢复原文件名，数据库改名失败时仍可从编号路径播放。
                if published == final_path
                    && old_path.extension() == final_path.extension()
                    && std::fs::hard_link(&final_path, old_path).is_ok()
                {
                    if self
                        .db
                        .update_download_task_state(
                            &task.id,
                            DownloadState::Completed,
                            Some(path),
                            None,
                        )
                        .is_ok()
                    {
                        published = old_path.to_owned();
                        let _ = remove_if_present(&final_path);
                        if wrote_lrc {
                            let _ = std::fs::rename(&lrc_path, old_path.with_extension("lrc"));
                        }
                    } else {
                        let _ = remove_if_present(old_path);
                    }
                }
            }
        }
        let _ = self.event_tx.send(WhaleEvent::DownloadStateChanged {
            task_id: task.id.clone(),
            state: DownloadState::Completed,
            local_path: Some(published.to_string_lossy().into_owned()),
            error: None,
        });
        Ok(())
    }

    async fn stream_with_resume(
        &self,
        task: &DownloadTask,
        source: &PlayableSource,
    ) -> Result<(), WhaleError> {
        let temp = Path::new(&task.temp_path);
        let offset = std::fs::metadata(temp).map_or(0, |m| m.len());
        let mut headers = HeaderMap::new();
        for (k, v) in &source.headers {
            if let (Ok(name), Ok(val)) = (HeaderName::from_str(k), HeaderValue::from_str(v)) {
                headers.insert(name, val);
            }
        }
        headers.remove(RANGE);
        headers.remove(IF_RANGE);
        headers.insert(ACCEPT_ENCODING, HeaderValue::from_static("identity"));
        let identity = format!(
            "{:?}|{:?}|{}|{}",
            source.resolved_plugin_id,
            source.quality_id,
            source.quality.as_str(),
            source.uri
        );
        let prior = self
            .resume
            .lock()
            .unwrap()
            .get(&task.id)
            .cloned()
            .filter(|r| r.identity == identity && offset > 0 && offset < r.total);
        if let Some(info) = &prior {
            headers.insert(
                RANGE,
                HeaderValue::from_str(&format!("bytes={offset}-")).unwrap(),
            );
            headers.insert(IF_RANGE, info.etag.clone());
        }
        let resp = self
            .runtime
            .http_client()
            .get(&source.uri)
            .headers(headers)
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(e.to_string()))?;
        let etag = resp.headers().get(ETAG).cloned().filter(|h| {
            let bytes = h.as_bytes();
            bytes.len() >= 2 && bytes.starts_with(b"\"") && bytes.ends_with(b"\"")
        });
        let (mut received, total) = match resp.status() {
            StatusCode::OK if !resp.headers().contains_key(CONTENT_RANGE) => {
                (0, resp.content_length())
            }
            StatusCode::PARTIAL_CONTENT
                if prior.as_ref().is_some_and(|r| {
                    r.accepts(
                        resp.url().as_str(),
                        offset,
                        etag.as_ref(),
                        resp.headers().get(CONTENT_RANGE),
                        resp.content_length(),
                    )
                }) =>
            {
                (offset, prior.as_ref().map(|r| r.total))
            }
            status => {
                self.resume.lock().unwrap().remove(&task.id);
                return Err(WhaleError::NetworkError(format!(
                    "下载响应或分段范围无效：{status}"
                )));
            }
        };
        // 同步写入保证停止确认之后没有异步文件操作继续修改下一轮的断点。
        let mut file = std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .append(received > 0)
            .truncate(received == 0)
            .open(temp)
            .map_err(disk_error)?;
        {
            let mut resume = self.resume.lock().unwrap();
            resume.remove(&task.id);
            if let (Some(etag), Some(total)) = (etag, total) {
                resume.insert(
                    task.id.clone(),
                    ResumeInfo {
                        identity,
                        final_url: resp.url().to_string(),
                        etag,
                        total,
                    },
                );
            }
        }
        self.db
            .update_download_task_progress(&task.id, received, total)?;
        let mut stream = resp.bytes_stream();
        let mut last_emit = Instant::now();
        let mut previous = received;
        while let Some(chunk) = stream.next().await {
            let chunk = chunk.map_err(|e| WhaleError::NetworkError(e.to_string()))?;
            file.write_all(&chunk).map_err(disk_error)?;
            received += chunk.len() as u64;
            if last_emit.elapsed() >= Duration::from_millis(200) {
                let speed_bps =
                    ((received - previous) as f64 / last_emit.elapsed().as_secs_f64()) as u64;
                self.db
                    .update_download_task_progress(&task.id, received, total)?;
                let _ = self.event_tx.send(WhaleEvent::DownloadProgress {
                    task_id: task.id.clone(),
                    received_bytes: received,
                    total_bytes: total,
                    speed_bps,
                });
                previous = received;
                last_emit = Instant::now();
            }
        }
        if total.is_some_and(|n| n != received) {
            return Err(WhaleError::NetworkError("下载内容长度不完整".into()));
        }
        file.flush().map_err(disk_error)?;
        self.db
            .update_download_task_progress(&task.id, received, Some(received))?;
        let _ = self.event_tx.send(WhaleEvent::DownloadProgress {
            task_id: task.id.clone(),
            received_bytes: received,
            total_bytes: Some(received),
            speed_bps: 0,
        });
        Ok(())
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
        let _ = self.db.update_download_task_state(
            task_id,
            DownloadState::Failed,
            local_path.as_deref(),
            Some(msg),
        );
        let _ = self.event_tx.send(WhaleEvent::DownloadStateChanged {
            task_id: task_id.to_string(),
            state: DownloadState::Failed,
            local_path,
            error: Some(msg.to_string()),
        });
    }
}

impl ResumeInfo {
    fn accepts(
        &self,
        final_url: &str,
        offset: u64,
        etag: Option<&HeaderValue>,
        range: Option<&HeaderValue>,
        length: Option<u64>,
    ) -> bool {
        // 同一入口可能重定向到不同 CDN，强标签仅在同一资源内可比较。
        if self.final_url != final_url || offset == 0 || offset >= self.total {
            return false;
        }
        let expected = format!("bytes {offset}-{}/{}", self.total - 1, self.total);
        etag == Some(&self.etag)
            && range.is_some_and(|v| v == expected.as_str())
            && length.map_or(true, |n| n == self.total - offset)
    }
}

// 移动存储可能不支持硬链接，退回排他创建并复制，失败时保留已有版本。
fn publish_file(source: &Path, target: &Path) -> Result<(), WhaleError> {
    if std::fs::hard_link(source, target).is_ok() {
        return Ok(());
    }
    let mut input = std::fs::File::open(source).map_err(disk_error)?;
    let mut output = std::fs::File::create_new(target).map_err(disk_error)?;
    if let Err(e) = std::io::copy(&mut input, &mut output).and_then(|_| output.sync_all()) {
        drop(output);
        remove_if_present(target)?;
        return Err(disk_error(e));
    }
    Ok(())
}

struct StagedFile(PathBuf);
impl Drop for StagedFile {
    fn drop(&mut self) {
        let _ = remove_if_present(&self.0);
    }
}

struct MediaCheck {
    quality: AudioQuality,
    duration: f64,
    matches: bool,
    bitrate: Option<u32>,
}

impl MediaCheck {
    fn can_replace(&self, path: &Path, track: &Track) -> bool {
        // 旧文件可能已被用户替换；仅自动清理本应用写入过相同曲目信息的版本。
        let Ok(old) = lofty::read_from_path(path) else {
            return false;
        };
        let Some(tag) = old.primary_tag() else {
            return false;
        };
        let duration = old.properties().duration().as_secs_f64();
        if duration < 1.0 || self.duration < 1.0 {
            // 极短文件的时长与码率估算误差过大，不能据此删除已有副本。
            return false;
        }
        // 旧库中保存的可能是申请档位，需要再核对实际容器和码率。
        if tagger::validate_audio_magic(path).ok() != Some(tagger::DetectedAudioFormat::Mp3) {
            return false;
        }
        if self.quality != AudioQuality::Super
            && !matches!(
                (old.properties().audio_bitrate(), self.bitrate),
                (Some(before), Some(after)) if before > 0 && after > before
            )
        {
            return false;
        }
        tag.title().as_deref() == Some(track.title.as_str())
            && tag.artist().as_deref() == Some(track.artist.as_str())
            && (duration - self.duration).abs() <= 3.0
    }
}

fn inspect_audio(
    path: &Path,
    track: &Track,
    mut quality: AudioQuality,
) -> Result<MediaCheck, WhaleError> {
    let audio = lofty::read_from_path(path).map_err(|e| WhaleError::CorruptMedia(e.to_string()))?;
    let duration = audio.properties().duration().as_secs_f64();
    let mut matches = track.duration_sec.is_some_and(|t| t.is_finite() && t > 0.0);
    // 即使文件头可识别，只有几个音频帧的截断文件也必须接受时长核对。
    if let Some(expected) = track.duration_sec.filter(|_| matches) {
        if (expected - duration).abs() > (expected * 0.02).clamp(2.0, 5.0) {
            return Err(WhaleError::CorruptMedia(
                "音频时长与曲目不符，可能是试听片段".into(),
            ));
        }
    }
    if duration >= 1.0 {
        let format = tagger::validate_audio_magic(path)?;
        if !matches!(
            format,
            tagger::DetectedAudioFormat::Mp3 | tagger::DetectedAudioFormat::Flac
        ) {
            // 容器不能证明编码为无损，保留旧文件。
            matches = false;
        }
        if format == tagger::DetectedAudioFormat::Mp3 {
            let cap = crate::resolver::mp3_quality(audio.properties().audio_bitrate());
            if quality.rank() > cap.rank() {
                quality = cap;
            }
        }
    }
    if let Some(tag) = audio.primary_tag().or_else(|| audio.first_tag()) {
        if !matches_track_tags(track, tag) {
            return Err(WhaleError::CorruptMedia("文件中的歌名、歌手或演唱版本与目标曲目不符".into()));
        }
        for (actual, expected) in [(tag.title(), &track.title), (tag.artist(), &track.artist)] {
            if let Some(value) = actual.filter(|v| !v.trim().is_empty()) {
                matches &= value.trim().to_lowercase() == expected.trim().to_lowercase();
            }
        }
    }
    Ok(MediaCheck {
        quality,
        duration,
        matches,
        bitrate: audio.properties().audio_bitrate(),
    })
}

/// 仅采纳文件中实际提供的字段。无标签时仍由播放器在时长就绪后复核。
fn matches_track_tags(track: &Track, tag: &lofty::tag::Tag) -> bool {
    let Some(title) = tag.title().filter(|s| !s.trim().is_empty()) else {
        return true;
    };
    let mut tagged = track.clone();
    tagged.title = title.into_owned();
    if let Some(artist) = tag.artist().filter(|s| !s.trim().is_empty()) {
        tagged.artist = artist.into_owned();
    }
    score_candidate(track, &tagged) >= MATCH_SCORE_THRESHOLD
        || (track.artist.trim().is_empty() && tagged.title.trim() == track.title.trim())
}

/// 临时文件和升级前的旧缓存都可能有合法音频头却包含别的录音。
/// 元数据解析器无法识别的容器保留给原生播放器校验，避免误清离线副本。
fn cache_matches_track(path: &Path, track: &Track) -> bool {
    let Some(audio) = lofty::probe::Probe::open(path).ok()
        .and_then(|probe| probe.guess_file_type().ok())
        .and_then(|probe| probe.read().ok()) else {
        return true;
    };
    let duration = audio.properties().duration().as_secs_f64();
    if let Some(expected) = track.duration_sec {
        if !crate::source_score::evaluate_duration_match(expected, duration).is_valid_match() {
            return false;
        }
    }
    audio.primary_tag().or_else(|| audio.first_tag())
        .is_none_or(|tag| matches_track_tags(track, tag))
}

/// Separate LRU cache manager for online preview streams, strictly isolated from user downloads.
///
/// Tracks played online are transparently cached under `stream_cache/` using deterministic
/// `<sha256_prefix>_<quality>.<ext>` filenames so subsequent plays work offline without network.
#[derive(Clone)]
pub struct StreamCacheManager {
    cache_dir: PathBuf,
    in_flight: Arc<Mutex<HashSet<String>>>,
    /// 单调递增代次：切歌触发新解析时自增，使上一首尚未完成的静默流缓存自动中止，避免大体积 FLAC 下载挤占新歌首帧带宽。
    cancel_gen: watch::Sender<u64>,
}

impl StreamCacheManager {
    const MIN_VALID_CACHE_BYTES: u64 = 8 * 1024;

    pub fn new(cache_dir: PathBuf) -> Self {
        let _ = std::fs::create_dir_all(&cache_dir);
        Self {
            cache_dir,
            in_flight: Arc::new(Mutex::new(HashSet::new())),
            cancel_gen: watch::channel(0).0,
        }
    }

    /// 中止此前所有进行中的后台静默流缓存下载并返回新的任务代次号。
    pub fn cancel_in_flight_downloads(&self) -> u64 {
        let mut generation = 0;
        self.cancel_gen.send_modify(|value| {
            *value += 1;
            generation = *value;
        });
        generation
    }

    pub fn current_generation(&self) -> u64 {
        *self.cancel_gen.borrow()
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

    /// Looks up a previously cached audio file for `track_uid`.
    /// Prefers cached copies at or above `preferred` quality, falling back to the
    /// highest available cached quality for offline playback.
    pub fn lookup(
        &self,
        track_uid: &str,
        preferred: AudioQuality,
    ) -> Option<(PathBuf, AudioQuality)> {
        self.lookup_with_cap(track_uid, preferred, None)
    }

    /// 按音质上限检索本地流缓存，并在读取时顺带执行音频魔数校验：
    /// - 若发现损坏或伪装成音频的 HTML/JSON 缓存文件，立即现场删除防止再次毒害播放；
    /// - 指定 `max_allowed` 后严格过滤高于上限的缓存（例如默认「高品质」绝不越级命中「无损」缓存）。
    pub fn lookup_with_cap(
        &self,
        track_uid: &str,
        preferred: AudioQuality,
        max_allowed: Option<AudioQuality>,
    ) -> Option<(PathBuf, AudioQuality)> {
        self.lookup_matching(track_uid, preferred, max_allowed, None)
    }

    /// 老版本缓存缺少候选版本信息，检查命中的文件时顺带核对实际标签。
    pub(crate) fn lookup_matching(
        &self,
        track_uid: &str,
        preferred: AudioQuality,
        max_allowed: Option<AudioQuality>,
        expected: Option<&Track>,
    ) -> Option<(PathBuf, AudioQuality)> {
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
                // 校验音频文件头魔数，损坏文件直接现场清理，杜绝坏缓存持续导致无法播放
                if tagger::validate_audio_magic(&path).is_err()
                    || expected.is_some_and(|track| !cache_matches_track(&path, track))
                {
                    let _ = std::fs::remove_file(&path);
                    continue;
                }
                if let Some(cap) = max_allowed {
                    if q.rank() > cap.rank() {
                        continue;
                    }
                }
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

    /// 清除指定曲目的全部流缓存文件（当播放器上报本地缓存播放失败时触发自愈）。
    pub fn invalidate_track(&self, track_uid: &str) -> usize {
        let _guard = self.in_flight.lock().unwrap();
        self.cancel_in_flight_downloads();
        let Ok(entries) = std::fs::read_dir(&self.cache_dir) else {
            return 0;
        };
        let hash_prefix = Self::track_hash(track_uid);
        let prefix = format!("{hash_prefix}_");
        let mut removed = 0usize;
        for entry in entries.flatten() {
            let path = entry.path();
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if name.starts_with(&prefix) && std::fs::remove_file(&path).is_ok() {
                removed += 1;
            }
        }
        removed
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

    // 同一曲目的多档文件共享哈希前缀；旧式未知文件名按单独条目处理。
    fn cache_key(path: &Path) -> String {
        let name = path.file_name().unwrap_or_default().to_string_lossy();
        if let Some((hash, _)) = name.split_once('_') {
            if Self::parse_quality_from_filename(&name, hash).is_some() {
                return hash.to_owned();
            }
        }
        name.into_owned()
    }

    pub fn current_track_count(&self) -> usize {
        let Ok(entries) = std::fs::read_dir(&self.cache_dir) else {
            return 0;
        };
        entries
            .flatten()
            .filter(|entry| Self::is_completed_cache_file(&entry.path()))
            .map(|entry| Self::cache_key(&entry.path()))
            .collect::<HashSet<_>>()
            .len()
    }

    pub fn clear(&self) -> Result<(), WhaleError> {
        // 与最终改名共用锁，清空前已经排队但尚未发起的请求也同时失效。
        let _guard = self.in_flight.lock().unwrap();
        self.cancel_in_flight_downloads();
        if self.cache_dir.try_exists().map_err(disk_error)? {
            for entry in std::fs::read_dir(&self.cache_dir).map_err(disk_error)? {
                let entry = entry.map_err(disk_error)?;
                if !entry.file_type().map_err(disk_error)?.is_dir() {
                    remove_if_present(&entry.path())?;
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
        let _guard = self.in_flight.lock().unwrap();
        self.trim_cache(mode, max_bytes, max_tracks)
    }

    fn trim_cache(
        &self,
        mode: StreamCacheLimitMode,
        max_bytes: u64,
        max_tracks: usize,
    ) -> Result<(), WhaleError> {
        if !self.cache_dir.try_exists().map_err(disk_error)? {
            return Ok(());
        }
        let mut groups = HashMap::new();
        let mut total = 0u64;
        for entry in std::fs::read_dir(&self.cache_dir).map_err(disk_error)? {
            let entry = entry.map_err(disk_error)?;
            let path = entry.path();
            if !Self::is_completed_cache_file(&path) {
                continue;
            }
            let meta = entry.metadata().map_err(disk_error)?;
            let timestamp = meta
                .accessed()
                .or_else(|_| meta.modified())
                .unwrap_or(std::time::UNIX_EPOCH);
            // 按曲裁剪取所有音质中最近一次访问；按容量裁剪仍逐个文件释放。
            let key = match mode {
                StreamCacheLimitMode::Count => Self::cache_key(&path),
                StreamCacheLimitMode::Bytes => path.to_string_lossy().into_owned(),
            };
            let group = groups.entry(key).or_insert((timestamp, Vec::new()));
            group.0 = group.0.max(timestamp);
            group.1.push((path, meta.len()));
            total += meta.len();
        }
        let mut groups: Vec<_> = groups.into_values().collect();
        groups.sort_by_key(|g| g.0);
        let mut count = groups.len();
        for (_, files) in groups {
            let over_limit = match mode {
                StreamCacheLimitMode::Bytes => total > max_bytes,
                StreamCacheLimitMode::Count => count > max_tracks,
            };
            if !over_limit {
                break;
            }
            for (path, size) in files {
                remove_if_present(&path)?;
                total = total.saturating_sub(size);
            }
            count -= 1;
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
        let gen = self.current_generation();
        self.cache_remote_source_with_gen(
            client, track_uid, source, mode, max_bytes, max_tracks, gen,
        )
        .await;
    }

    /// 带任务代次校验的后台静默流缓存：
    /// - 若切歌导致 `cancel_gen` 变更，立即中止下载并清理 `.tmp`，释放网络带宽给新歌首帧缓冲；
    /// - 写入完成后强制通过 `tagger::validate_audio_magic` 校验音频头并按真实容器扩展名落盘，杜绝缓存坏文件。
    #[allow(clippy::too_many_arguments)]
    pub async fn cache_remote_source_with_gen(
        &self,
        client: reqwest::Client,
        track_uid: String,
        source: PlayableSource,
        mode: StreamCacheLimitMode,
        max_bytes: u64,
        max_tracks: usize,
        expected_gen: u64,
    ) {
        self.cache_stream(client, &track_uid, None, source, mode, max_bytes, max_tracks, expected_gen).await;
    }

    /// 播放路径额外提供原曲元数据；保留只持有 UID 的旧调用入口。
    #[allow(clippy::too_many_arguments)]
    pub(crate) async fn cache_stream(
        &self,
        client: reqwest::Client,
        track_uid: &str,
        expected: Option<&Track>,
        source: PlayableSource,
        mode: StreamCacheLimitMode,
        max_bytes: u64,
        max_tracks: usize,
        expected_gen: u64,
    ) {
        if source.is_local
            || !(source.uri.starts_with("http://") || source.uri.starts_with("https://"))
        {
            return;
        }
        let mut generation = self.cancel_gen.subscribe();
        if self.current_generation() != expected_gen {
            return;
        }
        // Respect explicit zero-cache configuration.
        match mode {
            StreamCacheLimitMode::Bytes if max_bytes == 0 => return,
            StreamCacheLimitMode::Count if max_tracks == 0 => return,
            _ => {}
        }
        let hash_prefix = Self::track_hash(track_uid);
        let dedup_key = format!("{}_{}", hash_prefix, source.quality.as_str());
        if let Some((_, existing_q)) = self.lookup_matching(track_uid, source.quality, None, expected) {
            if existing_q == source.quality {
                return;
            }
        }
        let job_key = format!("{dedup_key}.{expected_gen}");
        {
            let Ok(mut guard) = self.in_flight.lock() else {
                return;
            };
            if !guard.insert(job_key.clone()) {
                return;
            }
        }

        let _ = std::fs::create_dir_all(&self.cache_dir);
        let tmp_path = self.cache_dir.join(format!("{job_key}.tmp"));

        let download = async {
            let mut req = client.get(&source.uri).timeout(Duration::from_secs(90));
            for (k, v) in &source.headers {
                if let (Ok(hn), Ok(hv)) = (HeaderName::from_str(k), HeaderValue::from_str(v)) {
                    req = req.header(hn, hv);
                }
            }
            let resp = req.send().await.map_err(|_| ())?;
            if !resp.status().is_success() || self.current_generation() != expected_gen {
                return Err(());
            }
            let content_type = resp
                .headers()
                .get(reqwest::header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .map(str::to_string);
            // 提前拦截 HTML/JSON 等非音频响应，避免下载后再丢弃
            if let Some(ref ct) = content_type {
                let lower = ct.to_ascii_lowercase();
                if lower.starts_with("text/")
                    || lower.contains("application/json")
                    || lower.contains("application/xml")
                {
                    return Err(());
                }
            }
            let expected_len = resp.content_length();

            let mut file = {
                let _guard = self.in_flight.lock().unwrap();
                if self.current_generation() != expected_gen {
                    return Err(());
                }
                let file = std::fs::File::create(&tmp_path).map_err(|_| ())?;
                tokio::fs::File::from_std(file)
            };
            let mut stream = resp.bytes_stream();
            let mut written = 0u64;
            while let Some(chunk_res) = stream.next().await {
                if self.current_generation() != expected_gen {
                    return Err(());
                }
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
            // 若服务端明确给出了 Content-Length 且实际写入少于 98%，说明连接被中途掐断，拒绝落盘半截文件
            if let Some(total) = expected_len {
                if total > Self::MIN_VALID_CACHE_BYTES && written * 100 < total * 98 {
                    return Err(());
                }
            }
            // 必须通过真实音频魔数头校验，并以真实音频容器扩展名落盘
            let detected = tagger::validate_audio_magic(&tmp_path).map_err(|_| ())?;
            if expected.is_some_and(|track| !cache_matches_track(&tmp_path, track)) {
                return Err(());
            }
            let ext = detected.extension();
            let final_path = self.cache_dir.join(format!("{dedup_key}.{ext}"));
            let _guard = self.in_flight.lock().unwrap();
            if self.current_generation() != expected_gen {
                return Err(());
            }
            std::fs::rename(&tmp_path, &final_path).map_err(|_| ())?;
            let _ = self.trim_cache(mode, max_bytes, max_tracks);
            Ok(())
        };
        let cache_result = tokio::select! {
            biased;
            _ = generation.changed() => Err(()),
            result = download => result,
        };

        if cache_result.is_err() {
            let _ = std::fs::remove_file(&tmp_path);
        }
        if let Ok(mut guard) = self.in_flight.lock() {
            guard.remove(&job_key);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn previous_cache_with_conflicting_tags_or_clip_is_bypassed() {
        let dir = tempfile::tempdir().unwrap();
        let cache = StreamCacheManager::new(dir.path().to_owned());
        let track = Track {
            uid: "wy:old".into(), plugin_id: "wy".into(), raw_id: "old".into(),
            title: "原曲".into(), artist: "同一歌手".into(), album: None,
            duration_sec: Some(10.0), artwork_url: None, extra_json: "{}".into(),
        };
        let file = dir.path().join(format!("{}_low.mp3", StreamCacheManager::track_hash(&track.uid)));
        // 同歌手、同长度、同档位，仅文件中的录音版本不同。
        let mut frame = vec![0u8; 417];
        frame[..4].copy_from_slice(&[0xff, 0xfb, 0x90, 0]);
        std::fs::write(&file, frame.repeat(383)).unwrap();
        let mut alternate = track.clone();
        alternate.title = "原曲（伴奏）".into();
        tagger::write_audio_tags(&file, &alternate, None, None).unwrap();
        assert!(cache.lookup_matching(&track.uid, AudioQuality::Low, None, Some(&alternate)).is_some());
        assert!(cache.lookup_matching(&track.uid, AudioQuality::Low, None, Some(&track)).is_none());
        assert!(!file.exists());
        std::fs::write(&file, frame.repeat(383)).unwrap();
        let full = Track { duration_sec: Some(272.0), ..track };
        assert!(cache.lookup_matching(&full.uid, AudioQuality::Low, None, Some(&full)).is_none());
        assert!(!file.exists());
    }

    #[test]
    fn resume_requires_same_resource_validator_range_and_length() {
        let info = ResumeInfo {
            identity: "wy:1".into(),
            final_url: "https://example.org/audio".into(),
            etag: HeaderValue::from_static("\"first\""),
            total: 200,
        };
        let range = HeaderValue::from_static("bytes 50-199/200");
        let check = |url: &str, tag: &HeaderValue, range: &HeaderValue, len| {
            info.accepts(url, 50, Some(tag), Some(range), Some(len))
        };
        assert!(check(&info.final_url, &info.etag, &range, 150));
        assert!(!check("https://example.org/other", &info.etag, &range, 150));
        assert!(!check(
            &info.final_url,
            &HeaderValue::from_static("\"other\""),
            &range,
            150
        ));
        assert!(!check(
            &info.final_url,
            &info.etag,
            &HeaderValue::from_static("bytes 51-199/200"),
            150
        ));
        assert!(!check(&info.final_url, &info.etag, &range, 149));
        assert!(!info.accepts(&info.final_url, 50, None, Some(&range), Some(150)));
    }

    #[tokio::test]
    async fn shrinking_limit_drains_active_slots_before_admitting_waiters() {
        let slots = DownloadSlots::new(2);
        let first = slots.acquire().await;
        let second = slots.acquire().await;
        slots.state.send_modify(|(limit, _)| *limit = 1);
        drop(first);
        let waiting = slots.acquire();
        tokio::pin!(waiting);
        assert!(futures::poll!(&mut waiting).is_pending());
        drop(second);
        assert!(futures::poll!(&mut waiting).is_ready());
    }
}
