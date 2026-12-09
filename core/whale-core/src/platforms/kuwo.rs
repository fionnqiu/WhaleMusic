//! Built-in Kuwo Music (`kw`) native Rust platform provider.
//!
//! Provides search (music / artist / album / playlist), charts, recommend sheets,
//! album & artist track listings, LRC lyrics, and free direct-link fallback,
//! normalizing every track into standard LX `musicInfo` so LX custom sources
//! can resolve `kw` audio URLs cleanly.

use super::{clean_cdn_url, cookie_value, format_interval, PLATFORM_KW};
use crate::error::WhaleError;
use crate::models::{
    AlbumItem, ArtistItem, AudioQuality, MusicSheet, PlatformAccountInfo, PlayableSource,
    RecommendTag, SearchResult, SearchType, TopListGroup, TopListItem, Track,
};
use chrono::Utc;
use regex::Regex;
use serde_json::json;
use std::collections::HashMap;

const PAGE_SIZE: usize = 20;
const KUWO_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

#[derive(Clone)]
pub struct KuwoPlatform {
    http: reqwest::Client,
    search_base: String,
    bang_base: String,
    playlist_base: String,
    wapi_base: String,
    lyric_base: String,
    play_base: String,
}

impl KuwoPlatform {
    pub fn new(http: reqwest::Client) -> Self {
        Self {
            http,
            search_base: "https://search.kuwo.cn".to_string(),
            bang_base: "https://kbangserver.kuwo.cn".to_string(),
            playlist_base: "https://nplserver.kuwo.cn".to_string(),
            wapi_base: "https://wapi.kuwo.cn".to_string(),
            lyric_base: "https://m.kuwo.cn".to_string(),
            play_base: "https://antiserver.kuwo.cn".to_string(),
        }
    }

    /// Test-only constructor pointing every endpoint family to a mock server.
    pub fn with_base_url(http: reqwest::Client, base: String) -> Self {
        let trimmed = base.trim_end_matches('/').to_string();
        Self {
            http,
            search_base: trimmed.clone(),
            bang_base: trimmed.clone(),
            playlist_base: trimmed.clone(),
            wapi_base: trimmed.clone(),
            lyric_base: trimmed.clone(),
            play_base: trimmed,
        }
    }

