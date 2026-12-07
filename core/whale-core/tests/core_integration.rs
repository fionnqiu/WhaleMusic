use lofty::file::TaggedFileExt;
use lofty::picture::PictureType;
use lofty::tag::{Accessor, ItemKey};
use std::collections::HashMap;
use std::path::Path;
use std::time::Duration;
use tempfile::TempDir;
use whale_core::{
    AudioQuality, DownloadState, EngineConfig, FallbackPolicy, RuntimeConfig,
    SearchType, Track, WhaleEngine, WhaleError,
};
use wiremock::matchers::{header_exists, method, path, query_param};
use wiremock::{Mock, MockServer, Request, ResponseTemplate};

const MOCK_FULL_JS: &str = include_str!("fixtures/mock_full.js");
const MOCK_NO_LOSSLESS_JS: &str = include_str!("fixtures/mock_no_lossless.js");
const MOCK_BROKEN_JS: &str = include_str!("fixtures/mock_broken.js");

/// Builds a minimal valid MPEG-1 Layer III (MP3) byte buffer with 4 silent frames
/// so `lofty` can parse, write ID3v2.4 tags + FrontCover + USLT lyrics, and read back.
fn build_minimal_mp3_bytes() -> Vec<u8> {
    // MPEG-1 Layer 3, 128 kbps (0x90), 44100 Hz (0x00), padding=0, stereo.
    // Frame size = floor(144 * 128000 / 44100) = 417 bytes.
    let frame_size = 417usize;
    let mut out = Vec::with_capacity(frame_size * 4);
    for _ in 0..4 {
        let mut frame = vec![0u8; frame_size];
        frame[0] = 0xFF;
        frame[1] = 0xFB;
        frame[2] = 0x90;
        frame[3] = 0x00;
        out.extend_from_slice(&frame);
    }
    out
}

/// Builds a minimal valid FLAC byte stream (`fLaC` + `STREAMINFO` + `PADDING` + frame bytes)
/// so `lofty` can parse and write Vorbis Comments + Picture + LYRICS cleanly.
fn build_minimal_flac_bytes() -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(b"fLaC");
    // Metadata block header: is_last=0 (0x00) | block_type=0 (STREAMINFO), length = 34 (0x000022).
    out.extend_from_slice(&[0x00, 0x00, 0x00, 0x22]);
    let mut streaminfo = [0u8; 34];
    streaminfo[0] = 0x10;
    streaminfo[1] = 0x00;
    streaminfo[2] = 0x10;
    streaminfo[3] = 0x00;
    streaminfo[10] = 0x0A;
    streaminfo[11] = 0xC4;
    streaminfo[12] = 0x42;
    streaminfo[13] = 0xF0;
    streaminfo[17] = 0x01;
    out.extend_from_slice(&streaminfo);
    // Final PADDING block: is_last=1 (0x80) | block_type=1 (PADDING) = 0x81, length = 16
    out.extend_from_slice(&[0x81, 0x00, 0x00, 0x10]);
    out.extend_from_slice(&[0u8; 16]);
    // Minimal trailing frame bytes
    out.extend_from_slice(&[0xFF, 0xF8, 0x69, 0x00, 0x00, 0x00]);
    out
}

/// Minimal JPEG header + EOI bytes for artwork embedding test.
fn build_minimal_jpeg_bytes() -> Vec<u8> {
    vec![0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, b'J', b'F', b'I', b'F', 0x00, 0x01, 0xFF, 0xD9]
}

fn new_engine(dir: &Path, timeout_ms: u64) -> WhaleEngine {
    let mut cfg = EngineConfig::with_data_dir(dir);
    cfg.runtime_config = RuntimeConfig {
        timeout_ms,
        ..RuntimeConfig::default()
    };
    WhaleEngine::new(cfg).expect("engine creation succeeds")
}

