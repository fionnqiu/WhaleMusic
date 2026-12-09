//! Built-in Kugou Music (`kg`) native Rust platform provider.
//!
//! Provides search (music / artist / album / playlist), charts, recommend sheets,
//! album & artist track listings, LRC lyrics, and free direct-link fallback,
//! normalizing every track into standard LX `musicInfo` so LX custom sources
//! can resolve `kg` audio URLs cleanly.

use super::{clean_cdn_url, cookie_value, format_interval, PLATFORM_KG};
use crate::error::WhaleError;
use crate::models::{
    AlbumItem, ArtistItem, AudioQuality, MusicSheet, PlatformAccountInfo, PlayableSource,
    RecommendTag, SearchResult, SearchType, TopListGroup, TopListItem, Track,
};
use base64::Engine;
use chrono::Utc;
use regex::Regex;
use serde_json::json;
use std::collections::HashMap;

const PAGE_SIZE: usize = 20;
const KUGOU_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

#[derive(Clone)]
pub struct KugouPlatform {
    http: reqwest::Client,
    search_base: String,
    mobile_base: String,
    rank_base: String,
    lyric_search_base: String,
    lyric_download_base: String,
    play_base: String,
}

impl KugouPlatform {
    pub fn new(http: reqwest::Client) -> Self {
        Self {
            http,
            search_base: "https://songsearch.kugou.com".to_string(),
            mobile_base: "https://mobilecdn.kugou.com".to_string(),
            rank_base: "https://mobilecdnbj.kugou.com".to_string(),
            lyric_search_base: "https://krcs.kugou.com".to_string(),
            lyric_download_base: "https://lyrics.kugou.com".to_string(),
            play_base: "https://wwwapi.kugou.com".to_string(),
        }
    }

