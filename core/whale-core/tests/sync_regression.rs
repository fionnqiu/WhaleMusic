use tempfile::NamedTempFile;
use whale_core::logging::RedactingLogBuffer;
use whale_core::models::{AppSettings, LocalTrack, Track};
use whale_core::storage::Database;
use whale_core::sync::SyncManager;

fn manager(db: &Database) -> SyncManager {
    let (events, _) = tokio::sync::broadcast::channel(4);
    SyncManager::new(db.clone(), reqwest::Client::new(), RedactingLogBuffer::new(events))
}

fn song(platform: &str) -> Track {
    Track {
        uid: format!("{platform}:1"),
        plugin_id: platform.into(),
        raw_id: "1".into(),
        title: "鲸落".into(),
        artist: "甲 / 乙".into(),
        album: None,
        duration_sec: Some(180.0),
        artwork_url: Some(format!("https://example.org/{platform}")),
        extra_json: "{}".into(),
    }
}

#[test]
fn versions_converge_with_original_position_and_cover() {
    // 固定双方离线编辑的逻辑时间，覆盖同毫秒冲突及两种交换方向。
    for (delta, expected) in [(0, "wy"), (1, "tx")] {
        for reverse in [false, true] {
            let a = Database::open_in_memory().unwrap();
            let b = Database::open_in_memory().unwrap();
            a.create_playlist("p", "歌单", None, None).unwrap();
            a.add_tracks_to_playlist("p", &[song("wy")]).unwrap();
            let mut other = a.export_sync_snapshot().unwrap();
            other.tracks[0] = song("tx");
            other.playlist_tracks[0].track_uid = "tx:1".into();
            other.playlist_tracks[0].position = 4;
            other.playlist_tracks[0].added_at += delta;
            b.merge_sync_snapshot(&other).unwrap();
            let (host, peer) = if reverse { (&b, &a) } else { (&a, &b) };
            for _ in 0..3 {
                host.merge_sync_snapshot(&peer.export_sync_snapshot().unwrap()).unwrap();
                peer.merge_sync_snapshot(&host.export_sync_snapshot().unwrap()).unwrap();
                for db in [&a, &b] {
                    let tracks = db.get_playlist_tracks("p").unwrap();
                    assert_eq!(tracks.len(), 1);
                    assert_eq!(tracks[0].plugin_id, expected);
                    let snapshot = db.export_sync_snapshot().unwrap();
                    let member = snapshot.playlist_tracks.iter().find(|m| m.deleted_at.is_none()).unwrap();
                    assert_eq!(member.position, 0);
                    assert_eq!(snapshot.playlists[0].cover_url, song(expected).artwork_url);
                    assert_eq!(snapshot.playlists[0].updated_at, other.playlists[0].updated_at);
                }
            }
        }
    }
}

#[test]
fn concurrent_first_tracks_keep_the_same_cover_on_both_devices() {
    let a = Database::open_in_memory().unwrap();
    let b = Database::open_in_memory().unwrap();
    a.create_playlist("p", "歌单", None, None).unwrap();
    a.add_tracks_to_playlist("p", &[song("wy")]).unwrap();
    let mut other = a.export_sync_snapshot().unwrap();
    other.tracks[0] = song("tx");
    other.tracks[0].title = "另一首".into();
    other.playlist_tracks[0].track_uid = "tx:1".into();
    b.merge_sync_snapshot(&other).unwrap();
    a.merge_sync_snapshot(&b.export_sync_snapshot().unwrap()).unwrap();
    b.merge_sync_snapshot(&a.export_sync_snapshot().unwrap()).unwrap();
    for db in [&a, &b] {
        let tracks = db.get_playlist_tracks("p").unwrap();
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].uid, "wy:1");
        assert_eq!(db.list_playlists().unwrap()[0].cover_url, song("wy").artwork_url);
    }
}

