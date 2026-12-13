//! Built-in NetEase Cloud Music (`wy`) provider using EAPI + optional cookie.

use crate::error::WhaleError;
use crate::models::{
    AlbumItem, ArtistItem, AudioQuality, MusicSheet, PlatformAccountInfo, PlayableSource,
    RecommendTag, SearchResult, SearchType, TopListGroup, TopListItem, Track,
};
use crate::platforms::crypto::netease_eapi_params;
use crate::platforms::{clean_cdn_url, format_interval, PLATFORM_WY};
use chrono::Utc;
use regex::Regex;
use serde_json::json;
use std::collections::{HashMap, HashSet};

const DEFAULT_WY_BASE: &str = "https://music.163.com";
const CHART_NAMES: [&str; 4] = ["飙升榜", "新歌榜", "热歌榜", "原创榜"];
const PAGE_SIZE: usize = 30;
const SONG_DETAIL_BATCH: usize = 500;
const ARTIST_PAGE_SIZE: usize = 100;
const MAX_ARTIST_PAGES: usize = 1000;

#[derive(Clone)]
pub struct NeteasePlatform {
    http: reqwest::Client,
    base_url: String,
}

impl NeteasePlatform {
    pub fn new(http: reqwest::Client) -> Self {
        Self::with_base_url(http, DEFAULT_WY_BASE.to_string())
    }

    pub fn with_base_url(http: reqwest::Client, base_url: String) -> Self {
        Self {
            http,
            base_url: base_url.trim_end_matches('/').to_string(),
        }
    }

