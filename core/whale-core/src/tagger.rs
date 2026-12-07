use crate::error::WhaleError;
use crate::models::Track;
use lofty::config::WriteOptions;
use lofty::file::AudioFile;
use lofty::picture::{MimeType, Picture, PictureType};
use lofty::prelude::{Accessor, ItemKey, TaggedFileExt};
use lofty::probe::Probe;
use lofty::tag::{ItemValue, Tag, TagItem};
use std::io::Read;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DetectedAudioFormat {
    Mp3,
    Flac,
    Mp4,
    Ogg,
    Wav,
}

impl DetectedAudioFormat {
    pub fn extension(&self) -> &'static str {
        match self {
            DetectedAudioFormat::Mp3 => "mp3",
            DetectedAudioFormat::Flac => "flac",
            DetectedAudioFormat::Mp4 => "m4a",
            DetectedAudioFormat::Ogg => "ogg",
            DetectedAudioFormat::Wav => "wav",
        }
    }

    pub fn mime_type(&self) -> &'static str {
        match self {
            DetectedAudioFormat::Mp3 => "audio/mpeg",
            DetectedAudioFormat::Flac => "audio/flac",
            DetectedAudioFormat::Mp4 => "audio/mp4",
            DetectedAudioFormat::Ogg => "audio/ogg",
            DetectedAudioFormat::Wav => "audio/wav",
        }
    }
}

/// Inspects the first 16 bytes of a file to verify it is a genuine audio container
/// (`ID3`/MPEG sync MP3, `fLaC`, `ftyp` MP4/M4A, `OggS`, or `RIFF..WAVE`) and
/// rejects HTML/JSON/text error responses disguised with HTTP 200.
pub fn validate_audio_magic(path: &Path) -> Result<DetectedAudioFormat, WhaleError> {
    let mut file = std::fs::File::open(path).map_err(|e| {
        WhaleError::CorruptMedia(format!("cannot open downloaded file for magic check: {e}"))
    })?;
    let mut header = [0u8; 16];
    let n = file.read(&mut header).map_err(|e| {
        WhaleError::CorruptMedia(format!("failed reading audio header: {e}"))
    })?;
    if n < 4 {
        return Err(WhaleError::CorruptMedia(format!(
            "file too small ({n} bytes) to be valid audio"
        )));
    }
    detect_magic_bytes(&header[..n])
}

pub fn detect_magic_bytes(bytes: &[u8]) -> Result<DetectedAudioFormat, WhaleError> {
    if bytes.len() >= 3 && &bytes[0..3] == b"ID3" {
        return Ok(DetectedAudioFormat::Mp3);
    }
    if bytes.len() >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0 {
        return Ok(DetectedAudioFormat::Mp3);
    }
    if bytes.len() >= 4 && &bytes[0..4] == b"fLaC" {
        return Ok(DetectedAudioFormat::Flac);
    }
    if bytes.len() >= 8 && &bytes[4..8] == b"ftyp" {
        return Ok(DetectedAudioFormat::Mp4);
    }
    if bytes.len() >= 4 && &bytes[0..4] == b"OggS" {
        return Ok(DetectedAudioFormat::Ogg);
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WAVE" {
        return Ok(DetectedAudioFormat::Wav);
    }

    let preview = String::from_utf8_lossy(&bytes[..bytes.len().min(16)]);
    Err(WhaleError::CorruptMedia(format!(
        "unrecognized audio magic bytes (prefix={preview:?}); possible HTML/JSON error payload"
    )))
}

