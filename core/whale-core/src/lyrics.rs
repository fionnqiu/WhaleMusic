use crate::models::{LyricData, LyricLine};
use regex::Regex;

/// Parses standard LRC text (`[mm:ss.xx]` / `[mm:ss.xxx]`, multi-timestamps per
/// line, `[offset:ms]`) into a chronologically sorted list of lyric lines.
pub fn parse_lrc(raw: &str) -> Vec<LyricLine> {
    let tag_re = Regex::new(r"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]").expect("valid lrc regex");
    let offset_re = Regex::new(r"(?i)\[offset\s*:\s*([+-]?\d+)\]").expect("valid offset regex");

    let mut global_offset_ms: i64 = 0;
    for line in raw.lines() {
        if let Some(cap) = offset_re.captures(line) {
            if let Ok(off) = cap[1].parse::<i64>() {
                global_offset_ms = off;
            }
        }
    }

    let mut lines = Vec::new();
    for raw_line in raw.lines() {
        let trimmed = raw_line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let mut timestamps = Vec::new();
        for cap in tag_re.captures_iter(trimmed) {
            let mins: i64 = cap[1].parse().unwrap_or(0);
            let secs: i64 = cap[2].parse().unwrap_or(0);
            let frac_ms: i64 = match cap.get(3).map(|m| m.as_str()) {
                Some(f) if f.len() == 1 => f.parse::<i64>().unwrap_or(0) * 100,
                Some(f) if f.len() == 2 => f.parse::<i64>().unwrap_or(0) * 10,
                Some(f) => f.parse::<i64>().unwrap_or(0),
                None => 0,
            };
            let ts = (mins * 60 + secs) * 1000 + frac_ms + global_offset_ms;
            timestamps.push(ts.max(0) as u64);
        }
        if timestamps.is_empty() {
            continue;
        }
        let text = tag_re.replace_all(trimmed, "").trim().to_string();
        if text.is_empty() {
            continue;
        }
        for ts in timestamps {
            lines.push(LyricLine {
                time_ms: ts,
                text: text.clone(),
                translation: None,
            });
        }
    }

    lines.sort_by_key(|l| l.time_ms);
    lines
}

/// Aligns translated LRC lines against primary LRC lines within a 300ms tolerance window.
pub fn merge_bilingual_lyrics(raw_lrc: Option<&str>, translation_lrc: Option<&str>) -> LyricData {
    let mut base_lines = raw_lrc.map(parse_lrc).unwrap_or_default();
    let trans_lines = translation_lrc.map(parse_lrc).unwrap_or_default();

    if !trans_lines.is_empty() {
        for base in &mut base_lines {
            let mut best_idx: Option<(usize, u64)> = None;
            for (idx, tr) in trans_lines.iter().enumerate() {
                let diff = base.time_ms.abs_diff(tr.time_ms);
                if diff <= 300 {
                    match best_idx {
                        Some((_, best_diff)) if diff >= best_diff => {}
                        _ => best_idx = Some((idx, diff)),
                    }
                }
            }
            if let Some((idx, _)) = best_idx {
                base.translation = Some(trans_lines[idx].text.clone());
            }
        }
    }

    LyricData {
        raw_lrc: raw_lrc.map(String::from),
        translation_lrc: translation_lrc.map(String::from),
        lines: base_lines,
    }
}