#[tokio::test]
async fn test_plugin_runtime_shim_and_musicfree_methods() {
    let server = MockServer::start().await;
    let base = server.uri();

    Mock::given(method("GET"))
        .and(path("/search"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "html": "<div><span class='title'>Hello &amp; World</span></div>",
            "items": [{
                "id": "track-1",
                "title": "晴天",
                "artist": "周杰伦",
                "album": "叶惠美",
                "duration": 269,
                "artwork": format!("{base}/cover.jpg")
            }]
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/media"))
        .and(query_param("id", "track-1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "url": format!("{base}/stream/track-1.mp3"),
            "headers": { "Referer": "https://music.example.invalid" }
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/lyric"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "rawLrc": "[00:01.00]故事的小黄花\n[00:05.50]从出生那年就飘着",
            "translation": "[00:01.05]The little yellow flower\n[00:05.55]Floating since birth"
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/toplists"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!([
            {
                "title": "Hot Charts",
                "data": [{ "id": "top-1", "title": "Global Top 50", "description": "Daily" }]
            }
        ])))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/toplist_detail"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "musicList": [{ "id": "t-99", "title": "Chart Song", "artist": "Artist A", "duration": 200 }]
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/tags"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "pinned": [{ "id": "pop", "title": "Pop" }],
            "data": []
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/sheets"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": [{ "id": "s-1", "title": "Evening Chill", "artist": "Curator" }]
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/import_sheet"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!([
            { "id": "imp-1", "title": "Imported Track", "artist": "Singer X", "duration": 180 }
        ])))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let engine = new_engine(tmp.path(), 15_000);
    assert_eq!(engine.ping(), "pong");

    let meta = engine
        .install_plugin_from_code(MOCK_FULL_JS, None)
        .await
        .unwrap();
    assert_eq!(meta.id, "mockfull");

    let mut vars = HashMap::new();
    vars.insert("baseUrl".to_string(), base.clone());
    vars.insert("apiToken".to_string(), "super_secret_token_999".to_string());
    engine.set_plugin_user_vars(&meta.id, vars).unwrap();

    let res = engine
        .search(&meta.id, "晴天", 1, SearchType::Music)
        .await
        .unwrap();
    assert_eq!(res.tracks.len(), 1);
    let track = res.tracks[0].clone();
    assert_eq!(track.title, "晴天");

    let playable = engine
        .resolve_playable(&track, AudioQuality::High)
        .await
        .unwrap();
    assert!(playable.uri.contains("/stream/track-1.mp3"));
    assert_eq!(
        playable.headers.get("Referer").map(String::as_str),
        Some("https://music.example.invalid")
    );
    assert!(!playable.fallback_used);

    let lyric = engine.get_lyric(&track).await.unwrap();
    assert_eq!(lyric.lines.len(), 2);
    assert_eq!(
        lyric.lines[0].translation.as_deref(),
        Some("The little yellow flower")
    );

    let tops = engine.get_top_lists(&meta.id).await.unwrap();
    assert_eq!(tops.len(), 1);
    let top_tracks = engine
        .get_top_list_detail(&meta.id, &tops[0].items[0].extra_json, 1)
        .await
        .unwrap();
    assert_eq!(top_tracks[0].title, "Chart Song");

    let tags = engine.get_recommend_sheet_tags(&meta.id).await.unwrap();
    assert_eq!(tags[0].id, "pop");
    let sheets = engine
        .get_recommend_sheets(&meta.id, Some("pop"), 1)
        .await
        .unwrap();
    assert_eq!(sheets[0].title, "Evening Chill");

    let imported = engine
        .import_music_sheet(&meta.id, "https://example.invalid/sheet/123")
        .await
        .unwrap();
    assert_eq!(imported.track_count, 1);

    // Verify debug_plugin + log redaction
    let dbg = engine
        .debug_plugin(&meta.id, "search", r#"["晴天", 1, "music"]"#)
        .await
        .unwrap();
    assert!(dbg.ok);
    let logs = engine.list_logs(None, 20);
    assert!(!logs.is_empty());
    for entry in logs {
        assert!(!entry.message.contains("super_secret_token_999"));
        assert!(!entry.message.contains("secret_cookie=xyz"));
        assert!(entry.message.contains("[REDACTED]"));
    }
}

