use lofty::file::TaggedFileExt;
use lofty::picture::PictureType;
use lofty::tag::{Accessor, ItemKey};
use rusqlite::Connection;
use std::collections::HashMap;
use std::path::Path;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tempfile::TempDir;
use whale_core::platforms::PlatformRegistry;
use whale_core::{
    AudioQuality, DownloadState, EngineConfig, RuntimeConfig, SearchType, Track, WhaleEngine,
    WhaleError,
};
use wiremock::matchers::{header_exists, method, path};
use wiremock::{Match, Mock, MockServer, Request, ResponseTemplate};

const MOCK_LX_JS: &str = include_str!("fixtures/mock_lx.js");

fn build_minimal_mp3_bytes() -> Vec<u8> {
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

// 383 帧 MPEG-1 Layer III 约 10 秒，分别使用实际 128/320 kbps 帧头与长度。
fn download_mp3_sample(high: bool) -> Vec<u8> {
    let (size, bitrate) = if high { (1044, 0xe0) } else { (417, 0x90) };
    let mut frame = vec![0; size];
    frame[..4].copy_from_slice(&[0xff, 0xfb, bitrate, 0]);
    frame.repeat(383)
}

fn build_minimal_flac_bytes() -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(b"fLaC");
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
    // FLAC STREAMINFO 和填充块与测试曲目时长、远端预检条件一致。
    streaminfo[14..18].copy_from_slice(&441_000u32.to_be_bytes());
    out.extend_from_slice(&streaminfo);
    out.extend_from_slice(&[0x81, 0x00, 0x10, 0x00]);
    out.extend_from_slice(&[0u8; 4096]);
    out.extend_from_slice(&[0xFF, 0xF8, 0x69, 0x00, 0x00, 0x00]);
    out
}

fn build_minimal_jpeg_bytes() -> Vec<u8> {
    vec![0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, b'J', b'F', b'I', b'F', 0x00, 0x01, 0xFF, 0xD9]
}

fn new_engine(dir: &Path, timeout_ms: u64) -> WhaleEngine {
    let mut cfg = EngineConfig::with_data_dir(dir);
    cfg.preflight_remote_urls = false;
    cfg.runtime_config = RuntimeConfig {
        timeout_ms,
        ..RuntimeConfig::default()
    };
    cfg.register_builtins = false;
    cfg.register_builtin_lx_sources = false;
    WhaleEngine::new(cfg).expect("engine creation succeeds")
}

fn new_engine_with_builtins(dir: &Path) -> WhaleEngine {
    let mut cfg = EngineConfig::with_data_dir(dir);
    cfg.register_builtin_lx_sources = false;
    WhaleEngine::new(cfg).expect("engine creation succeeds")
}

fn new_engine_with_mock_platforms(
    dir: &Path,
    wy_base: String,
    tx_musicu: String,
    tx_lyric: String,
) -> WhaleEngine {
    let mut cfg = EngineConfig::with_data_dir(dir);
    cfg.register_builtin_lx_sources = false;
    let client = reqwest::Client::new();
    let platforms = PlatformRegistry::with_endpoints(client, wy_base, tx_musicu, tx_lyric);
    WhaleEngine::with_platforms(cfg, platforms).expect("engine with mock platforms succeeds")
}

fn make_lx_script(name: &str, body_js: &str, sources_json: &str) -> String {
    format!(
        r#"
/**
 * @name {name}
 * @version 1.0.0
 * @author Test
 */
const {{ EVENT_NAMES, on, send }} = globalThis.lx;
on(EVENT_NAMES.request, async ({{ source, action, info }}) => {{
  {body_js}
}});
send(EVENT_NAMES.inited, {{
  openDevTools: false,
  sources: {sources_json}
}});
"#
    )
}

#[tokio::test]
async fn test_builtin_wy_tx_eapi_cookie_cdn_and_discovery() {
    let server = MockServer::start().await;
    let base = server.uri();

    // NetEase (`wy`) EAPI mocks
    Mock::given(method("POST"))
        .and(path("/eapi/cloudsearch/pc"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "result": {
                "songs": [{
                    "id": 186016,
                    "name": "晴天",
                    "ar": [{ "name": "周杰伦" }],
                    "al": { "id": 18907, "name": "叶惠美", "picUrl": "http://p1.music.126.net/cover.jpg" },
                    "dt": 269000,
                    "fee": 0
                }]
            }
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/song/enhance/player/url"))
        .respond_with(|req: &Request| {
            let cookie = req.headers.get("cookie").and_then(|v| v.to_str().ok()).unwrap_or("");
            let body_str = String::from_utf8_lossy(&req.body);
            // Verify EAPI `params=` form payload is encrypted uppercase hex
            assert!(body_str.starts_with("params="));
            if cookie.contains("MUSIC_U=vip_token") {
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "data": [{ "url": "http://m7c.music.126.net/vip/qingtian.flac?vuutv=999", "type": "flac" }]
                }))
            } else {
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "data": [{ "url": "http://m8c.music.126.net/free/qingtian.mp3?auth=ok", "type": "mp3" }]
                }))
            }
        })
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/song/lyric"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "lrc": { "lyric": "[00:01.00]故事的小黄花\n[00:05.00]从出生那年就飘着" },
            "tlyric": { "lyric": "[00:01.00]The little yellow flower\n[00:05.00]Floating since birth" }
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/toplist/detail"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "list": [{ "id": 19723756, "name": "飙升榜", "updateFrequency": "每天更新", "coverImgUrl": "http://p1.music.126.net/top.jpg" }]
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/v6/playlist/detail"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "playlist": {
                "id": 999,
                "name": "测试导入歌单",
                "coverImgUrl": "http://p1.music.126.net/pl.jpg",
                "tracks": [{
                    "id": 1001,
                    "name": "榜单热歌",
                    "ar": [{ "name": "歌手甲" }],
                    "al": { "id": 10, "name": "专辑A" },
                    "dt": 210000
                }]
            }
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/playlist/list"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "playlists": [{
                "id": 888,
                "name": "推荐精选歌单",
                "coverImgUrl": "http://p1.music.126.net/rec.jpg",
                "creator": { "nickname": "编辑" },
                "playCount": 12345
            }]
        })))
        .mount(&server)
        .await;

    // QQ Music (`tx`) musicu + lyric mocks
    Mock::given(method("POST"))
        .and(path("/musicu.fcg"))
        .respond_with(|req: &Request| {
            let v: serde_json::Value = serde_json::from_slice(&req.body).unwrap();
            let method_name = v["req_0"]["method"].as_str().unwrap_or("");
            match method_name {
                "DoSearchForQQMusicDesktop" => ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": {
                        "code": 0,
                        "data": {
                            "body": {
                                "song": {
                                    "list": [{
                                        "mid": "0039MnYb0qxYhV",
                                        "songid": 97773,
                                        "name": "晴天",
                                        "singer": [{ "name": "周杰伦" }],
                                        "albumName": "叶惠美",
                                        "albumMid": "000MkMNI19ClKG",
                                        "interval": 269,
                                        "file": { "media_mid": "0039MnYb0qxYhV" },
                                        "pay": { "pay_play": 0 }
                                    }]
                                }
                            }
                        }
                    }
                })),
                "CgiGetVkey" => ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": {
                        "code": 0,
                        "data": {
                            "sip": ["http://ws.stream.qqmusic.qq.com/"],
                            "midurlinfo": [{ "purl": "M5000039MnYb0qxYhV.mp3?vkey=abc" }]
                        }
                    }
                })),
                _ => ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": { "code": 0, "data": {} }
                })),
            }
        })
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/tx_lyric"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "lyric": "[00:01.00]QQ 歌词",
            "trans": "[00:01.00]QQ Lyric"
        })))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_mock_platforms(
        tmp.path(),
        base.clone(),
        format!("{base}/musicu.fcg"),
        format!("{base}/tx_lyric"),
    );

    // Search `wy` and verify LX `musicInfo` fields + CDN URL cleaning
    let wy_res = engine.search("wy", "晴天", 1, SearchType::Music).await.unwrap();
    assert_eq!(wy_res.tracks.len(), 1);
    let wy_track = &wy_res.tracks[0];
    assert_eq!(wy_track.plugin_id, "wy");
    assert!(wy_track.extra_json.contains(r#""source":"wy""#));
    assert!(wy_track.extra_json.contains(r#""songmid":"186016""#));

    // Without Cookie: `m8c` -> `m8`, `http` -> `https`, preserves `auth=ok`
    let free_src = engine.resolve_playable(wy_track, AudioQuality::High).await.unwrap();
    assert_eq!(free_src.uri, "https://m8.music.126.net/free/qingtian.mp3?auth=ok");

    // Configure user Cookie (`userVariables`): triggers VIP FLAC + `m7c -> m7` + strips `vuutv=`
    let mut vars = HashMap::new();
    vars.insert("cookie".to_string(), "MUSIC_U=vip_token".to_string());
    engine.set_plugin_user_vars("wy", vars).unwrap();
    let wy_track_vip = Track {
        uid: "wy:186016_vip".to_string(),
        raw_id: "186016".to_string(),
        ..wy_track.clone()
    };
    let vip_src = engine.resolve_playable(&wy_track_vip, AudioQuality::Super).await.unwrap();
    assert_eq!(vip_src.uri, "https://m7.music.126.net/vip/qingtian.flac");

    // Verify bilingual lyrics & discovery & import sheet on `wy`
    let lrc = engine.get_lyric(wy_track).await.unwrap();
    assert_eq!(lrc.lines.len(), 2);
    assert_eq!(lrc.lines[0].translation.as_deref(), Some("The little yellow flower"));

    let imported = engine
        .import_music_sheet("wy", "https://music.163.com/#/playlist?id=999")
        .await
        .unwrap();
    assert_eq!(imported.name, "测试导入歌单");
    assert_eq!(imported.track_count, 1);

    // Search `tx` and verify `ws.stream` -> `dl.stream` + `https`
    let tx_res = engine.search("tx", "晴天", 1, SearchType::Music).await.unwrap();
    assert_eq!(tx_res.tracks.len(), 1);
    let tx_src = engine
        .resolve_playable(&tx_res.tracks[0], AudioQuality::Standard)
        .await
        .unwrap();
    assert_eq!(
        tx_src.uri,
        "https://dl.stream.qqmusic.qq.com/M5000039MnYb0qxYhV.mp3?vkey=abc"
    );
}

#[tokio::test]
async fn test_lx_two_layer_priority_failover_and_builtin_fallback() {
    let wy_track = Track {
        uid: "wy:song-100".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "song-100".to_string(),
        title: "稻香".to_string(),
        artist: "周杰伦".to_string(),
        album: Some("魔杰座".to_string()),
        duration_sec: Some(223.0),
        artwork_url: None,
        extra_json: r#"{"source":"wy","songmid":"song-100"}"#.to_string(),
    };

    let lx_primary_failing = make_lx_script(
        "LX主源",
        r#"throw new Error("primary source rate-limited");"#,
        r#"{ wy: { name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k", "flac"] } }"#,
    );
    let lx_backup_working = make_lx_script(
        "LX备源",
        r#"return `http://m8c.music.126.net/lx_backup/${info.type}/${info.musicInfo.songmid}.flac`;"#,
        r#"{ wy: { name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k", "flac"] } }"#,
    );

    // Phase 1: Official built-in `wy` returns a complete non-trial URL -> used FIRST even with LX enabled.
    {
        let server = MockServer::start().await;
        let base = server.uri();
        Mock::given(method("POST"))
            .and(path("/eapi/song/enhance/player/url"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "data": [{
                    "url": "http://m7c.music.126.net/builtin/official_first.mp3?vuutv=1",
                    "type": "mp3",
                    "freeTrialInfo": null
                }]
            })))
            .mount(&server)
            .await;

        let tmp = TempDir::new().unwrap();
        let engine = new_engine_with_mock_platforms(
            tmp.path(),
            base.clone(),
            format!("{base}/musicu.fcg"),
            format!("{base}/tx_lyric"),
        );
        engine.install_plugin_from_code(&lx_backup_working, None).await.unwrap();

        let official_src = engine.resolve_playable(&wy_track, AudioQuality::Standard).await.unwrap();
        assert_eq!(official_src.resolved_plugin_id.as_deref(), Some("wy"));
        assert_eq!(official_src.uri, "https://m7.music.126.net/builtin/official_first.mp3");
    }

    // Phase 2: Official built-in `wy` returns only a 45s VIP trial (`freeTrialInfo != null`) ->
    // core rejects the trial clip and falls back through priority-ordered LX sources.
    let server = MockServer::start().await;
    let base = server.uri();
    Mock::given(method("POST"))
        .and(path("/eapi/song/enhance/player/url"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": [{
                "url": "http://m7c.music.126.net/builtin/trial_45s.mp3",
                "type": "mp3",
                "freeTrialInfo": { "start": 0, "end": 45 }
            }]
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/musicu.fcg"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "req_0": {
                "code": 0,
                "data": { "body": { "song": { "list": [] } } }
            }
        })))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_mock_platforms(
        tmp.path(),
        base.clone(),
        format!("{base}/musicu.fcg"),
        format!("{base}/tx_lyric"),
    );

    let m1 = engine.install_plugin_from_code(&lx_primary_failing, None).await.unwrap();
    let m2 = engine.install_plugin_from_code(&lx_backup_working, None).await.unwrap();
    assert!(m1.priority < m2.priority);

    // 1. Official 45s preview rejected -> Primary LX throws -> automatically fails over to secondary LX + CDN cleaned
    let src = engine.resolve_playable(&wy_track, AudioQuality::Super).await.unwrap();
    assert_eq!(src.resolved_plugin_id.as_deref(), Some(m2.id.as_str()));
    assert_eq!(src.uri, "https://m8.music.126.net/lx_backup/flac/song-100.flac");

    // 2. Reorder so working LX is first; verify priority persists
    engine.reorder_lx_sources(vec![m2.id.clone(), m1.id.clone()]).unwrap();
    let list = engine.list_plugins().unwrap();
    let lx_only: Vec<String> = list
        .into_iter()
        .filter(|p| p.source_kind == "lx_source")
        .map(|p| p.id)
        .collect();
    assert_eq!(lx_only, vec![m2.id.clone(), m1.id.clone()]);

    // 3. Disable all LX sources when official only returns trial preview -> Stage 4 FallbackExhausted
    engine.set_plugin_enabled(&m1.id, false).unwrap();
    engine.set_plugin_enabled(&m2.id, false).unwrap();
    let wy_track_3 = Track {
        uid: "wy:song-102".to_string(),
        raw_id: "song-102".to_string(),
        ..wy_track
    };
    let err = engine.resolve_playable(&wy_track_3, AudioQuality::Standard).await.unwrap_err();
    assert!(matches!(err, WhaleError::FallbackExhausted { .. }));
}