/// Writes Title, Artist, Album, FrontCover Picture, and Lyrics (ID3v2.4 USLT /
/// FLAC LYRICS / MP4 ©lyr) into `path` using `lofty`.
pub fn write_audio_tags(
    path: &Path,
    track: &Track,
    artwork_bytes: Option<&[u8]>,
    lyrics_text: Option<&str>,
) -> Result<(), WhaleError> {
    let mut tagged_file = Probe::open(path)
        .map_err(|e| WhaleError::StorageError(format!("lofty probe open failed: {e}")))?
        .read()
        .map_err(|e| WhaleError::StorageError(format!("lofty read failed: {e}")))?;

    let primary_type = tagged_file.primary_tag_type();
    if tagged_file.tag(primary_type).is_none() {
        tagged_file.insert_tag(Tag::new(primary_type));
    }
    let tag = tagged_file
        .tag_mut(primary_type)
        .ok_or_else(|| WhaleError::StorageError("unable to acquire mutable audio tag".to_string()))?;

    tag.set_title(track.title.clone());
    tag.set_artist(track.artist.clone());
    if let Some(album) = &track.album {
        if !album.trim().is_empty() {
            tag.set_album(album.clone());
        }
    }

    if let Some(lrc) = lyrics_text {
        let trimmed = lrc.trim();
        if !trimmed.is_empty() {
            tag.remove_key(&ItemKey::Lyrics);
            tag.push(TagItem::new(
                ItemKey::Lyrics,
                ItemValue::Text(trimmed.to_string()),
            ));
        }
    }

    if let Some(img) = artwork_bytes {
        if !img.is_empty() {
            let mime = detect_image_mime(img);
            let mut pic = Picture::new_unchecked(
                PictureType::CoverFront,
                Some(mime),
                None,
                img.to_vec(),
            );
            pic.set_pic_type(PictureType::CoverFront);
            tag.remove_picture_type(PictureType::CoverFront);
            tag.push_picture(pic);
        }
    }

    tagged_file
        .save_to_path(path, WriteOptions::default())
        .map_err(|e| WhaleError::StorageError(format!("lofty save_to_path failed: {e}")))?;
    Ok(())
}

fn detect_image_mime(bytes: &[u8]) -> MimeType {
    if bytes.starts_with(&[0x89, 0x50, 0x4E, 0x47]) {
        MimeType::Png
    } else if bytes.starts_with(b"GIF") {
        MimeType::Gif
    } else if bytes.starts_with(b"RIFF") {
        MimeType::Unknown("image/webp".to_string())
    } else {
        MimeType::Jpeg
    }
}

/// Replaces path-illegal characters so downloaded audio filenames remain portable across macOS/Android/HarmonyOS.
pub fn sanitize_filename(input: &str) -> String {
    let cleaned: String = input
        .chars()
        .map(|c| match c {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\0' => '_',
            c if c.is_control() => '_',
            c => c,
        })
        .collect();
    let trimmed = cleaned.trim().trim_matches('.');
    if trimmed.is_empty() {
        "Unknown".to_string()
    } else {
        trimmed.chars().take(120).collect()
    }
}

/// Renders filename template (e.g. `{artist} - {title}.{ext}`) and resolves
/// collisions in `dir` by appending ` (1)`, ` (2)`, etc.
pub fn resolve_target_audio_path(dir: &Path, template: &str, track: &Track, ext: &str) -> PathBuf {
    let rendered = template
        .replace("{artist}", &sanitize_filename(&track.artist))
        .replace("{title}", &sanitize_filename(&track.title))
        .replace(
            "{album}",
            &sanitize_filename(track.album.as_deref().unwrap_or("Unknown Album")),
        )
        .replace("{ext}", ext);

    let candidate = dir.join(&rendered);
    if !candidate.exists() {
        return candidate;
    }

    let stem = Path::new(&rendered)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("track")
        .to_string();
    let extension = Path::new(&rendered)
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or(ext)
        .to_string();

    for idx in 1..10_000 {
        let next_name = format!("{stem} ({idx}).{extension}");
        let next_path = dir.join(next_name);
        if !next_path.exists() {
            return next_path;
        }
    }
    dir.join(format!("{stem}_{}.{extension}", uuid::Uuid::new_v4()))
}