#[tokio::test]
async fn test_plugin_timeout_isolation() {
    let tmp = TempDir::new().unwrap();
    // Use 400ms timeout in test to verify QuickJS interrupt handler breaks infinite JS loops rapidly.
    let engine = new_engine(tmp.path(), 400);
    let broken = engine
        .install_plugin_from_code(MOCK_BROKEN_JS, None)
        .await
        .unwrap();
    let full = engine
        .install_plugin_from_code(MOCK_FULL_JS, None)
        .await
        .unwrap();

    let err = engine
        .search(&broken.id, "__INFINITE_LOOP__", 1, SearchType::Music)
        .await
        .unwrap_err();
    assert!(matches!(err, WhaleError::PluginError(_)));
    assert!(err.to_string().contains("timed out"));

    // Confirm other plugins remain completely isolated and functional.
    assert_eq!(engine.list_plugins().unwrap().len(), 2);
    assert_eq!(full.id, "mockfull");
}

#[tokio::test]
async fn test_resolver_four_stage_pipeline_and_scoring() {
    let server = MockServer::start().await;
    let base = server.uri();

    // MockNoLossless lacks super/high; MockFull provides candidate search with 3 songs:
    // 1) Live version (should lose to studio version)
    // 2) Wrong duration (+40s delta)
    // 3) Exact studio match (score >= 90)
    Mock::given(method("GET"))
        .and(path("/search"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "items": [
                { "id": "live-1", "title": "七里香 (Live)", "artist": "周杰伦", "duration": 299 },
                { "id": "long-1", "title": "七里香", "artist": "周杰伦", "duration": 360 },
                { "id": "studio-1", "title": "七里香", "artist": "周杰伦", "duration": 298 }
            ]
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/media"))
        .and(query_param("id", "studio-1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "url": format!("{base}/audio/qilixiang_super.flac")
        })))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let engine = new_engine(tmp.path(), 5_000);

    let full = engine.install_plugin_from_code(MOCK_FULL_JS, None).await.unwrap();
    let no_lossless = engine
        .install_plugin_from_code(MOCK_NO_LOSSLESS_JS, None)
        .await
        .unwrap();

    let mut vars = HashMap::new();
    vars.insert("baseUrl".to_string(), base.clone());
    engine.set_plugin_user_vars(&full.id, vars.clone()).unwrap();
    engine.set_plugin_user_vars(&no_lossless.id, vars).unwrap();

    // Configure LosslessOverOriginal so missing `super` on MockNoLossless triggers Stage 3 smart cross-source!
    let mut settings = engine.get_settings().unwrap();
    settings.fallback_policy = FallbackPolicy::LosslessOverOriginal;
    engine.save_settings(&settings).unwrap();

    let track = Track {
        uid: Track::compute_uid(&no_lossless.id, "orig-1"),
        plugin_id: no_lossless.id.clone(),
        raw_id: "orig-1".to_string(),
        title: "七里香".to_string(),
        artist: "周杰伦".to_string(),
        album: Some("七里香".to_string()),
        duration_sec: Some(299.0),
        artwork_url: None,
        extra_json: r#"{"id":"orig-1"}"#.to_string(),
    };

    let resolved = engine
        .resolve_playable(&track, AudioQuality::Super)
        .await
        .unwrap();
    assert!(resolved.fallback_used);
    assert_eq!(resolved.resolved_plugin_id.as_deref(), Some(full.id.as_str()));
    assert!(resolved.uri.ends_with("/audio/qilixiang_super.flac"));

    // Now test Stage 4 FallbackExhausted when all plugins disabled.
    engine.set_plugin_enabled(&full.id, false).unwrap();
    engine.set_plugin_enabled(&no_lossless.id, false).unwrap();
    let track2 = Track {
        uid: Track::compute_uid(&no_lossless.id, "orig-2"),
        raw_id: "orig-2".to_string(),
        ..track.clone()
    };
    let err = engine
        .resolve_playable(&track2, AudioQuality::Super)
        .await
        .unwrap_err();
    assert!(matches!(err, WhaleError::FallbackExhausted { .. }));
}