#[tokio::test]
async fn test_lx_sandbox_timeout_and_legacy_rejection() {
    let tmp = TempDir::new().unwrap();
    let engine = new_engine(tmp.path(), 250);

    // Rejects legacy MusicFree CommonJS plugin
    let mf_err = engine
        .install_plugin_from_code(r#"module.exports = { platform: "Old" };"#, None)
        .await
        .unwrap_err();
    assert!(mf_err.to_string().contains("落雪") || mf_err.to_string().contains("LX Music"));

    // Infinite loop inside `musicUrl` is cleanly terminated by QuickJS interrupt handler
    let loop_lx = make_lx_script(
        "LoopLX",
        r#"while (true) {}"#,
        r#"{ wy: { name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k"] } }"#,
    );
    let meta = engine.install_plugin_from_code(&loop_lx, None).await.unwrap();
    let dbg = engine
        .debug_plugin(&meta.id, "musicUrl", r#"["wy", {"musicInfo":{"songmid":"1"}}]"#)
        .await
        .unwrap();
    assert!(!dbg.ok);
    assert!(dbg.error.unwrap_or_default().contains("超时"));
}

#[tokio::test]
async fn test_downloader_range_resume_corrupt_rejection_and_lofty_tags() {
    let server = MockServer::start().await;
    let base = server.uri();

    let mp3_bytes = download_mp3_sample(false);
    let flac_bytes = build_minimal_flac_bytes();
    let jpeg_bytes = build_minimal_jpeg_bytes();

    Mock::given(method("GET"))
        .and(path("/cover.jpg"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(jpeg_bytes.clone()))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/song/lyric"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "lrc": { "lyric": "[00:00.50]Test Lyric Line" }
        })))
        .mount(&server)
        .await;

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

    Mock::given(method("GET"))
        .and(path("/stream/song.flac"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(flac_bytes.clone()))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/audio/dirty_html"))
        .respond_with(ResponseTemplate::new(200).set_body_string("<html><body>403 Forbidden</body></html>"))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_mock_platforms(
        tmp.path(),
        base.clone(),
        format!("{base}/musicu.fcg"),
        format!("{base}/tx_lyric"),
    );

    let lx_dl = make_lx_script(
        "DownloaderLX",
        &format!(
            r#"
            const id = info.musicInfo.songmid;
            if (id === "mp3-1") return "{base}/stream/song.mp3";
            if (id === "flac-1") return "{base}/stream/song.flac";
            if (id === "dirty_html") return "{base}/audio/dirty_html";
            return null;
            "#
        ),
        r#"{ wy: { name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k", "flac"] } }"#,
    );
    engine.install_plugin_from_code(&lx_dl, None).await.unwrap();

    let mut settings = engine.get_settings().unwrap();
    settings.write_sibling_lrc = true;
    engine.save_settings(&settings).unwrap();

    let dl_dir = tmp.path().join("user_dl");
    let mp3_track = Track {
        uid: Track::compute_uid("wy", "mp3-1"),
        plugin_id: "wy".to_string(),
        raw_id: "mp3-1".to_string(),
        title: "Blue Whale".to_string(),
        artist: "Fionn".to_string(),
        album: Some("Ocean".to_string()),
        duration_sec: Some(10.0),
        artwork_url: Some(format!("{base}/cover.jpg")),
        extra_json: r#"{"source":"wy","songmid":"mp3-1"}"#.to_string(),
    };

    let flac_track = Track {
        uid: Track::compute_uid("wy", "flac-1"),
        plugin_id: "wy".to_string(),
        raw_id: "flac-1".to_string(),
        title: "Deep Sea".to_string(),
        artist: "Fionn".to_string(),
        album: Some("Ocean".to_string()),
        duration_sec: Some(10.0),
        artwork_url: Some(format!("{base}/cover.jpg")),
        extra_json: r#"{"source":"wy","songmid":"flac-1"}"#.to_string(),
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

    let flac_path = Path::new(&completed_paths[&flac_track.uid]);
    let tagged_flac = lofty::read_from_path(flac_path).unwrap();
    let flac_tag = tagged_flac.primary_tag().unwrap();
    assert_eq!(flac_tag.title().as_deref(), Some("Deep Sea"));
    assert_eq!(
        flac_tag.get_string(&ItemKey::Lyrics),
        Some("[00:00.50]Test Lyric Line")
    );

    // Local-first Stage 1 hits downloaded MP3
    let local_hit = engine
        .resolve_playable(&mp3_track, AudioQuality::Super)
        .await
        .unwrap();
    assert!(local_hit.is_local);
    assert!(local_hit.uri.starts_with("file://"));

    // Dirty HTML file rejected as CorruptMedia
    let dirty_track = Track {
        uid: Track::compute_uid("wy", "dirty_html"),
        plugin_id: "wy".to_string(),
        raw_id: "dirty_html".to_string(),
        title: "Dirty".to_string(),
        artist: "Broken".to_string(),
        album: None,
        duration_sec: None,
        artwork_url: None,
        extra_json: r#"{"source":"wy","songmid":"dirty_html"}"#.to_string(),
    };
    let dirty_tasks = engine
        .enqueue_download(
            vec![dirty_track],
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

    // Range 206 resume check
    let resumed = engine
        .enqueue_download(
            vec![mp3_track],
            AudioQuality::High,
            Some(dl_dir.to_string_lossy().into_owned()),
        )
        .await
        .unwrap();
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

    let pl_a = engine_a.create_playlist("Roadtrip").unwrap();
    let fav_track = Track {
        uid: "wy:sync-1".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "sync-1".to_string(),
        title: "Synced Song".to_string(),
        artist: "Sync Artist".to_string(),
        album: None,
        duration_sec: Some(210.0),
        artwork_url: None,
        extra_json: r#"{"source":"wy","songmid":"sync-1"}"#.to_string(),
    };
    engine_a.toggle_favorite(&fav_track).unwrap();
    engine_a.add_tracks_to_playlist(&pl_a.id, &[fav_track]).unwrap();

    engine_b.install_plugin_from_code(MOCK_LX_JS, None).await.unwrap();
    let mut sb = engine_b.get_settings().unwrap();
    sb.preferred_quality = AudioQuality::Super;
    engine_b.save_settings(&sb).unwrap();

    let mut host_info = engine_a.start_lan_sync_host().await.unwrap();
    host_info.host_ip = "127.0.0.1".to_string();

    let mut bad_info = host_info.clone();
    bad_info.pairing_pin = "000000".to_string();
    let bad_json = serde_json::to_string(&bad_info).unwrap();
    let err = engine_b.sync_with_lan_peer(&bad_json).await.unwrap_err();
    assert!(matches!(err, WhaleError::SyncError(_)));
    assert!(engine_a.list_plugins().unwrap().is_empty());

    let good_json = serde_json::to_string(&host_info).unwrap();
    let sync_res = engine_b.sync_with_lan_peer(&good_json).await.unwrap();
    assert!(sync_res.merged_playlists >= 1);
    assert!(sync_res.merged_favorites >= 1);

    assert_eq!(engine_b.list_playlists().unwrap()[0].name, "Roadtrip");
    assert_eq!(engine_b.list_favorites().unwrap().len(), 1);
    assert_eq!(engine_a.list_plugins().unwrap().len(), 1);
    assert_eq!(
        engine_a.get_settings().unwrap().preferred_quality,
        AudioQuality::Super
    );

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
    let src = new_engine_with_builtins(tmp_src.path());
    let dst = new_engine_with_builtins(tmp_dst.path());

    src.install_plugin_from_code(MOCK_LX_JS, None).await.unwrap();
    let mut vars = HashMap::new();
    vars.insert("cookie".to_string(), "MUSIC_U=backup_secret_123".to_string());
    src.set_plugin_user_vars("wy", vars).unwrap();

    // Local self-created playlist + track + favorite SHOULD be backed up.
    let local_pl = src.create_playlist("Archive Mix").unwrap();
    let fav_track = Track {
        uid: "wy:fav_001".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "fav_001".to_string(),
        title: "晴天".to_string(),
        artist: "周杰伦".to_string(),
        album: Some("叶惠美".to_string()),
        duration_sec: Some(269.0),
        artwork_url: None,
        extra_json: "{}".to_string(),
    };
    src.add_tracks_to_playlist(&local_pl.id, std::slice::from_ref(&fav_track))
        .unwrap();
    src.toggle_favorite(&fav_track).unwrap();

    // Cloud-synced playlist MUST be excluded from default offline backup scope.
    whale_core::storage::Database::open(&tmp_src.path().join("whalemusic.db"))
        .unwrap()
        .upsert_synced_playlist(
            "cloud:wy:cloud_999",
            "云端同步歌单",
            None,
            std::slice::from_ref(&fav_track),
        )
        .unwrap();

    let enc_path = tmp_src.path().join("backup.whalebkp");
    let summary = src
        .export_backup(&enc_path.to_string_lossy(), Some("whale-pass-2026"))
        .unwrap();
    assert!(summary.encrypted);
    assert_eq!(summary.plugins_count, 0);
    assert_eq!(summary.playlists_count, 1);
    assert_eq!(summary.favorites_count, 1);

    let wrong = dst
        .import_backup(&enc_path.to_string_lossy(), Some("wrong-pass"))
        .unwrap_err();
    assert!(matches!(wrong, WhaleError::SyncError(_)));

    let restored = dst
        .import_backup(&enc_path.to_string_lossy(), Some("whale-pass-2026"))
        .unwrap();
    assert_eq!(restored.playlists_count, 1);
    assert_eq!(restored.favorites_count, 1);
    // Destination platform cookie must NOT be overwritten by offline backup.
    let plugins = dst.list_plugins().unwrap();
    let wy = plugins.iter().find(|p| p.id == "wy").unwrap();
    assert_eq!(wy.user_vars_values.get("cookie"), None);
    let restored_pls = dst.list_playlists().unwrap();
    assert_eq!(restored_pls.len(), 1);
    assert_eq!(restored_pls[0].name, "Archive Mix");
    assert_eq!(dst.list_favorites().unwrap().len(), 1);
}

#[tokio::test]
async fn test_aggregate_home_feed_dedupes_songs_and_sheets_across_platforms() {
    let server = MockServer::start().await;
    let base = server.uri();

    // NetEase (`wy`) mocks
    Mock::given(method("POST"))
        .and(path("/eapi/toplist/detail"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "list": [{ "id": 1, "name": "热歌榜" }]
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/v6/playlist/detail"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "playlist": {
                "tracks": [
                    { "id": 1, "name": "夜曲 (Live)", "ar": [{ "name": "周杰伦" }, { "name": "方文山" }], "al": { "name": "A" }, "dt": 226000 },
                    { "id": 2, "name": "晴天", "ar": [{ "name": "周杰伦" }], "al": { "name": "B" }, "dt": 269000 }
                ]
            }
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/playlist/list"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "playlists": [
                { "id": 10, "name": "夜曲合集" },
                { "id": 11, "name": "夜曲合集（精选）" }
            ]
        })))
        .mount(&server)
        .await;

    // QQ (`tx`) mocks returning the same songs & sheets so dedup collapses them
    Mock::given(method("POST"))
        .and(path("/musicu.fcg"))
        .respond_with(|req: &Request| {
            let v: serde_json::Value = serde_json::from_slice(&req.body).unwrap();
            let m = v["req_0"]["method"].as_str().unwrap_or("");
            match m {
                "GetAll" => ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": { "code": 0, "data": { "group": [{ "toplist": [{ "topId": 26, "title": "热歌榜" }] }] } }
                })),
                "GetDetail" => ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": {
                        "code": 0,
                        "data": {
                            "songInfoList": [
                                { "mid": "tx1", "name": "夜曲", "singer": [{ "name": "周杰伦" }], "interval": 226 },
                                { "mid": "tx2", "name": "晴天", "singer": [{ "name": "周杰伦" }], "interval": 269 }
                            ]
                        }
                    }
                })),
                "get_playlist_by_category" => ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": {
                        "code": 0,
                        "data": {
                            "v_playlist": [
                                { "tid": 100, "title": "夜曲合集" }
                            ]
                        }
                    }
                })),
                _ => ResponseTemplate::new(200).set_body_json(serde_json::json!({ "req_0": { "code": 0, "data": {} } })),
            }
        })
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_mock_platforms(
        tmp.path(),
        base.clone(),
        format!("{base}/musicu.fcg"),
        format!("{base}/tx_lyric"),
    );

    let feed = engine.aggregate_home_feed(100, 30).await.unwrap();
    assert_eq!(feed.tracks.len(), 2);
    assert_eq!(feed.sheets.len(), 1);
    assert_eq!(feed.sheets[0].title, "夜曲合集");
}