    /// Test-only constructor pointing every endpoint family to a mock server.
    pub fn with_base_url(http: reqwest::Client, base: String) -> Self {
        let trimmed = base.trim_end_matches('/').to_string();
        Self {
            http,
            search_base: trimmed.clone(),
            mobile_base: trimmed.clone(),
            rank_base: trimmed.clone(),
            lyric_search_base: trimmed.clone(),
            lyric_download_base: trimmed.clone(),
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
            .header("User-Agent", KUGOU_UA)
            .header("Referer", "https://www.kugou.com/")
            .query(query);
        if let Some(c) = cookie.map(str::trim).filter(|s| !s.is_empty()) {
            req = req.header("Cookie", c);
        }

        let resp = req
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("酷狗音乐请求失败: {e}")))?;
        let text = resp
            .text()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("酷狗音乐读取响应失败: {e}")))?;

        // Strip Kugou mobile JSON comment wrappers when present.
        let cleaned = text
            .trim()
            .trim_start_matches("<!--KG_TAG_RES_START-->")
            .trim_end_matches("<!--KG_TAG_RES_END-->")
            .trim();

        serde_json::from_str(cleaned)
            .map_err(|e| WhaleError::PluginError(format!("酷狗音乐 JSON 解析失败: {e}")))
    }

    /// Normalizes a Kugou search v2 / mobile v3 song object into `Track`.
    fn normalize_song(&self, item: &serde_json::Value) -> Option<Track> {
        let hash = item
            .get("FileHash")
            .or_else(|| item.get("hash"))
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from);
        let audio_id = id_string(item.get("Audioid").or_else(|| item.get("audio_id")));
        let raw_id = hash.clone().or(audio_id)?;

        let filename_raw = item
            .get("FileName")
            .or_else(|| item.get("filename"))
            .and_then(|v| v.as_str())
            .unwrap_or("");
        let (split_artist, split_title) = split_kugou_filename(filename_raw);

        let title = item
            .get("SongName")
            .or_else(|| item.get("songname"))
            .or_else(|| item.get("OriSongName"))
            .and_then(|v| v.as_str())
            .map(strip_em_tags)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| {
                if split_title.is_empty() {
                    "未知歌曲".to_string()
                } else {
                    split_title
                }
            });

        let artist = item
            .get("SingerName")
            .or_else(|| item.get("singername"))
            .and_then(|v| v.as_str())
            .map(strip_em_tags)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| {
                if split_artist.is_empty() {
                    "未知歌手".to_string()
                } else {
                    split_artist
                }
            });

        let album = item
            .get("AlbumName")
            .or_else(|| item.get("album_name"))
            .or_else(|| item.get("remark"))
            .and_then(|v| v.as_str())
            .map(strip_em_tags)
            .filter(|s| !s.is_empty());

        let artist_id = id_string(
            item.get("SingerId")
                .or_else(|| item.get("singerid"))
                .or_else(|| item.get("singerId"))
                .or_else(|| {
                    item.get("Authors")
                        .and_then(|v| v.as_array())
                        .and_then(|arr| arr.first())
                        .and_then(|a| a.get("author_id"))
                }),
        )
        .filter(|s| s != "0");
        let album_id = id_string(item.get("AlbumID").or_else(|| item.get("album_id")));
        let duration_sec = item
            .get("Duration")
            .or_else(|| item.get("duration"))
            .and_then(|v| v.as_f64())
            .filter(|d| *d > 0.0);

        let artwork_url = item
            .get("Image")
            .or_else(|| item.get("imgurl"))
            .or_else(|| {
                item.get("trans_param")
                    .and_then(|tp| tp.get("union_cover"))
            })
            .and_then(|v| v.as_str())
            .map(normalize_kugou_image)
            .filter(|s| !s.is_empty());

        let hash_128 = hash.clone().unwrap_or_else(|| raw_id.clone());
        let hash_320 = item
            .get("HQFileHash")
            .or_else(|| item.get("320hash"))
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty() && !s.chars().all(|c| c == '0'))
            .map(String::from);
        let hash_sq = item
            .get("SQFileHash")
            .or_else(|| item.get("sqhash"))
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty() && !s.chars().all(|c| c == '0'))
            .map(String::from);

        let mut types = vec![json!({ "type": "128k" })];
        let mut types_map = serde_json::Map::new();
        types_map.insert("128k".to_string(), json!({ "hash": hash_128 }));
        if let Some(h320) = &hash_320 {
            types.push(json!({ "type": "320k" }));
            types_map.insert("320k".to_string(), json!({ "hash": h320 }));
        }
        if let Some(hsq) = &hash_sq {
            types.push(json!({ "type": "flac" }));
            types_map.insert("flac".to_string(), json!({ "hash": hsq }));
        }

        // Standard LX `musicInfo` payload expected by third-party `kg` LX custom sources.
        let mut extra = serde_json::Map::new();
        extra.insert("source".to_string(), json!(PLATFORM_KG));
        extra.insert("id".to_string(), json!(raw_id));
        extra.insert("songmid".to_string(), json!(raw_id));
        extra.insert("hash".to_string(), json!(hash_128));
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
        if let Some(aaid) = id_string(item.get("album_audio_id")) {
            extra.insert("albumAudioId".to_string(), json!(aaid));
        }
        if let Some(interval) = format_interval(duration_sec) {
            extra.insert("interval".to_string(), json!(interval));
        }
        if let Some(img) = &artwork_url {
            extra.insert("img".to_string(), json!(img));
        }
        extra.insert("types".to_string(), json!(types));
        extra.insert("_types".to_string(), serde_json::Value::Object(types_map));

        Some(Track {
            uid: Track::compute_uid(PLATFORM_KG, &raw_id),
            plugin_id: PLATFORM_KG.to_string(),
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
        let page_num = page.max(1);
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
                let url = format!("{}/song_search_v2", self.search_base);
                let data = self
                    .get_json(
                        &url,
                        &[
                            ("keyword", query.to_string()),
                            ("page", page_num.to_string()),
                            ("pagesize", PAGE_SIZE.to_string()),
                            ("userid", "0".to_string()),
                            ("clientver", "".to_string()),
                            ("platform", "WebFilter".to_string()),
                            ("filter", "2".to_string()),
                            ("iscorrection", "1".to_string()),
                            ("privilege_filter", "0".to_string()),
                        ],
                        cookie,
                    )
                    .await?;
                let list = data
                    .get("data")
                    .and_then(|d| d.get("lists").or_else(|| d.get("info")))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                out.tracks = list.iter().filter_map(|s| self.normalize_song(s)).collect();
            }
            SearchType::Artist => {
                let url = format!("{}/api/v3/search/singer", self.mobile_base);
                let data = self
                    .get_json(
                        &url,
                        &[
                            ("format", "json".to_string()),
                            ("keyword", query.to_string()),
                            ("page", page_num.to_string()),
                            ("pagesize", PAGE_SIZE.to_string()),
                        ],
                        cookie,
                    )
                    .await?;
                let list = data
                    .get("data")
                    .and_then(|d| d.get("info"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                for a in list {
                    if let Some(id) = id_string(a.get("singerid").or_else(|| a.get("singerId"))) {
                        let name = a
                            .get("singername")
                            .or_else(|| a.get("singerName"))
                            .and_then(|v| v.as_str())
                            .map(strip_em_tags)
                            .filter(|s| !s.is_empty())
                            .unwrap_or_else(|| "未知歌手".to_string());
                        let avatar = a
                            .get("imgurl")
                            .or_else(|| a.get("imgUrl"))
                            .and_then(|v| v.as_str())
                            .map(normalize_kugou_image)
                            .filter(|s| !s.is_empty());
                        let works_num = a
                            .get("songcount")
                            .or_else(|| a.get("albumcount"))
                            .and_then(|v| v.as_u64())
                            .map(|n| n as u32);
                        let extra = json!({
                            "singerid": id,
                            "name": name,
                            "avatarUrl": avatar,
                            "worksNum": works_num
                        })
                        .to_string();
                        out.artists.push(ArtistItem {
                            plugin_id: PLATFORM_KG.to_string(),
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
                let url = format!("{}/api/v3/search/album", self.mobile_base);
                let data = self
                    .get_json(
                        &url,
                        &[
                            ("format", "json".to_string()),
                            ("keyword", query.to_string()),
                            ("page", page_num.to_string()),
                            ("pagesize", PAGE_SIZE.to_string()),
                        ],
                        cookie,
                    )
                    .await?;
                let list = data
                    .get("data")
                    .and_then(|d| d.get("info"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                for a in list {
                    if let Some(id) = id_string(a.get("albumid").or_else(|| a.get("albumId"))) {
                        let title = a
                            .get("albumname")
                            .or_else(|| a.get("albumName"))
                            .and_then(|v| v.as_str())
                            .map(strip_em_tags)
                            .filter(|s| !s.is_empty())
                            .unwrap_or_else(|| "未知专辑".to_string());
                        let artist = a
                            .get("singername")
                            .or_else(|| a.get("singerName"))
                            .and_then(|v| v.as_str())
                            .map(strip_em_tags)
                            .filter(|s| !s.is_empty());
                        let artwork = a
                            .get("imgurl")
                            .or_else(|| a.get("imgUrl"))
                            .and_then(|v| v.as_str())
                            .map(normalize_kugou_image)
                            .filter(|s| !s.is_empty());
                        let date = a
                            .get("publishtime")
                            .and_then(|v| v.as_str())
                            .map(|s| s.split(' ').next().unwrap_or(s).to_string())
                            .filter(|s| !s.is_empty());
                        let extra = json!({
                            "albumid": id,
                            "title": title,
                            "artist": artist,
                            "coverImg": artwork,
                            "description": a.get("intro").and_then(|v| v.as_str())
                        })
                        .to_string();
                        out.albums.push(AlbumItem {
                            plugin_id: PLATFORM_KG.to_string(),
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
                let url = format!("{}/api/v3/search/special", self.mobile_base);
                let data = self
                    .get_json(
                        &url,
                        &[
                            ("format", "json".to_string()),
                            ("keyword", query.to_string()),
                            ("page", page_num.to_string()),
                            ("pagesize", PAGE_SIZE.to_string()),
                        ],
                        cookie,
                    )
                    .await?;
                let list = data
                    .get("data")
                    .and_then(|d| d.get("info"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                for p in list {
                    if let Some(id) = id_string(p.get("specialid").or_else(|| p.get("specialId"))) {
                        let title = p
                            .get("specialname")
                            .and_then(|v| v.as_str())
                            .map(strip_em_tags)
                            .filter(|s| !s.is_empty())
                            .unwrap_or_else(|| "未命名歌单".to_string());
                        let artist = p
                            .get("nickname")
                            .and_then(|v| v.as_str())
                            .map(String::from)
                            .filter(|s| !s.is_empty());
                        let cover = p
                            .get("imgurl")
                            .and_then(|v| v.as_str())
                            .map(normalize_kugou_image)
                            .filter(|s| !s.is_empty());
                        let desc = p
                            .get("intro")
                            .and_then(|v| v.as_str())
                            .map(String::from)
                            .filter(|s| !s.is_empty());
                        let extra = json!({
                            "specialid": id,
                            "title": title,
                            "artist": artist,
                            "coverImg": cover,
                            "description": desc
                        })
                        .to_string();
                        out.sheets.push(MusicSheet {
                            plugin_id: PLATFORM_KG.to_string(),
                            raw_id: id,
                            title,
                            artist,
                            cover_url: cover,
                            description: desc,
                            play_count: p.get("playcount").and_then(|v| v.as_u64()),
                            tracks: Vec::new(),
                            extra_json: extra,
                        });
                    }
                }
            }
        }

        Ok(out)
    }

    pub async fn get_top_lists(&self, cookie: Option<&str>) -> Result<Vec<TopListGroup>, WhaleError> {
        let url = format!("{}/api/v3/rank/list", self.rank_base);
        if let Ok(data) = self
            .get_json(
                &url,
                &[
                    ("version", "9108".to_string()),
                    ("plat", "0".to_string()),
                    ("showtype", "2".to_string()),
                    ("parentid", "0".to_string()),
                    ("apiver", "6".to_string()),
                    ("area_code", "1".to_string()),
                    ("withsong", "0".to_string()),
                    ("with_res_tag", "0".to_string()),
                ],
                cookie,
            )
            .await
        {
            let items: Vec<TopListItem> = data
                .get("data")
                .and_then(|d| d.get("info"))
                .and_then(|v| v.as_array())
                .cloned()
                .unwrap_or_default()
                .into_iter()
                .take(8)
                .filter_map(|r| {
                    let id = id_string(r.get("rankid").or_else(|| r.get("id")))?;
                    let title = r
                        .get("rankname")
                        .and_then(|v| v.as_str())
                        .unwrap_or("酷狗榜单")
                        .to_string();
                    let cover = r
                        .get("imgurl")
                        .or_else(|| r.get("banner7url"))
                        .and_then(|v| v.as_str())
                        .map(normalize_kugou_image)
                        .filter(|s| !s.is_empty());
                    let desc = r
                        .get("intro")
                        .and_then(|v| v.as_str())
                        .map(String::from);
                    Some(TopListItem {
                        plugin_id: PLATFORM_KG.to_string(),
                        raw_id: id.clone(),
                        title: title.clone(),
                        cover_url: cover.clone(),
                        description: desc.clone(),
                        extra_json: json!({
                            "id": id,
                            "rankid": id,
                            "title": title,
                            "coverImg": cover,
                            "description": desc
                        })
                        .to_string(),
                    })
                })
                .collect();
            if !items.is_empty() {
                return Ok(vec![TopListGroup {
                    title: "酷狗榜单".to_string(),
                    items,
                }]);
            }
        }

        let static_charts = [
            ("6666", "酷狗飙升榜"),
            ("8888", "酷狗TOP500"),
            ("52144", "抖音热歌榜"),
            ("52767", "快手热歌榜"),
        ];
        let items = static_charts
            .iter()
            .map(|(id, title)| TopListItem {
                plugin_id: PLATFORM_KG.to_string(),
                raw_id: (*id).to_string(),
                title: (*title).to_string(),
                cover_url: None,
                description: Some("酷狗音乐官方榜单".to_string()),
                extra_json: json!({ "id": id, "rankid": id, "title": title }).to_string(),
            })
            .collect();
        Ok(vec![TopListGroup {
            title: "酷狗榜单".to_string(),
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
        let rank_id = id_string(parsed.get("rankid").or_else(|| parsed.get("id")))
            .unwrap_or_else(|| "8888".to_string());
        let url = format!("{}/api/v3/rank/song", self.rank_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("version", "9108".to_string()),
                    ("ranktype", "1".to_string()),
                    ("plat", "0".to_string()),
                    ("pagesize", "50".to_string()),
                    ("area_code", "1".to_string()),
                    ("page", page.max(1).to_string()),
                    ("rankid", rank_id),
                    ("show_portrait_mv", "1".to_string()),
                ],
                cookie,
            )
            .await?;

        Ok(data
            .get("data")
            .and_then(|d| d.get("info"))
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
            RecommendTag { id: "0".to_string(), title: "推荐".to_string() },
            RecommendTag { id: "9".to_string(), title: "流行".to_string() },
            RecommendTag { id: "10".to_string(), title: "华语".to_string() },
            RecommendTag { id: "13".to_string(), title: "轻音乐".to_string() },
        ])
    }

    pub async fn get_recommend_sheets(
        &self,
        tag_id: Option<&str>,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        let tag = tag_id.filter(|s| !s.is_empty()).unwrap_or("0");
        let url = format!("{}/api/v3/tag/specialList", self.mobile_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("plat", "0".to_string()),
                    ("page", page.max(1).to_string()),
                    ("pagesize", PAGE_SIZE.to_string()),
                    ("tagid", tag.to_string()),
                    ("sort", "2".to_string()),
                ],
                cookie,
            )
            .await?;

        Ok(data
            .get("data")
            .and_then(|d| d.get("info"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .into_iter()
            .filter_map(|p| {
                let id = id_string(p.get("specialid").or_else(|| p.get("id")))?;
                let title = p
                    .get("specialname")
                    .and_then(|v| v.as_str())
                    .unwrap_or("酷狗歌单")
                    .to_string();
                let artist = p.get("nickname").and_then(|v| v.as_str()).map(String::from);
                let cover = p
                    .get("imgurl")
                    .and_then(|v| v.as_str())
                    .map(normalize_kugou_image)
                    .filter(|s| !s.is_empty());
                let desc = p.get("intro").and_then(|v| v.as_str()).map(String::from);
                Some(MusicSheet {
                    plugin_id: PLATFORM_KG.to_string(),
                    raw_id: id.clone(),
                    title: title.clone(),
                    artist: artist.clone(),
                    cover_url: cover.clone(),
                    description: desc.clone(),
                    play_count: p.get("playcount").and_then(|v| v.as_u64()),
                    tracks: Vec::new(),
                    extra_json: json!({
                        "specialid": id,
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
        let special_id = id_string(parsed.get("specialid").or_else(|| parsed.get("id")))
            .ok_or_else(|| WhaleError::InvalidArgument("缺少酷狗歌单 ID".to_string()))?;

        let url = format!("{}/api/v3/special/song", self.mobile_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("format", "json".to_string()),
                    ("specialid", special_id.clone()),
                    ("page", page.max(1).to_string()),
                    ("pagesize", "50".to_string()),
                ],
                cookie,
            )
            .await?;

        let tracks = data
            .get("data")
            .and_then(|d| d.get("info"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .iter()
            .filter_map(|s| self.normalize_song(s))
            .collect();

        let title = parsed
            .get("title")
            .and_then(|v| v.as_str())
            .unwrap_or("酷狗歌单")
            .to_string();
        let artist = parsed.get("artist").and_then(|v| v.as_str()).map(String::from);
        let cover = parsed
            .get("coverImg")
            .and_then(|v| v.as_str())
            .map(normalize_kugou_image)
            .filter(|s| !s.is_empty());
        let desc = parsed
            .get("description")
            .and_then(|v| v.as_str())
            .map(String::from);

        Ok(MusicSheet {
            plugin_id: PLATFORM_KG.to_string(),
            raw_id: special_id,
            title,
            artist,
            cover_url: cover,
            description: desc,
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
        .ok_or_else(|| WhaleError::InvalidArgument("缺少酷狗专辑 ID".to_string()))?;

        let url = format!("{}/api/v3/album/song", self.mobile_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("format", "json".to_string()),
                    ("albumid", album_id.clone()),
                    ("page", page.max(1).to_string()),
                    ("pagesize", "50".to_string()),
                ],
                cookie,
            )
            .await?;

        let tracks = data
            .get("data")
            .and_then(|d| d.get("info"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .iter()
            .filter_map(|s| self.normalize_song(s))
            .collect();

        let title = parsed
            .get("title")
            .or_else(|| parsed.get("albumname"))
            .and_then(|v| v.as_str())
            .map(strip_em_tags)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "酷狗专辑".to_string());
        let artist = parsed
            .get("artist")
            .or_else(|| parsed.get("singername"))
            .and_then(|v| v.as_str())
            .map(strip_em_tags)
            .filter(|s| !s.is_empty());
        let cover = parsed
            .get("coverImg")
            .or_else(|| parsed.get("imgurl"))
            .and_then(|v| v.as_str())
            .map(normalize_kugou_image)
            .filter(|s| !s.is_empty());

        Ok(MusicSheet {
            plugin_id: PLATFORM_KG.to_string(),
            raw_id: album_id,
            title,
            artist,
            cover_url: cover,
            description: parsed
                .get("description")
                .and_then(|v| v.as_str())
                .map(String::from),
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
        let singer_id = id_string(
            parsed
                .get("singerid")
                .or_else(|| parsed.get("singerId"))
                .or_else(|| parsed.get("id")),
        )
        .ok_or_else(|| WhaleError::InvalidArgument("缺少酷狗歌手 ID".to_string()))?;

        let url = format!("{}/api/v3/singer/song", self.mobile_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("format", "json".to_string()),
                    ("singerid", singer_id.clone()),
                    ("page", page.max(1).to_string()),
                    ("pagesize", "50".to_string()),
                    ("sorttype", "2".to_string()),
                ],
                cookie,
            )
            .await?;

        let tracks = data
            .get("data")
            .and_then(|d| d.get("info"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .iter()
            .filter_map(|s| self.normalize_song(s))
            .collect();

        let title = parsed
            .get("name")
            .or_else(|| parsed.get("singername"))
            .and_then(|v| v.as_str())
            .map(strip_em_tags)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "酷狗歌手".to_string());
        let cover = parsed
            .get("avatarUrl")
            .or_else(|| parsed.get("imgurl"))
            .and_then(|v| v.as_str())
            .map(normalize_kugou_image)
            .filter(|s| !s.is_empty());

        Ok(MusicSheet {
            plugin_id: PLATFORM_KG.to_string(),
            raw_id: singer_id,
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
        let re = Regex::new(r"(?:special/single/|specialid=)(\d+)|^(\d+)$")
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;
        let caps = re
            .captures(trimmed)
            .ok_or_else(|| WhaleError::InvalidArgument("无法识别酷狗歌单链接或 ID".to_string()))?;
        let id = caps
            .get(1)
            .or_else(|| caps.get(2))
            .map(|m| m.as_str())
            .unwrap_or_default();
        let sheet = self
            .get_music_sheet_info(&json!({ "specialid": id }).to_string(), 1, cookie)
            .await?;
        Ok((sheet.title, sheet.tracks))
    }

    pub async fn get_lyric(
        &self,
        track: &Track,
        cookie: Option<&str>,
    ) -> Result<(Option<String>, Option<String>), WhaleError> {
        let extra: serde_json::Value = serde_json::from_str(&track.extra_json).unwrap_or(json!({}));
        let hash = extra
            .get("hash")
            .and_then(|v| v.as_str())
            .unwrap_or(&track.raw_id);
        let keyword = if track.artist.is_empty() {
            track.title.clone()
        } else {
            format!("{} - {}", track.artist, track.title)
        };
        let dur_ms = (track.duration_sec.unwrap_or(240.0) * 1000.0).round() as u64;

        let search_url = format!("{}/search", self.lyric_search_base);
        let search_resp = self
            .get_json(
                &search_url,
                &[
                    ("ver", "1".to_string()),
                    ("man", "yes".to_string()),
                    ("client", "mobi".to_string()),
                    ("keyword", keyword),
                    ("duration", dur_ms.to_string()),
                    ("hash", hash.to_string()),
                ],
                cookie,
            )
            .await?;

        let cand = search_resp
            .get("candidates")
            .and_then(|v| v.as_array())
            .and_then(|a| a.first());
        let Some(cand) = cand else {
            return Ok((None, None));
        };
        let Some(lid) = id_string(cand.get("id")) else {
            return Ok((None, None));
        };
        let Some(accesskey) = cand.get("accesskey").and_then(|v| v.as_str()) else {
            return Ok((None, None));
        };

        let dl_url = format!("{}/download", self.lyric_download_base);
        let dl_resp = self
            .get_json(
                &dl_url,
                &[
                    ("ver", "1".to_string()),
                    ("client", "pc".to_string()),
                    ("id", lid),
                    ("accesskey", accesskey.to_string()),
                    ("fmt", "lrc".to_string()),
                    ("charset", "utf8".to_string()),
                ],
                cookie,
            )
            .await?;

        let raw_b64 = dl_resp
            .get("content")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim();
        if raw_b64.is_empty() {
            return Ok((None, None));
        }
        let decoded = base64::engine::general_purpose::STANDARD
            .decode(raw_b64)
            .ok()
            .and_then(|bytes| String::from_utf8(bytes).ok())
            .filter(|s| !s.trim().is_empty());
        Ok((decoded, None))
    }

    pub async fn get_media_url(
        &self,
        track: &Track,
        quality: AudioQuality,
        cookie: Option<&str>,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        let extra: serde_json::Value = serde_json::from_str(&track.extra_json).unwrap_or(json!({}));
        let hash = pick_kugou_hash(&extra, quality, &track.raw_id);
        let album_id = id_string(extra.get("albumId").or_else(|| extra.get("album_id")))
            .unwrap_or_default();
        let has_cookie = cookie.map(str::trim).filter(|s| !s.is_empty()).is_some();
        let effective_cookie = cookie
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("kg_mid=1");

        let url = format!("{}/yy/index.php", self.play_base);
        let data = self
            .get_json(
                &url,
                &[
                    ("r", "play/getdata".to_string()),
                    ("hash", hash),
                    ("album_id", album_id),
                    ("dfid", "1".to_string()),
                    ("mid", "1".to_string()),
                ],
                Some(effective_cookie),
            )
            .await?;

        let inner = data.get("data").unwrap_or(&data);
        // Kugou sets `is_free_part == 1` on 60s trial clips for VIP-gated songs.
        let is_trial = inner
            .get("is_free_part")
            .and_then(|v| v.as_i64())
            .unwrap_or(0)
            == 1
            || (!has_cookie
                && inner
                    .get("privilege")
                    .and_then(|v| v.as_i64())
                    .unwrap_or(0)
                    >= 8);
        if is_trial {
            return Ok(None);
        }

        let play_url = inner
            .get("play_url")
            .or_else(|| inner.get("play_backup_url"))
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|u| !u.is_empty());

        let Some(raw_url) = play_url else {
            return Ok(None);
        };

        let clean = clean_cdn_url(PLATFORM_KG, raw_url);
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
            resolved_plugin_id: Some(PLATFORM_KG.to_string()),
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
                platform_id: PLATFORM_KG.to_string(),
                logged_in: false,
                ..Default::default()
            });
        };

        let uid = cookie_value(Some(ck), "userid")
            .or_else(|| cookie_value(Some(ck), "KugooID"))
            .filter(|id| id != "0");
        let token = cookie_value(Some(ck), "t").or_else(|| cookie_value(Some(ck), "token"));
        if uid.is_none() && token.is_none() {
            return Ok(PlatformAccountInfo {
                platform_id: PLATFORM_KG.to_string(),
                logged_in: false,
                ..Default::default()
            });
        }

        if let Ok(info) = self
            .get_json(
                &format!("{}/yy/index.php", self.play_base),
                &[("r", "user/getinfo".to_string())],
                Some(ck),
            )
            .await
        {
            if let Some(d) = info.get("data").filter(|v| v.is_object()) {
                let nick = d
                    .get("nickname")
                    .or_else(|| d.get("username"))
                    .and_then(|v| v.as_str())
                    .map(String::from)
                    .filter(|s| !s.trim().is_empty());
                let avatar = d
                    .get("pic")
                    .and_then(|v| v.as_str())
                    .map(|u| u.replace("http://", "https://"))
                    .filter(|s| !s.trim().is_empty());
                let raw_vip = d
                    .get("is_vip")
                    .and_then(|v| {
                        v.as_i64()
                            .or_else(|| v.as_str().and_then(|s| s.trim().parse::<i64>().ok()))
                            .or_else(|| v.as_bool().map(|b| if b { 1 } else { 0 }))
                    })
                    .unwrap_or(0);
                let vip_end_ms = d
                    .get("vip_end_time")
                    .or_else(|| d.get("m_end_time"))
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
                    platform_id: PLATFORM_KG.to_string(),
                    logged_in: true,
                    user_id: uid,
                    nickname: nick.or_else(|| Some("酷狗用户".to_string())),
                    avatar_url: avatar,
                    is_vip,
                    vip_label: if is_vip {
                        Some("酷狗 VIP".to_string())
                    } else {
                        None
                    },
                });
            }
        }

        Ok(PlatformAccountInfo {
            platform_id: PLATFORM_KG.to_string(),
            logged_in: true,
            user_id: uid.clone(),
            nickname: Some(
                uid.map(|id| format!("酷狗用户 {id}"))
                    .unwrap_or_else(|| "酷狗用户".to_string()),
            ),
            avatar_url: None,
            is_vip: false,
            vip_label: None,
        })
    }

    pub async fn list_account_playlists(
        &self,
        _cookie: Option<&str>,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        // Kugou web cookies do not expose an unauthenticated-client user playlist list API.
        Ok(Vec::new())
    }
}

fn pick_kugou_hash(extra: &serde_json::Value, quality: AudioQuality, fallback_id: &str) -> String {
    let pref_keys: &[&str] = match quality {
        AudioQuality::Super => &["flac", "320k", "128k"],
        AudioQuality::High => &["320k", "128k"],
        AudioQuality::Standard | AudioQuality::Low => &["128k"],
    };
    if let Some(types) = extra.get("_types").and_then(|v| v.as_object()) {
        for key in pref_keys {
            if let Some(h) = types
                .get(*key)
                .and_then(|obj| obj.get("hash"))
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                return h.to_string();
            }
        }
    }
    extra
        .get("hash")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(fallback_id)
        .to_string()
}

fn split_kugou_filename(filename: &str) -> (String, String) {
    let cleaned = strip_em_tags(filename);
    if let Some((artist, title)) = cleaned.split_once(" - ") {
        (artist.trim().to_string(), title.trim().to_string())
    } else {
        (String::new(), cleaned)
    }
}

fn strip_em_tags(raw: &str) -> String {
    raw.replace("<em>", "")
        .replace("</em>", "")
        .replace("&amp;", "&")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .trim()
        .to_string()
}

fn normalize_kugou_image(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    trimmed
        .replace("{size}", "400")
        .replace("http://", "https://")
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