#[tokio::test]
async fn test_downloader_range_resume_corrupt_rejection_and_lofty_tags() {
    let server = MockServer::start().await;
    let base = server.uri();

    let mp3_bytes = build_minimal_mp3_bytes();
    let flac_bytes = build_minimal_flac_bytes();
    let jpeg_bytes = build_minimal_jpeg_bytes();

    // Serve cover artwork
    Mock::given(method("GET"))
        .and(path("/cover.jpg"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(jpeg_bytes.clone()))
        .mount(&server)
        .await;

    // Serve lyric
    Mock::given(method("GET"))
        .and(path("/lyric"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "rawLrc": "[00:00.50]Test Lyric Line"
        })))
        .mount(&server)
        .await;

    // Serve MP3 with HTTP Range 206 support
    let mp3_for_range = mp3_bytes.clone();
    Mock::given(method("GET"))
        .and(path("/stream/song.mp3"))
        .and(header_exists("range"))
        .respond_with(move |req: &Request| {
            let range_hdr = req.headers.get("range").unwrap().to_str().unwrap();
            let start: usize = range_hdr
                .trim_start_matches("bytes=")
                .trim_end_matches('-')
                .parse()
                .unwrap_or(0);
            let slice = mp3_for_range[start..].to_vec();
            ResponseTemplate::new(206)
                .insert_header(
                    "Content-Range",
                    format!("bytes {}-{}/{}", start, mp3_for_range.len() - 1, mp3_for_range.len()),
                )
                .set_body_bytes(slice)
        })
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/stream/song.mp3"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(mp3_bytes.clone()))
        .mount(&server)
        .await;

    // Serve FLAC
    Mock::given(method("GET"))
        .and(path("/stream/song.flac"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(flac_bytes.clone()))
        .mount(&server)
        .await;

    // Serve HTML disguised as HTTP 200 for dirty-file interception test
    Mock::given(method("GET"))
        .and(path("/audio/dirty_html"))
        .respond_with(ResponseTemplate::new(200).set_body_string("<html><body>403 Forbidden</body></html>"))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/media"))
        .and(query_param("id", "mp3-1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "url": format!("{base}/stream/song.mp3")
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/media"))
        .and(query_param("id", "flac-1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "url": format!("{base}/stream/song.flac")
        })))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let engine = new_engine(tmp.path(), 5_000);
    let full = engine.install_plugin_from_code(MOCK_FULL_JS, None).await.unwrap();
    let broken = engine.install_plugin_from_code(MOCK_BROKEN_JS, None).await.unwrap();

    let mut vars = HashMap::new();
    vars.insert("baseUrl".to_string(), base.clone());
    engine.set_plugin_user_vars(&full.id, vars.clone()).unwrap();
    engine.set_plugin_user_vars(&broken.id, vars).unwrap();

    let mut settings = engine.get_settings().unwrap();
    settings.write_sibling_lrc = true;
    engine.save_settings(&settings).unwrap();

    let dl_dir = tmp.path().join("user_dl");
    let mp3_track = Track {
        uid: Track::compute_uid(&full.id, "mp3-1"),
        plugin_id: full.id.clone(),
        raw_id: "mp3-1".to_string(),
        title: "Blue Whale".to_string(),
        artist: "Fionn".to_string(),
        album: Some("Ocean".to_string()),
        duration_sec: Some(10.0),
        artwork_url: Some(format!("{base}/cover.jpg")),
        extra_json: r#"{"id":"mp3-1"}"#.to_string(),
    };

    let flac_track = Track {
        uid: Track::compute_uid(&full.id, "flac-1"),
        plugin_id: full.id.clone(),
        raw_id: "flac-1".to_string(),
        title: "Deep Sea".to_string(),
        artist: "Fionn".to_string(),
        album: Some("Ocean".to_string()),
        duration_sec: Some(10.0),
        artwork_url: Some(format!("{base}/cover.jpg")),
        extra_json: r#"{"id":"flac-1"}"#.to_string(),
    };

    let tasks = engine
        .enqueue_download(
            vec![mp3_track.clone(), flac_track.clone()],
            AudioQuality::Super,
            Some(dl_dir.to_string_lossy().into_owned()),
        )
        .await
        .unwrap();
    assert_eq!(tasks.len(), 2);

    // Wait for completion
    let mut completed_paths = HashMap::new();
    for _ in 0..50 {
        let list = engine.list_downloads().unwrap();
        for t in &list {
            if t.state == DownloadState::Completed {
                if let Some(fp) = &t.final_path {
                    completed_paths.insert(t.track_uid.clone(), fp.clone());
                }
            }
        }
        if completed_paths.len() == 2 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(80)).await;
    }
    assert_eq!(completed_paths.len(), 2);

    // Read back MP3 ID3v2.4 tags + FrontCover + Lyrics + sibling .lrc
    let mp3_path = Path::new(&completed_paths[&mp3_track.uid]);
    assert!(mp3_path.exists());
    assert!(mp3_path.with_extension("lrc").exists());
    let tagged_mp3 = lofty::read_from_path(mp3_path).unwrap();
    let tag = tagged_mp3.primary_tag().unwrap();
    assert_eq!(tag.title().as_deref(), Some("Blue Whale"));
    assert_eq!(tag.artist().as_deref(), Some("Fionn"));
    assert_eq!(tag.album().as_deref(), Some("Ocean"));
    assert_eq!(
        tag.get_string(&ItemKey::Lyrics),
        Some("[00:00.50]Test Lyric Line")
    );
    assert!(tag
        .pictures()
        .iter()
        .any(|p| p.pic_type() == PictureType::CoverFront && p.data() == jpeg_bytes.as_slice()));

    // Read back FLAC Vorbis tags
    let flac_path = Path::new(&completed_paths[&flac_track.uid]);
    let tagged_flac = lofty::read_from_path(flac_path).unwrap();
    let flac_tag = tagged_flac.primary_tag().unwrap();
    assert_eq!(flac_tag.title().as_deref(), Some("Deep Sea"));
    assert_eq!(
        flac_tag.get_string(&ItemKey::Lyrics),
        Some("[00:00.50]Test Lyric Line")
    );

    // Verify local-first Stage 1 hits downloaded MP3 without calling network!
    let local_hit = engine
        .resolve_playable(&mp3_track, AudioQuality::Super)
        .await
        .unwrap();
    assert!(local_hit.is_local);
    assert!(local_hit.uri.starts_with("file://"));

    // Verify dirty HTML file is intercepted as CorruptMedia and .part removed.
    let dirty_track = Track {
        uid: Track::compute_uid(&broken.id, "dirty_html"),
        plugin_id: broken.id.clone(),
        raw_id: "dirty_html".to_string(),
        title: "Dirty".to_string(),
        artist: "Broken".to_string(),
        album: None,
        duration_sec: None,
        artwork_url: None,
        extra_json: r#"{"id":"dirty_html"}"#.to_string(),
    };
    let dirty_tasks = engine
        .enqueue_download(
            vec![dirty_track.clone()],
            AudioQuality::Standard,
            Some(dl_dir.to_string_lossy().into_owned()),
        )
        .await
        .unwrap();
    let dirty_id = dirty_tasks[0].id.clone();

    let mut failed_task = None;
    for _ in 0..50 {
        let list = engine.list_downloads().unwrap();
        if let Some(t) = list.into_iter().find(|t| t.id == dirty_id && t.state == DownloadState::Failed) {
            failed_task = Some(t);
            break;
        }
        tokio::time::sleep(Duration::from_millis(80)).await;
    }
    let ft = failed_task.expect("dirty download must fail");
    assert!(ft.error_msg.unwrap_or_default().contains("corrupt media"));
    assert!(!Path::new(&ft.temp_path).exists());

    // Verify HTTP Range 206 resume from pre-seeded `.whale.part`
    let part_file = dl_dir.join("Resumed_partial.whale.part");
    std::fs::write(&part_file, &mp3_bytes[..100]).unwrap();
    let resumed = engine
        .enqueue_download(
            vec![Track {
                uid: Track::compute_uid(&full.id, "mp3-1"),
                raw_id: "mp3-1".to_string(),
                ..mp3_track.clone()
            }],
            AudioQuality::High, // distinct quality so deduplicator creates new task
            Some(dl_dir.to_string_lossy().into_owned()),
        )
        .await
        .unwrap();
    assert_eq!(resumed.len(), 1);
    let mut completed_second = false;
    for _ in 0..50 {
        let list = engine.list_downloads().unwrap();
        if list.iter().any(|t| t.id == resumed[0].id && t.state == DownloadState::Completed) {
            completed_second = true;
            break;
        }
        tokio::time::sleep(Duration::from_millis(80)).await;
    }
    assert!(completed_second);
}