#[tokio::test]
async fn test_search_all_merges_dedupes_and_skips_failing_platform() {
    let server = MockServer::start().await;
    let base = server.uri();

    Mock::given(method("POST"))
        .and(path("/eapi/cloudsearch/pc"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "result": {
                "songs": [
                    { "id": 1, "name": "歌曲一", "ar": [{ "name": "歌手甲" }], "al": { "name": "A" }, "dt": 100000 },
                    { "id": 2, "name": "歌曲一 (Live)", "ar": [{ "name": "歌手甲" }], "al": { "name": "A" }, "dt": 100000 },
                    { "id": 3, "name": "歌曲二", "ar": [{ "name": "歌手乙" }, { "name": "合作歌手" }], "al": { "name": "B" }, "dt": 200000 }
                ]
            }
        })))
        .mount(&server)
        .await;

    // 1. Both wy and tx working
    Mock::given(method("POST"))
        .and(path("/musicu.fcg"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "req_0": {
                "code": 0,
                "data": {
                    "body": {
                        "song": {
                            "list": [
                                { "mid": "q1", "name": "歌曲一", "singer": [{ "name": "歌手甲" }], "interval": 100 },
                                { "mid": "q2", "name": "歌曲三", "singer": [{ "name": "歌手丙" }], "interval": 150 }
                            ]
                        }
                    }
                }
            }
        })))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_mock_platforms(
        tmp.path(),
        base.clone(),
        format!("{base}/musicu.fcg"),
        format!("{base}/tx_lyric"),
    );
    // Focus this partial-failure test on `wy` + `tx` by disabling `kg`.
    engine.set_plugin_enabled("kg", false).unwrap();

    let res = engine.search_all("测试", 1, SearchType::Music).await.unwrap();
    assert_eq!(res.sources_searched, 2);
    assert_eq!(res.sources_failed, 0);
    assert_eq!(res.tracks.len(), 3);

    // 2. Point `tx` at a closed port -> skipped without failing the search
    let tmp_fail = TempDir::new().unwrap();
    let engine_fail = new_engine_with_mock_platforms(
        tmp_fail.path(),
        base.clone(),
        "http://127.0.0.1:9/musicu.fcg".to_string(),
        format!("{base}/tx_lyric"),
    );
    engine_fail.set_plugin_enabled("kg", false).unwrap();
    let partial = engine_fail.search_all("测试", 1, SearchType::Music).await.unwrap();
    assert_eq!(partial.sources_searched, 1);
    assert_eq!(partial.sources_failed, 1);
    assert_eq!(partial.tracks.len(), 2);
    assert!(partial.is_end);
}

#[tokio::test]
async fn test_builtin_sources_register_once_and_stay_deleted() {
    let tmp = TempDir::new().unwrap();
    let path = tmp.path().to_path_buf();

    let engine = new_engine_with_builtins(&path);
    let metas = engine.list_plugins().unwrap();
    assert_eq!(metas.iter().filter(|m| m.source_kind == "builtin_platform").count(), 3);
    assert!(metas.iter().any(|m| m.id == "wy" && m.enabled));
    assert!(metas.iter().any(|m| m.id == "tx" && m.enabled));
    assert!(metas.iter().any(|m| m.id == "kg" && m.enabled));
    assert!(!metas.iter().any(|m| m.id == "kw"));
    for p in metas.iter().filter(|m| m.source_kind == "builtin_platform") {
        assert!(p.supported_search_types.contains(&"artist".to_string()));
    }

    engine.set_plugin_enabled("tx", false).unwrap();
    engine.remove_plugin("wy").unwrap();

    let relaunched = new_engine_with_builtins(&path);
    let plugins = relaunched.list_plugins().unwrap();
    assert_eq!(plugins.iter().find(|m| m.id == "tx").map(|m| m.enabled), Some(false));
    assert!(plugins.iter().all(|m| m.id != "wy"));
}

#[tokio::test]
async fn test_restore_builtins_only_revives_deleted_ones() {
    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_builtins(tmp.path());

    engine.remove_plugin("wy").unwrap();
    engine.set_plugin_enabled("tx", false).unwrap();

    let restored = engine.restore_builtin_plugins().unwrap();
    assert_eq!(restored, vec!["wy".to_string()]);

    let plugins = engine.list_plugins().unwrap();
    assert!(plugins.iter().find(|m| m.id == "wy").unwrap().enabled);
    assert!(!plugins.iter().find(|m| m.id == "tx").unwrap().enabled);
    assert!(plugins.iter().all(|m| m.id != "kw"));
    assert!(engine.restore_builtin_plugins().unwrap().is_empty());
}

#[test]
fn test_cross_source_match_rejects_different_artist_covers() {
    use whale_core::resolver::score_candidate;

    let scoring_track = |title: &str, artist: &str, duration: Option<f64>| Track {
        uid: String::new(),
        plugin_id: String::new(),
        raw_id: String::new(),
        title: title.to_string(),
        artist: artist.to_string(),
        album: None,
        duration_sec: duration,
        artwork_url: None,
        extra_json: "{}".to_string(),
    };

    let target = scoring_track("发如雪", "周杰伦", Some(259.0));
    let same = scoring_track("发如雪", "周杰伦", Some(262.0));
    assert!(score_candidate(&target, &same) >= 65);

    for (title, artist) in [
        ("发如雪", "Choiyl"),
        ("发如雪", "新时代轻音乐团"),
        ("发如雪(钢琴版) [原唱：周杰伦]", "贵族音乐"),
    ] {
        let cand = scoring_track(title, artist, Some(259.0));
        assert!(score_candidate(&target, &cand) < 65);
    }
}

#[tokio::test]
async fn test_search_cache_reuses_results_for_identical_queries() {
    struct Counter(Arc<AtomicUsize>);
    impl Match for Counter {
        fn matches(&self, _request: &Request) -> bool {
            self.0.fetch_add(1, Ordering::SeqCst);
            true
        }
    }

    let server = MockServer::start().await;
    let hits: Arc<AtomicUsize> = Arc::new(AtomicUsize::new(0));

    Mock::given(Counter(hits.clone()))
        .and(path("/eapi/cloudsearch/pc"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "result": { "songs": [{ "id": 99, "name": "缓存歌曲", "ar": [{ "name": "歌手" }], "dt": 100000 }] }
        })))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let base = server.uri();
    let engine = new_engine_with_mock_platforms(
        tmp.path(),
        base.clone(),
        format!("{base}/musicu.fcg"),
        format!("{base}/tx_lyric"),
    );

    for _ in 0..2 {
        let res = engine.search("wy", "缓存歌曲", 1, SearchType::Music).await.unwrap();
        assert_eq!(res.tracks.len(), 1);
    }
    assert_eq!(hits.load(Ordering::SeqCst), 1);

    let res = engine.search("wy", "  缓存歌曲 \n", 1, SearchType::Music).await.unwrap();
    assert_eq!(res.tracks.len(), 1);
    assert_eq!(hits.load(Ordering::SeqCst), 1);

    engine.search("wy", "缓存歌曲", 2, SearchType::Music).await.unwrap();
    assert_eq!(hits.load(Ordering::SeqCst), 2);
}

