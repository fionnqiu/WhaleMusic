use std::fs;
use std::path::Path;
use std::time::Duration;
use tempfile::TempDir;
use whale_core::downloader::StreamCacheManager;
use whale_core::models::{PlayableSource, StreamCacheLimitMode};
use whale_core::{AudioQuality, DownloadState, EngineConfig, Track, WhaleEngine};
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

// 禁用外部音源，所有下载走本地模拟服务。
fn engine(root: &Path) -> WhaleEngine {
    let mut config = EngineConfig::with_data_dir(root);
    config.preflight_remote_urls = false;
    config.register_builtins = false;
    config.register_builtin_lx_sources = false;
    WhaleEngine::new(config).unwrap()
}

#[tokio::test]
async fn scan_keeps_siblings_ids_and_inaccessible_entries() {
    let temp = TempDir::new().unwrap();
    let root = temp.path();
    let music = root.join("M%_usic");
    let sibling = root.join("M%_usicBackup");
    let wildcard = root.join("MyMusic");
    let player = engine(root);
    for dir in [&music, &sibling, &wildcard] {
        fs::create_dir(dir).unwrap();
        fs::write(dir.join("track.mp3"), b"ID3").unwrap();
        player.scan_local_directory(dir.to_str().unwrap()).unwrap();
    }
    let before = player.list_local_tracks().unwrap();
    let after = player
        .scan_local_directory(music.to_str().unwrap())
        .unwrap();
    assert_eq!(after.len(), 3);
    for track in &before {
        assert!(after
            .iter()
            .any(|other| other.id == track.id && other.file_path == track.file_path));
    }
    // 文件暂时全部离线时，只可清理本次成功遍历的目录。
    for dir in [&music, &sibling, &wildcard] {
        fs::remove_file(dir.join("track.mp3")).unwrap();
    }
    #[cfg(unix)]
    {
        std::os::unix::fs::symlink(&music, music.join("loop")).unwrap();
        assert!(player
            .scan_local_directory(music.to_str().unwrap())
            .is_err());
        assert_eq!(player.list_local_tracks().unwrap().len(), 3);
        fs::remove_file(music.join("loop")).unwrap();
    }
    assert_eq!(
        player
            .scan_local_directory(music.to_str().unwrap())
            .unwrap()
            .len(),
        2
    );
    let blocked = sibling.join("track.mp3");
    fs::create_dir(&blocked).unwrap();
    assert!(player
        .remove_local_track(blocked.to_str().unwrap(), true)
        .is_err());
    drop(player);
    let reopened = engine(root).list_local_tracks().unwrap();
    assert_eq!(reopened.len(), 2);
    assert!(reopened
        .iter()
        .all(|t| before.iter().any(|old| old.id == t.id)));
}

#[tokio::test]
async fn count_lru_groups_tiers_and_clear_rejects_delayed_writes() {
    let temp = TempDir::new().unwrap();
    let cache = StreamCacheManager::new(temp.path().to_owned());
    for name in ["a_low.mp3", "a_high.mp3", "b_low.mp3", "b_super.flac"] {
        fs::write(temp.path().join(name), vec![1; 8192]).unwrap();
    }
    assert_eq!(cache.current_track_count(), 2);
    cache
        .enforce_limits(StreamCacheLimitMode::Count, 0, 1)
        .unwrap();
    assert_eq!(cache.current_track_count(), 1);
    assert_eq!(cache.current_size_bytes(), 16384);
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_bytes(b"fLaC".repeat(4096))
                .set_delay(Duration::from_millis(300)),
        )
        .mount(&server)
        .await;
    let source = PlayableSource {
        uri: server.uri(),
        is_local: false,
        headers: Default::default(),
        quality: AudioQuality::Super,
        quality_id: None,
        quality_label: None,
        mime_hint: None,
        resolved_plugin_id: None,
        fallback_used: false,
        expires_at_ms: None,
    };
    let generation = cache.current_generation();
    let write = || {
        cache.cache_remote_source_with_gen(
            reqwest::Client::new(),
            "wy:one".into(),
            source.clone(),
            StreamCacheLimitMode::Count,
            0,
            1,
            generation,
        )
    };
    // 一次已经发出，另一次模拟播放器延迟调度。
    tokio::join!(write(), async {
        wait_until(|| async { !server.received_requests().await.unwrap().is_empty() }).await;
        cache.clear().unwrap();
    });
    write().await;
    assert_eq!(server.received_requests().await.unwrap().len(), 1);
    assert_eq!(fs::read_dir(temp.path()).unwrap().count(), 0);
}