    async fn post_eapi(
        &self,
        api_path: &str,
        eapi_path: &str,
        body: serde_json::Value,
        cookie: Option<&str>,
    ) -> Result<serde_json::Value, WhaleError> {
        let body_json = body.to_string();
        let params = netease_eapi_params(api_path, &body_json);
        let url = format!("{}{}", self.base_url, eapi_path);

        let cookie_header = match cookie.map(str::trim).filter(|c| !c.is_empty()) {
            Some(user_cookie) => {
                if user_cookie.contains("os=") {
                    user_cookie.to_string()
                } else {
                    format!("{user_cookie}; os=pc; appver=2.9.7")
                }
            }
            None => "os=pc; appver=2.9.7".to_string(),
        };

        let resp = self
            .http
            .post(&url)
            .header("Referer", "https://music.163.com/")
            .header(
                "User-Agent",
                "Mozilla/5.0 (Linux; Android 11; M2007J3SC) NeteaseMusic/8.7.01",
            )
            .header("Cookie", cookie_header)
            .form(&[("params", params)])
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("网易云接口请求失败: {e}")))?;

        if !resp.status().is_success() {
            // 旧网关可能直接以 HTTP 状态表示作品路由不可用，交给分页调用方按页码决定是否回退。
            let status = resp.status().as_u16();
            if api_path == "/api/v1/artist/songs" && matches!(status, 404 | 405 | 501) {
                return Ok(json!({ "code": status }));
            }
            return Err(WhaleError::NetworkError(format!(
                "网易云接口返回 HTTP {}",
                resp.status().as_u16()
            )));
        }

        resp.json::<serde_json::Value>()
            .await
            .map_err(|e| WhaleError::PluginError(format!("网易云响应 JSON 解析失败: {e}")))
    }

    fn normalize_song(&self, raw: &serde_json::Value) -> Option<Track> {
        let raw_id = raw
            .get("id")
            .and_then(|v| match v {
                serde_json::Value::String(s) => Some(s.clone()),
                serde_json::Value::Number(n) => Some(n.to_string()),
                _ => None,
            })
            .filter(|s| !s.is_empty())?;

        let title = raw
            .get("name")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("未知歌曲")
            .to_string();

        let artists_arr = raw
            .get("ar")
            .or_else(|| raw.get("artists"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let artist_entries: Vec<serde_json::Value> = artists_arr
            .iter()
            .filter_map(|a| {
                let name = a.get("name").and_then(|n| n.as_str()).map(str::trim).filter(|s| !s.is_empty())?;
                let id = id_string(a.get("id")).filter(|s| s != "0");
                let mut obj = serde_json::Map::new();
                obj.insert("name".to_string(), json!(name));
                if let Some(aid) = id {
                    obj.insert("id".to_string(), json!(aid));
                }
                Some(serde_json::Value::Object(obj))
            })
            .collect();
        let artist_names: Vec<String> = artists_arr
            .iter()
            .filter_map(|a| a.get("name").and_then(|n| n.as_str()).map(String::from))
            .collect();
        let first_artist_id = artists_arr
            .iter()
            .find_map(|a| id_string(a.get("id")).filter(|s| s != "0"));
        let artist = if artist_names.is_empty() {
            "未知歌手".to_string()
        } else {
            artist_names.join(" / ")
        };

        let album_obj = raw.get("al").or_else(|| raw.get("album"));
        let album = album_obj
            .and_then(|a| a.get("name"))
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(String::from);
        let album_id = album_obj.and_then(|a| a.get("id")).and_then(|v| match v {
            serde_json::Value::String(s) => Some(s.clone()),
            serde_json::Value::Number(n) => Some(n.to_string()),
            _ => None,
        });

        let artwork_url = album_obj
            .and_then(|a| {
                a.get("picUrl")
                    .and_then(|v| v.as_str())
                    .map(String::from)
                    .or_else(|| {
                        a.get("pic")
                            .or_else(|| a.get("picId"))
                            .and_then(|v| match v {
                                serde_json::Value::Number(n) => Some(n.to_string()),
                                serde_json::Value::String(s) => Some(s.clone()),
                                _ => None,
                            })
                            .map(|pid| format!("{}/api/img/blur/{pid}", self.base_url))
                    })
            })
            .map(|u| u.replace("http://", "https://"));

        let duration_ms = raw
            .get("dt")
            .or_else(|| raw.get("duration"))
            .and_then(|v| v.as_f64());
        let duration_sec = duration_ms.map(|ms| (ms / 1000.0).round());
        let fee = raw.get("fee").and_then(|v| v.as_i64()).unwrap_or(0);

        // Emit standard LX `musicInfo` fields so any LX source receives expected aliases.
        let mut extra = serde_json::Map::new();
        extra.insert("source".to_string(), json!(PLATFORM_WY));
        extra.insert("id".to_string(), json!(raw_id));
        extra.insert("songmid".to_string(), json!(raw_id));
        extra.insert("name".to_string(), json!(title));
        extra.insert("singer".to_string(), json!(artist));
        if let Some(aid) = &first_artist_id {
            extra.insert("artistId".to_string(), json!(aid));
        }
        if !artist_entries.is_empty() {
            extra.insert("artists".to_string(), serde_json::Value::Array(artist_entries));
        }
        if let Some(alb) = &album {
            extra.insert("albumName".to_string(), json!(alb));
        }
        if let Some(aid) = &album_id {
            extra.insert("albumId".to_string(), json!(aid));
        }
        if let Some(d) = duration_sec {
            extra.insert("duration".to_string(), json!(d));
        }
        if let Some(iv) = format_interval(duration_sec) {
            extra.insert("interval".to_string(), json!(iv));
        }
        if let Some(art) = &artwork_url {
            extra.insert("pic".to_string(), json!(art));
        }
        extra.insert("fee".to_string(), json!(fee));

        Some(Track {
            uid: Track::compute_uid(PLATFORM_WY, &raw_id),
            plugin_id: PLATFORM_WY.to_string(),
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
        let p = page.max(1);
        let offset = (p - 1) as usize * PAGE_SIZE;
        let wy_type = match search_type {
            SearchType::Music => 1,
            SearchType::Album => 10,
            SearchType::Artist => 100,
            SearchType::Sheet => 1000,
        };

        let val = self
            .post_eapi(
                "/api/cloudsearch/pc",
                "/eapi/cloudsearch/pc",
                json!({
                    "s": query,
                    "type": wy_type,
                    "offset": offset,
                    "limit": PAGE_SIZE,
                    "total": true
                }),
                cookie,
            )
            .await?;

        let result = val.get("result").unwrap_or(&val);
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
                let songs = result
                    .get("songs")
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = songs.len() < PAGE_SIZE;
                out.tracks = songs.iter().filter_map(|s| self.normalize_song(s)).collect();
            }
            SearchType::Artist => {
                let artists = result
                    .get("artists")
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = artists.len() < PAGE_SIZE;
                for a in artists {
                    if let Some(id) = id_string(a.get("id")) {
                        out.artists.push(ArtistItem {
                            plugin_id: PLATFORM_WY.to_string(),
                            raw_id: id,
                            name: a
                                .get("name")
                                .and_then(|v| v.as_str())
                                .unwrap_or("未知歌手")
                                .to_string(),
                            avatar_url: a
                                .get("picUrl")
                                .or_else(|| a.get("img1v1Url"))
                                .and_then(|v| v.as_str())
                                .map(|u| u.replace("http://", "https://")),
                            works_num: a
                                .get("musicSize")
                                .and_then(|v| v.as_u64())
                                .map(|n| n as u32),
                            extra_json: a.to_string(),
                        });
                    }
                }
            }
            SearchType::Album => {
                let albums = result
                    .get("albums")
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = albums.len() < PAGE_SIZE;
                for a in albums {
                    if let Some(id) = id_string(a.get("id")) {
                        let artwork = a
                            .get("picUrl")
                            .and_then(|v| v.as_str())
                            .map(|u| u.replace("http://", "https://"))
                            .or_else(|| {
                                id_string(a.get("picId"))
                                    .map(|pid| format!("{}/api/img/blur/{pid}", self.base_url))
                            });
                        out.albums.push(AlbumItem {
                            plugin_id: PLATFORM_WY.to_string(),
                            raw_id: id,
                            title: a
                                .get("name")
                                .and_then(|v| v.as_str())
                                .unwrap_or("未知专辑")
                                .to_string(),
                            artist: a
                                .get("artist")
                                .and_then(|ar| ar.get("name"))
                                .and_then(|v| v.as_str())
                                .map(String::from),
                            artwork_url: artwork,
                            date: a
                                .get("publishTime")
                                .and_then(|v| v.as_i64())
                                .and_then(|ms| chrono::DateTime::from_timestamp_millis(ms))
                                .map(|dt| dt.format("%Y").to_string()),
                            extra_json: a.to_string(),
                        });
                    }
                }
            }
            SearchType::Sheet => {
                let sheets = result
                    .get("playlists")
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = sheets.len() < PAGE_SIZE;
                for p in sheets {
                    if let Some(id) = id_string(p.get("id")) {
                        out.sheets.push(MusicSheet {
                            plugin_id: PLATFORM_WY.to_string(),
                            raw_id: id,
                            title: p
                                .get("name")
                                .and_then(|v| v.as_str())
                                .unwrap_or("未命名歌单")
                                .to_string(),
                            artist: p
                                .get("creator")
                                .and_then(|c| c.get("nickname"))
                                .and_then(|v| v.as_str())
                                .map(String::from),
                            cover_url: p
                                .get("coverImgUrl")
                                .and_then(|v| v.as_str())
                                .map(|u| u.replace("http://", "https://")),
                            description: p
                                .get("description")
                                .and_then(|v| v.as_str())
                                .map(String::from),
                            play_count: p.get("playCount").and_then(|v| v.as_u64()),
                            tracks: Vec::new(),
                            extra_json: p.to_string(),
                        });
                    }
                }
            }
        }
        Ok(out)
    }

    pub async fn get_top_lists(&self, cookie: Option<&str>) -> Result<Vec<TopListGroup>, WhaleError> {
        let val = self
            .post_eapi("/api/toplist/detail", "/eapi/toplist/detail", json!({}), cookie)
            .await?;
        let all = val
            .get("list")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        let mut picked: Vec<serde_json::Value> = CHART_NAMES
            .iter()
            .filter_map(|name| {
                all.iter()
                    .find(|item| item.get("name").and_then(|n| n.as_str()) == Some(*name))
                    .cloned()
            })
            .collect();

        if picked.is_empty() {
            picked = all.into_iter().take(4).collect();
        }

        let items = picked
            .into_iter()
            .filter_map(|p| {
                let id = id_string(p.get("id"))?;
                let title = p
                    .get("name")
                    .and_then(|v| v.as_str())
                    .unwrap_or("官方榜单")
                    .to_string();
                let cover = p
                    .get("coverImgUrl")
                    .and_then(|v| v.as_str())
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(|u| {
                        if u.starts_with("//") {
                            format!("https:{u}")
                        } else {
                            u.replace("http://", "https://")
                        }
                    });
                let desc = p
                    .get("updateFrequency")
                    .and_then(|v| v.as_str())
                    .unwrap_or("网易云音乐官方榜单")
                    .to_string();
                let extra = json!({
                    "id": id,
                    "title": title,
                    "coverImg": cover,
                    "description": desc,
                })
                .to_string();
                Some(TopListItem {
                    plugin_id: PLATFORM_WY.to_string(),
                    raw_id: id,
                    title,
                    cover_url: cover,
                    description: Some(desc),
                    extra_json: extra,
                })
            })
            .collect();

        Ok(vec![TopListGroup {
            title: "网易云音乐榜单".to_string(),
            items,
        }])
    }

    pub async fn get_top_list_detail(
        &self,
        extra_json: &str,
        _page: u32,
        cookie: Option<&str>,
    ) -> Result<Vec<Track>, WhaleError> {
        let parsed: serde_json::Value =
            serde_json::from_str(extra_json).unwrap_or_else(|_| json!({}));
        let id = id_string(parsed.get("id"))
            .ok_or_else(|| WhaleError::InvalidArgument("榜单缺少 id".to_string()))?;
        let val = self
            .post_eapi(
                "/api/v6/playlist/detail",
                "/eapi/v6/playlist/detail",
                json!({ "id": id, "n": 300, "s": 0, "t": 0 }),
                cookie,
            )
            .await?;
        let tracks = val
            .get("playlist")
            .or_else(|| val.get("result"))
            .and_then(|p| p.get("tracks"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        Ok(tracks.iter().filter_map(|s| self.normalize_song(s)).collect())
    }

    pub async fn get_recommend_sheet_tags(
        &self,
        cookie: Option<&str>,
    ) -> Result<Vec<RecommendTag>, WhaleError> {
        if let Ok(val) = self
            .post_eapi(
                "/api/playlist/catalogue",
                "/eapi/playlist/catalogue",
                json!({}),
                cookie,
            )
            .await
        {
            if let Some(sub) = val.get("sub").and_then(|v| v.as_array()) {
                let mut tags: Vec<RecommendTag> = vec![RecommendTag {
                    id: "全部".to_string(),
                    title: "全部".to_string(),
                }];
                for item in sub.iter().take(12) {
                    if let Some(name) = item.get("name").and_then(|v| v.as_str()) {
                        if !tags.iter().any(|t| t.id == name) {
                            tags.push(RecommendTag {
                                id: name.to_string(),
                                title: name.to_string(),
                            });
                        }
                    }
                }
                if tags.len() > 1 {
                    return Ok(tags);
                }
            }
        }

        Ok(["全部", "华语", "流行", "摇滚", "民谣", "电子", "轻音乐"]
            .into_iter()
            .map(|t| RecommendTag {
                id: t.to_string(),
                title: t.to_string(),
            })
            .collect())
    }

    pub async fn get_recommend_sheets(
        &self,
        tag_id: Option<&str>,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        let p = page.max(1);
        let offset = (p - 1) * 30;
        let cat = tag_id
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("全部");
        let val = self
            .post_eapi(
                "/api/playlist/list",
                "/eapi/playlist/list",
                json!({
                    "cat": cat,
                    "order": "hot",
                    "offset": offset,
                    "limit": 30,
                    "total": true
                }),
                cookie,
            )
            .await?;

        let playlists = val
            .get("playlists")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        Ok(playlists
            .into_iter()
            .filter_map(|p| {
                let id = id_string(p.get("id"))?;
                let title = p
                    .get("name")
                    .and_then(|v| v.as_str())
                    .unwrap_or("推荐歌单")
                    .to_string();
                let cover = p
                    .get("coverImgUrl")
                    .and_then(|v| v.as_str())
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(|u| {
                        if u.starts_with("//") {
                            format!("https:{u}")
                        } else {
                            u.replace("http://", "https://")
                        }
                    });
                let artist = p
                    .get("creator")
                    .and_then(|c| c.get("nickname"))
                    .and_then(|v| v.as_str())
                    .map(String::from);
                let description = p
                    .get("description")
                    .and_then(|v| v.as_str())
                    .map(String::from);
                let play_count = p.get("playCount").and_then(|v| v.as_u64());
                let extra = json!({
                    "id": id,
                    "title": title,
                    "coverImg": cover,
                    "description": description
                })
                .to_string();
                Some(MusicSheet {
                    plugin_id: PLATFORM_WY.to_string(),
                    raw_id: id,
                    title,
                    artist,
                    cover_url: cover,
                    description,
                    play_count,
                    tracks: Vec::new(),
                    extra_json: extra,
                })
            })
            .collect())
    }

    /// 歌单返回的内嵌曲目可能截断或乱序。按完整索引补缺，批次返回顺序不参与排序。
    async fn playlist_tracks(
        &self,
        playlist: &serde_json::Value,
        cookie: Option<&str>,
    ) -> Result<Vec<Track>, WhaleError> {
        let embedded: Vec<_> = playlist["tracks"].as_array().into_iter().flatten()
            .filter_map(|song| self.normalize_song(song))
            .collect();
        let Some(ids) = playlist["trackIds"].as_array().filter(|ids| !ids.is_empty()) else {
            return Ok(embedded);
        };

        let mut seen = HashSet::new();
        let mut order: Vec<_> = ids.iter()
            .filter_map(|entry| id_string(Some(entry.get("id").unwrap_or(entry))))
            .filter(|id| seen.insert(id.clone()))
            .collect();
        let mut by_id = HashMap::new();
        for track in embedded {
            // 兼容索引不完整的旧响应，保留只出现在 tracks 中的有效曲目。
            if seen.insert(track.raw_id.clone()) {
                order.push(track.raw_id.clone());
            }
            by_id.insert(track.raw_id.clone(), track);
        }
        let missing: Vec<_> = order.iter()
            .filter(|id| !by_id.contains_key(*id))
            .map(|id| id.parse::<u64>().map_err(|_| {
                WhaleError::PluginError("网易云歌单包含无效曲目标识".into())
            }))
            .collect::<Result<_, _>>()?;
        for (index, batch) in missing.chunks(SONG_DETAIL_BATCH).enumerate() {
            let label = format!("网易云歌单第 {} 批曲目", index + 1);
            let entries: Vec<_> = batch.iter().map(|id| json!({"id": id})).collect();
            // EAPI 要求两个字段均为序列化后的数组字符串。
            let response = self.post_eapi(
                "/api/v3/song/detail",
                "/eapi/v3/song/detail",
                json!({"c": json!(entries).to_string(), "ids": json!(batch).to_string()}),
                cookie,
            ).await.map_err(|e| WhaleError::PluginError(format!("{label}加载失败：{e}")))?;
            let songs = Self::response_songs(&response, &label)?;
            for track in songs.iter().filter_map(|song| self.normalize_song(song)) {
                by_id.entry(track.raw_id.clone()).or_insert(track);
            }
            if batch.iter().any(|id| !by_id.contains_key(&id.to_string())) {
                return Err(WhaleError::PluginError(format!("{label}返回不完整，请重试")));
            }
        }
        Ok(order.iter().filter_map(|id| by_id.remove(id)).collect())
    }

    /// HTTP 成功仍可能携带业务错误，避免把错误页当成末页。
    fn check_detail_code(response: &serde_json::Value, label: &str) -> Result<(), WhaleError> {
        if let Some(code) = id_string(response.get("code")).filter(|code| code != "200") {
            return Err(WhaleError::PluginError(format!("{label}加载失败，错误码 {code}")));
        }
        Ok(())
    }

    fn response_songs<'a>(
        response: &'a serde_json::Value,
        label: &str,
    ) -> Result<&'a [serde_json::Value], WhaleError> {
        Self::check_detail_code(response, label)?;
        response["songs"].as_array().map(Vec::as_slice)
            .ok_or_else(|| WhaleError::PluginError(format!("{label}缺少曲目列表")))
    }

    pub async fn get_music_sheet_info(
        &self,
        extra_json: &str,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<MusicSheet, WhaleError> {
        let parsed: serde_json::Value =
            serde_json::from_str(extra_json).unwrap_or_else(|_| json!({}));
        let id = id_string(parsed.get("id"))
            .ok_or_else(|| WhaleError::InvalidArgument("歌单缺少 id".to_string()))?;

        // 端侧按页探测结束，只有第一页发起网络请求并返回完整歌单。
        let val = if page > 1 {
            serde_json::Value::Null
        } else {
            self.post_eapi(
                "/api/v6/playlist/detail",
                "/eapi/v6/playlist/detail",
                json!({ "id": id, "n": 1000, "s": 0, "t": 0 }),
                cookie,
            ).await?
        };
        Self::check_detail_code(&val, "网易云歌单")?;

        let pl = val
            .get("playlist")
            .or_else(|| val.get("result"))
            .unwrap_or(&val);
        let tracks = self.playlist_tracks(pl, cookie).await?;

        let sheet_id = id_string(pl.get("id")).unwrap_or(id);
        let title = pl
            .get("name")
            .and_then(|v| v.as_str())
            .or_else(|| parsed.get("title").and_then(|v| v.as_str()))
            .unwrap_or("歌单")
            .to_string();
        let cover_url = pl
            .get("coverImgUrl")
            .and_then(|v| v.as_str())
            .map(|u| u.replace("http://", "https://"));
        let description = pl
            .get("description")
            .and_then(|v| v.as_str())
            .map(String::from);

        Ok(MusicSheet {
            plugin_id: PLATFORM_WY.to_string(),
            raw_id: sheet_id.clone(),
            title: title.clone(),
            artist: pl
                .get("creator")
                .and_then(|c| c.get("nickname"))
                .and_then(|v| v.as_str())
                .map(String::from),
            cover_url: cover_url.clone(),
            description: description.clone(),
            play_count: pl.get("playCount").and_then(|v| v.as_u64()),
            tracks,
            extra_json: json!({
                "id": sheet_id,
                "title": title,
                "coverImg": cover_url,
                "description": description
            })
            .to_string(),
        })
    }

    pub async fn import_music_sheet(
        &self,
        url_like: &str,
        cookie: Option<&str>,
    ) -> Result<(String, Vec<Track>), WhaleError> {
        let trimmed = url_like.trim();
        let re = Regex::new(r"(?:id=|playlist/)(\d+)|^(\d+)$")
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;
        let caps = re
            .captures(trimmed)
            .ok_or_else(|| WhaleError::InvalidArgument("无法识别网易云歌单链接或 ID".to_string()))?;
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

    pub async fn get_album_info(
        &self,
        extra_json: &str,
        _page: u32,
        cookie: Option<&str>,
    ) -> Result<MusicSheet, WhaleError> {
        let parsed: serde_json::Value = serde_json::from_str(extra_json).unwrap_or(json!({}));
        let album_id = id_string(parsed.get("id").or_else(|| parsed.get("albumId")))
            .ok_or_else(|| WhaleError::InvalidArgument("缺少网易云专辑 ID".to_string()))?;

        let api_path = format!("/api/v1/album/{album_id}");
        let eapi_path = format!("/eapi/v1/album/{album_id}");
        let val = self.post_eapi(&api_path, &eapi_path, json!({}), cookie).await?;

        let album = val.get("album").unwrap_or(&parsed);
        let tracks = val
            .get("songs")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .iter()
            .filter_map(|s| self.normalize_song(s))
            .collect();

        let title = album
            .get("name")
            .and_then(|v| v.as_str())
            .unwrap_or("网易云专辑")
            .to_string();
        let artist = album
            .get("artist")
            .and_then(|a| a.get("name"))
            .and_then(|v| v.as_str())
            .map(String::from);
        let cover_url = album
            .get("picUrl")
            .and_then(|v| v.as_str())
            .map(|u| u.replace("http://", "https://"));
        let description = album
            .get("description")
            .and_then(|v| v.as_str())
            .map(String::from);

        Ok(MusicSheet {
            plugin_id: PLATFORM_WY.to_string(),
            raw_id: album_id,
            title,
            artist,
            cover_url,
            description,
            play_count: None,
            tracks,
            extra_json: extra_json.to_string(),
        })
    }

    /// 首页不支持分页接口时返回空选项，已开始分页后禁止用热门歌曲覆盖作品列表。
    async fn artist_songs(
        &self,
        artist_id: &str,
        cookie: Option<&str>,
        artist: &mut serde_json::Value,
    ) -> Result<Option<Vec<Track>>, WhaleError> {
        let mut tracks = Vec::new();
        let mut offset = 0;
        let mut seen = HashSet::new();
        let mut total = None;
        let mut promised_more = false;
        for number in 1..=MAX_ARTIST_PAGES {
            let label = format!("网易云歌手作品第 {number} 页");
            let value = self.post_eapi(
                "/api/v1/artist/songs",
                "/eapi/v1/artist/songs",
                json!({
                    "id": artist_id, "offset": offset, "limit": ARTIST_PAGE_SIZE,
                    "order": "hot", "private_cloud": true
                }),
                cookie,
            ).await.map_err(|error| WhaleError::NetworkError(format!("{label}加载失败：{error}")))?;
            if number == 1 {
                let code = id_string(value.get("code"));
                let unsupported = matches!(code.as_deref(), Some("404" | "405" | "501"));
                let legacy_shape = matches!(code.as_deref(), None | Some("200"))
                    && value["songs"].is_null();
                if unsupported || legacy_shape {
                    return Ok(None);
                }
            }
            let songs = Self::response_songs(&value, &label)?;
            if number == 1 {
                if let Some(fields) = value["artist"].as_object() {
                    // 作品接口可能只带部分歌手字段，保留搜索结果里的头像和名称。
                    if let Some(metadata) = artist.as_object_mut() {
                        metadata.extend(fields.clone());
                    }
                }
            }
            let before = tracks.len();
            tracks.extend(songs.iter()
                .filter_map(|song| self.normalize_song(song))
                .filter(|track| seen.insert(track.raw_id.clone())));
            // 偏移量按服务端原始条数推进，跨页重叠只在展示时去重。
            offset += songs.len();
            total = value["total"].as_u64().or(total);
            let more = value["more"].as_bool().or_else(|| value["hasMore"].as_bool());
            let has_next = more.or_else(|| total.map(|count| (offset as u64) < count));
            if tracks.len() == before {
                if !songs.is_empty() || promised_more || has_next == Some(true) {
                    return Err(WhaleError::PluginError(format!("{label}未返回新曲目")));
                }
                return Ok(Some(tracks));
            }
            if !has_next.unwrap_or(songs.len() >= ARTIST_PAGE_SIZE) {
                return Ok(Some(tracks));
            }
            promised_more = has_next == Some(true);
        }
        // 即使服务持续返回新标识且永远宣称还有下一页，也要有明确的终止条件。
        Err(WhaleError::PluginError(format!("网易云歌手作品超过 {MAX_ARTIST_PAGES} 页")))
    }

    pub async fn get_artist_works(
        &self,
        extra_json: &str,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<MusicSheet, WhaleError> {
        let parsed: serde_json::Value = serde_json::from_str(extra_json).unwrap_or(json!({}));
        let artist_id = id_string(parsed.get("id").or_else(|| parsed.get("artistId")))
            .ok_or_else(|| WhaleError::InvalidArgument("缺少网易云歌手 ID".to_string()))?;

        let mut artist_obj = parsed;
        let (tracks, subtitle) = if page > 1 {
            (Vec::new(), "歌手作品")
        } else if let Some(songs) = self.artist_songs(&artist_id, cookie, &mut artist_obj).await? {
            (songs, "歌手作品")
        } else {
            let legacy = self.post_eapi(
                &format!("/api/v1/artist/{artist_id}"),
                &format!("/eapi/v1/artist/{artist_id}"),
                json!({}), cookie,
            ).await?;
            Self::check_detail_code(&legacy, "网易云歌手热门歌曲")?;
            let hot = legacy["hotSongs"].as_array().ok_or_else(|| {
                WhaleError::PluginError("网易云歌手热门歌曲加载失败".into())
            })?;
            if let Some(artist) = legacy.get("artist") {
                artist_obj = artist.clone();
            }
            (hot.iter().filter_map(|song| self.normalize_song(song)).collect(), "歌手热门歌曲")
        };

        let title = artist_obj
            .get("name")
            .and_then(|v| v.as_str())
            .unwrap_or("网易云歌手")
            .to_string();
        let cover_url = artist_obj
            .get("picUrl")
            .or_else(|| artist_obj.get("img1v1Url"))
            .and_then(|v| v.as_str())
            .map(|u| u.replace("http://", "https://"));
        let description = artist_obj
            .get("briefDesc")
            .and_then(|v| v.as_str())
            .map(String::from);

        Ok(MusicSheet {
            plugin_id: PLATFORM_WY.to_string(),
            raw_id: artist_id,
            title,
            artist: Some(subtitle.to_string()),
            cover_url,
            description,
            play_count: None,
            tracks,
            extra_json: extra_json.to_string(),
        })
    }

    pub async fn get_lyric(
        &self,
        track: &Track,
        cookie: Option<&str>,
    ) -> Result<(Option<String>, Option<String>), WhaleError> {
        let val = self
            .post_eapi(
                "/api/song/lyric",
                "/eapi/song/lyric",
                json!({
                    "id": track.raw_id,
                    "os": "linux",
                    "lv": -1,
                    "kv": -1,
                    "tv": -1
                }),
                cookie,
            )
            .await?;

        let raw_lrc = val
            .get("lrc")
            .and_then(|l| l.get("lyric"))
            .and_then(|v| v.as_str())
            .map(String::from);
        let translation = val
            .get("tlyric")
            .and_then(|l| l.get("lyric"))
            .and_then(|v| v.as_str())
            .map(String::from);
        Ok((raw_lrc, translation))
    }

    pub async fn get_media_url(
        &self,
        track: &Track,
        quality: AudioQuality,
        cookie: Option<&str>,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        let br = match quality {
            AudioQuality::Low => 128_000,
            AudioQuality::Standard => 192_000,
            AudioQuality::High => 320_000,
            AudioQuality::Super => 999_000,
        };
        let ids_text = format!("[{}]", track.raw_id);
        let val = self
            .post_eapi(
                "/api/song/enhance/player/url",
                "/eapi/song/enhance/player/url",
                json!({ "ids": ids_text, "br": br }),
                cookie,
            )
            .await?;

        let item = val.get("data").and_then(|d| d.as_array()).and_then(|a| a.first());
        let Some(item) = item else {
            return Ok(None);
        };
        // Reject 30s/45s VIP trial clips (`freeTrialInfo != null`) so LX custom
        // sources take over instead of playing a truncated preview.
        if item
            .get("freeTrialInfo")
            .map(|v| !v.is_null())
            .unwrap_or(false)
        {
            return Ok(None);
        }
        let raw_url = item
            .get("uf")
            .and_then(|u| u.get("url"))
            .and_then(|v| v.as_str())
            .or_else(|| item.get("url").and_then(|v| v.as_str()));
        let Some(raw_url) = raw_url.map(str::trim).filter(|u| !u.is_empty()) else {
            return Ok(None);
        };

        let clean = clean_cdn_url(PLATFORM_WY, raw_url);
        let actual_ext = item
            .get("type")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        let actual_br = item.get("br").and_then(|v| v.as_i64()).unwrap_or(0);
        let mime_hint = if actual_ext.is_empty() {
            None
        } else {
            Some(match actual_ext.as_str() {
                "flac" => "audio/flac".to_string(),
                "m4a" | "aac" => "audio/mp4".to_string(),
                _ => "audio/mpeg".to_string(),
            })
        };
        let resolved_opt = if actual_ext == "flac" || actual_br >= 500_000 {
            crate::models::QualityOption::from_raw_id("flac")
        } else if actual_br >= 256_000 {
            crate::models::QualityOption::from_raw_id("320k")
        } else if actual_br >= 160_000 {
            crate::models::QualityOption::from_raw_id("192k")
        } else if actual_br > 0 {
            crate::models::QualityOption::from_raw_id("128k")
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
            resolved_plugin_id: Some(PLATFORM_WY.to_string()),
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
                platform_id: PLATFORM_WY.to_string(),
                logged_in: false,
                ..Default::default()
            });
        };

        let val = self
            .post_eapi("/api/nuser/account/get", "/eapi/nuser/account/get", json!({}), Some(ck))
            .await?;
        let profile = val.get("profile");
        let Some(profile) = profile.filter(|p| p.is_object()) else {
            return Ok(PlatformAccountInfo {
                platform_id: PLATFORM_WY.to_string(),
                logged_in: false,
                ..Default::default()
            });
        };

        let user_id = id_string(
            profile
                .get("userId")
                .or_else(|| val.get("account").and_then(|a| a.get("id"))),
        );
        let nickname = profile
            .get("nickname")
            .and_then(|v| v.as_str())
            .map(String::from);
        let avatar_url = profile
            .get("avatarUrl")
            .and_then(|v| v.as_str())
            .map(|u| u.replace("http://", "https://"));
        let vip_type = profile
            .get("vipType")
            .or_else(|| val.get("account").and_then(|a| a.get("vipType")))
            .and_then(|v| v.as_i64())
            .unwrap_or(0);
        // 网易云历史开通过会员后过期时 `profile.vipType` 仍可能保留为 10/11，
        // 必须额外请求会员权益接口校验 `rights == true` 且 `expireTime > now_ms` 才认定为有效会员。
        let (is_vip, vip_label) = if vip_type > 0 {
            let now_ms = Utc::now().timestamp_millis();
            let vip_resp = match self
                .post_eapi(
                    "/api/music-vip-membership/front/vip/info",
                    "/eapi/music-vip-membership/front/vip/info",
                    json!({}),
                    Some(ck),
                )
                .await
            {
                Ok(v) if v.get("data").is_some() => Ok(v),
                _ => {
                    self.post_eapi(
                        "/api/music-vip-membership/client/vip/info",
                        "/eapi/music-vip-membership/client/vip/info",
                        json!({}),
                        Some(ck),
                    )
                    .await
                }
            };
            match vip_resp {
                Ok(info) => parse_netease_vip_info(&info, vip_type, now_ms),
                Err(_) => (false, None),
            }
        } else {
            (false, None)
        };

        Ok(PlatformAccountInfo {
            platform_id: PLATFORM_WY.to_string(),
            logged_in: true,
            user_id,
            nickname,
            avatar_url,
            is_vip,
            vip_label,
        })
    }

    pub async fn list_account_playlists(
        &self,
        cookie: Option<&str>,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        let info = self.get_account_info(cookie).await?;
        if !info.logged_in {
            return Ok(Vec::new());
        }
        let Some(uid_str) = info.user_id else {
            return Ok(Vec::new());
        };
        let uid: i64 = uid_str.parse().unwrap_or(0);
        if uid <= 0 {
            return Ok(Vec::new());
        }

        let val = self
            .post_eapi(
                "/api/user/playlist",
                "/eapi/user/playlist",
                json!({
                    "uid": uid,
                    "limit": 100,
                    "offset": 0,
                    "includeVideo": false
                }),
                cookie,
            )
            .await?;

        let list = val
            .get("playlist")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        Ok(list
            .into_iter()
            .filter_map(|p| {
                let id = id_string(p.get("id"))?;
                let title = p
                    .get("name")
                    .and_then(|v| v.as_str())
                    .unwrap_or("网易云歌单")
                    .to_string();
                let artist = p
                    .get("creator")
                    .and_then(|c| c.get("nickname"))
                    .and_then(|v| v.as_str())
                    .map(String::from);
                let cover = p
                    .get("coverImgUrl")
                    .and_then(|v| v.as_str())
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(|u| {
                        if u.starts_with("//") {
                            format!("https:{u}")
                        } else {
                            u.replace("http://", "https://")
                        }
                    });
                let desc = p
                    .get("description")
                    .and_then(|v| v.as_str())
                    .map(String::from);
                Some(MusicSheet {
                    plugin_id: PLATFORM_WY.to_string(),
                    raw_id: id.clone(),
                    title: title.clone(),
                    artist,
                    cover_url: cover.clone(),
                    description: desc.clone(),
                    play_count: p.get("playCount").and_then(|v| v.as_u64()),
                    tracks: Vec::new(),
                    extra_json: json!({
                        "id": id,
                        "title": title,
                        "coverImg": cover,
                        "description": desc
                    })
                    .to_string(),
                })
            })
            .collect())
    }
}

fn id_string(val: Option<&serde_json::Value>) -> Option<String> {
    val.and_then(|v| match v {
        serde_json::Value::String(s) if !s.trim().is_empty() => Some(s.trim().to_string()),
        serde_json::Value::Number(n) => Some(n.to_string()),
        _ => None,
    })
}

/// 解析网易云会员权益详情（`/api/music-vip-membership/*/vip/info`）：
/// 仅当 `rights == true` 且 `expireTime > now_ms` 时视为当前有效会员，剔除历史已过期账号误报。
fn parse_netease_vip_info(
    resp: &serde_json::Value,
    vip_type: i64,
    now_ms: i64,
) -> (bool, Option<String>) {
    let Some(data) = resp.get("data").filter(|v| v.is_object()) else {
        return (false, None);
    };
    let is_active_tier = |key: &str| -> bool {
        data.get(key)
            .and_then(|v| v.as_object())
            .map(|obj| {
                let rights = obj
                    .get("rights")
                    .and_then(|v| v.as_bool())
                    .unwrap_or(false);
                let expire_ms = obj
                    .get("expireTime")
                    .and_then(|v| v.as_i64())
                    .unwrap_or(0);
                let vip_code = obj
                    .get("vipCode")
                    .and_then(|v| v.as_i64())
                    .unwrap_or(1);
                rights && expire_ms > now_ms && vip_code > 0
            })
            .unwrap_or(false)
    };

    if is_active_tier("redplus") {
        return (true, Some("黑胶 SVIP".to_string()));
    }
    if is_active_tier("associator") {
        let label = if vip_type >= 12 {
            "黑胶 SVIP"
        } else {
            "黑胶 VIP"
        };
        return (true, Some(label.to_string()));
    }
    if is_active_tier("musicPackage") {
        return (true, Some("音乐包".to_string()));
    }
    (false, None)
}

#[cfg(test)]
mod detail_tests {
    use super::*;
    use wiremock::matchers::{method, path};
    use wiremock::{Mock, MockServer, Request, ResponseTemplate};

    async fn fixture() -> (MockServer, NeteasePlatform) {
        let server = MockServer::start().await;
        let client = reqwest::Client::builder().no_proxy().build().unwrap();
        let platform = NeteasePlatform::with_base_url(client, server.uri());
        (server, platform)
    }

    // 直接比对现有 EAPI 封装生成的表单，错误的偏移量、字段类型或重复请求都会导致测试失败。
    async fn expect_post(
        server: &MockServer,
        route: &str,
        body: serde_json::Value,
        response: serde_json::Value,
    ) {
        let params = netease_eapi_params(&format!("/api/{route}"), &body.to_string());
        let expected = format!("params={params}");
        Mock::given(method("POST"))
            .and(path(format!("/eapi/{route}")))
            .and(move |request: &Request| request.body == expected.as_bytes())
            .respond_with(ResponseTemplate::new(200).set_body_json(response))
            .expect(1)
            .mount(server)
            .await;
    }

    async fn artist_page(server: &MockServer, offset: usize, response: serde_json::Value) {
        expect_post(server, "v1/artist/songs", json!({
            "id":"7", "offset":offset, "limit":100, "order":"hot", "private_cloud":true
        }), response).await;
    }

    #[tokio::test]
    async fn playlist_fetches_only_missing_ids_and_restores_index_order() {
        let (server, platform) = fixture().await;
        // 内嵌曲目倒序并缺首曲，索引混用字符串和数字，缺失部分跨两个批次。
        let mut ids: Vec<_> = (1..=1501).map(|id| json!({"id":id})).collect();
        ids[0] = json!({"id":"1"});
        let embedded: Vec<_> = (2..=1001).rev().map(|id| json!({"id":id})).collect();
        expect_post(&server, "v6/playlist/detail", json!({"id":"8","n":1000,"s":0,"t":0}),
            json!({"playlist":{"name":"长歌单","trackIds":ids,"tracks":embedded}})).await;
        let missing: Vec<_> = std::iter::once(1).chain(1002..=1501).collect();
        for batch in missing.chunks(500) {
            let mut songs: Vec<_> = batch.iter().map(|id| json!({"id":id})).collect();
            let body = json!({
                "c": serde_json::to_string(&songs).unwrap(),
                "ids": serde_json::to_string(batch).unwrap()
            });
            songs.reverse();
            expect_post(&server, "v3/song/detail", body, json!({"code":200,"songs":songs})).await;
        }
        let (name, tracks) = platform.import_music_sheet("8", None).await.unwrap();
        assert_eq!(name, "长歌单");
        assert_eq!(tracks.len(), 1501);
        for (position, track) in tracks.iter().enumerate() {
            assert_eq!(track.raw_id, (position + 1).to_string());
        }
        let next = platform.get_music_sheet_info(r#"{"id":8}"#, 2, None).await.unwrap();
        assert!(next.tracks.is_empty());
        assert_eq!(server.received_requests().await.unwrap().len(), 3);
    }

    #[tokio::test]
    async fn playlist_incomplete_batch_is_an_error() {
        let (server, platform) = fixture().await;
        expect_post(&server, "v6/playlist/detail", json!({"id":"8","n":1000,"s":0,"t":0}),
            json!({"result":{"trackIds":[1,2],"tracks":[{"id":1}]}})).await;
        expect_post(&server, "v3/song/detail", json!({"c":"[{\"id\":2}]","ids":"[2]"}),
            json!({"code":200,"songs":[]})).await;
        let error = platform.import_music_sheet("8", None).await.unwrap_err();
        assert!(error.to_string().contains("第 1 批"));
    }

    #[tokio::test]
    async fn artist_uses_raw_offsets_and_deduplicates_overlapping_pages() {
        let (server, platform) = fixture().await;
        artist_page(&server, 0, json!({"songs":[{"id":1},{"id":2}],"more":true})).await;
        artist_page(&server, 2, json!({"songs":[{"id":"2"},{"id":3}],"more":true})).await;
        artist_page(&server, 4, json!({"songs":[{"id":4}],"more":false})).await;
        let input = r#"{"artistId":"7","name":"歌手甲","picUrl":"http://img/a"}"#;
        let sheet = platform.get_artist_works(input, 1, None).await.unwrap();
        assert_eq!(sheet.title, "歌手甲");
        assert_eq!(sheet.cover_url.as_deref(), Some("https://img/a"));
        let ids: Vec<_> = sheet.tracks.iter().map(|track| track.raw_id.as_str()).collect();
        assert_eq!(ids, ["1", "2", "3", "4"]);
        assert!(platform.get_artist_works(input, 2, None).await.unwrap().tracks.is_empty());
        assert_eq!(server.received_requests().await.unwrap().len(), 3);
    }

    #[tokio::test]
    async fn artist_uses_total_when_more_is_absent() {
        let (server, platform) = fixture().await;
        artist_page(&server, 0, json!({"songs":[{"id":1}],"total":2})).await;
        artist_page(&server, 1, json!({"songs":[{"id":2}]})).await;
        let sheet = platform.get_artist_works(r#"{"id":7}"#, 1, None).await.unwrap();
        assert_eq!(sheet.tracks.len(), 2);
        assert_eq!(server.received_requests().await.unwrap().len(), 2);
    }

    #[tokio::test]
    async fn artist_falls_back_only_on_unsupported_first_page() {
        let (server, platform) = fixture().await;
        artist_page(&server, 0, json!({"code":404})).await;
        expect_post(&server, "v1/artist/7", json!({}),
            json!({"artist":{"name":"歌手乙"},"hotSongs":[{"id":9}]})).await;
        let sheet = platform.get_artist_works(r#"{"id":7}"#, 1, None).await.unwrap();
        assert_eq!(sheet.title, "歌手乙");
        assert_eq!(sheet.tracks[0].raw_id, "9");
        assert_eq!(server.received_requests().await.unwrap().len(), 2);
    }

    #[tokio::test]
    async fn artist_first_page_service_failure_is_visible() {
        let (server, platform) = fixture().await;
        artist_page(&server, 0, json!({"code":503})).await;
        let error = platform.get_artist_works(r#"{"id":7}"#, 1, None).await.unwrap_err();
        assert!(error.to_string().contains("第 1 页"));
        assert!(error.to_string().contains("503"));
        assert_eq!(server.received_requests().await.unwrap().len(), 1);
    }

    #[tokio::test]
    async fn artist_rejects_errors_empty_or_repeated_pages_without_retry() {
        for response in [
            json!({"code":500}),
            json!({"songs":[],"more":false}),
            json!({"songs":[{"id":1}],"more":true}),
        ] {
            let (server, platform) = fixture().await;
            artist_page(&server, 0, json!({"songs":[{"id":1}],"more":true})).await;
            artist_page(&server, 1, response).await;
            let error = platform.get_artist_works(r#"{"id":7}"#, 1, None).await.unwrap_err();
            assert!(error.to_string().contains("第 2 页"));
            assert_eq!(server.received_requests().await.unwrap().len(), 2);
        }
    }
}

#[cfg(test)]
mod vip_tests {
    use super::parse_netease_vip_info;
    use serde_json::json;

    #[test]
    fn netease_expired_vip_is_not_vip() {
        let now_ms = 1_800_000_000_000_i64;
        let expired = json!({
            "code": 200,
            "data": {
                "redVipLevel": 5,
                "associator": {
                    "vipCode": 100,
                    "rights": false,
                    "expireTime": now_ms - 86_400_000
                },
                "musicPackage": {
                    "vipCode": 230,
                    "rights": true,
                    "expireTime": now_ms - 1000
                }
            }
        });
        assert_eq!(parse_netease_vip_info(&expired, 11, now_ms), (false, None));
    }

    #[test]
    fn netease_active_vip_returns_accurate_label() {
        let now_ms = 1_800_000_000_000_i64;
        let active = json!({
            "code": 200,
            "data": {
                "associator": {
                    "vipCode": 100,
                    "rights": true,
                    "expireTime": now_ms + 86_400_000
                }
            }
        });
        assert_eq!(
            parse_netease_vip_info(&active, 11, now_ms),
            (true, Some("黑胶 VIP".to_string()))
        );
    }
}