#[tokio::test]
async fn test_legacy_musicfree_database_migration_to_lx() {
    let tmp = TempDir::new().unwrap();
    let db_path = tmp.path().join("whalemusic.db");

    // Pre-populate a legacy v1 SQLite database (no `priority` column yet)
    {
        let conn = Connection::open(&db_path).unwrap();
        conn.execute_batch(
            r#"
            CREATE TABLE plugins (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                version TEXT NOT NULL,
                src_url TEXT,
                code TEXT NOT NULL,
                enabled INTEGER NOT NULL DEFAULT 1,
                user_vars_json TEXT NOT NULL DEFAULT '{}',
                meta_json TEXT NOT NULL DEFAULT '{}',
                updated_at INTEGER NOT NULL,
                deleted_at INTEGER
            );
            CREATE TABLE subscriptions (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, url TEXT NOT NULL,
                last_synced_at INTEGER, updated_at INTEGER NOT NULL, deleted_at INTEGER
            );
            CREATE TABLE tracks (
                uid TEXT PRIMARY KEY, plugin_id TEXT NOT NULL, raw_id TEXT NOT NULL,
                title TEXT NOT NULL, artist TEXT NOT NULL, album TEXT,
                duration_sec REAL, artwork_url TEXT, extra_json TEXT NOT NULL DEFAULT '{}'
            );
            CREATE TABLE playlists (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, cover_url TEXT, source_url TEXT,
                sort_order INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL, deleted_at INTEGER
            );
            CREATE TABLE playlist_tracks (
                playlist_id TEXT NOT NULL, track_uid TEXT NOT NULL, position INTEGER NOT NULL DEFAULT 0,
                added_at INTEGER NOT NULL, deleted_at INTEGER, PRIMARY KEY (playlist_id, track_uid)
            );
            CREATE TABLE favorites (
                track_uid TEXT PRIMARY KEY, added_at INTEGER NOT NULL, deleted_at INTEGER
            );
            CREATE TABLE play_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT, track_uid TEXT NOT NULL, played_at INTEGER NOT NULL
            );
            CREATE TABLE local_tracks (
                id TEXT PRIMARY KEY, file_path TEXT NOT NULL UNIQUE, title TEXT NOT NULL, artist TEXT NOT NULL,
                album TEXT, duration_sec REAL, file_size INTEGER NOT NULL, mtime INTEGER NOT NULL, format TEXT NOT NULL
            );
            CREATE TABLE download_tasks (
                id TEXT PRIMARY KEY, track_uid TEXT NOT NULL, quality TEXT NOT NULL, state TEXT NOT NULL,
                received_bytes INTEGER NOT NULL DEFAULT 0, total_bytes INTEGER, temp_path TEXT NOT NULL,
                final_path TEXT, error_msg TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
            );
            CREATE TABLE settings (key TEXT PRIMARY KEY, value_json TEXT NOT NULL, updated_at INTEGER NOT NULL);

            INSERT INTO plugins VALUES ('builtin_netease', '网易云音乐（内置）', '1.0.0', NULL, '', 1, '{"cookie":"legacy_ck"}', '{}', 1000, NULL);
            INSERT INTO plugins VALUES ('builtin_qq', 'QQ 音乐（内置）', '1.0.0', NULL, '', 0, '{}', '{}', 1000, NULL);
            INSERT INTO plugins VALUES ('kw', '酷我音乐', '2.2.0', 'https://www.kuwo.cn', '', 1, '{}', '{"sourceKind":"builtin_platform"}', 1000, NULL);
            INSERT INTO plugins VALUES ('old_mf_plugin', 'LegacyMF', '1.0.0', NULL, 'module.exports = { platform: "Old" };', 1, '{}', '{}', 1000, NULL);
            INSERT INTO subscriptions VALUES ('sub-1', 'OldSub', 'https://example.com/plugins.json', NULL, 1000, NULL);

            INSERT INTO tracks VALUES ('builtin_netease:186016', 'builtin_netease', '186016', '晴天', '周杰伦', '叶惠美', 269, NULL, '{"id":"186016"}');
            INSERT INTO tracks VALUES ('builtin_qq:0039MnYb0qxYhV', 'builtin_qq', '0039MnYb0qxYhV', '七里香', '周杰伦', '七里香', 299, NULL, '{"id":"0039MnYb0qxYhV"}');

            INSERT INTO favorites VALUES ('builtin_netease:186016', 2000, NULL);
            INSERT INTO playlists VALUES ('pl-1', '老歌单', NULL, NULL, 1, 2000, NULL);
            INSERT INTO playlist_tracks VALUES ('pl-1', 'builtin_qq:0039MnYb0qxYhV', 0, 2000, NULL);
            INSERT INTO play_history (track_uid, played_at) VALUES ('builtin_netease:186016', 3000);
            INSERT INTO download_tasks VALUES ('dl-1', 'builtin_netease:186016', 'high', 'completed', 100, 100, '/tmp/a.part', '/tmp/a.mp3', NULL, 1000, 2000);
            "#,
        )
        .unwrap();
    }

    // Booting WhaleEngine triggers automatic migration.
    let engine = new_engine_with_builtins(tmp.path());

    let plugins = engine.list_plugins().unwrap();
    assert!(plugins.iter().all(|p| p.id != "builtin_netease" && p.id != "builtin_qq" && p.id != "old_mf_plugin" && p.id != "kw"));
    let wy = plugins.iter().find(|p| p.id == "wy").unwrap();
    assert!(wy.enabled);
    assert_eq!(wy.user_vars_values.get("cookie").map(String::as_str), Some("legacy_ck"));
    let tx = plugins.iter().find(|p| p.id == "tx").unwrap();
    assert!(!tx.enabled); // Preserved disabled state!

    let favs = engine.list_favorites().unwrap();
    assert_eq!(favs.len(), 1);
    assert_eq!(favs[0].uid, "wy:186016");
    assert_eq!(favs[0].plugin_id, "wy");
    assert!(favs[0].extra_json.contains(r#""source":"wy""#));

    let pl_tracks = engine.get_playlist_tracks("pl-1").unwrap();
    assert_eq!(pl_tracks.len(), 1);
    assert_eq!(pl_tracks[0].uid, "tx:0039MnYb0qxYhV");
    assert_eq!(pl_tracks[0].plugin_id, "tx");

    let hist = engine.list_play_history(10).unwrap();
    assert_eq!(hist[0].uid, "wy:186016");

    let dls = engine.list_downloads().unwrap();
    assert_eq!(dls[0].track_uid, "wy:186016");

    // Re-opening is idempotent.
    let engine2 = new_engine_with_builtins(tmp.path());
    assert_eq!(engine2.list_favorites().unwrap().len(), 1);
}

#[tokio::test]
async fn test_kg_platform_artist_album_details_sort_and_strict_source_switch() {
    let server = MockServer::start().await;
    let base = server.uri();

    // NetEase (`wy`) mocks: music + artist + album details
    Mock::given(method("POST"))
        .and(path("/eapi/cloudsearch/pc"))
        .respond_with(|req: &Request| {
            let s = String::from_utf8_lossy(&req.body);
            // Both search_all music & album/artist go through EAPI, return rich superset or check decrypted?
            // Return generic payload containing songs, artists, and albums so all search types work cleanly.
            let _ = s;
            ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "result": {
                    "songs": [
                        { "id": 1001, "name": "晴天", "ar": [{ "name": "周杰伦" }], "al": { "id": 18907, "name": "叶惠美" }, "dt": 269000 }
                    ],
                    "artists": [
                        { "id": 6452, "name": "周杰伦", "picUrl": "http://p1.music.126.net/jay.jpg", "musicSize": 320 }
                    ],
                    "albums": [
                        { "id": 18907, "name": "叶惠美", "artist": { "name": "周杰伦" }, "picUrl": "http://p1.music.126.net/yhm.jpg", "publishTime": 1059667200000i64 }
                    ]
                }
            }))
        })
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/v1/album/18907"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "album": { "id": 18907, "name": "叶惠美", "artist": { "name": "周杰伦" }, "picUrl": "http://p1.music.126.net/yhm.jpg" },
            "songs": [
                { "id": 1001, "name": "晴天", "ar": [{ "name": "周杰伦" }], "al": { "id": 18907, "name": "叶惠美" }, "dt": 269000 }
            ]
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/v1/artist/6452"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "artist": { "id": 6452, "name": "周杰伦", "picUrl": "http://p1.music.126.net/jay.jpg", "briefDesc": "华语流行歌手" },
            "hotSongs": [
                { "id": 1001, "name": "晴天", "ar": [{ "name": "周杰伦" }], "al": { "id": 18907, "name": "叶惠美" }, "dt": 269000 }
            ]
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/song/enhance/player/url"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": [{ "url": "http://m7c.music.126.net/wy/qingtian.mp3", "type": "mp3" }]
        })))
        .mount(&server)
        .await;

    // QQ (`tx`) mocks: music + singer + album/artist details, but empty media URL (to test strict manual failure)
    Mock::given(method("POST"))
        .and(path("/musicu.fcg"))
        .respond_with(|req: &Request| {
            let v: serde_json::Value = serde_json::from_slice(&req.body).unwrap();
            let method_name = v["req_0"]["method"].as_str().unwrap_or("");
            match method_name {
                "DoSearchForQQMusicDesktop" => ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": {
                        "code": 0,
                        "data": {
                            "body": {
                                "song": {
                                    "list": [{ "mid": "tx_qt", "name": "晴天", "singer": [{ "name": "周杰伦" }], "interval": 269 }]
                                },
                                "singer": {
                                    "list": [{ "singerMID": "0025NhlN2yWrP4", "singerName": "周杰伦", "songNum": 500 }]
                                }
                            }
                        }
                    }
                })),
                "GetAlbumSongList" => ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": {
                        "code": 0,
                        "data": {
                            "songList": [{ "songInfo": { "mid": "tx_qt", "name": "晴天", "singer": [{ "name": "周杰伦" }], "interval": 269 } }]
                        }
                    }
                })),
                "GetSingerSongList" => {
                    assert_eq!(
                        v["req_0"]["module"].as_str(),
                        Some("musichall.song_list_server")
                    );
                    ResponseTemplate::new(200).set_body_json(serde_json::json!({
                        "req_0": {
                            "code": 0,
                            "data": {
                                "songList": [{ "songInfo": { "mid": "tx_qt", "name": "晴天", "singer": [{ "name": "周杰伦" }], "interval": 269 } }]
                            }
                        }
                    }))
                }
                _ => ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": { "code": 0, "data": { "midurlinfo": [] } }
                })),
            }
        })
        .mount(&server)
        .await;

    // Kugou (`kg`) mocks: HAS "晴天" plus an unrelated cover song -> unrelated song must be EXCLUDED by find_track_sources!
    Mock::given(method("GET"))
        .and(path("/song_search_v2"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": {
                "lists": [
                    {
                        "FileHash": "KGHASH001",
                        "SongName": "晴天",
                        "SingerName": "周杰伦",
                        "AlbumName": "叶惠美",
                        "AlbumID": "8801",
                        "Duration": 269
                    },
                    {
                        "FileHash": "KGHASH_UNRELATED",
                        "SongName": "完全无关的翻唱",
                        "SingerName": "路人歌手",
                        "AlbumName": "合集",
                        "AlbumID": "8802",
                        "Duration": 200
                    }
                ]
            }
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v3/album/song"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": {
                "info": [{ "hash": "KGHASH001", "filename": "周杰伦 - 晴天", "duration": 269, "album_id": 8801 }]
            }
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/v3/singer/song"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": {
                "info": [{ "hash": "KGHASH001", "filename": "周杰伦 - 晴天", "duration": 269 }]
            }
        })))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_mock_platforms(
        tmp.path(),
        base.clone(),
        format!("{base}/musicu.fcg"),
        format!("{base}/tx_lyric"),
    );

    // 1. Artist search returns artists cleanly (no longer filtered out!)
    let artist_res = engine
        .search_all_with_sort("周杰伦", 1, SearchType::Artist, None)
        .await
        .unwrap();
    assert!(!artist_res.artists.is_empty());

    // 2. Search sorting: `preferred_source = Some("tx")` makes `tx` come first & win dedup
    let tx_first = engine
        .search_all_with_sort("晴天", 1, SearchType::Music, Some("tx"))
        .await
        .unwrap();
    assert_eq!(tx_first.tracks[0].plugin_id, "tx");
    assert_eq!(tx_first.tracks[0].title, "晴天");

    // 3. Album & artist detail endpoints work across platforms (`wy` & `kg` & `tx`)
    let wy_album = engine
        .get_album_info("wy", r#"{"id":"18907"}"#, 1)
        .await
        .unwrap();
    assert_eq!(wy_album.tracks.len(), 1);
    let wy_artist = engine
        .get_artist_works("wy", r#"{"id":"6452"}"#, 1)
        .await
        .unwrap();
    assert_eq!(wy_artist.tracks.len(), 1);
    let kg_album = engine
        .get_album_info("kg", r#"{"albumid":"8801","title":"叶惠美"}"#, 1)
        .await
        .unwrap();
    assert_eq!(kg_album.tracks[0].plugin_id, "kg");

    // 4. find_track_sources returns ONLY platforms that have the matching song (wy, tx, kg) and excludes unrelated covers
    let wy_track = Track {
        uid: "wy:1001".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "1001".to_string(),
        title: "晴天".to_string(),
        artist: "周杰伦".to_string(),
        album: Some("叶惠美".to_string()),
        duration_sec: Some(269.0),
        artwork_url: None,
        extra_json: r#"{"source":"wy","songmid":"1001"}"#.to_string(),
    };
    let sources = engine.find_track_sources(&wy_track).await.unwrap();
    let source_ids: Vec<&str> = sources.iter().map(|s| s.plugin_id.as_str()).collect();
    assert!(source_ids.contains(&"wy"));
    assert!(source_ids.contains(&"tx"));
    assert!(source_ids.contains(&"kg"));
    assert!(
        sources.iter().all(|s| s.track.title != "完全无关的翻唱"),
        "unrelated candidate result must be filtered out"
    );

    // 5. Strict single-source playback (`resolve_playable_for_source`) does NOT jump from `tx` to `wy`
    let tx_cand = sources.into_iter().find(|s| s.plugin_id == "tx").unwrap().track;
    let strict_err = engine
        .resolve_playable_for_source(&tx_cand, AudioQuality::Standard)
        .await
        .unwrap_err();
    assert!(matches!(strict_err, WhaleError::FallbackExhausted { .. }));

    // Whereas auto mode (`resolve_playable`) falls back to `wy` and succeeds!
    let auto_src = engine
        .resolve_playable(&tx_cand, AudioQuality::Standard)
        .await
        .unwrap();
    assert!(auto_src.fallback_used);
    assert_eq!(auto_src.resolved_plugin_id.as_deref(), Some("wy"));
}

#[tokio::test]
async fn test_qq_search_falls_back_cleanly_on_rate_limit_2001() {
    use whale_core::platforms::qq::QqPlatform;

    let server = MockServer::start().await;
    let base = server.uri();

    // Primary `musicu.fcg` returns rate-limit code 2001.
    Mock::given(method("POST"))
        .and(path("/musicu.fcg"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "req_0": { "code": 2001, "data": { "body": {} } }
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/soso/fcgi-bin/music_search_new_platform"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "song": {
                    "list": [{
                        "fsong": "发如雪",
                        "fsinger": "周杰伦",
                        "f": "718475|发如雪|4558|周杰伦|60671|十一月的萧邦|2426201|299|0|0|0|0|0|0|0|0|0|0|0|0|0027oMO61wWi55|0025NhlN2yWrP4|0024bjiL2aocxT|0|4009"
                    }]
                }
            }
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/soso/fcgi-bin/client_music_search_songlist"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "list": [{
                    "dissid": "3805603854",
                    "dissname": "周杰伦金曲合集",
                    "imgurl": "http://y.gtimg.cn/sheet.jpg",
                    "creator": { "name": "歌单君" },
                    "listennum": 12345
                }]
            }
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/splcloud/fcgi-bin/smartbox_new.fcg"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "singer": {
                    "itemlist": [{
                        "id": "4558",
                        "mid": "0025NhlN2yWrP4",
                        "name": "周杰伦",
                        "pic": "http://y.gtimg.cn/singer.jpg"
                    }]
                },
                "album": {
                    "itemlist": [{
                        "id": "60671",
                        "mid": "0024bjiL2aocxT",
                        "name": "十一月的萧邦",
                        "singer": "周杰伦",
                        "pic": "http://y.gtimg.cn/album.jpg"
                    }]
                }
            }
        })))
        .mount(&server)
        .await;

    let qq = QqPlatform::with_endpoints(
        reqwest::Client::new(),
        format!("{base}/musicu.fcg"),
        format!("{base}/lyric"),
    )
    .with_fallback_base(base);

    let music = qq.search("周杰伦", 1, SearchType::Music, None).await.unwrap();
    assert_eq!(music.tracks.len(), 1);
    assert_eq!(music.tracks[0].raw_id, "0027oMO61wWi55");
    assert_eq!(music.tracks[0].album.as_deref(), Some("十一月的萧邦"));
    assert_eq!(music.tracks[0].duration_sec, Some(299.0));

    let sheets = qq.search("周杰伦", 1, SearchType::Sheet, None).await.unwrap();
    assert_eq!(sheets.sheets.len(), 1);
    assert_eq!(sheets.sheets[0].raw_id, "3805603854");

    let artists = qq.search("周杰伦", 1, SearchType::Artist, None).await.unwrap();
    assert_eq!(artists.artists.len(), 1);
    assert_eq!(artists.artists[0].raw_id, "0025NhlN2yWrP4");
    assert!(artists.artists[0].extra_json.contains("0025NhlN2yWrP4"));

    let albums = qq.search("周杰伦", 1, SearchType::Album, None).await.unwrap();
    assert_eq!(albums.albums.len(), 1);
    assert_eq!(albums.albums[0].raw_id, "0024bjiL2aocxT");
    assert!(albums.albums[0].extra_json.contains("0024bjiL2aocxT"));
}