    async fn get_json(
        &self,
        url: &str,
        query: &[(&str, String)],
        cookie: Option<&str>,
    ) -> Result<serde_json::Value, WhaleError> {
        let mut req = self
            .http
            .get(url)
            .header("User-Agent", KUWO_UA)
            .header("Referer", "https://www.kuwo.cn/")
            .query(query);
        if let Some(c) = cookie.map(str::trim).filter(|s| !s.is_empty()) {
            req = req.header("Cookie", c);
        }

        let resp = req
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("酷我音乐请求失败: {e}")))?;
        let text = resp
            .text()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("酷我音乐读取响应失败: {e}")))?;

        let trimmed = text.trim();
        if let Ok(parsed) = serde_json::from_str::<serde_json::Value>(trimmed) {
            return Ok(parsed);
        }
        // Kuwo legacy r.s endpoints sometimes wrap strings with single quotes (`'key': 'val'`).
        let repaired = trimmed.replace('\'', "\"");
        serde_json::from_str(&repaired)
            .map_err(|e| WhaleError::PluginError(format!("酷我音乐 JSON 解析失败: {e}")))
    }

    /// Normalizes Kuwo song records across search (`MUSICRID`/`SONGNAME`) and
    /// playlist/album/artist (`id`/`rid`/`name`/`artist`) response shapes.
    fn normalize_song(&self, item: &serde_json::Value) -> Option<Track> {
        let raw_rid = item
            .get("MUSICRID")
            .or_else(|| item.get("rid"))
            .or_else(|| item.get("id"))
            .and_then(|v| match v {
                serde_json::Value::String(s) => Some(s.trim().to_string()),
                serde_json::Value::Number(n) => Some(n.to_string()),
                _ => None,
            })?;
        let raw_id = raw_rid
            .strip_prefix("MUSIC_")
            .unwrap_or(&raw_rid)
            .trim()
            .to_string();
        if raw_id.is_empty() {
            return None;
        }

        let title = item
            .get("SONGNAME")
            .or_else(|| item.get("NAME"))
            .or_else(|| item.get("name"))
            .and_then(|v| v.as_str())
            .map(decode_kuwo_text)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "未知歌曲".to_string());

        let artist = item
            .get("ARTIST")
            .or_else(|| item.get("artist"))
            .and_then(|v| v.as_str())
            .map(|s| decode_kuwo_text(s).replace('&', " / "))
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "未知歌手".to_string());

        let album = item
            .get("ALBUM")
            .or_else(|| item.get("album"))
            .and_then(|v| v.as_str())
            .map(decode_kuwo_text)
            .filter(|s| !s.is_empty());

        let artist_id = id_string(
            item.get("ARTISTID")
                .or_else(|| item.get("artistId"))
                .or_else(|| item.get("artistid")),
        )
        .filter(|s| s != "0");
        let album_id = id_string(item.get("ALBUMID").or_else(|| item.get("albumId")).or_else(|| item.get("albumid")));

        let duration_sec = item
            .get("DURATION")
            .or_else(|| item.get("duration"))
            .and_then(|v| match v {
                serde_json::Value::Number(n) => n.as_f64(),
                serde_json::Value::String(s) => s.trim().parse::<f64>().ok(),
                _ => None,
            })
            .filter(|d| *d > 0.0);

        let artwork_url = item
            .get("web_albumpic_short")
            .or_else(|| item.get("hts_MVPIC"))
            .or_else(|| item.get("pic"))
            .and_then(|v| v.as_str())
            .map(normalize_kuwo_cover)
            .filter(|s| !s.is_empty());

        let mut types = vec![json!({ "type": "128k" }), json!({ "type": "320k" })];
        if item.get("hasLossless").and_then(|v| v.as_bool()) == Some(true)
            || item
                .get("N_MINFO")
                .and_then(|v| v.as_str())
                .map(|s| s.contains("2000kflac") || s.contains("flac"))
                .unwrap_or(false)
        {
            types.push(json!({ "type": "flac" }));
        }

        // Standard LX `musicInfo` payload expected by third-party `kw` LX custom sources.
        let mut extra = serde_json::Map::new();
        extra.insert("source".to_string(), json!(PLATFORM_KW));
        extra.insert("id".to_string(), json!(raw_id));
        extra.insert("songmid".to_string(), json!(raw_id));
        extra.insert("name".to_string(), json!(title));
        extra.insert("singer".to_string(), json!(artist));
        if let Some(arid) = &artist_id {
            extra.insert("artistId".to_string(), json!(arid));
        }
        if let Some(alb) = &album {
            extra.insert("albumName".to_string(), json!(alb));
        }
        if let Some(aid) = &album_id {
            extra.insert("albumId".to_string(), json!(aid));
        }
        if let Some(interval) = format_interval(duration_sec) {
            extra.insert("interval".to_string(), json!(interval));
        }
        if let Some(img) = &artwork_url {
            extra.insert("img".to_string(), json!(img));
        }
        extra.insert("types".to_string(), json!(types));

        Some(Track {
            uid: Track::compute_uid(PLATFORM_KW, &raw_id),
            plugin_id: PLATFORM_KW.to_string(),
            raw_id,
            title,
            artist,
            album,
            duration_sec,
            artwork_url,
            extra_json: serde_json::Value::Object(extra).to_string(),
        })
    }

    pub async fn search(
        &self,
        query: &str,
        page: u32,
        search_type: SearchType,
        cookie: Option<&str>,
    ) -> Result<SearchResult, WhaleError> {
        let pn = page.saturating_sub(1);
        let url = format!("{}/r.s", self.search_base);
        let mut out = SearchResult {
            is_end: true,
            tracks: Vec::new(),
            artists: Vec::new(),
            albums: Vec::new(),
            sheets: Vec::new(),
            sources_searched: 1,
            sources_failed: 0,
        };

        match search_type {
            SearchType::Music => {
                let data = self
                    .get_json(
                        &url,
                        &[
                            ("client", "kt".to_string()),
                            ("all", query.to_string()),
                            ("pn", pn.to_string()),
                            ("rn", PAGE_SIZE.to_string()),
                            ("uid", "794762570".to_string()),
                            ("ver", "kwplayer_ar_9.2.2.1".to_string()),
                            ("vipver", "1".to_string()),
                            ("show_copyright_off", "1".to_string()),
                            ("newver", "1".to_string()),
                            ("ft", "music".to_string()),
                            ("cluster", "0".to_string()),
                            ("strategy", "2012".to_string()),
                            ("encoding", "utf8".to_string()),
                            ("rformat", "json".to_string()),
                            ("vermerge", "1".to_string()),
                            ("mobi", "1".to_string()),
                            ("issubtitle", "1".to_string()),
                        ],
                        cookie,
                    )
                    .await?;
                let list = data
                    .get("abslist")
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                out.tracks = list.iter().filter_map(|s| self.normalize_song(s)).collect();
            }
            SearchType::Artist => {
                let data = self
                    .get_json(
                        &url,
                        &[
                            ("client", "kt".to_string()),
                            ("all", query.to_string()),
                            ("pn", pn.to_string()),
                            ("rn", PAGE_SIZE.to_string()),
                            ("ft", "artist".to_string()),
                            ("encoding", "utf8".to_string()),
                            ("rformat", "json".to_string()),
                            ("mobi", "1".to_string()),
                        ],
                        cookie,
                    )
                    .await?;
                let list = data
                    .get("abslist")
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                for a in list {
                    if let Some(id) = id_string(a.get("ARTISTID").or_else(|| a.get("artistid"))) {
                        let name = a
                            .get("ARTIST")
                            .or_else(|| a.get("name"))
                            .and_then(|v| v.as_str())
                            .map(decode_kuwo_text)
                            .filter(|s| !s.is_empty())
                            .unwrap_or_else(|| "未知歌手".to_string());
                        let avatar = a
                            .get("hts_PICPATH")
                            .or_else(|| a.get("PICPATH"))
                            .or_else(|| a.get("pic"))
                            .and_then(|v| v.as_str())
                            .map(normalize_kuwo_image_url)
                            .filter(|s| !s.is_empty());
                        let works_num = a
                            .get("SONGNUM")
                            .or_else(|| a.get("songNum"))
                            .and_then(|v| match v {
                                serde_json::Value::Number(n) => n.as_u64(),
                                serde_json::Value::String(s) => s.trim().parse::<u64>().ok(),
                                _ => None,
                            })
                            .map(|n| n as u32);
                        let extra = json!({
                            "artistid": id,
                            "name": name,
                            "avatarUrl": avatar,
                            "worksNum": works_num
                        })
                        .to_string();
                        out.artists.push(ArtistItem {
                            plugin_id: PLATFORM_KW.to_string(),
                            raw_id: id,
                            name,
                            avatar_url: avatar,
                            works_num,
                            extra_json: extra,
                        });
                    }
                }
            }
            SearchType::Album => {
                let data = self
                    .get_json(
                        &url,
                        &[
                            ("client", "kt".to_string()),
                            ("all", query.to_string()),
                            ("pn", pn.to_string()),
                            ("rn", PAGE_SIZE.to_string()),
                            ("ft", "album".to_string()),
                            ("encoding", "utf8".to_string()),
                            ("rformat", "json".to_string()),
                            ("mobi", "1".to_string()),
                        ],
                        cookie,
                    )
                    .await?;
                let list = data
                    .get("albumlist")
                    .or_else(|| data.get("abslist"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                for a in list {
                    if let Some(id) = id_string(a.get("albumid").or_else(|| a.get("ALBUMID"))) {
                        let title = a
                            .get("name")
                            .or_else(|| a.get("ALBUM"))
                            .and_then(|v| v.as_str())
                            .map(decode_kuwo_text)
                            .filter(|s| !s.is_empty())
                            .unwrap_or_else(|| "未知专辑".to_string());
                        let artist = a
                            .get("artist")
                            .or_else(|| a.get("ARTIST"))
                            .and_then(|v| v.as_str())
                            .map(decode_kuwo_text)
                            .filter(|s| !s.is_empty());
                        let artwork = a
                            .get("hts_pic")
                            .or_else(|| a.get("pic"))
                            .and_then(|v| v.as_str())
                            .map(normalize_kuwo_cover)
                            .filter(|s| !s.is_empty());
                        let date = a
                            .get("pub")
                            .and_then(|v| v.as_str())
                            .map(String::from)
                            .filter(|s| !s.is_empty());
                        let extra = json!({
                            "albumid": id,
                            "title": title,
                            "artist": artist,
                            "coverImg": artwork
                        })
                        .to_string();
                        out.albums.push(AlbumItem {
                            plugin_id: PLATFORM_KW.to_string(),
                            raw_id: id,
                            title,
                            artist,
                            artwork_url: artwork,
                            date,
                            extra_json: extra,
                        });
                    }
                }
            }
            SearchType::Sheet => {
                let data = self
                    .get_json(
                        &url,
                        &[
                            ("client", "kt".to_string()),
                            ("all", query.to_string()),
                            ("pn", pn.to_string()),
                            ("rn", PAGE_SIZE.to_string()),
                            ("ft", "playlist".to_string()),
                            ("encoding", "utf8".to_string()),
                            ("rformat", "json".to_string()),
                            ("mobi", "1".to_string()),
                        ],
                        cookie,
                    )
                    .await?;
                let list = data
                    .get("abslist")
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                for p in list {
                    if let Some(id) = id_string(p.get("playlistid").or_else(|| p.get("id"))) {
                        let title = p
                            .get("name")
                            .and_then(|v| v.as_str())
                            .map(decode_kuwo_text)
                            .filter(|s| !s.is_empty())
                            .unwrap_or_else(|| "未命名歌单".to_string());
                        let artist = p
                            .get("nickname")
                            .and_then(|v| v.as_str())
                            .map(decode_kuwo_text)
                            .filter(|s| !s.is_empty());
                        let cover = p
                            .get("pic")
                            .and_then(|v| v.as_str())
                            .map(normalize_kuwo_image_url)
                            .filter(|s| !s.is_empty());
                        let desc = p
                            .get("intro")
                            .and_then(|v| v.as_str())
                            .map(decode_kuwo_text)
                            .filter(|s| !s.is_empty());
                        let play_count = p.get("playcnt").and_then(|v| match v {
                            serde_json::Value::Number(n) => n.as_u64(),
                            serde_json::Value::String(s) => s.trim().parse::<u64>().ok(),
                            _ => None,
                        });
                        let extra = json!({
                            "id": id,
                            "title": title,
                            "artist": artist,
                            "coverImg": cover,
                            "description": desc
                        })
                        .to_string();
                        out.sheets.push(MusicSheet {
                            plugin_id: PLATFORM_KW.to_string(),
                            raw_id: id,
                            title,
                            artist,
                            cover_url: cover,
                            description: desc,
                            play_count,
                            tracks: Vec::new(),
                            extra_json: extra,
                        });
                    }
                }
            }
        }

        Ok(out)
    }

    pub async fn get_top_lists(
        &self,
        _cookie: Option<&str>,
    ) -> Result<Vec<TopListGroup>, WhaleError> {
        let charts = [
            ("93", "酷我飙升榜"),
            ("17", "酷我新歌榜"),
            ("16", "酷我热歌榜"),
            ("158", "抖音热歌榜"),
        ];
        let items = charts
            .iter()
            .map(|(id, title)| TopListItem {
                plugin_id: PLATFORM_KW.to_string(),
                raw_id: (*id).to_string(),
                title: (*title).to_string(),
                cover_url: None,
                description: Some("酷我音乐官方榜单".to_string()),
                extra_json: json!({ "id": id, "title": title }).to_string(),
            })
            .collect();
        Ok(vec![TopListGroup {
            title: "酷我榜单".to_string(),
            items,
        }])
    }

    pub async fn get_top_list_detail(
        &self,
        extra_json: &str,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<Vec<Track>, WhaleError> {
        let parsed: serde_json::Value = serde_json::from_str(extra_json).unwrap_or(json!({}));
        let bang_id = id_string(parsed.get("id")).unwrap_or_else(|| "93".to_string());
        let pn = page.saturating_sub(1);
        let url = format!("{}/ksong.s", self.bang_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("from", "pc".to_string()),
                    ("fmt", "json".to_string()),
                    ("pn", pn.to_string()),
                    ("rn", "50".to_string()),
                    ("type", "bang".to_string()),
                    ("data", "content".to_string()),
                    ("id", bang_id),
                    ("show_copyright_off", "0".to_string()),
                    ("pcmp4", "1".to_string()),
                    ("isbang", "1".to_string()),
                ],
                cookie,
            )
            .await?;

        Ok(data
            .get("musiclist")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .iter()
            .filter_map(|s| self.normalize_song(s))
            .collect())
    }

    pub async fn get_recommend_sheet_tags(
        &self,
        _cookie: Option<&str>,
    ) -> Result<Vec<RecommendTag>, WhaleError> {
        Ok(vec![
            RecommendTag { id: "hot".to_string(), title: "最热".to_string() },
            RecommendTag { id: "new".to_string(), title: "最新".to_string() },
        ])
    }

    pub async fn get_recommend_sheets(
        &self,
        tag_id: Option<&str>,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        let order = match tag_id {
            Some("new") => "new",
            _ => "hot",
        };
        let url = format!("{}/api/pc/classify/playlist/getRcmPlayList", self.wapi_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("loginUid", "0".to_string()),
                    ("loginSid", "0".to_string()),
                    ("appUid", "76039576".to_string()),
                    ("pn", page.max(1).to_string()),
                    ("rn", PAGE_SIZE.to_string()),
                    ("order", order.to_string()),
                ],
                cookie,
            )
            .await?;

        Ok(data
            .get("data")
            .and_then(|d| d.get("data"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .into_iter()
            .filter_map(|p| {
                let id = id_string(p.get("id"))?;
                let title = p
                    .get("name")
                    .and_then(|v| v.as_str())
                    .map(decode_kuwo_text)
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| "酷我歌单".to_string());
                let artist = p
                    .get("uname")
                    .and_then(|v| v.as_str())
                    .map(decode_kuwo_text)
                    .filter(|s| !s.is_empty());
                let cover = p
                    .get("img")
                    .and_then(|v| v.as_str())
                    .map(normalize_kuwo_image_url)
                    .filter(|s| !s.is_empty());
                let desc = p
                    .get("desc")
                    .and_then(|v| v.as_str())
                    .map(decode_kuwo_text)
                    .filter(|s| !s.is_empty());
                Some(MusicSheet {
                    plugin_id: PLATFORM_KW.to_string(),
                    raw_id: id.clone(),
                    title: title.clone(),
                    artist: artist.clone(),
                    cover_url: cover.clone(),
                    description: desc.clone(),
                    play_count: p.get("listencnt").and_then(|v| v.as_u64()),
                    tracks: Vec::new(),
                    extra_json: json!({
                        "id": id,
                        "title": title,
                        "artist": artist,
                        "coverImg": cover,
                        "description": desc
                    })
                    .to_string(),
                })
            })
            .collect())
    }

    pub async fn get_music_sheet_info(
        &self,
        extra_json: &str,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<MusicSheet, WhaleError> {
        let parsed: serde_json::Value = serde_json::from_str(extra_json).unwrap_or(json!({}));
        let pid = id_string(parsed.get("id").or_else(|| parsed.get("pid")))
            .ok_or_else(|| WhaleError::InvalidArgument("缺少酷我歌单 ID".to_string()))?;
        let pn = page.saturating_sub(1);
        let url = format!("{}/pl.svc", self.playlist_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("op", "getlistinfo".to_string()),
                    ("pid", pid.clone()),
                    ("pn", pn.to_string()),
                    ("rn", "50".to_string()),
                    ("encode", "utf8".to_string()),
                    ("keyset", "pl2012".to_string()),
                    ("identity", "kuwo".to_string()),
                    ("pcmp4", "1".to_string()),
                    ("vipver", "MUSIC_9.0.5.0_W1".to_string()),
                    ("newver", "1".to_string()),
                ],
                cookie,
            )
            .await?;

        let tracks = data
            .get("musiclist")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .iter()
            .filter_map(|s| self.normalize_song(s))
            .collect();

        let title = data
            .get("title")
            .or_else(|| parsed.get("title"))
            .and_then(|v| v.as_str())
            .map(decode_kuwo_text)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "酷我歌单".to_string());
        let cover = data
            .get("pic")
            .or_else(|| parsed.get("coverImg"))
            .and_then(|v| v.as_str())
            .map(normalize_kuwo_image_url)
            .filter(|s| !s.is_empty());

        Ok(MusicSheet {
            plugin_id: PLATFORM_KW.to_string(),
            raw_id: pid,
            title,
            artist: parsed
                .get("artist")
                .and_then(|v| v.as_str())
                .map(String::from),
            cover_url: cover,
            description: data
                .get("info")
                .or_else(|| parsed.get("description"))
                .and_then(|v| v.as_str())
                .map(decode_kuwo_text)
                .filter(|s| !s.is_empty()),
            play_count: None,
            tracks,
            extra_json: extra_json.to_string(),
        })
    }

    pub async fn get_album_info(
        &self,
        extra_json: &str,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<MusicSheet, WhaleError> {
        let parsed: serde_json::Value = serde_json::from_str(extra_json).unwrap_or(json!({}));
        let album_id = id_string(
            parsed
                .get("albumid")
                .or_else(|| parsed.get("albumId"))
                .or_else(|| parsed.get("id")),
        )
        .ok_or_else(|| WhaleError::InvalidArgument("缺少酷我专辑 ID".to_string()))?;
        let pn = page.saturating_sub(1);
        let url = format!("{}/r.s", self.search_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("stype", "albuminfo".to_string()),
                    ("albumid", album_id.clone()),
                    ("pn", pn.to_string()),
                    ("rn", "50".to_string()),
                    ("show_copyright_off", "0".to_string()),
                    ("alflac", "1".to_string()),
                    ("pcmp4", "1".to_string()),
                    ("encoding", "utf8".to_string()),
                    ("plat", "pc".to_string()),
                    ("vipver", "MUSIC_9.1.1.2_BCS2".to_string()),
                    ("devid", "38668888".to_string()),
                    ("newver", "0".to_string()),
                    ("pcjson", "1".to_string()),
                ],
                cookie,
            )
            .await?;

        let tracks = data
            .get("musiclist")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .iter()
            .filter_map(|s| self.normalize_song(s))
            .collect();

        let title = data
            .get("name")
            .or_else(|| parsed.get("title"))
            .and_then(|v| v.as_str())
            .map(decode_kuwo_text)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "酷我专辑".to_string());
        let artist = data
            .get("artist")
            .or_else(|| parsed.get("artist"))
            .and_then(|v| v.as_str())
            .map(decode_kuwo_text)
            .filter(|s| !s.is_empty());
        let cover = data
            .get("hts_img")
            .or_else(|| data.get("img"))
            .or_else(|| parsed.get("coverImg"))
            .and_then(|v| v.as_str())
            .map(normalize_kuwo_cover)
            .filter(|s| !s.is_empty());

        Ok(MusicSheet {
            plugin_id: PLATFORM_KW.to_string(),
            raw_id: album_id,
            title,
            artist,
            cover_url: cover,
            description: data
                .get("info")
                .and_then(|v| v.as_str())
                .map(decode_kuwo_text)
                .filter(|s| !s.is_empty()),
            play_count: None,
            tracks,
            extra_json: extra_json.to_string(),
        })
    }

    pub async fn get_artist_works(
        &self,
        extra_json: &str,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<MusicSheet, WhaleError> {
        let parsed: serde_json::Value = serde_json::from_str(extra_json).unwrap_or(json!({}));
        let artist_id = id_string(
            parsed
                .get("artistid")
                .or_else(|| parsed.get("artistId"))
                .or_else(|| parsed.get("id")),
        )
        .ok_or_else(|| WhaleError::InvalidArgument("缺少酷我歌手 ID".to_string()))?;
        let pn = page.saturating_sub(1);
        let url = format!("{}/r.s", self.search_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("stype", "artist2music".to_string()),
                    ("artistid", artist_id.clone()),
                    ("pn", pn.to_string()),
                    ("rn", "50".to_string()),
                    ("show_copyright_off", "0".to_string()),
                    ("encoding", "utf8".to_string()),
                    ("pcjson", "1".to_string()),
                ],
                cookie,
            )
            .await?;

        let tracks = data
            .get("musiclist")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .iter()
            .filter_map(|s| self.normalize_song(s))
            .collect();

        let title = parsed
            .get("name")
            .or_else(|| data.get("artist"))
            .and_then(|v| v.as_str())
            .map(decode_kuwo_text)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "酷我歌手".to_string());
        let cover = parsed
            .get("avatarUrl")
            .and_then(|v| v.as_str())
            .map(normalize_kuwo_image_url)
            .filter(|s| !s.is_empty());

        Ok(MusicSheet {
            plugin_id: PLATFORM_KW.to_string(),
            raw_id: artist_id,
            title,
            artist: Some("歌手热门歌曲".to_string()),
            cover_url: cover,
            description: None,
            play_count: None,
            tracks,
            extra_json: extra_json.to_string(),
        })
    }

    pub async fn import_music_sheet(
        &self,
        url_like: &str,
        cookie: Option<&str>,
    ) -> Result<(String, Vec<Track>), WhaleError> {
        let trimmed = url_like.trim();
        let re = Regex::new(r"(?:playlist_detail/|pid=)(\d+)|^(\d+)$")
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;
        let caps = re
            .captures(trimmed)
            .ok_or_else(|| WhaleError::InvalidArgument("无法识别酷我歌单链接或 ID".to_string()))?;
        let id = caps
            .get(1)
            .or_else(|| caps.get(2))
            .map(|m| m.as_str())
            .unwrap_or_default();
        let sheet = self
            .get_music_sheet_info(&json!({ "id": id }).to_string(), 1, cookie)
            .await?;
        Ok((sheet.title, sheet.tracks))
    }

    pub async fn get_lyric(
        &self,
        track: &Track,
        cookie: Option<&str>,
    ) -> Result<(Option<String>, Option<String>), WhaleError> {
        let url = format!("{}/newh5/singles/songinfoandlrc", self.lyric_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("musicId", track.raw_id.clone()),
                    ("httpsStatus", "1".to_string()),
                ],
                cookie,
            )
            .await?;

        let list = data
            .get("data")
            .and_then(|d| d.get("lrclist"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        if list.is_empty() {
            return Ok((None, None));
        }

        // Kuwo emits duplicate timestamps when bilingual lines are present: keep first as raw, second as translation.
        let mut raw_lines = Vec::new();
        let mut trans_lines = Vec::new();
        let mut last_tag = String::new();
        for item in list {
            let sec: f64 = item
                .get("time")
                .and_then(|v| match v {
                    serde_json::Value::Number(n) => n.as_f64(),
                    serde_json::Value::String(s) => s.trim().parse::<f64>().ok(),
                    _ => None,
                })
                .unwrap_or(0.0);
            let line_text = item
                .get("lineLyric")
                .and_then(|v| v.as_str())
                .map(decode_kuwo_text)
                .unwrap_or_default();
            if line_text.is_empty() {
                continue;
            }
            let tag = format_lrc_timestamp(sec);
            let formatted = format!("[{tag}]{line_text}");
            if tag == last_tag && !last_tag.is_empty() {
                trans_lines.push(formatted);
            } else {
                last_tag = tag;
                raw_lines.push(formatted);
            }
        }

        let raw = if raw_lines.is_empty() {
            None
        } else {
            Some(raw_lines.join("\n"))
        };
        let trans = if trans_lines.is_empty() {
            None
        } else {
            Some(trans_lines.join("\n"))
        };
        Ok((raw, trans))
    }

    pub async fn get_media_url(
        &self,
        track: &Track,
        quality: AudioQuality,
        cookie: Option<&str>,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        let br = match quality {
            AudioQuality::High | AudioQuality::Super => "320kmp3",
            AudioQuality::Standard | AudioQuality::Low => "128kmp3",
        };
        let url = format!("{}/anti.s", self.play_base);
        let mut req = self
            .http
            .get(&url)
            .header("User-Agent", KUWO_UA)
            .query(&[
                ("type", "convert_url3"),
                ("rid", track.raw_id.as_str()),
                ("br", br),
            ]);
        if let Some(c) = cookie.map(str::trim).filter(|s| !s.is_empty()) {
            req = req.header("Cookie", c);
        }
        let resp = req
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("酷我播放地址请求失败: {e}")))?;
        let text = resp
            .text()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("酷我播放地址读取失败: {e}")))?;

        let raw_url = serde_json::from_str::<serde_json::Value>(text.trim())
            .ok()
            .and_then(|v| v.get("url").and_then(|u| u.as_str()).map(String::from))
            .or_else(|| {
                let t = text.trim();
                if t.starts_with("http") {
                    Some(t.to_string())
                } else {
                    None
                }
            });

        let Some(raw_url) = raw_url.map(|u| u.trim().to_string()).filter(|u| !u.is_empty()) else {
            return Ok(None);
        };

        let clean = clean_cdn_url(PLATFORM_KW, &raw_url);
        let is_flac = clean.to_ascii_lowercase().contains(".flac");
        let mime_hint = if is_flac {
            Some("audio/flac".to_string())
        } else {
            Some("audio/mpeg".to_string())
        };
        let resolved_opt = if is_flac {
            crate::models::QualityOption::from_raw_id("flac")
        } else {
            None
        }
        .unwrap_or_else(|| crate::models::QualityOption::from_coarse(quality));

        Ok(Some(PlayableSource {
            uri: clean,
            is_local: false,
            headers: HashMap::new(),
            quality: resolved_opt.tier,
            quality_id: Some(resolved_opt.id),
            quality_label: Some(resolved_opt.label),
            mime_hint,
            resolved_plugin_id: Some(PLATFORM_KW.to_string()),
            fallback_used: false,
            expires_at_ms: Some(Utc::now().timestamp_millis() + 5 * 60 * 1000),
        }))
    }

    pub async fn get_account_info(
        &self,
        cookie: Option<&str>,
    ) -> Result<PlatformAccountInfo, WhaleError> {
        let Some(ck) = cookie.map(str::trim).filter(|s| !s.is_empty()) else {
            return Ok(PlatformAccountInfo {
                platform_id: PLATFORM_KW.to_string(),
                logged_in: false,
                ..Default::default()
            });
        };

        let uid = cookie_value(Some(ck), "userid").filter(|id| id != "0");
        let has_session =
            cookie_value(Some(ck), "websid").is_some() || cookie_value(Some(ck), "kw_token").is_some();
        if uid.is_none() && !has_session {
            return Ok(PlatformAccountInfo {
                platform_id: PLATFORM_KW.to_string(),
                logged_in: false,
                ..Default::default()
            });
        }

        if let Some(ref user_id) = uid {
            let url = format!("{}/api/www/user/info", "https://www.kuwo.cn");
            if let Ok(resp) = self
                .get_json(&url, &[("uid", user_id.clone())], Some(ck))
                .await
            {
                if let Some(d) = resp.get("data").filter(|v| v.is_object()) {
                    let nick = d
                        .get("uname")
                        .or_else(|| d.get("nickname"))
                        .and_then(|v| v.as_str())
                        .map(String::from)
                        .filter(|s| !s.trim().is_empty());
                    let avatar = d
                        .get("headImg")
                        .and_then(|v| v.as_str())
                        .map(normalize_kuwo_image_url)
                        .filter(|s| !s.is_empty());
                    let raw_vip = d
                        .get("isVip")
                        .and_then(|v| {
                            v.as_i64()
                                .or_else(|| v.as_str().and_then(|s| s.trim().parse::<i64>().ok()))
                                .or_else(|| v.as_bool().map(|b| if b { 1 } else { 0 }))
                        })
                        .unwrap_or(0);
                    let vip_end_ms = d
                        .get("vipEndTime")
                        .or_else(|| d.get("vipOverTime"))
                        .and_then(|v| {
                            v.as_i64()
                                .or_else(|| v.as_str().and_then(|s| s.trim().parse::<i64>().ok()))
                        })
                        .unwrap_or(0);
                    let now_ms = Utc::now().timestamp_millis();
                    let expired = if vip_end_ms > 1_000_000_000_000 {
                        vip_end_ms <= now_ms
                    } else if vip_end_ms > 1_000_000_000 {
                        vip_end_ms * 1000 <= now_ms
                    } else {
                        false
                    };
                    let is_vip = raw_vip == 1 && !expired;
                    return Ok(PlatformAccountInfo {
                        platform_id: PLATFORM_KW.to_string(),
                        logged_in: true,
                        user_id: uid,
                        nickname: nick.or_else(|| Some("酷我用户".to_string())),
                        avatar_url: avatar,
                        is_vip,
                        vip_label: if is_vip {
                            Some("酷我 VIP".to_string())
                        } else {
                            None
                        },
                    });
                }
            }
        }

        Ok(PlatformAccountInfo {
            platform_id: PLATFORM_KW.to_string(),
            logged_in: true,
            user_id: uid.clone(),
            nickname: Some(
                uid.map(|id| format!("酷我用户 {id}"))
                    .unwrap_or_else(|| "酷我用户".to_string()),
            ),
            avatar_url: None,
            is_vip: false,
            vip_label: None,
        })
    }

    pub async fn list_account_playlists(
        &self,
        cookie: Option<&str>,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        let Some(ck) = cookie.map(str::trim).filter(|s| !s.is_empty()) else {
            return Ok(Vec::new());
        };
        let Some(uid) = cookie_value(Some(ck), "userid").filter(|id| id != "0") else {
            return Ok(Vec::new());
        };

        let url = format!("{}/pl.svc", self.playlist_base);
        let data = match self
            .get_json(
                &url,
                &[
                    ("op", "getlist".to_string()),
                    ("uid", uid),
                    ("encode", "utf8".to_string()),
                    ("keyset", "pl2012".to_string()),
                    ("identity", "kuwo".to_string()),
                ],
                Some(ck),
            )
            .await
        {
            Ok(d) => d,
            Err(_) => return Ok(Vec::new()),
        };

        let list = data
            .get("list")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        Ok(list
            .into_iter()
            .filter_map(|p| {
                let id = id_string(p.get("id").or_else(|| p.get("pid")))?;
                let title = p
                    .get("title")
                    .or_else(|| p.get("name"))
                    .and_then(|v| v.as_str())
                    .map(decode_kuwo_text)
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| "酷我歌单".to_string());
                let cover = p
                    .get("pic")
                    .and_then(|v| v.as_str())
                    .map(normalize_kuwo_image_url)
                    .filter(|s| !s.is_empty());
                Some(MusicSheet {
                    plugin_id: PLATFORM_KW.to_string(),
                    raw_id: id.clone(),
                    title: title.clone(),
                    artist: None,
                    cover_url: cover.clone(),
                    description: None,
                    play_count: None,
                    tracks: Vec::new(),
                    extra_json: json!({
                        "id": id,
                        "title": title,
                        "coverImg": cover
                    })
                    .to_string(),
                })
            })
            .collect())
    }
}