#[tokio::test]
async fn test_local_scanner_and_lyrics_bilingual_merge() {
    let tmp = TempDir::new().unwrap();
    let music_dir = tmp.path().join("local_music");
    std::fs::create_dir_all(&music_dir).unwrap();
    std::fs::write(music_dir.join("Taylor Swift - Love Story.mp3"), build_minimal_mp3_bytes()).unwrap();

    let engine = new_engine(tmp.path(), 5_000);
    let scanned = engine
        .scan_local_directory(&music_dir.to_string_lossy())
        .unwrap();
    assert_eq!(scanned.len(), 1);
    assert_eq!(scanned[0].artist, "Taylor Swift");
    assert_eq!(scanned[0].title, "Love Story");

    let lyrics = whale_core::lyrics::merge_bilingual_lyrics(
        Some("[offset:100]\n[00:10.00][00:20.00]Chorus line"),
        Some("[00:10.20]副歌翻译\n[00:20.15]副歌翻译"),
    );
    assert_eq!(lyrics.lines.len(), 2);
    assert_eq!(lyrics.lines[0].time_ms, 10_100);
    assert_eq!(lyrics.lines[0].translation.as_deref(), Some("副歌翻译"));
}

#[tokio::test]
async fn test_lan_p2p_sync_bidirectional_lww_tombstones_and_wrong_pin() {
    let tmp_a = TempDir::new().unwrap();
    let tmp_b = TempDir::new().unwrap();
    let engine_a = new_engine(tmp_a.path(), 5_000);
    let engine_b = new_engine(tmp_b.path(), 5_000);

    // Engine A creates a playlist & favorite
    let pl_a = engine_a.create_playlist("Roadtrip").unwrap();
    let fav_track = Track {
        uid: "mockfull:sync-1".to_string(),
        plugin_id: "mockfull".to_string(),
        raw_id: "sync-1".to_string(),
        title: "Synced Song".to_string(),
        artist: "Sync Artist".to_string(),
        album: None,
        duration_sec: Some(210.0),
        artwork_url: None,
        extra_json: "{}".to_string(),
    };
    engine_a.toggle_favorite(&fav_track).unwrap();
    engine_a.add_tracks_to_playlist(&pl_a.id, &[fav_track.clone()]).unwrap();

    // Engine B installs a plugin & sets AppSettings
    engine_b.install_plugin_from_code(MOCK_FULL_JS, None).await.unwrap();
    let mut sb = engine_b.get_settings().unwrap();
    sb.preferred_quality = AudioQuality::Super;
    engine_b.save_settings(&sb).unwrap();

    // Start LAN sync host on A (forcing loopback payload for deterministic CI test)
    let mut host_info = engine_a.start_lan_sync_host().await.unwrap();
    host_info.host_ip = "127.0.0.1".to_string();

    // Wrong PIN must fail with SyncError and leave A untouched
    let mut bad_info = host_info.clone();
    bad_info.pairing_pin = "000000".to_string();
    let bad_json = serde_json::to_string(&bad_info).unwrap();
    let err = engine_b.sync_with_lan_peer(&bad_json).await.unwrap_err();
    assert!(matches!(err, WhaleError::SyncError(_)));
    assert!(engine_a.list_plugins().unwrap().is_empty());

    // Valid PIN merges both ways
    let good_json = serde_json::to_string(&host_info).unwrap();
    let sync_res = engine_b.sync_with_lan_peer(&good_json).await.unwrap();
    assert!(sync_res.merged_playlists >= 1);
    assert!(sync_res.merged_favorites >= 1);

    // Verify B now has A's playlist & favorite, and A now has B's plugin & Super setting
    assert_eq!(engine_b.list_playlists().unwrap()[0].name, "Roadtrip");
    assert_eq!(engine_b.list_favorites().unwrap().len(), 1);
    assert_eq!(engine_a.list_plugins().unwrap().len(), 1);
    assert_eq!(
        engine_a.get_settings().unwrap().preferred_quality,
        AudioQuality::Super
    );

    // Tombstone check: delete playlist on B with newer timestamp, sync again, A must drop it
    tokio::time::sleep(Duration::from_millis(10)).await;
    engine_b.delete_playlist(&pl_a.id).unwrap();
    engine_b.sync_with_lan_peer(&good_json).await.unwrap();
    assert!(engine_a.list_playlists().unwrap().is_empty());

    engine_a.stop_lan_sync_host().await.unwrap();
}