#[tokio::test]
async fn test_bundled_16_lx_sources_registration_and_all_enabled_defaults() {
    let tmp = TempDir::new().unwrap();
    let cfg = EngineConfig::with_data_dir(tmp.path());
    assert!(cfg.register_builtin_lx_sources);

    let engine = WhaleEngine::new(cfg).unwrap();
    let plugins = engine.list_plugins().unwrap();
    let lx_sources: Vec<_> = plugins
        .into_iter()
        .filter(|p| p.source_kind == "lx_source")
        .collect();
    assert_eq!(lx_sources.len(), 16);
    assert!(
        lx_sources.iter().all(|p| p.enabled),
        "all 16 bundled LX sources must be enabled by default"
    );

    // Manually disabling a bundled LX source persists across relaunches (migration marker prevents override).
    engine.set_plugin_enabled("lx_builtin_fish", false).unwrap();
    let relaunched = WhaleEngine::new(EngineConfig::with_data_dir(tmp.path())).unwrap();
    let fish = relaunched
        .list_plugins()
        .unwrap()
        .into_iter()
        .find(|p| p.id == "lx_builtin_fish")
        .unwrap();
    assert!(!fish.enabled);

    // Deleting a bundled LX source removes it from active list, and restore revives only the deleted one.
    relaunched.remove_plugin("lx_builtin_qingliang").unwrap();
    assert_eq!(
        relaunched
            .list_plugins()
            .unwrap()
            .into_iter()
            .filter(|p| p.source_kind == "lx_source")
            .count(),
        15
    );
    let restored = relaunched.restore_builtin_lx_sources().unwrap();
    assert_eq!(restored, vec!["lx_builtin_qingliang".to_string()]);
    assert_eq!(
        relaunched
            .list_plugins()
            .unwrap()
            .into_iter()
            .filter(|p| p.source_kind == "lx_source")
            .count(),
        16
    );

    // Simulate a legacy DB row from the old "top 4 only" version (`isBuiltinLx` without `defaultEnabledV2`, `enabled = 0`).
    drop(relaunched);
    {
        let conn = rusqlite::Connection::open(tmp.path().join("whalemusic.db")).unwrap();
        conn.execute(
            "UPDATE plugins SET enabled = 0, meta_json = '{\"sourceKind\":\"lx_source\",\"isBuiltinLx\":true}' WHERE id = 'lx_builtin_changqing'",
            [],
        )
        .unwrap();
    }
    let upgraded = WhaleEngine::new(EngineConfig::with_data_dir(tmp.path())).unwrap();
    let changqing = upgraded
        .list_plugins()
        .unwrap()
        .into_iter()
        .find(|p| p.id == "lx_builtin_changqing")
        .unwrap();
    assert!(changqing.enabled, "legacy disabled bundled LX source should upgrade to enabled");
}

#[tokio::test]
async fn test_netease_account_profile_and_incremental_cloud_playlist_sync() {
    let server = MockServer::start().await;
    let base = server.uri();

    Mock::given(method("POST"))
        .and(path("/eapi/nuser/account/get"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "account": { "id": 987654, "vipType": 11 },
            "profile": {
                "userId": 987654,
                "nickname": "鲸听测试号",
                "avatarUrl": "http://p1.music.126.net/avatar.jpg",
                "vipType": 11
            }
        })))
        .mount(&server)
        .await;

    // 网易云需二次校验会员权益有效期（expireTime > now），mock 有效未过期黑胶 VIP
    Mock::given(method("POST"))
        .and(path("/eapi/music-vip-membership/front/vip/info"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "data": {
                "redVipLevel": 4,
                "associator": {
                    "vipCode": 100,
                    "rights": true,
                    "expireTime": chrono::Utc::now().timestamp_millis() + 86_400_000 * 30
                }
            }
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/user/playlist"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "playlist": [{
                "id": 778899,
                "name": "我喜欢的音乐",
                "coverImgUrl": "http://p1.music.126.net/like.jpg",
                "description": "个人收藏红心",
                "playCount": 1200,
                "creator": { "nickname": "鲸听测试号" }
            }]
        })))
        .mount(&server)
        .await;

    Mock::given(method("POST"))
        .and(path("/eapi/v6/playlist/detail"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 200,
            "playlist": {
                "id": 778899,
                "name": "我喜欢的音乐",
                "coverImgUrl": "http://p1.music.126.net/like.jpg",
                "tracks": [
                    {
                        "id": 1001,
                        "name": "晴天",
                        "ar": [{ "name": "周杰伦" }],
                        "al": { "name": "叶惠美", "picUrl": "http://p1.music.126.net/a.jpg" },
                        "dt": 269000
                    },
                    {
                        "id": 1002,
                        "name": "七里香",
                        "ar": [{ "name": "周杰伦" }],
                        "al": { "name": "七里香", "picUrl": "http://p1.music.126.net/b.jpg" },
                        "dt": 299000
                    }
                ]
            }
        })))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_mock_platforms(
        tmp.path(),
        base.clone(),
        format!("{base}/musicu.fcg"),
        format!("{base}/tx_lyric"),
    );

    let mut vars = HashMap::new();
    vars.insert("cookie".to_string(), "MUSIC_U=mock_valid_token_abc".to_string());
    engine.set_plugin_user_vars("wy", vars).unwrap();

    let account = engine.get_platform_account_info("wy").await.unwrap();
    assert!(account.logged_in);
    assert_eq!(account.user_id.as_deref(), Some("987654"));
    assert_eq!(account.nickname.as_deref(), Some("鲸听测试号"));
    assert!(account.is_vip);

    let sheets = engine.list_platform_account_playlists("wy").await.unwrap();
    assert_eq!(sheets.len(), 1);
    assert_eq!(sheets[0].title, "我喜欢的音乐");

    let first_sync = engine.sync_all_platform_playlists("wy").await.unwrap();
    assert_eq!(first_sync.synced_playlists, 1);
    assert_eq!(first_sync.total_tracks, 2);

    // Syncing again updates incrementally by canonical `source_url` without creating duplicates.
    let second_sync = engine.sync_all_platform_playlists("wy").await.unwrap();
    assert_eq!(second_sync.synced_playlists, 1);
    assert_eq!(second_sync.total_tracks, 2);

    let local_playlists = engine.list_playlists().unwrap();
    assert_eq!(local_playlists.len(), 1);
    assert_eq!(local_playlists[0].name, "我喜欢的音乐");
    assert_eq!(local_playlists[0].track_count, 2);
}

struct QqPaginatedSheetResponder;

impl wiremock::Respond for QqPaginatedSheetResponder {
    fn respond(&self, request: &Request) -> ResponseTemplate {
        let body: serde_json::Value = serde_json::from_slice(&request.body).unwrap_or_default();
        let begin = body
            .pointer("/req_0/param/song_begin")
            .and_then(|v| v.as_u64())
            .unwrap_or(0) as usize;
        let total = 250usize;
        let end = (begin + 100).min(total);
        let songs: Vec<serde_json::Value> = (begin..end)
            .map(|idx| {
                serde_json::json!({
                    "id": 10000 + idx,
                    "mid": format!("tx_mid_{idx:04}"),
                    "name": format!("测试曲目 {idx}"),
                    "singer": [{ "name": "周杰伦" }],
                    "album": { "name": "叶惠美", "mid": "alb_001" },
                    "interval": 240
                })
            })
            .collect();

        ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "req_0": {
                "code": 0,
                "data": {
                    "total_song_num": total,
                    "dirinfo": {
                        "id": 987654,
                        "title": "我喜欢的大型歌单",
                        "nickname": "小七测试"
                    },
                    "songlist": songs
                }
            }
        }))
    }
}

#[tokio::test]
async fn test_qq_playlist_pagination_filters_purchased_and_disables_kg_login() {
    let server = MockServer::start().await;
    let base = server.uri();

    // Simulate QQ `uniform_get_Dissinfo` returning at most 100 tracks per request for a 250-song playlist.
    Mock::given(method("POST"))
        .and(path("/musicu.fcg"))
        .respond_with(QqPaginatedSheetResponder)
        .mount(&server)
        .await;

    // Simulate homepage returning both valid "我喜欢" (`id: "123456"`, `type: 0`) and
    // virtual asset "已购音乐" (`id: "0"`, `type: 2`) plus user's created/collected playlists.
    Mock::given(method("GET"))
        .and(path("/rsc/fcgi-bin/fcg_get_profile_homepage.fcg"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "creator": {
                    "nick": "小七测试",
                    "headpic": "http://example.com/avatar.jpg"
                },
                "mymusic": [
                    { "id": "123456", "title": "我喜欢", "type": 0, "picurl": "http://example.com/fav.jpg" },
                    { "id": "0", "title": "已购音乐", "type": 2, "picurl": "" },
                    { "id": "777", "title": "已购数字专辑", "type": 3, "picurl": "" }
                ],
                "mydiss": { "list": [] }
            }
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/rsc/fcgi-bin/fcg_user_created_diss"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": { "disslist": [] }
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/fav/fcgi-bin/fcg_get_profile_order_asset.fcg"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "cdlist": [
                    { "dissid": "888999", "dissname": "收藏大型歌单", "logo": "http://example.com/c.jpg" }
                ]
            }
        })))
        .mount(&server)
        .await;

    let qq = whale_core::platforms::qq::QqPlatform::with_endpoints(
        reqwest::Client::new(),
        format!("{base}/musicu.fcg"),
        format!("{base}/lyric"),
    )
    .with_fallback_base(base.clone());

    let cookie = "uin=o123456789; qm_keyst=Q_H_L_mock_token";
    let sheet = qq
        .get_music_sheet_info(r#"{"id":"987654"}"#, 1, Some(cookie))
        .await
        .unwrap();
    assert_eq!(sheet.tracks.len(), 250);
    assert_eq!(sheet.tracks[0].raw_id, "tx_mid_0000");
    assert_eq!(sheet.tracks[249].raw_id, "tx_mid_0249");

    // Page > 1 stops cleanly with 0 tracks so sync loop doesn't duplicate or over-fetch.
    let page2 = qq
        .get_music_sheet_info(r#"{"id":"987654"}"#, 2, Some(cookie))
        .await
        .unwrap();
    assert!(page2.tracks.is_empty());

    let account_sheets = qq.list_account_playlists(Some(cookie)).await.unwrap();
    assert_eq!(account_sheets.len(), 2);
    assert!(account_sheets.iter().any(|s| s.raw_id == "123456" && s.title == "我喜欢"));
    assert!(account_sheets.iter().any(|s| s.raw_id == "888999"));
    assert!(!account_sheets.iter().any(|s| s.title.contains("已购")));

    // KuGou (`kg`) account login is temporarily disabled even when cookies exist.
    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_builtins(tmp.path());
    let mut kg_vars = HashMap::new();
    kg_vars.insert("cookie".to_string(), "userid=10001; t=kugou_secret".to_string());
    engine.set_plugin_user_vars("kg", kg_vars).unwrap();
    let kg_info = engine.get_platform_account_info("kg").await.unwrap();
    assert!(!kg_info.logged_in);
    assert!(engine.list_platform_account_playlists("kg").await.unwrap().is_empty());
}

#[tokio::test]
async fn test_qq_cloud_cover_normalization_and_backfill() {
    let server = MockServer::start().await;
    let base = server.uri();

    // Dissinfo returns real dirinfo picurl for 11111 and only a song album art for 22222.
    Mock::given(method("POST"))
        .and(path("/musicu.fcg"))
        .respond_with(|req: &Request| {
            let body: serde_json::Value = serde_json::from_slice(&req.body).unwrap_or_default();
            let disstid = body
                .pointer("/req_0/param/disstid")
                .and_then(|v| v.as_i64())
                .unwrap_or(0);
            if disstid == 11111 {
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": {
                        "code": 0,
                        "data": {
                            "dirinfo": {
                                "id": 11111,
                                "title": "我喜欢",
                                "picurl": "//y.gtimg.cn/music/photo_new/real_liked_cover.jpg"
                            },
                            "songlist": []
                        }
                    }
                }))
            } else {
                ResponseTemplate::new(200).set_body_json(serde_json::json!({
                    "req_0": {
                        "code": 0,
                        "data": {
                            "dirinfo": {
                                "id": 22222,
                                "title": "自建空封面歌单",
                                "picurl": ""
                            },
                            "songlist": [{
                                "id": 5001,
                                "mid": "tx_first_song",
                                "name": "晴天",
                                "singer": [{ "name": "周杰伦" }],
                                "album": { "name": "叶惠美", "mid": "000000000000000", "pmid": "alb_yhm_pmid_001" },
                                "interval": 269
                            }]
                        }
                    }
                }))
            }
        })
        .mount(&server)
        .await;

    // Homepage returns dead `cover_like_300.png` for 我喜欢 (11111), empty picurl for 22222,
    // and protocol-relative cover for 33333.
    Mock::given(method("GET"))
        .and(path("/rsc/fcgi-bin/fcg_get_profile_homepage.fcg"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": {
                "creator": { "nick": "小七测试" },
                "mymusic": [
                    { "id": "11111", "title": "我喜欢", "type": 0, "picurl": "http://y.gtimg.cn/mediastyle/y/img/cover_like_300.png" }
                ],
                "mydiss": {
                    "list": [
                        { "dissid": "22222", "title": "自建空封面歌单", "picurl": "" },
                        { "dissid": "33333", "title": "协议省略封面歌单", "picurl": "//y.gtimg.cn/music/photo_new/direct_proto.jpg" }
                    ]
                }
            }
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/rsc/fcgi-bin/fcg_user_created_diss"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": { "disslist": [] }
        })))
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/fav/fcgi-bin/fcg_get_profile_order_asset.fcg"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "code": 0,
            "data": { "cdlist": [] }
        })))
        .mount(&server)
        .await;

    let qq = whale_core::platforms::qq::QqPlatform::with_endpoints(
        reqwest::Client::new(),
        format!("{base}/musicu.fcg"),
        format!("{base}/lyric"),
    )
    .with_fallback_base(base);

    let sheets = qq
        .list_account_playlists(Some("uin=o123456789; qm_keyst=Q_H_L_mock_token"))
        .await
        .unwrap();
    assert_eq!(sheets.len(), 3);

    let liked = sheets.iter().find(|s| s.raw_id == "11111").unwrap();
    assert_eq!(
        liked.cover_url.as_deref(),
        Some("https://y.gtimg.cn/music/photo_new/real_liked_cover.jpg")
    );

    let song_backfilled = sheets.iter().find(|s| s.raw_id == "22222").unwrap();
    assert_eq!(
        song_backfilled.cover_url.as_deref(),
        Some("https://y.gtimg.cn/music/photo_new/T002R300x300M000alb_yhm_pmid_001.jpg")
    );

    let proto_norm = sheets.iter().find(|s| s.raw_id == "33333").unwrap();
    assert_eq!(
        proto_norm.cover_url.as_deref(),
        Some("https://y.gtimg.cn/music/photo_new/direct_proto.jpg")
    );
}