fn format_lrc_timestamp(seconds: f64) -> String {
    let clamped = seconds.max(0.0);
    let mins = (clamped / 60.0).floor() as u64;
    let rem = clamped - (mins as f64 * 60.0);
    format!("{mins:02}:{rem:05.2}")
}

fn decode_kuwo_text(raw: &str) -> String {
    raw.replace("&amp;", "&")
        .replace("&apos;", "'")
        .replace("&#39;", "'")
        .replace("&quot;", "\"")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&nbsp;", " ")
        .trim()
        .to_string()
}

fn normalize_kuwo_cover(raw: &str) -> String {
    let t = raw.trim();
    if t.is_empty() {
        return String::new();
    }
    if t.starts_with("http://") || t.starts_with("https://") {
        return t.replace("http://", "https://").replace("/120/", "/500/");
    }
    format!(
        "https://img4.kuwo.cn/star/albumcover/{}",
        t.replacen("120/", "500/", 1)
    )
}

fn normalize_kuwo_image_url(raw: &str) -> String {
    let t = raw.trim();
    if t.is_empty() {
        return String::new();
    }
    if t.starts_with("//") {
        format!("https:{t}")
    } else {
        t.replace("http://", "https://")
    }
}

fn id_string(val: Option<&serde_json::Value>) -> Option<String> {
    val.and_then(|v| match v {
        serde_json::Value::String(s) => {
            let t = s.trim();
            if t.is_empty() || t == "0" {
                None
            } else {
                Some(t.to_string())
            }
        }
        serde_json::Value::Number(n) => {
            let s = n.to_string();
            if s == "0" {
                None
            } else {
                Some(s)
            }
        }
        _ => None,
    })
}