async fn wait_until<F: std::future::Future<Output = bool>>(check: impl Fn() -> F) {
    tokio::time::timeout(Duration::from_secs(5), async {
        while !check().await {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
}

// 128 kbps MPEG 帧构成约 10 秒音频，可直接检验时长与实际码率。
fn mp3() -> Vec<u8> {
    let mut frame = vec![0; 417];
    frame[..4].copy_from_slice(&[0xff, 0xfb, 0x90, 0]);
    frame.repeat(383)
}

async fn setup(root: &Path) -> (WhaleEngine, MockServer, Track) {
    let player = engine(root);
    let server = MockServer::start().await;
    Mock::given(path("/audio"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(mp3()))
        .mount(&server)
        .await;
    let track = install_source(&player, &server.uri()).await;
    (player, server, track)
}

async fn install_source(player: &WhaleEngine, base: &str) -> Track {
    let script = format!(
        r#"/**
 * @name RegressionLX
 * @version 1.0.0
 * @author Test
 */
const {{ EVENT_NAMES, on, send }} = globalThis.lx;
on(EVENT_NAMES.request, async () => "{}/audio");
send(EVENT_NAMES.inited, {{ sources: {{ wy: {{ name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k", "flac"] }} }} }});
"#,
        base
    );
    player
        .install_plugin_from_code(&script, None)
        .await
        .unwrap();
    Track {
        uid: "wy:reg".into(),
        plugin_id: "wy".into(),
        raw_id: "reg".into(),
        title: "测试".into(),
        artist: "歌手".into(),
        duration_sec: Some(10.0),
        album: None,
        artwork_url: None,
        extra_json: "{}".into(),
    }
}

#[tokio::test]
async fn changed_entity_on_resume_forces_clean_full_get() {
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
    use tokio::net::TcpListener;
    let temp = TempDir::new().unwrap();
    let player = engine(temp.path());
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let track = install_source(
        &player,
        &format!("http://{}", listener.local_addr().unwrap()),
    )
    .await;
    let server = tokio::spawn(async move {
        let audio = mp3();
        let size = audio.len();
        for request in 0..3 {
            let (socket, _) = listener.accept().await.unwrap();
            let mut socket = BufReader::new(socket);
            let mut headers = String::new();
            while !headers.ends_with("\r\n\r\n") {
                assert_ne!(socket.read_line(&mut headers).await.unwrap(), 0);
            }
            let headers = headers.to_lowercase();
            // 首次只发前缀并保持连接，第二次故意返回不同实体的 206。
            let response = match request {
                0 => format!("200 OK\r\nContent-Length: {size}\r\nETag: \"a\""),
                1 => {
                    assert!(headers.contains("range: bytes=1024-"));
                    assert!(headers.contains("if-range: \"a\""));
                    format!("206 Partial Content\r\nETag: \"b\"\r\nContent-Length: {}\r\nContent-Range: bytes 1024-{}/{size}", size - 1024, size - 1)
                }
                _ => {
                    assert!(!headers.contains("range:"));
                    format!("200 OK\r\nContent-Length: {size}\r\nETag: \"b\"")
                }
            };
            socket
                .get_mut()
                .write_all(format!("HTTP/1.1 {response}\r\nConnection: close\r\n\r\n").as_bytes())
                .await
                .unwrap();
            match request {
                0 => {
                    socket.get_mut().write_all(&[0; 1024]).await.unwrap();
                    let mut end = String::new();
                    let _ = socket.read_line(&mut end).await;
                }
                1 => {
                    let _ = socket.get_mut().write_all(&audio[1024..]).await;
                }
                _ => socket.get_mut().write_all(&audio).await.unwrap(),
            }
        }
    });
    let task = player
        .enqueue_download(vec![track], AudioQuality::Low, None)
        .await
        .unwrap()
        .remove(0);
    wait_until(|| async { fs::metadata(&task.temp_path).is_ok_and(|m| m.len() == 1024) }).await;
    player.pause_download(&task.id).await.unwrap();
    player.resume_download(&task.id).await.unwrap();
    tokio::time::timeout(Duration::from_secs(4), server)
        .await
        .unwrap()
        .unwrap();
    wait_until(|| async { player.list_downloads().unwrap()[0].state == DownloadState::Completed })
        .await;
}

#[tokio::test]
async fn downgrade_preserves_previous_file_and_missing_file_allows_retry() {
    let temp = TempDir::new().unwrap();
    let (player, _server, mut track) = setup(temp.path()).await;
    let state = |id: &str| {
        player
            .list_downloads()
            .unwrap()
            .into_iter()
            .find(|t| t.id == id)
            .unwrap()
    };
    let enqueue = |track, quality| player.enqueue_download(vec![track], quality, None);
    let old = enqueue(track.clone(), AudioQuality::Low)
        .await
        .unwrap()
        .remove(0);
    wait_until(|| async { state(&old.id).state == DownloadState::Completed }).await;
    let path = state(&old.id).final_path.unwrap();
    let bytes = fs::read(&path).unwrap();
    let new = enqueue(track.clone(), AudioQuality::Super)
        .await
        .unwrap()
        .remove(0);
    wait_until(|| async { state(&new.id).state == DownloadState::Completed }).await;
    assert_eq!(state(&new.id).quality, AudioQuality::Low);
    assert_eq!(fs::read(&path).unwrap(), bytes);
    player.delete_download_task(&new.id, true).await.unwrap();
    fs::remove_file(&path).unwrap();
    fs::create_dir(&path).unwrap();
    assert!(player.delete_download_task(&old.id, true).await.is_err());
    assert_eq!(state(&old.id).state, DownloadState::Failed);
    fs::remove_dir(&path).unwrap();
    // 原路径被新任务复用后，旧任务不能再删除新文件。
    let replacement = enqueue(track.clone(), AudioQuality::Low)
        .await
        .unwrap()
        .remove(0);
    wait_until(|| async { state(&replacement.id).state == DownloadState::Completed }).await;
    assert_eq!(state(&old.id).state, DownloadState::Failed);
    player.delete_download_task(&old.id, true).await.unwrap();
    assert_eq!(fs::read(&path).unwrap(), bytes);
    track.duration_sec = Some(200.0);
    let retry = enqueue(track, AudioQuality::High).await.unwrap().remove(0);
    assert_ne!(old.id, retry.id);
    wait_until(|| async { state(&retry.id).state == DownloadState::Failed }).await;
    assert!(state(&retry.id).error_msg.unwrap().contains("时长"));
    assert_eq!(fs::read(&path).unwrap(), bytes);
}

#[tokio::test]
async fn verified_bitrate_upgrade_keeps_one_playable_copy() {
    let temp = TempDir::new().unwrap();
    let (player, server, track) = setup(temp.path()).await;
    let completed = |id: &str| {
        player
            .list_downloads()
            .unwrap()
            .into_iter()
            .find(|task| task.id == id && task.state == DownloadState::Completed)
    };
    let low = player
        .enqueue_download(vec![track.clone()], AudioQuality::Low, None)
        .await
        .unwrap()
        .remove(0);
    wait_until(|| async { completed(&low.id).is_some() }).await;
    let original = completed(&low.id).unwrap().final_path.unwrap();

    // 使用相同时长的 320 kbps 帧验证真实升级，避免只靠请求档位判断。
    server.reset().await;
    let mut frame = vec![0; 1044];
    frame[..4].copy_from_slice(&[0xff, 0xfb, 0xe0, 0]);
    Mock::given(path("/audio"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(frame.repeat(383)))
        .mount(&server)
        .await;
    let high = player
        .enqueue_download(vec![track], AudioQuality::High, None)
        .await
        .unwrap()
        .remove(0);
    wait_until(|| async { completed(&high.id).is_some() }).await;
    let upgraded = completed(&high.id).unwrap();
    assert_eq!(upgraded.quality, AudioQuality::High);
    assert_eq!(upgraded.final_path.as_deref(), Some(original.as_str()));
    assert!(fs::metadata(original).unwrap().len() > 390_000);
    assert_eq!(player.list_downloads().unwrap().len(), 1);
}

#[tokio::test]
async fn cancel_during_artwork_and_resize_while_queued() {
    let temp = TempDir::new().unwrap();
    let (player, server, mut track) = setup(temp.path()).await;
    Mock::given(path("/art"))
        .respond_with(ResponseTemplate::new(200).set_delay(Duration::from_secs(10)))
        .mount(&server)
        .await;
    track.artwork_url = Some(format!("{}/art", server.uri()));
    let mut second = track.clone();
    second.raw_id = "other".into();
    second.uid = "wy:other".into();
    let mut settings = player.get_settings().unwrap();
    settings.max_concurrent_downloads = 1;
    player.save_settings(&settings).unwrap();
    let tasks = player
        .enqueue_download(vec![track, second], AudioQuality::Low, None)
        .await
        .unwrap();
    let art_count = || async {
        server
            .received_requests()
            .await
            .unwrap()
            .iter()
            .filter(|r| r.url.path() == "/art")
            .count()
    };
    wait_until(|| async { art_count().await == 1 }).await;
    assert_eq!(
        player
            .list_downloads()
            .unwrap()
            .iter()
            .filter(|t| t.state == DownloadState::Pending)
            .count(),
        1
    );
    settings.max_concurrent_downloads = 2;
    player.save_settings(&settings).unwrap();
    wait_until(|| async { art_count().await == 2 }).await;
    let id = &tasks[0].id;
    player.pause_download(id).await.unwrap();
    player.resume_download(id).await.unwrap();
    player.resume_download(id).await.unwrap();
    wait_until(|| async { art_count().await == 3 }).await;
    for task in tasks {
        player.cancel_download(&task.id).await.unwrap();
    }
    assert!(player
        .list_downloads()
        .unwrap()
        .iter()
        .all(|t| t.state == DownloadState::Cancelled));
    assert_eq!(
        fs::read_dir(temp.path().join("downloads")).unwrap().count(),
        0
    );
}