#[test]
fn device_paths_stay_local_and_missing_files_are_reported() {
    let src = Database::open_in_memory().unwrap();
    let dst = Database::open_in_memory().unwrap();
    let mut local = song("local");
    local.uid = "local:/foreign/music.mp3".into();
    local.raw_id = "/foreign/music.mp3".into();
    local.extra_json = r#"{"localPath":"/foreign/music.mp3"}"#.into();
    src.toggle_favorite(&local).unwrap();
    src.save_settings(&AppSettings { download_dir: "/foreign".into(), ..Default::default() }).unwrap();
    dst.save_settings(&AppSettings { download_dir: "/mine".into(), ..Default::default() }).unwrap();
    let mut snapshot = src.export_sync_snapshot().unwrap();
    assert!(!serde_json::to_string(&snapshot).unwrap().contains("/foreign"));
    // 模拟旧设备仍发送完整路径。
    local.uid = "download:other".into();
    snapshot.favorites[0].track_uid = local.uid.clone();
    snapshot.tracks[0] = local;
    snapshot.settings[0].updated_at += 10000;
    snapshot.settings[0].value_json = serde_json::to_string(&src.get_settings().unwrap()).unwrap();
    let result = dst.merge_sync_report(&snapshot).unwrap();
    assert_eq!(result.missing_files, 1);
    assert_eq!(result.skipped_favorites, 1);
    assert_eq!(result.counts.settings, 1);
    assert_eq!(dst.get_settings().unwrap().download_dir, "/mine");
    assert!(dst.list_favorites().unwrap().is_empty());

    let file = NamedTempFile::new().unwrap();
    let path = file.path().to_string_lossy().into_owned();
    dst.upsert_local_track(&LocalTrack {
        id: "here".into(),
        file_path: path.clone(),
        title: "鲸落".into(),
        artist: "甲、乙".into(),
        album: None,
        duration_sec: Some(180.0),
        file_size: 0,
        mtime: 0,
        format: "mp3".into(),
    }).unwrap();
    assert_eq!(dst.merge_sync_report(&snapshot).unwrap().counts.favorites, 1);
    assert_eq!(dst.merge_sync_report(&snapshot).unwrap().counts.favorites, 0);
    let favorites = dst.list_favorites().unwrap();
    assert_eq!(favorites.len(), 1);
    assert_eq!(favorites[0].uid, "local:here");
    assert_eq!(favorites[0].raw_id, path);
    assert!(!favorites[0].extra_json.contains("/foreign"));
}

#[test]
fn backup_counts_only_committed_records_and_respects_deletions() {
    let db = Database::open_in_memory().unwrap();
    let sync = manager(&db);
    let file = NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    db.create_playlist("p", "歌单", None, None).unwrap();
    db.add_tracks_to_playlist("p", &[song("wy")]).unwrap();
    db.toggle_favorite(&song("wy")).unwrap();
    sync.export_backup(path, None).unwrap();
    let fresh = manager(&Database::open_in_memory().unwrap());
    let (summary, report) = fresh.import_backup_report(path, None).unwrap();
    assert_eq!((summary.playlists_count, report.playlist_tracks, summary.favorites_count), (1, 1, 1));
    assert_eq!(fresh.import_backup(path, None).unwrap().favorites_count, 0);
    db.soft_delete_playlist("p").unwrap();
    db.toggle_favorite(&song("wy")).unwrap();
    let (summary, report) = sync.import_backup_report(path, None).unwrap();
    assert_eq!((summary.playlists_count, report.playlist_tracks, summary.favorites_count), (0, 0, 0));
    assert_eq!((report.skipped_playlists, report.skipped_tracks, report.skipped_favorites), (1, 1, 1));
    assert!(db.list_playlists().unwrap().is_empty());
    assert!(db.list_favorites().unwrap().is_empty());
}

#[tokio::test]
async fn restarted_host_observes_committed_exchange() {
    let db = Database::open_in_memory().unwrap();
    let host = manager(&db);
    let peer_db = Database::open_in_memory().unwrap();
    let peer = manager(&peer_db);
    assert!(peer.sync_with_lan_peer("123456").await.unwrap_err().to_string().contains("完整配对信息"));
    host.start_lan_sync_host().await.unwrap();
    let mut info = host.start_lan_sync_host().await.unwrap();
    info.host_ip = "127.0.0.1".into();
    peer_db.toggle_favorite(&song("tx")).unwrap();
    peer.sync_with_lan_peer(&serde_json::to_string(&info).unwrap()).await.unwrap();
    let progress = host.lan_host_progress().unwrap();
    assert_eq!(progress.revision, 1);
    assert_eq!(progress.latest.unwrap().counts.favorites, 1);
    assert_eq!(db.list_favorites().unwrap().len(), 1);
    host.stop_lan_sync_host().await.unwrap();
    assert!(host.lan_host_progress().is_none());
}