#[test]
fn test_play_history_dedup_and_500_cap() {
    let tmp = TempDir::new().unwrap();
    let engine = new_engine(tmp.path(), 5000);

    let t1 = Track {
        uid: "wy:hist_1".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "hist_1".to_string(),
        title: "曲目一".to_string(),
        artist: "歌手A".to_string(),
        album: None,
        duration_sec: Some(200.0),
        artwork_url: None,
        extra_json: "{}".to_string(),
    };
    let t2 = Track {
        uid: "wy:hist_2".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "hist_2".to_string(),
        title: "曲目二".to_string(),
        artist: "歌手B".to_string(),
        album: None,
        duration_sec: Some(210.0),
        artwork_url: None,
        extra_json: "{}".to_string(),
    };

    engine.record_play_history(&t1).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(5));
    engine.record_play_history(&t2).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(5));
    // Re-playing t1 must move it to the top without creating a duplicate row.
    engine.record_play_history(&t1).unwrap();

    let hist = engine.list_play_history(500).unwrap();
    assert_eq!(hist.len(), 2);
    assert_eq!(hist[0].uid, "wy:hist_1");
    assert_eq!(hist[1].uid, "wy:hist_2");

    // Verify 500-track retention cap.
    for i in 0..505usize {
        let t = Track {
            uid: format!("wy:cap_{i}"),
            plugin_id: "wy".to_string(),
            raw_id: format!("cap_{i}"),
            title: format!("歌曲 {i}"),
            artist: "测试歌手".to_string(),
            album: None,
            duration_sec: Some(180.0),
            artwork_url: None,
            extra_json: "{}".to_string(),
        };
        engine.record_play_history(&t).unwrap();
    }
    let capped = engine.list_play_history(600).unwrap();
    assert_eq!(capped.len(), 500);
    assert_eq!(capped[0].uid, "wy:cap_504");
}

#[tokio::test]
async fn test_stream_cache_offline_reuse_and_count_limit() {
    use whale_core::downloader::StreamCacheManager;
    use whale_core::models::{PlayableSource, StreamCacheLimitMode};

    let server = MockServer::start().await;
    let mut fake_audio = build_minimal_mp3_bytes();
    fake_audio.resize(16 * 1024, 0u8); // 16 KiB valid MP3 payload with ID3 magic header

    Mock::given(method("GET"))
        .and(path("/audio/song1.mp3"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "audio/mpeg")
                .set_body_bytes(fake_audio.clone()),
        )
        .mount(&server)
        .await;

    Mock::given(method("GET"))
        .and(path("/audio/song2.mp3"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "audio/mpeg")
                .set_body_bytes(fake_audio.clone()),
        )
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let cache = StreamCacheManager::new(tmp.path().join("stream_cache"));
    let client = reqwest::Client::new();

    let src1 = PlayableSource {
        uri: format!("{}/audio/song1.mp3", server.uri()),
        is_local: false,
        headers: std::collections::HashMap::new(),
        quality: AudioQuality::High,
        quality_id: Some("320k".to_string()),
        quality_label: Some("极高 320k".to_string()),
        mime_hint: None,
        expires_at_ms: None,
        resolved_plugin_id: Some("wy".to_string()),
        fallback_used: false,
    };
    cache
        .cache_remote_source(
            client.clone(),
            "wy:cache_1".to_string(),
            src1,
            StreamCacheLimitMode::Count,
            1024 * 1024 * 1024,
            1,
        )
        .await;

    let hit1 = cache.lookup("wy:cache_1", AudioQuality::High);
    assert!(hit1.is_some());
    assert_eq!(cache.current_track_count(), 1);
    assert!(cache.current_size_bytes() >= 16 * 1024);

    // Caching a 2nd track under max_tracks=1 must evict the older cached file.
    std::thread::sleep(std::time::Duration::from_millis(20));
    let src2 = PlayableSource {
        uri: format!("{}/audio/song2.mp3", server.uri()),
        is_local: false,
        headers: std::collections::HashMap::new(),
        quality: AudioQuality::High,
        quality_id: Some("320k".to_string()),
        quality_label: Some("极高 320k".to_string()),
        mime_hint: None,
        expires_at_ms: None,
        resolved_plugin_id: Some("wy".to_string()),
        fallback_used: false,
    };
    cache
        .cache_remote_source(
            client,
            "wy:cache_2".to_string(),
            src2,
            StreamCacheLimitMode::Count,
            1024 * 1024 * 1024,
            1,
        )
        .await;

    assert_eq!(cache.current_track_count(), 1);
    assert!(cache.lookup("wy:cache_2", AudioQuality::High).is_some());
}

#[test]
fn test_custom_and_imported_playlist_uses_first_track_artwork_as_cover() {
    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_builtins(tmp.path());

    // 1. 新建自定义歌单初始无封面，添加曲目后应自动采用第一首（最上方）歌曲的封面。
    let created = engine.create_playlist("夜间歌单").unwrap();
    assert_eq!(created.cover_url, None);

    let first_track = Track {
        uid: "wy:top_1".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "top_1".to_string(),
        title: "第一首歌".to_string(),
        artist: "歌手甲".to_string(),
        album: Some("专辑一".to_string()),
        duration_sec: Some(210.0),
        artwork_url: Some("https://img.example.com/first_cover.jpg".to_string()),
        extra_json: "{}".to_string(),
    };
    let second_track = Track {
        uid: "wy:top_2".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "top_2".to_string(),
        title: "第二首歌".to_string(),
        artist: "歌手乙".to_string(),
        album: Some("专辑二".to_string()),
        duration_sec: Some(198.0),
        artwork_url: Some("https://img.example.com/second_cover.jpg".to_string()),
        extra_json: "{}".to_string(),
    };

    engine
        .add_tracks_to_playlist(&created.id, std::slice::from_ref(&first_track))
        .unwrap();
    let list_after_first = engine.list_playlists().unwrap();
    let pl_after_first = list_after_first.iter().find(|p| p.id == created.id).unwrap();
    assert_eq!(
        pl_after_first.cover_url.as_deref(),
        Some("https://img.example.com/first_cover.jpg")
    );

    // 2. 继续追加第二首歌后，封面仍应锁定为最上方（第一首）歌曲的封面。
    engine
        .add_tracks_to_playlist(&created.id, std::slice::from_ref(&second_track))
        .unwrap();
    let list_after_second = engine.list_playlists().unwrap();
    let pl_after_second = list_after_second.iter().find(|p| p.id == created.id).unwrap();
    assert_eq!(
        pl_after_second.cover_url.as_deref(),
        Some("https://img.example.com/first_cover.jpg")
    );
}

#[test]
fn test_playlist_replaces_same_song_different_platform_latest_wins() {
    let tmp = TempDir::new().unwrap();
    let engine = new_engine_with_builtins(tmp.path());
    let pl = engine.create_playlist("同曲换源歌单").unwrap();

    let wy_song_a = Track {
        uid: "wy:song_a".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "song_a".to_string(),
        title: "晴天".to_string(),
        artist: "周杰伦".to_string(),
        album: Some("叶惠美".to_string()),
        duration_sec: Some(269.0),
        artwork_url: Some("https://img.example.com/wy_a.jpg".to_string()),
        extra_json: "{}".to_string(),
    };
    let other_song = Track {
        uid: "kg:song_b".to_string(),
        plugin_id: "kg".to_string(),
        raw_id: "song_b".to_string(),
        title: "七里香".to_string(),
        artist: "周杰伦".to_string(),
        album: Some("七里香".to_string()),
        duration_sec: Some(299.0),
        artwork_url: Some("https://img.example.com/kg_b.jpg".to_string()),
        extra_json: "{}".to_string(),
    };
    let tx_song_a = Track {
        uid: "tx:song_a_qq".to_string(),
        plugin_id: "tx".to_string(),
        raw_id: "song_a_qq".to_string(),
        title: "晴天".to_string(),
        artist: "周杰伦".to_string(),
        album: Some("叶惠美".to_string()),
        duration_sec: Some(269.0),
        artwork_url: Some("https://img.example.com/tx_a.jpg".to_string()),
        extra_json: "{}".to_string(),
    };

    engine
        .add_tracks_to_playlist(&pl.id, &[wy_song_a, other_song])
        .unwrap();
    assert_eq!(engine.get_playlist_tracks(&pl.id).unwrap().len(), 2);

    // 再添加 QQ 音乐版本的同一首「晴天 - 周杰伦」，应覆盖掉网易云版本并维持单版本存在。
    engine.add_tracks_to_playlist(&pl.id, &[tx_song_a]).unwrap();
    let tracks = engine.get_playlist_tracks(&pl.id).unwrap();
    assert_eq!(tracks.len(), 2);
    assert_eq!(tracks[0].uid, "tx:song_a_qq");
    assert_eq!(tracks[0].plugin_id, "tx");
    assert_eq!(tracks[1].uid, "kg:song_b");

    // 首曲封面应同步更新为后添加的 QQ 音乐版本封面。
    let pls = engine.list_playlists().unwrap();
    let updated = pls.iter().find(|p| p.id == pl.id).unwrap();
    assert_eq!(
        updated.cover_url.as_deref(),
        Some("https://img.example.com/tx_a.jpg")
    );
}