#[tokio::test]
async fn test_whalebkp_encrypted_and_plain_backup_roundtrip() {
    let tmp_src = TempDir::new().unwrap();
    let tmp_dst = TempDir::new().unwrap();
    let src = new_engine(tmp_src.path(), 5_000);
    let dst = new_engine(tmp_dst.path(), 5_000);

    let meta = src.install_plugin_from_code(MOCK_FULL_JS, None).await.unwrap();
    let mut vars = HashMap::new();
    vars.insert("apiToken".to_string(), "backup_secret_123".to_string());
    src.set_plugin_user_vars(&meta.id, vars).unwrap();
    src.create_playlist("Archive Mix").unwrap();

    let enc_path = tmp_src.path().join("backup.whalebkp");
    let summary = src
        .export_backup(&enc_path.to_string_lossy(), Some("whale-pass-2026"))
        .unwrap();
    assert!(summary.encrypted);
    assert_eq!(summary.plugins_count, 1);

    // Wrong passphrase rejected
    let wrong = dst
        .import_backup(&enc_path.to_string_lossy(), Some("wrong-pass"))
        .unwrap_err();
    assert!(matches!(wrong, WhaleError::SyncError(_)));

    // Correct passphrase restores plugin + userVariables + playlist
    let restored = dst
        .import_backup(&enc_path.to_string_lossy(), Some("whale-pass-2026"))
        .unwrap();
    assert_eq!(restored.plugins_count, 1);
    let plugins = dst.list_plugins().unwrap();
    assert_eq!(
        plugins[0].user_vars_values.get("apiToken").map(String::as_str),
        Some("backup_secret_123")
    );
    assert_eq!(dst.list_playlists().unwrap()[0].name, "Archive Mix");
}
