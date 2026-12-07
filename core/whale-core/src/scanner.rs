use crate::error::WhaleError;
use crate::models::{LocalScanProgress, LocalTrack, WhaleEvent};
use crate::storage::Database;
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::tag::Accessor;
use std::path::Path;
use std::time::UNIX_EPOCH;
use tokio::sync::broadcast;
use uuid::Uuid;
use walkdir::WalkDir;

const AUDIO_EXTENSIONS: &[&str] = &[
    "mp3", "flac", "m4a", "mp4", "ogg", "opus", "wav", "aac", "alac", "aiff",
];

/// Recursively scans `dir_path` for local audio files, extracts metadata via
/// `lofty` (falling back to `"Artist - Title"` filename parsing), updates SQLite,
/// prunes deleted files under that directory, and emits `LocalScanProgress`.
pub fn scan_directory(
    db: &Database,
    dir_path: &str,
    event_tx: &broadcast::Sender<WhaleEvent>,
) -> Result<Vec<LocalTrack>, WhaleError> {
    let root = Path::new(dir_path);
    if !root.exists() || !root.is_dir() {
        return Err(WhaleError::StorageError(format!(
            "scan directory does not exist: {dir_path}"
        )));
    }

    let mut scanned = 0usize;
    let mut indexed_tracks = Vec::new();
    let mut present_paths = Vec::new();

    for entry in WalkDir::new(root).follow_links(true).into_iter().flatten() {
        if !entry.file_type().is_file() {
            continue;
        }
        let path = entry.path();
        let Some(ext) = path.extension().and_then(|e| e.to_str()) else {
            continue;
        };
        let ext_lower = ext.to_ascii_lowercase();
        if !AUDIO_EXTENSIONS.contains(&ext_lower.as_str()) {
            continue;
        }

        scanned += 1;
        let abs_path = path.to_string_lossy().into_owned();
        present_paths.push(abs_path.clone());

        let meta = std::fs::metadata(path)
            .map_err(|e| WhaleError::StorageError(format!("stat failed for {abs_path}: {e}")))?;
        let file_size = meta.len();
        let mtime = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);

        let (fallback_artist, fallback_title) = parse_filename_artist_title(path);
        let mut title = fallback_title;
        let mut artist = fallback_artist;
        let mut album = None;
        let mut duration_sec = None;

        if let Ok(tagged) = lofty::read_from_path(path) {
            let props = tagged.properties();
            let dur = props.duration().as_secs_f64();
            if dur > 0.0 {
                duration_sec = Some(dur);
            }
            if let Some(tag) = tagged.primary_tag().or_else(|| tagged.first_tag()) {
                if let Some(t) = tag.title() {
                    if !t.trim().is_empty() {
                        title = t.trim().to_string();
                    }
                }
                if let Some(a) = tag.artist() {
                    if !a.trim().is_empty() {
                        artist = a.trim().to_string();
                    }
                }
                if let Some(al) = tag.album() {
                    if !al.trim().is_empty() {
                        album = Some(al.trim().to_string());
                    }
                }
            }
        }

        let local_track = LocalTrack {
            id: Uuid::new_v4().to_string(),
            file_path: abs_path,
            title,
            artist,
            album,
            duration_sec,
            file_size,
            mtime,
            format: ext_lower,
        };
        db.upsert_local_track(&local_track)?;
        indexed_tracks.push(local_track);

        if scanned % 10 == 0 {
            let _ = event_tx.send(WhaleEvent::LocalScanProgress {
                scanned,
                indexed: indexed_tracks.len(),
                finished: false,
            });
        }
    }

    db.prune_missing_local_tracks_under(dir_path, &present_paths)?;

    let progress = LocalScanProgress {
        scanned,
        indexed: indexed_tracks.len(),
        finished: true,
    };
    let _ = event_tx.send(WhaleEvent::LocalScanProgress {
        scanned: progress.scanned,
        indexed: progress.indexed,
        finished: true,
    });

    Ok(indexed_tracks)
}

fn parse_filename_artist_title(path: &Path) -> (String, String) {
    let stem = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Unknown Track");
    if let Some((left, right)) = stem.split_once(" - ") {
        let a = left.trim();
        let t = right.trim();
        if !a.is_empty() && !t.is_empty() {
            return (a.to_string(), t.to_string());
        }
    }
    ("Unknown Artist".to_string(), stem.to_string())
}