#[tokio::test]
async fn test_dynamic_available_qualities_and_auto_highest_resolution() {
    let tmp = TempDir::new().unwrap();
    let engine = new_engine(tmp.path(), 2000);

    let lx_high = make_lx_script(
        "LXHighTier",
        r#"
            const t = info.type;
            if (t === "flac24bit" || t === "master") {
                return Promise.reject(new Error("该曲目暂无母带"));
            }
            if (t === "320k") {
                return "https://m8.music.126.net/high/auto_320.mp3";
            }
            if (t === "128k") {
                return "https://m8.music.126.net/low/auto_128.mp3";
            }
            return null;
        "#,
        r#"{ wy: { name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k", "flac24bit", "master"] } }"#,
    );
    let lx_low_only = make_lx_script(
        "LXLowOnly",
        r#"return "https://m8.music.126.net/only128/song.mp3";"#,
        r#"{ wy: { name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k"] } }"#,
    );

    let m_high = engine.install_plugin_from_code(&lx_high, None).await.unwrap();
    let m_low = engine
        .install_plugin_from_code(&lx_low_only, None)
        .await
        .unwrap();

    let wy_track = Track {
        uid: "wy:dyn_1".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "dyn_1".to_string(),
        title: "夜曲".to_string(),
        artist: "周杰伦".to_string(),
        album: Some("十一月的萧邦".to_string()),
        duration_sec: Some(226.0),
        artwork_url: None,
        extra_json: r#"{"source":"wy","songmid":"dyn_1"}"#.to_string(),
    };

    // 1. 取当前平台已启用音源的并集（排序从高到低）
    let avail = engine.get_available_qualities(&wy_track).await.unwrap();
    let ids: Vec<&str> = avail.iter().map(|q| q.id.as_str()).collect();
    assert_eq!(ids, vec!["master", "flac24bit", "320k", "128k"]);

    // 2. 不设默认档位时从最高档尝试，高档不支持时不误拉黑同源并顺次平滑降级到 320k
    let auto_src = engine
        .resolve_playable_by_quality_id(&wy_track, None, true)
        .await
        .unwrap();
    assert_eq!(auto_src.uri, "https://m8.music.126.net/high/auto_320.mp3");
    assert_eq!(auto_src.quality_id.as_deref(), Some("320k"));
    assert_eq!(auto_src.quality_label.as_deref(), Some("极高 320k"));
    assert_eq!(auto_src.quality, AudioQuality::High);

    // 3. 手动指定 128k 精确命中
    let manual_128 = engine
        .resolve_playable_by_quality_id(&wy_track, Some("128k"), true)
        .await
        .unwrap();
    assert_eq!(manual_128.quality_id.as_deref(), Some("128k"));
    assert_eq!(manual_128.quality_label.as_deref(), Some("标准 128k"));

    // 4. 仅启用 128k 音源时，动态识别结果仅剩 ["128k"]
    engine.set_plugin_enabled(&m_high.id, false).unwrap();
    let avail_low = engine.get_available_qualities(&wy_track).await.unwrap();
    let low_ids: Vec<&str> = avail_low.iter().map(|q| q.id.as_str()).collect();
    assert_eq!(low_ids, vec!["128k"]);
    let low_src = engine
        .resolve_playable_by_quality_id(&wy_track, None, false)
        .await
        .unwrap();
    assert_eq!(low_src.resolved_plugin_id.as_deref(), Some(m_low.id.as_str()));
    assert_eq!(low_src.quality_id.as_deref(), Some("128k"));
}

// 失败事件直接给出原因，期限到达后终止断言，避免等待已不可能到达的完成事件。
async fn expect_download_completed(
    rx: &mut tokio::sync::broadcast::Receiver<whale_core::WhaleEvent>,
    expected_id: &str,
) {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    loop {
        let event = tokio::time::timeout_at(deadline, rx.recv()).await
            .expect("等待下载完成超时").expect("下载事件接收失败");
        if let whale_core::WhaleEvent::DownloadStateChanged { task_id, state, error, .. } = event {
            if task_id != expected_id { continue; }
            match state {
                DownloadState::Completed => return,
                DownloadState::Failed | DownloadState::Cancelled => panic!("下载未完成：{error:?}"),
                _ => {}
            }
        }
    }
}

#[tokio::test]
async fn test_download_quality_upgrade_replaces_lower_quality_file_and_record() {
    let server = MockServer::start().await;
    let mp3_bytes = download_mp3_sample(false);
    let flac_bytes = build_minimal_flac_bytes();

    Mock::given(method("GET"))
        .and(path("/audio_low.mp3"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(mp3_bytes))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/audio_high.mp3"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(download_mp3_sample(true)))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/audio_super.flac"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(flac_bytes))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let dl_dir = tmp.path().join("downloads");
    let engine = new_engine_with_builtins(tmp.path());

    let lx_code = make_lx_script(
        "LXDownloadUpgrade",
        &format!(
            r#"
            const t = String((info && info.type) || "").toLowerCase();
            if (t === "flac" || t === "flac24bit") return "{base}/audio_super.flac";
            if (t === "320k") return "{base}/audio_high.mp3";
            return "{base}/audio_low.mp3";
            "#,
            base = server.uri()
        ),
        r#"{ wy: { name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k", "flac"] } }"#,
    );
    engine.install_plugin_from_code(&lx_code, None).await.unwrap();

    let track = Track {
        uid: "wy:upgrade_01".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "upgrade_01".to_string(),
        title: "兰亭序".to_string(),
        artist: "周杰伦".to_string(),
        album: Some("魔杰座".to_string()),
        duration_sec: Some(10.0),
        artwork_url: None,
        extra_json: r#"{"source":"wy","songmid":"upgrade_01"}"#.to_string(),
    };

    // 1. 先下载标准音质（Low -> .mp3）
    let mut rx = engine.subscribe_events();
    let low_tasks = engine
        .enqueue_download(
            vec![track.clone()],
            AudioQuality::Low,
            Some(dl_dir.to_string_lossy().into_owned()),
        )
        .await
        .unwrap();
    assert_eq!(low_tasks.len(), 1);
    let low_id = low_tasks[0].id.clone();

    expect_download_completed(&mut rx, &low_id).await;
    let after_low = engine.list_downloads().unwrap();
    assert_eq!(after_low.len(), 1);
    assert_eq!(after_low[0].quality, AudioQuality::Low);
    let low_path = after_low[0].final_path.clone().unwrap();
    assert!(Path::new(&low_path).exists());

    // 2. 再下载极高音质（High -> 同扩展名 .mp3），应自动替换原标准版任务且保留干净文件名
    let high_tasks = engine
        .enqueue_download(
            vec![track.clone()],
            AudioQuality::High,
            Some(dl_dir.to_string_lossy().into_owned()),
        )
        .await
        .unwrap();
    let high_id = high_tasks[0].id.clone();
    expect_download_completed(&mut rx, &high_id).await;
    let after_high = engine.list_downloads().unwrap();
    assert_eq!(after_high.len(), 1);
    assert_eq!(after_high[0].quality, AudioQuality::High);
    let high_path = after_high[0].final_path.clone().unwrap();
    assert_eq!(high_path, low_path, "同扩展名升级应回迁到无编号标准文件名");
    assert!(Path::new(&high_path).exists());

    // 3. 再下载无损音质（Super -> 跨扩展名 .flac），应自动删除旧 .mp3 文件与旧记录
    let super_tasks = engine
        .enqueue_download(
            vec![track],
            AudioQuality::Super,
            Some(dl_dir.to_string_lossy().into_owned()),
        )
        .await
        .unwrap();
    let super_id = super_tasks[0].id.clone();
    expect_download_completed(&mut rx, &super_id).await;
    let after_super = engine.list_downloads().unwrap();
    assert_eq!(after_super.len(), 1);
    assert_eq!(after_super[0].quality, AudioQuality::Super);
    let super_path = after_super[0].final_path.clone().unwrap();
    assert!(super_path.ends_with(".flac"));
    assert!(Path::new(&super_path).exists());
    assert!(
        !Path::new(&high_path).exists(),
        "升级至无损后旧 mp3 文件应已被自动删除"
    );
}

#[tokio::test]
async fn test_concurrent_lx_race_and_coarse_quality_stream_cache_fast_hit() {
    let server = MockServer::start().await;
    // 以真实帧时长验证缓存命中，避免把短音频扩容成伪造的长歌。
    let mp3_bytes = download_mp3_sample(false);

    // 模拟高优先级音源响应极慢（1500ms），低优先级音源秒回（0ms）
    Mock::given(method("GET"))
        .and(path("/slow_lx_api"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_delay(Duration::from_millis(1500))
                .set_body_json(serde_json::json!({ "url": format!("{}/audio_slow.mp3", server.uri()) })),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/fast_lx_api"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_json(serde_json::json!({ "url": format!("{}/audio_fast.mp3", server.uri()) })),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/audio_fast.mp3"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(mp3_bytes))
        .mount(&server)
        .await;

    // 内置 wy 返回试听片段，强制回退 LX 音源
    Mock::given(method("POST"))
        .and(path("/eapi/song/enhance/player/url"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": [{ "url": "http://m7c.music.126.net/trial.mp3", "freeTrialInfo": { "start": 0, "end": 30 } }]
        })))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let base = server.uri();
    let engine = new_engine_with_mock_platforms(
        tmp.path(),
        base.clone(),
        format!("{base}/musicu.fcg"),
        format!("{base}/tx_lyric"),
    );

    let slow_lx = format!(
        r#"
/**
 * @name LXSlow
 * @version 1.0.0
 * @author Test
 */
const {{ EVENT_NAMES, on, send, request }} = globalThis.lx;
on(EVENT_NAMES.request, async () => {{
  const res = await new Promise((resolve, reject) => {{
    request("{base}/slow_lx_api", {{ method: "GET" }}, (err, resp) => {{
      if (err) reject(err); else resolve(resp.body);
    }});
  }});
  return res && res.url ? res.url : null;
}});
send(EVENT_NAMES.inited, {{
  openDevTools: false,
  sources: {{ wy: {{ name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k"] }} }}
}});
"#
    );
    let fast_lx = format!(
        r#"
/**
 * @name LXFast
 * @version 1.0.0
 * @author Test
 */
const {{ EVENT_NAMES, on, send, request }} = globalThis.lx;
on(EVENT_NAMES.request, async () => {{
  const res = await new Promise((resolve, reject) => {{
    request("{base}/fast_lx_api", {{ method: "GET" }}, (err, resp) => {{
      if (err) reject(err); else resolve(resp.body);
    }});
  }});
  return res && res.url ? res.url : null;
}});
send(EVENT_NAMES.inited, {{
  openDevTools: false,
  sources: {{ wy: {{ name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k"] }} }}
}});
"#
    );

    let m_slow = engine.install_plugin_from_code(&slow_lx, None).await.unwrap();
    let m_fast = engine.install_plugin_from_code(&fast_lx, None).await.unwrap();
    assert!(m_slow.priority < m_fast.priority);

    let track = Track {
        uid: "wy:race_fast_01".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "race_fast_01".to_string(),
        title: "七里香".to_string(),
        artist: "周杰伦".to_string(),
        album: Some("七里香".to_string()),
        duration_sec: Some(10.0),
        artwork_url: None,
        extra_json: r#"{"source":"wy","songmid":"race_fast_01"}"#.to_string(),
    };

    // 1. 并发竞速应在远低于慢源 1500ms 的时间内由快源胜出
    let started = std::time::Instant::now();
    let src = engine
        .resolve_playable_by_quality_id(&track, Some("low"), true)
        .await
        .unwrap();
    let elapsed = started.elapsed();
    assert_eq!(src.resolved_plugin_id.as_deref(), Some(m_fast.id.as_str()));
    assert!(
        elapsed < Duration::from_millis(1200),
        "并发竞速不应等待慢源 1500ms，实际耗时 {:?}",
        elapsed
    );

    // 2. 等待后台静默缓存完成后，再次以默认粗粒度档位("low")解析应直接命中本地流缓存
    let mut hit_cache = false;
    for _ in 0..30 {
        tokio::time::sleep(Duration::from_millis(80)).await;
        let second = engine
            .resolve_playable_by_quality_id(&track, Some("low"), true)
            .await
            .unwrap();
        if second.is_local && second.resolved_plugin_id.as_deref() == Some("stream_cache") {
            hit_cache = true;
            break;
        }
    }
    assert!(hit_cache, "常规按默认音质档位二次播放应命中本地 stream_cache 毫秒起播");
}

#[tokio::test]
async fn test_remove_local_track_keep_or_delete_file() {
    let tmp = TempDir::new().unwrap();
    let engine = new_engine(tmp.path(), 5000);
    let music_dir = tmp.path().join("local_music");
    std::fs::create_dir_all(&music_dir).unwrap();

    let mp3_keep = music_dir.join("keep_me.mp3");
    let mp3_del = music_dir.join("delete_me.mp3");
    std::fs::write(&mp3_keep, build_minimal_mp3_bytes()).unwrap();
    std::fs::write(&mp3_del, build_minimal_mp3_bytes()).unwrap();

    let scanned = engine
        .scan_local_directory(music_dir.to_str().unwrap())
        .unwrap();
    assert_eq!(scanned.len(), 2);

    // 仅移除数据库记录时保留原文件
    engine
        .remove_local_track(mp3_keep.to_str().unwrap(), false)
        .unwrap();
    assert!(mp3_keep.exists(), "delete_file=false 时应保留磁盘文件");
    assert_eq!(engine.list_local_tracks().unwrap().len(), 1);

    // 同步删除文件时应同时移除磁盘文件与记录
    engine
        .remove_local_track(mp3_del.to_str().unwrap(), true)
        .unwrap();
    assert!(!mp3_del.exists(), "delete_file=true 时应删除磁盘文件");
    assert!(engine.list_local_tracks().unwrap().is_empty());
}

#[tokio::test]
async fn test_delete_download_task_keep_or_delete_file() {
    let tmp = TempDir::new().unwrap();
    let server = MockServer::start().await;
    let base = server.uri();
    let mp3_bytes = download_mp3_sample(false);
    Mock::given(method("GET"))
        .and(path("/dl/song.mp3"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_bytes(mp3_bytes)
                .insert_header("content-type", "audio/mpeg"),
        )
        .mount(&server)
        .await;

    let engine = new_engine(tmp.path(), 5000);
    let lx_code = format!(
        r#"
/**
 * @name DLTestLX
 * @version 1.0.0
 * @author Test
 */
const {{ EVENT_NAMES, on, send }} = globalThis.lx;
on(EVENT_NAMES.request, async () => "{base}/dl/song.mp3");
send(EVENT_NAMES.inited, {{
  openDevTools: false,
  sources: {{ wy: {{ name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k"] }} }}
}});
"#
    );
    engine.install_plugin_from_code(&lx_code, None).await.unwrap();

    let t1 = Track {
        uid: "wy:dl_del_1".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "dl_del_1".to_string(),
        title: "KeepFileSong".to_string(),
        artist: "Tester".to_string(),
        album: Some("Album".to_string()),
        artwork_url: None,
        duration_sec: Some(10.0),
        extra_json: "{}".to_string(),
    };
    let t2 = Track {
        uid: "wy:dl_del_2".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "dl_del_2".to_string(),
        title: "DeleteFileSong".to_string(),
        artist: "Tester".to_string(),
        album: Some("Album".to_string()),
        artwork_url: None,
        duration_sec: Some(10.0),
        extra_json: "{}".to_string(),
    };

    let dl_dir = tmp.path().join("downloads");
    let tasks = engine
        .enqueue_download(
            vec![t1.clone(), t2.clone()],
            AudioQuality::Low,
            Some(dl_dir.to_string_lossy().to_string()),
        )
        .await
        .unwrap();
    assert_eq!(tasks.len(), 2);

    // 等待两首下载全部完成
    let mut final_tasks = Vec::new();
    for _ in 0..40 {
        tokio::time::sleep(Duration::from_millis(50)).await;
        let list = engine.list_downloads().unwrap();
        if list.len() == 2 && list.iter().all(|d| d.state == DownloadState::Completed) {
            final_tasks = list;
            break;
        }
    }
    assert_eq!(final_tasks.len(), 2);

    let d1 = final_tasks.iter().find(|d| d.track_uid == t1.uid).unwrap();
    let d2 = final_tasks.iter().find(|d| d.track_uid == t2.uid).unwrap();
    let p1 = Path::new(d1.final_path.as_deref().unwrap()).to_path_buf();
    let p2 = Path::new(d2.final_path.as_deref().unwrap()).to_path_buf();
    assert!(p1.exists() && p2.exists());

    // 1. 仅删下载记录：保留文件与 tracks 表元数据
    engine.delete_download_task(&d1.id, false).await.unwrap();
    assert!(p1.exists(), "delete_file=false 时应保留已下载音频");
    assert!(engine.get_track(&t1.uid).unwrap().is_some());

    // 2. 删除记录与文件：删除音频文件但仍保留 tracks 表元数据供歌单/收藏引用
    engine.delete_download_task(&d2.id, true).await.unwrap();
    assert!(!p2.exists(), "delete_file=true 时应删除已下载音频");
    assert!(engine.get_track(&t2.uid).unwrap().is_some());
    assert!(engine.list_downloads().unwrap().is_empty());
}

#[tokio::test]
async fn test_standard_quality_never_upgrades_to_lossless_and_scores_rank_lx_sources() {
    let server = MockServer::start().await;

    // 模拟官方 wy 返回无损 FLAC（用户设置高品质时绝不能越级跳无损）
    Mock::given(method("POST"))
        .and(path("/eapi/song/enhance/player/url"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "data": [{ "url": "http://m7c.music.126.net/over_tier.flac", "type": "flac", "br": 999000 }]
        })))
        .mount(&server)
        .await;

    let tmp = TempDir::new().unwrap();
    let base = server.uri();
    let engine = new_engine_with_mock_platforms(
        tmp.path(),
        base.clone(),
        format!("{base}/musicu.fcg"),
        format!("{base}/tx_lyric"),
    );

    // 安装两个支持 wy + tx 的 LX 音源：A 初始优先级更高（priority 更小），但故意让 A 在 wy 上报错失败
    let lx_a = r#"
/**
 * @name LXScoreA
 * @version 1.0.0
 * @author Test
 */
const { EVENT_NAMES, on, send } = globalThis.lx;
on(EVENT_NAMES.request, async ({ source, info }) => {
  if (source === 'wy') {
    throw new Error('simulated upstream error');
  }
  return `https://cdn.example.com/a/${source}/${info.type}.mp3`;
});
send(EVENT_NAMES.inited, {
  openDevTools: false,
  sources: {
    wy: { name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k", "flac"] },
    tx: { name: "QQ", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k", "flac"] }
  }
});
"#;
    let lx_b = r#"
/**
 * @name LXScoreB
 * @version 1.0.0
 * @author Test
 */
const { EVENT_NAMES, on, send } = globalThis.lx;
on(EVENT_NAMES.request, async ({ source, info }) => {
  return `https://cdn.example.com/b/${source}/${info.type}.mp3`;
});
send(EVENT_NAMES.inited, {
  openDevTools: false,
  sources: {
    wy: { name: "网易云", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k", "flac"] },
    tx: { name: "QQ", type: "music", actions: ["musicUrl"], qualitys: ["128k", "320k", "flac"] }
  }
});
"#;

    let meta_a = engine.install_plugin_from_code(lx_a, None).await.unwrap();
    let meta_b = engine.install_plugin_from_code(lx_b, None).await.unwrap();
    assert!(meta_a.priority < meta_b.priority);

    let track_wy = Track {
        uid: "wy:std_cap_01".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "std_cap_01".to_string(),
        title: "晴天".to_string(),
        artist: "周杰伦".to_string(),
        album: None,
        duration_sec: Some(269.0),
        artwork_url: None,
        extra_json: r#"{"source":"wy","songmid":"std_cap_01"}"#.to_string(),
    };

    // 1. 以「高品质（standard）」解析：绝不能跳无损 FLAC，且应由 LX B 返回 320k MP3（方案 A）
    let resolved = engine
        .resolve_playable_by_quality_id(&track_wy, Some("standard"), true)
        .await
        .unwrap();
    assert_ne!(
        resolved.quality,
        AudioQuality::Super,
        "设置高品质时严禁越级返回无损音质"
    );
    assert_eq!(resolved.quality, AudioQuality::High);
    assert_eq!(resolved.quality_id.as_deref(), Some("320k"));
    assert_eq!(resolved.resolved_plugin_id.as_deref(), Some(meta_b.id.as_str()));

    // 2. 查看三平台评分列表（方案 B：仅展示 LX 音源，且 wy 上 B 评分高于报错的 A，tx 上 A/B 分数不受 wy 影响）
    let groups = engine.list_platform_source_scores().unwrap();
    assert_eq!(groups.len(), 3);
    assert_eq!(
        groups.iter().map(|g| g.platform_id.as_str()).collect::<Vec<_>>(),
        vec!["wy", "tx", "kg"]
    );
    let wy_group = groups.iter().find(|g| g.platform_id == "wy").unwrap();
    let tx_group = groups.iter().find(|g| g.platform_id == "tx").unwrap();
    assert!(wy_group.sources.iter().all(|s| s.source_id != "wy"));
    let wy_a = wy_group.sources.iter().find(|s| s.source_id == meta_a.id).unwrap();
    let wy_b = wy_group.sources.iter().find(|s| s.source_id == meta_b.id).unwrap();
    assert!(
        wy_b.total_score > wy_a.total_score,
        "wy 上成功的 B({:.1}) 评分应高于报错的 A({:.1})",
        wy_b.total_score,
        wy_a.total_score
    );
    assert_eq!(wy_group.sources[0].source_id, meta_b.id);

    let tx_a = tx_group.sources.iter().find(|s| s.source_id == meta_a.id).unwrap();
    let tx_b = tx_group.sources.iter().find(|s| s.source_id == meta_b.id).unwrap();
    assert!(
        (tx_a.total_score - tx_b.total_score).abs() < 0.01,
        "wy 平台报错不应影响 tx 平台上的评分"
    );

    // 3. 验证流缓存上限保护与损坏文件自动清理
    let cache_dir = tmp.path().join("stream_cache");
    let cache_mgr = whale_core::downloader::StreamCacheManager::new(cache_dir.clone());
    // 写入合法 FLAC 无损缓存：当请求 standard（上限 High）时不应越级命中该无损缓存
    let mut flac_bytes = b"fLaC".to_vec();
    flac_bytes.resize(16 * 1024, 0u8);
    Mock::given(method("GET"))
        .and(path("/valid.flac"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "audio/flac")
                .set_body_bytes(flac_bytes),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/bad_html.flac"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "audio/flac")
                .set_body_bytes(b"<html><body>403 Forbidden</body></html>".repeat(400)),
        )
        .mount(&server)
        .await;

    let http = reqwest::Client::new();
    let flac_src = whale_core::models::PlayableSource {
        uri: format!("{}/valid.flac", server.uri()),
        is_local: false,
        headers: std::collections::HashMap::new(),
        quality: AudioQuality::Super,
        quality_id: Some("flac".to_string()),
        quality_label: Some("无损 FLAC".to_string()),
        mime_hint: Some("audio/flac".to_string()),
        resolved_plugin_id: Some(meta_b.id.clone()),
        fallback_used: false,
        expires_at_ms: None,
    };
    cache_mgr
        .cache_remote_source(
            http.clone(),
            "wy:cap_cache_test".to_string(),
            flac_src,
            whale_core::models::StreamCacheLimitMode::Bytes,
            1024 * 1024 * 1024,
            100,
        )
        .await;
    assert!(
        cache_mgr
            .lookup_with_cap("wy:cap_cache_test", AudioQuality::Standard, Some(AudioQuality::High))
            .is_none(),
        "高品质上限不得越级命中已缓存的无损 FLAC"
    );
    assert!(
        cache_mgr
            .lookup_with_cap("wy:cap_cache_test", AudioQuality::Super, Some(AudioQuality::Super))
            .is_some(),
        "选择无损时应正常命中无损缓存"
    );

    // 伪装成音频的 HTML 响应不得落盘缓存
    let bad_src = whale_core::models::PlayableSource {
        uri: format!("{}/bad_html.flac", server.uri()),
        is_local: false,
        headers: std::collections::HashMap::new(),
        quality: AudioQuality::Super,
        quality_id: Some("flac".to_string()),
        quality_label: Some("无损 FLAC".to_string()),
        mime_hint: Some("audio/flac".to_string()),
        resolved_plugin_id: Some(meta_b.id.clone()),
        fallback_used: false,
        expires_at_ms: None,
    };
    cache_mgr
        .cache_remote_source(
            http,
            "wy:corrupt_cache_test".to_string(),
            bad_src,
            whale_core::models::StreamCacheLimitMode::Bytes,
            1024 * 1024 * 1024,
            100,
        )
        .await;
    assert!(
        cache_mgr.lookup("wy:corrupt_cache_test", AudioQuality::Super).is_none(),
        "HTML 伪装响应必须被魔数校验拦截，不得写入流缓存"
    );

    // 4. 重置评分后 wy 平台恢复初始一致分
    engine.reset_source_scores(Some("wy")).unwrap();
    let after_reset = engine.list_platform_source_scores().unwrap();
    let wy_reset = after_reset.iter().find(|g| g.platform_id == "wy").unwrap();
    let wy_a2 = wy_reset.sources.iter().find(|s| s.source_id == meta_a.id).unwrap();
    let wy_b2 = wy_reset.sources.iter().find(|s| s.source_id == meta_b.id).unwrap();
    assert!((wy_a2.total_score - wy_b2.total_score).abs() < 0.01);
}

#[test]
fn score_candidate_rejects_short_duration_mismatch() {
    let target = Track {
        uid: "tx:target_432".to_string(),
        plugin_id: "tx".to_string(),
        raw_id: "target_432".to_string(),
        title: "风华正茂".to_string(),
        artist: "门尼".to_string(),
        album: Some("风华正茂".to_string()),
        duration_sec: Some(272.0), // 4:32
        artwork_url: None,
        extra_json: "{}".to_string(),
    };
    let short_wrong = Track {
        uid: "wy:short_100".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "short_100".to_string(),
        title: "风华正茂".to_string(),
        artist: "门尼".to_string(),
        album: Some("风华正茂".to_string()),
        duration_sec: Some(60.0), // 1:00
        artwork_url: None,
        extra_json: "{}".to_string(),
    };
    let full_match = Track {
        uid: "wy:full_431".to_string(),
        plugin_id: "wy".to_string(),
        raw_id: "full_431".to_string(),
        title: "风华正茂".to_string(),
        artist: "门尼".to_string(),
        album: Some("风华正茂".to_string()),
        duration_sec: Some(271.0), // 4:31
        artwork_url: None,
        extra_json: "{}".to_string(),
    };
    assert_eq!(
        whale_core::resolver::score_candidate(&target, &short_wrong),
        0,
        "同歌名同歌手但时长为 1:00 vs 4:32 不应视为有效匹配"
    );
    assert!(
        whale_core::resolver::score_candidate(&target, &full_match) >= 95,
        "时长吻合的完整歌曲应保持高匹配分"
    );
}
