//! Built-in QQ Music (`tx`) provider using `u.y.qq.com/cgi-bin/musicu.fcg` + optional cookie.

use crate::error::WhaleError;
use crate::models::{
    AlbumItem, ArtistItem, AudioQuality, MusicSheet, PlatformAccountInfo, PlayableSource,
    RecommendTag, SearchResult, SearchType, TopListGroup, TopListItem, Track,
};
use crate::platforms::{clean_cdn_url, cookie_value, format_interval, PLATFORM_TX};
use chrono::Utc;
use regex::Regex;
use serde_json::json;
use std::collections::HashMap;

const DEFAULT_TX_MUSICU: &str = "https://u.y.qq.com/cgi-bin/musicu.fcg";
const DEFAULT_TX_LYRIC: &str = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg";
const DEFAULT_TX_FALLBACK: &str = "https://c.y.qq.com";
const QQ_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";
const CHART_NAMES: [&str; 4] = ["热歌榜", "飙升榜", "新歌榜", "内地榜"];
const PAGE_SIZE: usize = 30;

#[derive(Clone)]
pub struct QqPlatform {
    http: reqwest::Client,
    musicu_url: String,
    lyric_url: String,
    fallback_base: Option<String>,
}

impl QqPlatform {
    pub fn new(http: reqwest::Client) -> Self {
        Self {
            http,
            musicu_url: DEFAULT_TX_MUSICU.to_string(),
            lyric_url: DEFAULT_TX_LYRIC.to_string(),
            fallback_base: Some(DEFAULT_TX_FALLBACK.to_string()),
        }
    }

    pub fn with_endpoints(http: reqwest::Client, musicu_url: String, lyric_url: String) -> Self {
        Self {
            http,
            musicu_url,
            lyric_url,
            fallback_base: None,
        }
    }

    /// Overrides the `c.y.qq.com` search fallback base URL (used by tests).
    pub fn with_fallback_base(mut self, base: String) -> Self {
        self.fallback_base = Some(base.trim_end_matches('/').to_string());
        self
    }

    // 网页常用 o 前缀及左侧补零，服务端会返回数字。只接受完整的十进制账号。
    fn normalized_uin(value: &str) -> Option<&str> {
        let digits = value.strip_prefix('o').unwrap_or(value).trim_start_matches('0');
        (!digits.is_empty() && digits.bytes().all(|c| c.is_ascii_digit())).then_some(digits)
    }

    fn parse_uin(cookie: Option<&str>) -> String {
        // 同时存在多个登录标识时按登录方式选取，避免结果随 WebKit 的枚举顺序改变。
        let wechat = match cookie_value(cookie, "login_type").as_deref() {
            Some("2") => true,
            Some("1") => false,
            _ => cookie_value(cookie, "wxopenid").is_some(),
        };
        let fields = if wechat {
            ["wxuin", "uin", "p_uin", "qqmusic_uin"]
        } else {
            ["uin", "wxuin", "p_uin", "qqmusic_uin"]
        };
        fields
            .iter()
            .find_map(|field| {
                let value = cookie_value(cookie, field)?;
                Self::normalized_uin(&value).map(String::from)
            })
            .unwrap_or_else(|| "0".into())
    }

    /// 仅判断会话是否齐全。登录结果仍由当前用户资料接口确认。
    pub(crate) fn login_uin(cookie: &str) -> Option<String> {
        let cookie = Some(cookie);
        cookie_value(cookie, "qm_keyst").or_else(|| cookie_value(cookie, "qqmusic_key"))?;
        let uin = Self::parse_uin(cookie);
        (uin != "0").then_some(uin)
    }

    async fn call_qq(
        &self,
        module: &str,
        method: &str,
        param: serde_json::Value,
        cookie: Option<&str>,
    ) -> Result<serde_json::Value, WhaleError> {
        let uin = Self::parse_uin(cookie);
        let payload = json!({
            "comm": { "ct": "19", "cv": "1873", "uin": uin },
            "req_0": { "module": module, "method": method, "param": param }
        });

        let mut req = self
            .http
            .post(&self.musicu_url)
            .header("User-Agent", QQ_UA)
            .header("Referer", "https://y.qq.com/")
            .json(&payload);
        if let Some(c) = cookie.map(str::trim).filter(|s| !s.is_empty()) {
            req = req.header("Cookie", c);
        }

        let resp = req
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("QQ音乐接口请求失败: {e}")))?;

        if !resp.status().is_success() {
            return Err(WhaleError::NetworkError(format!(
                "QQ音乐接口返回 HTTP {}",
                resp.status().as_u16()
            )));
        }

        let body: serde_json::Value = resp
            .json()
            .await
            .map_err(|e| WhaleError::PluginError(format!("QQ音乐响应 JSON 解析失败: {e}")))?;

        let req_0 = body.get("req_0").unwrap_or(&body);
        let code = req_0.get("code").and_then(|v| v.as_i64());
        match code {
            Some(0) => Ok(req_0.get("data").cloned().unwrap_or_else(|| json!({}))),
            Some(2001) => Err(WhaleError::NetworkError(
                "QQ音乐请求过于频繁，已被暂时限制，请稍后再试".to_string(),
            )),
            Some(other) => Err(WhaleError::PluginError(format!(
                "QQ音乐接口返回错误码 {other}"
            ))),
            None => Ok(req_0.get("data").cloned().unwrap_or_else(|| json!({}))),
        }
    }

    fn normalize_song(&self, raw: &serde_json::Value) -> Option<Track> {
        let mid = raw
            .get("mid")
            .or_else(|| raw.get("songmid"))
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from);
        let numeric_id = raw.get("songid").or_else(|| raw.get("id")).and_then(|v| match v {
            serde_json::Value::Number(n) => Some(n.to_string()),
            serde_json::Value::String(s) if !s.trim().is_empty() => Some(s.trim().to_string()),
            _ => None,
        });
        let raw_id = mid.clone().or(numeric_id.clone())?;

        let title = raw
            .get("name")
            .or_else(|| raw.get("title"))
            .or_else(|| raw.get("songname"))
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("未知歌曲")
            .to_string();

        let singers = raw
            .get("singer")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let singer_entries: Vec<serde_json::Value> = singers
            .iter()
            .filter_map(|s| {
                let name = s.get("name").and_then(|n| n.as_str()).map(str::trim).filter(|v| !v.is_empty())?;
                let smid = s
                    .get("mid")
                    .or_else(|| s.get("singerMid"))
                    .or_else(|| s.get("singerMID"))
                    .and_then(|v| v.as_str())
                    .map(str::trim)
                    .filter(|v| !v.is_empty())
                    .map(String::from);
                let sid = id_string(s.get("id").or_else(|| s.get("singerID"))).filter(|v| v != "0");
                let mut obj = serde_json::Map::new();
                obj.insert("name".to_string(), json!(name));
                if let Some(m) = smid {
                    obj.insert("mid".to_string(), json!(m));
                }
                if let Some(id_val) = sid {
                    obj.insert("id".to_string(), json!(id_val));
                }
                Some(serde_json::Value::Object(obj))
            })
            .collect();
        let first_singer_mid = singers.iter().find_map(|s| {
            s.get("mid")
                .or_else(|| s.get("singerMid"))
                .or_else(|| s.get("singerMID"))
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|v| !v.is_empty())
                .map(String::from)
        });
        let first_singer_id = first_singer_mid.clone().or_else(|| {
            singers
                .iter()
                .find_map(|s| id_string(s.get("id").or_else(|| s.get("singerID"))).filter(|v| v != "0"))
        });
        let singer_names: Vec<String> = singers
            .iter()
            .filter_map(|s| s.get("name").and_then(|n| n.as_str()).map(String::from))
            .collect();
        let artist = if singer_names.is_empty() {
            "未知歌手".to_string()
        } else {
            singer_names.join(" / ")
        };

        let album_obj = raw.get("album");
        let album = raw
            .get("albumName")
            .and_then(|v| v.as_str())
            .or_else(|| album_obj.and_then(|a| a.get("title").or_else(|| a.get("name"))).and_then(|v| v.as_str()))
            .filter(|s| !s.is_empty())
            .map(String::from);

        let album_mid = raw
            .get("albumMid")
            .and_then(|v| v.as_str())
            .or_else(|| album_obj.and_then(|a| a.get("mid")).and_then(|v| v.as_str()))
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from);

        // Prefer `album.pmid` over `album.mid` and reject all-zero dummy MIDs so real album covers resolve cleanly.
        let album_pic_mid = album_obj
            .and_then(|a| a.get("pmid"))
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty() && !s.chars().all(|c| c == '0'))
            .map(String::from)
            .or_else(|| {
                album_mid
                    .as_ref()
                    .filter(|s| !s.chars().all(|c| c == '0'))
                    .cloned()
            });

        let artwork_url = album_pic_mid.as_ref().map(|amid| {
            format!("https://y.gtimg.cn/music/photo_new/T002R300x300M000{amid}.jpg")
        });

        let duration_sec = raw.get("interval").and_then(|v| v.as_f64());
        let media_mid = raw
            .get("file")
            .and_then(|f| f.get("media_mid"))
            .or_else(|| raw.get("strMediaMid"))
            .or_else(|| raw.get("media_mid"))
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(String::from);

        let fee = raw
            .get("pay")
            .and_then(|p| p.get("pay_play"))
            .and_then(|v| v.as_i64())
            .map(|p| if p == 0 { 0 } else { 1 })
            .unwrap_or(1);

        // Emit standard LX `musicInfo` fields expected by LX sources (`tx`).
        let mut extra = serde_json::Map::new();
        extra.insert("source".to_string(), json!(PLATFORM_TX));
        extra.insert("id".to_string(), json!(raw_id));
        extra.insert("songmid".to_string(), json!(mid.as_deref().unwrap_or(&raw_id)));
        if let Some(sid) = &numeric_id {
            extra.insert("songid".to_string(), json!(sid));
        }
        if let Some(mm) = &media_mid {
            extra.insert("strMediaMid".to_string(), json!(mm));
            extra.insert("media_mid".to_string(), json!(mm));
        }
        if let Some(amid) = &album_mid {
            extra.insert("albumMid".to_string(), json!(amid));
        }
        extra.insert("name".to_string(), json!(title));
        extra.insert("singer".to_string(), json!(artist));
        if let Some(smid) = &first_singer_mid {
            extra.insert("singerMid".to_string(), json!(smid));
        }
        if let Some(aid) = &first_singer_id {
            extra.insert("artistId".to_string(), json!(aid));
        }
        if !singer_entries.is_empty() {
            extra.insert("artists".to_string(), serde_json::Value::Array(singer_entries));
        }
        if let Some(alb) = &album {
            extra.insert("albumName".to_string(), json!(alb));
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
            uid: Track::compute_uid(PLATFORM_TX, &raw_id),
            plugin_id: PLATFORM_TX.to_string(),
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
        let qq_type = match search_type {
            SearchType::Music => 0,
            SearchType::Artist => 1,
            SearchType::Album => 2,
            SearchType::Sheet => 3,
        };

        let data = match self
            .call_qq(
                "music.search.SearchCgiService",
                "DoSearchForQQMusicDesktop",
                json!({
                    "query": query,
                    "search_type": qq_type,
                    "num_per_page": PAGE_SIZE,
                    "page_num": page_num,
                    "grp": 1
                }),
                cookie,
            )
            .await
        {
            Ok(data) => data,
            Err(primary_err) => {
                // `DoSearchForQQMusicDesktop` frequently hits rate-limit code 2001;
                // fall back to `c.y.qq.com` endpoints when configured.
                if let Some(base) = &self.fallback_base {
                    if let Ok(fallback) = self
                        .search_fallback(base, query, page_num, search_type, cookie)
                        .await
                    {
                        return Ok(fallback);
                    }
                }
                return Err(primary_err);
            }
        };

        let body = data.get("body").unwrap_or(&data);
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
                let list = body
                    .get("song")
                    .and_then(|s| s.get("list"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                out.tracks = list.iter().filter_map(|s| self.normalize_song(s)).collect();
            }
            SearchType::Album => {
                let list = body
                    .get("album")
                    .and_then(|a| a.get("list"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                for a in list {
                    let id = a
                        .get("albumMID")
                        .and_then(|v| v.as_str())
                        .map(String::from)
                        .or_else(|| a.get("albumID").and_then(|v| v.as_u64()).map(|n| n.to_string()));
                    if let Some(id) = id {
                        out.albums.push(AlbumItem {
                            plugin_id: PLATFORM_TX.to_string(),
                            raw_id: id,
                            title: a
                                .get("albumName")
                                .and_then(|v| v.as_str())
                                .unwrap_or("未知专辑")
                                .to_string(),
                            artist: a
                                .get("singerName")
                                .and_then(|v| v.as_str())
                                .map(String::from),
                            artwork_url: a
                                .get("albumPic")
                                .and_then(|v| v.as_str())
                                .map(|u| u.replace("http://", "https://")),
                            date: a
                                .get("publicTime")
                                .and_then(|v| v.as_str())
                                .map(String::from),
                            extra_json: a.to_string(),
                        });
                    }
                }
            }
            SearchType::Sheet => {
                let list = body
                    .get("songlist")
                    .and_then(|s| s.get("list"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                out.sheets = list.iter().filter_map(parse_qq_sheet_item).collect();
            }
            SearchType::Artist => {
                let list = body
                    .get("singer")
                    .and_then(|s| s.get("list"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                for s in list {
                    let mid = s
                        .get("singerMID")
                        .or_else(|| s.get("singerMid"))
                        .and_then(|v| v.as_str())
                        .map(String::from);
                    let id = mid.clone().or_else(|| id_string(s.get("singerID")));
                    if let Some(id) = id {
                        let avatar = s
                            .get("singerPic")
                            .and_then(|v| v.as_str())
                            .map(|u| u.replace("http://", "https://"))
                            .filter(|u| !u.is_empty())
                            .or_else(|| {
                                mid.as_ref().map(|m| {
                                    format!("https://y.gtimg.cn/music/photo_new/T001R300x300M000{m}.jpg")
                                })
                            });
                        out.artists.push(ArtistItem {
                            plugin_id: PLATFORM_TX.to_string(),
                            raw_id: id,
                            name: s
                                .get("singerName")
                                .and_then(|v| v.as_str())
                                .unwrap_or("未知歌手")
                                .to_string(),
                            avatar_url: avatar,
                            works_num: s
                                .get("songNum")
                                .and_then(|v| v.as_u64())
                                .map(|n| n as u32),
                            extra_json: s.to_string(),
                        });
                    }
                }
            }
        }

        Ok(out)
    }

    pub async fn get_top_lists(&self, cookie: Option<&str>) -> Result<Vec<TopListGroup>, WhaleError> {
        let data = self
            .call_qq("musicToplist.ToplistInfoServer", "GetAll", json!({}), cookie)
            .await?;

        let mut all = Vec::new();
        for group in data.get("group").and_then(|v| v.as_array()).into_iter().flatten() {
            for item in group.get("toplist").and_then(|v| v.as_array()).into_iter().flatten() {
                all.push(item.clone());
            }
        }

        let mut picked: Vec<serde_json::Value> = CHART_NAMES
            .iter()
            .filter_map(|name| {
                all.iter()
                    .find(|t| t.get("title").and_then(|v| v.as_str()) == Some(*name))
                    .cloned()
            })
            .collect();
        if picked.is_empty() {
            picked = all.into_iter().take(4).collect();
        }

        let items = picked
            .into_iter()
            .filter_map(|t| {
                let id = id_string(t.get("topId"))?;
                let title = t
                    .get("title")
                    .and_then(|v| v.as_str())
                    .unwrap_or("官方榜单")
                    .to_string();
                let cover = t
                    .get("headPicUrl")
                    .or_else(|| t.get("frontPicUrl"))
                    .and_then(|v| v.as_str())
                    .map(|u| u.replace("http://", "https://"));
                let extra = json!({
                    "id": id,
                    "title": title,
                    "coverImg": cover,
                    "description": "QQ音乐官方榜单"
                })
                .to_string();
                Some(TopListItem {
                    plugin_id: PLATFORM_TX.to_string(),
                    raw_id: id,
                    title,
                    cover_url: cover,
                    description: Some("QQ音乐官方榜单".to_string()),
                    extra_json: extra,
                })
            })
            .collect();

        Ok(vec![TopListGroup {
            title: "QQ 音乐榜单".to_string(),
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
        let id_str = id_string(parsed.get("id"))
            .ok_or_else(|| WhaleError::InvalidArgument("QQ音乐榜单缺少 id".to_string()))?;
        let topid: i64 = id_str.parse().unwrap_or(0);

        // Omit `period`: passing it causes QQ Music to return code 2000 with empty list.
        let data = self
            .call_qq(
                "musicToplist.ToplistInfoServer",
                "GetDetail",
                json!({ "topid": topid, "offset": 0, "num": 100 }),
                cookie,
            )
            .await?;

        let list = data
            .get("songInfoList")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        Ok(list.iter().filter_map(|s| self.normalize_song(s)).collect())
    }

    pub async fn get_recommend_sheet_tags(
        &self,
        _cookie: Option<&str>,
    ) -> Result<Vec<RecommendTag>, WhaleError> {
        Ok([
            ("10000000", "全部"),
            ("165", "流行"),
            ("6", "华语"),
            ("11", "摇滚"),
            ("15", "轻音乐"),
            ("24", "电子"),
        ]
        .into_iter()
        .map(|(id, title)| RecommendTag {
            id: id.to_string(),
            title: title.to_string(),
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
        let sin = (p - 1) * 30;
        let ein = p * 30 - 1;
        let cat_id: i64 = tag_id
            .and_then(|s| s.trim().parse::<i64>().ok())
            .unwrap_or(10000000);

        let data = match self
            .call_qq(
                "playlist.PlayListCategoryServer",
                "get_playlist_by_category",
                json!({
                    "id": cat_id,
                    "sin": sin,
                    "ein": ein,
                    "sortId": 5,
                    "size": 30
                }),
                cookie,
            )
            .await
        {
            Ok(d) => d,
            Err(_) => return Ok(Vec::new()),
        };

        let list = data
            .get("v_playlist")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        Ok(list
            .into_iter()
            .filter_map(|item| {
                let id = id_string(item.get("tid").or_else(|| item.get("dissid")))?;
                let title = item
                    .get("title")
                    .or_else(|| item.get("dissname"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("推荐歌单")
                    .to_string();
                let cover = item
                    .get("cover_url_medium")
                    .or_else(|| item.get("imgurl"))
                    .and_then(|v| v.as_str())
                    .map(|u| u.replace("http://", "https://"));
                let play_count = item
                    .get("access_num")
                    .or_else(|| item.get("listennum"))
                    .and_then(|v| v.as_u64());
                let extra = json!({
                    "id": id,
                    "title": title,
                    "coverImg": cover
                })
                .to_string();
                Some(MusicSheet {
                    plugin_id: PLATFORM_TX.to_string(),
                    raw_id: id,
                    title,
                    artist: item
                        .get("creator_info")
                        .and_then(|c| c.get("nick"))
                        .and_then(|v| v.as_str())
                        .map(String::from),
                    cover_url: cover,
                    description: None,
                    play_count,
                    tracks: Vec::new(),
                    extra_json: extra,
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
        let parsed: serde_json::Value =
            serde_json::from_str(extra_json).unwrap_or_else(|_| json!({}));
        let id_str = id_string(parsed.get("id").or_else(|| parsed.get("dissid")))
            .ok_or_else(|| WhaleError::InvalidArgument("QQ音乐歌单缺少 id".to_string()))?;
        let disstid: i64 = id_str.parse().unwrap_or(0);

        let fallback_title = parsed
            .get("dissname")
            .or_else(|| parsed.get("title"))
            .and_then(|v| v.as_str())
            .unwrap_or("QQ音乐歌单")
            .to_string();
        let fallback_artist = parsed
            .get("creator")
            .and_then(|c| c.get("name"))
            .and_then(|v| v.as_str())
            .or_else(|| parsed.get("artist").and_then(|v| v.as_str()))
            .map(String::from);
        let fallback_cover = parsed
            .get("imgurl")
            .or_else(|| parsed.get("coverImg"))
            .and_then(|v| v.as_str())
            .map(|u| u.replace("http://", "https://"));
        let fallback_desc = parsed
            .get("introduction")
            .and_then(|v| v.as_str())
            .map(String::from);

        // Full playlist tracks are paginated automatically on page 1 so multi-page callers stop cleanly.
        if page > 1 {
            return Ok(MusicSheet {
                plugin_id: PLATFORM_TX.to_string(),
                raw_id: id_str.clone(),
                title: fallback_title.clone(),
                artist: fallback_artist,
                cover_url: fallback_cover.clone(),
                description: fallback_desc.clone(),
                play_count: None,
                tracks: Vec::new(),
                extra_json: json!({
                    "id": id_str,
                    "title": fallback_title,
                    "coverImg": fallback_cover,
                    "description": fallback_desc
                })
                .to_string(),
            });
        }

        const BATCH_SIZE: usize = 300;
        const MAX_BATCHES: usize = 60;
        let mut song_begin: usize = 0;
        let mut batch_count: usize = 0;
        let mut total_song_num: Option<usize> = None;
        let mut all_tracks: Vec<Track> = Vec::new();
        let mut seen_uids: std::collections::HashSet<String> = std::collections::HashSet::new();

        let mut sheet_id = id_str.clone();
        let mut title = fallback_title;
        let mut artist = fallback_artist;
        let mut cover_url = fallback_cover;
        let mut description = fallback_desc;

        loop {
            let res = self
                .call_qq(
                    "music.srfDissInfo.aiDissInfo",
                    "uniform_get_Dissinfo",
                    json!({
                        "disstid": disstid,
                        "song_begin": song_begin,
                        "song_num": BATCH_SIZE,
                        "onlysong": if song_begin == 0 { 0 } else { 1 },
                        "userinfo": 1,
                        "tag": 1,
                        "orderlist": 1,
                        "ctx": 1
                    }),
                    cookie,
                )
                .await;

            let data = match res {
                Ok(d) => d,
                Err(err) => {
                    if song_begin == 0 {
                        return Err(err);
                    }
                    // Preserve tracks fetched from earlier batches if a later tail page fails.
                    break;
                }
            };

            if song_begin == 0 {
                let dirinfo = data.get("dirinfo").unwrap_or(&data);
                total_song_num = data
                    .get("total_song_num")
                    .or_else(|| dirinfo.get("songnum"))
                    .and_then(|v| v.as_u64())
                    .map(|n| n as usize);
                if let Some(sid) = id_string(dirinfo.get("id")) {
                    sheet_id = sid;
                }
                if let Some(t) = dirinfo
                    .get("title")
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty())
                {
                    title = t.to_string();
                }
                if let Some(nick) = dirinfo
                    .get("nickname")
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty())
                {
                    artist = Some(nick.to_string());
                }
                if let Some(pic) = first_valid_qq_cover(dirinfo, &["picurl", "logo", "headurl"]) {
                    cover_url = Some(pic);
                }
                if let Some(desc) = dirinfo
                    .get("desc")
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty())
                {
                    description = Some(desc.to_string());
                }
            }

            let songlist = data
                .get("songlist")
                .and_then(|v| v.as_array())
                .cloned()
                .unwrap_or_default();
            let raw_batch_len = songlist.len();
            if raw_batch_len == 0 {
                break;
            }

            let mut added_new = 0usize;
            for item in &songlist {
                if let Some(track) = self.normalize_song(item) {
                    if seen_uids.insert(track.uid.clone()) {
                        all_tracks.push(track);
                        added_new += 1;
                    }
                }
            }

            song_begin += raw_batch_len;
            batch_count += 1;

            let reached_total = total_song_num
                .map(|total| song_begin >= total || all_tracks.len() >= total)
                .unwrap_or(false);
            if added_new == 0 || reached_total || batch_count >= MAX_BATCHES {
                break;
            }
        }

        if cover_url.is_none() {
            cover_url = all_tracks.iter().find_map(|t| t.artwork_url.clone());
        }

        Ok(MusicSheet {
            plugin_id: PLATFORM_TX.to_string(),
            raw_id: sheet_id.clone(),
            title: title.clone(),
            artist,
            cover_url: cover_url.clone(),
            description: description.clone(),
            play_count: None,
            tracks: all_tracks,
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
        let re = Regex::new(r"(?:playlist/|id=)(\d+)|^(\d+)$")
            .map_err(|e| WhaleError::PluginError(e.to_string()))?;
        let caps = re
            .captures(trimmed)
            .ok_or_else(|| WhaleError::InvalidArgument("无法识别 QQ 音乐歌单链接或 ID".to_string()))?;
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
        page: u32,
        cookie: Option<&str>,
    ) -> Result<MusicSheet, WhaleError> {
        let parsed: serde_json::Value = serde_json::from_str(extra_json).unwrap_or(json!({}));
        let album_mid = parsed
            .get("albumMID")
            .or_else(|| parsed.get("albumMid"))
            .or_else(|| parsed.get("mid"))
            .and_then(|v| v.as_str())
            .map(String::from)
            .or_else(|| id_string(parsed.get("albumID").or_else(|| parsed.get("id"))))
            .ok_or_else(|| WhaleError::InvalidArgument("缺少 QQ 音乐专辑 MID".to_string()))?;

        let begin = page.saturating_sub(1) * 50;
        let data = self
            .call_qq(
                "music.musichallAlbum.AlbumSongList",
                "GetAlbumSongList",
                json!({
                    "albumMid": album_mid,
                    "begin": begin,
                    "num": 50,
                    "order": 2
                }),
                cookie,
            )
            .await?;

        let tracks = data
            .get("songList")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .into_iter()
            .filter_map(|item| {
                let song_val = item.get("songInfo").unwrap_or(&item);
                self.normalize_song(song_val)
            })
            .collect();

        let title = parsed
            .get("albumName")
            .or_else(|| parsed.get("title"))
            .and_then(|v| v.as_str())
            .unwrap_or("QQ音乐专辑")
            .to_string();
        let artist = parsed
            .get("singerName")
            .or_else(|| parsed.get("artist"))
            .and_then(|v| v.as_str())
            .map(String::from);
        let cover_url = parsed
            .get("albumPic")
            .or_else(|| parsed.get("coverImg"))
            .and_then(|v| v.as_str())
            .map(|u| u.replace("http://", "https://"))
            .or_else(|| {
                Some(format!(
                    "https://y.gtimg.cn/music/photo_new/T002R500x500M000{album_mid}.jpg"
                ))
            });

        Ok(MusicSheet {
            plugin_id: PLATFORM_TX.to_string(),
            raw_id: album_mid,
            title,
            artist,
            cover_url,
            description: None,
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
        let singer_mid = parsed
            .get("singerMID")
            .or_else(|| parsed.get("singerMid"))
            .or_else(|| parsed.get("mid"))
            .and_then(|v| v.as_str())
            .map(String::from)
            .or_else(|| id_string(parsed.get("singerID").or_else(|| parsed.get("id"))))
            .ok_or_else(|| WhaleError::InvalidArgument("缺少 QQ 音乐歌手 MID".to_string()))?;

        let begin = page.saturating_sub(1) * 50;
        let data = self
            .call_qq(
                "musichall.song_list_server",
                "GetSingerSongList",
                json!({
                    "singerMid": singer_mid,
                    "begin": begin,
                    "num": 50,
                    "order": 1
                }),
                cookie,
            )
            .await?;

        let tracks = data
            .get("songList")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
            .into_iter()
            .filter_map(|item| {
                let song_val = item.get("songInfo").unwrap_or(&item);
                self.normalize_song(song_val)
            })
            .collect();

        let title = parsed
            .get("singerName")
            .or_else(|| parsed.get("name"))
            .and_then(|v| v.as_str())
            .unwrap_or("QQ音乐歌手")
            .to_string();
        let cover_url = parsed
            .get("singerPic")
            .or_else(|| parsed.get("avatarUrl"))
            .and_then(|v| v.as_str())
            .map(|u| u.replace("http://", "https://"))
            .or_else(|| {
                Some(format!(
                    "https://y.gtimg.cn/music/photo_new/T001R300x300M000{singer_mid}.jpg"
                ))
            });

        Ok(MusicSheet {
            plugin_id: PLATFORM_TX.to_string(),
            raw_id: singer_mid,
            title,
            artist: Some("歌手热门歌曲".to_string()),
            cover_url,
            description: None,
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
        let mut req = self
            .http
            .get(&self.lyric_url)
            .header("Referer", "https://y.qq.com/")
            .query(&[
                ("format", "json"),
                ("nobase64", "1"),
                ("g_tk", "5381"),
                ("songmid", track.raw_id.as_str()),
            ]);
        if let Some(c) = cookie.map(str::trim).filter(|s| !s.is_empty()) {
            req = req.header("Cookie", c);
        }

        let resp = req
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("QQ音乐歌词请求失败: {e}")))?;
        let body: serde_json::Value = resp
            .json()
            .await
            .map_err(|e| WhaleError::PluginError(format!("QQ音乐歌词 JSON 解析失败: {e}")))?;

        let raw_lrc = body
            .get("lyric")
            .and_then(|v| v.as_str())
            .filter(|s| !s.trim().is_empty())
            .map(String::from);
        let translation = body
            .get("trans")
            .and_then(|v| v.as_str())
            .filter(|s| !s.trim().is_empty())
            .map(String::from);
        Ok((raw_lrc, translation))
    }

    pub async fn enrich_music_info(
        &self,
        track: &Track,
        cookie: Option<&str>,
    ) -> Result<serde_json::Value, WhaleError> {
        let mut item = crate::resolver::build_lx_music_item(track);
        let has_media_mid = item
            .get("strMediaMid")
            .or_else(|| item.get("media_mid"))
            .and_then(|v| v.as_str())
            .map(|s| !s.is_empty())
            .unwrap_or(false);
        if has_media_mid {
            return Ok(item);
        }

        let song_mid = item
            .get("songmid")
            .and_then(|v| v.as_str())
            .unwrap_or(&track.raw_id)
            .to_string();

        if let Ok(detail) = self
            .call_qq(
                "music.pf_song_detail_svr",
                "get_song_detail_yqq",
                json!({ "song_mid": song_mid }),
                cookie,
            )
            .await
        {
            if let Some(track_info) = detail.get("track_info") {
                if let Some(mm) = track_info
                    .get("file")
                    .and_then(|f| f.get("media_mid"))
                    .and_then(|v| v.as_str())
                {
                    if let Some(obj) = item.as_object_mut() {
                        obj.insert("strMediaMid".to_string(), json!(mm));
                        obj.insert("media_mid".to_string(), json!(mm));
                        if let Some(mid) = track_info.get("mid").and_then(|v| v.as_str()) {
                            obj.insert("songmid".to_string(), json!(mid));
                        }
                        if let Some(sid) = track_info.get("id").and_then(|v| v.as_u64()) {
                            obj.insert("songid".to_string(), json!(sid.to_string()));
                        }
                    }
                }
            }
        }
        Ok(item)
    }

    pub async fn get_media_url(
        &self,
        track: &Track,
        quality: AudioQuality,
        cookie: Option<&str>,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        let has_cookie = cookie.map(str::trim).filter(|s| !s.is_empty()).is_some();
        let uin = Self::parse_uin(cookie);

        // Fetch media_mid from track metadata or song detail endpoint.
        let mut media_mid = serde_json::from_str::<serde_json::Value>(&track.extra_json)
            .ok()
            .and_then(|v| {
                v.get("strMediaMid")
                    .or_else(|| v.get("media_mid"))
                    .and_then(|m| m.as_str())
                    .map(String::from)
            })
            .filter(|s| !s.is_empty());
        let mut song_mid = track.raw_id.clone();

        if media_mid.is_none() {
            let detail = self
                .call_qq(
                    "music.pf_song_detail_svr",
                    "get_song_detail_yqq",
                    json!({ "song_mid": track.raw_id }),
                    cookie,
                )
                .await?;
            let ti = detail.get("track_info").unwrap_or(&detail);
            media_mid = ti
                .get("file")
                .and_then(|f| f.get("media_mid"))
                .and_then(|v| v.as_str())
                .map(String::from);
            if let Some(m) = ti.get("mid").and_then(|v| v.as_str()) {
                song_mid = m.to_string();
            }
        }

        let Some(media_mid) = media_mid else {
            return Ok(None);
        };

        // Without cookie, QQ Music only serves real audio bytes on M500/C400 for free songs.
        let specs: Vec<(&str, &str, &str)> = if has_cookie {
            match quality {
                AudioQuality::Super => vec![
                    ("F000", "flac", "audio/flac"),
                    ("M800", "mp3", "audio/mpeg"),
                    ("C600", "m4a", "audio/mp4"),
                    ("M500", "mp3", "audio/mpeg"),
                    ("C400", "m4a", "audio/mp4"),
                ],
                AudioQuality::High => vec![
                    ("M800", "mp3", "audio/mpeg"),
                    ("C600", "m4a", "audio/mp4"),
                    ("M500", "mp3", "audio/mpeg"),
                    ("C400", "m4a", "audio/mp4"),
                ],
                AudioQuality::Standard => vec![
                    ("M500", "mp3", "audio/mpeg"),
                    ("C400", "m4a", "audio/mp4"),
                ],
                AudioQuality::Low => vec![
                    ("C400", "m4a", "audio/mp4"),
                    ("M500", "mp3", "audio/mpeg"),
                ],
            }
        } else {
            match quality {
                AudioQuality::Low => vec![
                    ("C400", "m4a", "audio/mp4"),
                    ("M500", "mp3", "audio/mpeg"),
                ],
                _ => vec![
                    ("M500", "mp3", "audio/mpeg"),
                    ("C400", "m4a", "audio/mp4"),
                ],
            }
        };

        for (prefix, ext, mime_type) in specs {
            let vkey = self
                .call_qq(
                    "vkey.GetVkeyServer",
                    "CgiGetVkey",
                    json!({
                        "guid": "10000",
                        "songmid": [song_mid],
                        "songtype": [0],
                        "uin": uin,
                        "loginflag": 1,
                        "platform": "20",
                        "filename": [format!("{prefix}{media_mid}.{ext}")]
                    }),
                    cookie,
                )
                .await?;

            let info = vkey
                .get("midurlinfo")
                .and_then(|v| v.as_array())
                .and_then(|a| a.first());
            let purl = info
                .and_then(|i| i.get("purl"))
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty());
            let Some(purl) = purl else {
                continue;
            };
            // 过期凭据也可能返回试听地址，文件类型判断与登录状态无关。
            let normalized = purl.to_ascii_uppercase();
            if normalized.contains("RS02") || normalized.contains("O4M0") {
                continue;
            }
            let sip = vkey
                .get("sip")
                .and_then(|v| v.as_array())
                .and_then(|a| a.first())
                .and_then(|v| v.as_str())
                .unwrap_or("https://ws.stream.qqmusic.qq.com/");
            let raw_url = if purl.starts_with("http") {
                purl.to_string()
            } else {
                format!("{sip}{purl}")
            };
            let clean = clean_cdn_url(PLATFORM_TX, &raw_url);
            let actual_id = match prefix {
                "F000" => "flac",
                "M800" => "320k",
                "C600" => "192k",
                _ => "128k",
            };
            let resolved_opt = crate::models::QualityOption::from_raw_id(actual_id)
                .unwrap_or_else(|| crate::models::QualityOption::from_coarse(quality));
            return Ok(Some(PlayableSource {
                uri: clean,
                is_local: false,
                headers: HashMap::new(),
                quality: resolved_opt.tier,
                quality_id: Some(resolved_opt.id),
                quality_label: Some(resolved_opt.label),
                mime_hint: Some(mime_type.to_string()),
                resolved_plugin_id: Some(PLATFORM_TX.to_string()),
                fallback_used: false,
                expires_at_ms: Some(Utc::now().timestamp_millis() + 5 * 60 * 1000),
            }));
        }

        Ok(None)
    }

    pub async fn get_account_info(
        &self,
        cookie: Option<&str>,
    ) -> Result<PlatformAccountInfo, WhaleError> {
        let (account, _) = self.account_and_profile(cookie).await?;
        Ok(account)
    }

    /// 账号校验和云端歌单读取共用本人主页，避免另查指定用户的公开资料。
    async fn account_and_profile(
        &self,
        cookie: Option<&str>,
    ) -> Result<(PlatformAccountInfo, serde_json::Value), WhaleError> {
        let Some(uin) = cookie.and_then(Self::login_uin) else {
            let guest = PlatformAccountInfo {
                platform_id: PLATFORM_TX.to_string(),
                ..Default::default()
            };
            return Ok((guest, serde_json::Value::Null));
        };

        let base = self.fallback_base.as_deref().unwrap_or(DEFAULT_TX_FALLBACK);
        let url = format!("{base}/rsc/fcgi-bin/fcg_get_profile_homepage.fcg");
        // 与桌面端「我的音乐」一致，userid=0 表示当前会话，具体账号通过 loginUin 传递。
        let query = [
            ("format", "json".into()),
            ("cid", "205360838".into()),
            ("ct", "24".into()),
            ("userid", "0".into()),
            ("reqfrom", "1".into()),
            ("reqtype", "0".into()),
            ("hostUin", "0".into()),
            ("loginUin", uin.clone()),
            ("needNewCode", "0".into()),
        ];
        // 响应体迟到时也要让登录弹窗恢复交互，错误信息中避免带出查询参数。
        let response = tokio::time::timeout(
            std::time::Duration::from_secs(10),
            self.get_fallback_json(&url, &query, cookie),
        )
        .await
        .map_err(|_| WhaleError::NetworkError("QQ 音乐账号校验超时".into()))?
        .map_err(|_| WhaleError::NetworkError("暂时无法读取 QQ 音乐账号资料".into()))?;
        Ok((Self::account_from_profile(&response, uin), response))
    }

    fn account_from_profile(resp: &serde_json::Value, uin: String) -> PlatformAccountInfo {
        let data = &resp["data"];
        let creator = &data["creator"];
        let nick = creator["nick"].as_str().map(str::trim).filter(|s| !s.is_empty());
        // 部分本人主页只返回加密标识。明文账号可用时须和本次会话一致。
        let owner = id_string(creator.get("uin"));
        let mismatched = owner.as_deref().is_some_and(|id| {
            if id == "0" && id_string(creator.get("encrypt_uin")).is_some() {
                return false;
            }
            Self::normalized_uin(id) != Some(uin.as_str())
        });
        let denied = ["isLogin", "isOwner", "islogin", "isowner"]
            .iter()
            .any(|key| {
                let flag = &data[*key];
                flag == false || flag == 0 || flag == "0" || flag == "false"
            });
        let success = resp["code"] == 0 || resp["code"] == "0";
        if !success || nick.is_none() || mismatched || denied {
            return PlatformAccountInfo {
                platform_id: PLATFORM_TX.to_string(),
                ..Default::default()
            };
        }

        let (is_vip, vip_label) = parse_qq_vip_status(creator);
        PlatformAccountInfo {
            platform_id: PLATFORM_TX.to_string(),
            logged_in: true,
            user_id: Some(uin),
            nickname: nick.map(String::from),
            avatar_url: creator["headpic"].as_str().filter(|s| !s.trim().is_empty())
                .map(|url| url.replace("http://", "https://")),
            is_vip,
            vip_label,
        }
    }

    pub async fn list_account_playlists(
        &self,
        cookie: Option<&str>,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        let (info, home) = self.account_and_profile(cookie).await?;
        if !info.logged_in {
            return Ok(Vec::new());
        }
        let Some(uin) = info.user_id else {
            return Ok(Vec::new());
        };
        let ck = cookie.unwrap_or_default();
        let base = self.fallback_base.as_deref().unwrap_or(DEFAULT_TX_FALLBACK);
        let mut sheets: Vec<MusicSheet> = Vec::new();
        let mut id_to_index: HashMap<String, usize> = HashMap::new();

        // 1) 直接复用已通过校验的本人主页中「我喜欢」和自建歌单。
        if let Some(data) = home.get("data") {
            if let Some(mymusic) = data.get("mymusic").and_then(|v| v.as_array()) {
                for fav in mymusic {
                    let Some(id) = id_string(
                        fav.get("id")
                            .or_else(|| fav.get("dissid"))
                            .or_else(|| fav.get("tid")),
                    ) else {
                        continue;
                    };
                    let title = fav
                        .get("title")
                        .and_then(|v| v.as_str())
                        .unwrap_or("我喜欢的音乐")
                        .to_string();
                    // Skip virtual asset rows like "已购音乐" / "数字专辑" (`id == "0"` or `type != 0`),
                    // which are not `disstid` playlists and trigger error 10004 in `uniform_get_Dissinfo`.
                    let item_type = fav.get("type").and_then(|v| v.as_i64()).unwrap_or(0);
                    if id == "0"
                        || item_type != 0
                        || title.contains("已购")
                        || title.contains("数字专辑")
                        || title.contains("付费音乐包")
                    {
                        continue;
                    }
                    let cover = first_valid_qq_cover(fav, &["picurl", "laypic", "pic", "logo"]);
                    if !id_to_index.contains_key(&id) {
                        id_to_index.insert(id.clone(), sheets.len());
                        sheets.push(MusicSheet {
                            plugin_id: PLATFORM_TX.to_string(),
                            raw_id: id.clone(),
                            title: title.clone(),
                            artist: info.nickname.clone(),
                            cover_url: cover.clone(),
                            description: Some("QQ 音乐云端我喜欢".to_string()),
                            play_count: None,
                            tracks: Vec::new(),
                            extra_json: json!({
                                "id": id,
                                "title": title,
                                "coverImg": cover
                            })
                            .to_string(),
                        });
                    } else if let (Some(&idx), Some(url)) = (id_to_index.get(&id), cover.as_ref()) {
                        backfill_sheet_cover(&mut sheets[idx], url);
                    }
                }
            }
            if let Some(mydiss) = data
                .get("mydiss")
                .and_then(|m| m.get("list"))
                .and_then(|v| v.as_array())
            {
                for d in mydiss {
                    if let Some(id) = id_string(d.get("dissid")) {
                        if id == "0" {
                            continue;
                        }
                        let title = d
                            .get("title")
                            .and_then(|v| v.as_str())
                            .unwrap_or("QQ 自建歌单")
                            .to_string();
                        let cover = first_valid_qq_cover(d, &["picurl", "logo", "diss_cover"]);
                        if !id_to_index.contains_key(&id) {
                            id_to_index.insert(id.clone(), sheets.len());
                            sheets.push(MusicSheet {
                                plugin_id: PLATFORM_TX.to_string(),
                                raw_id: id.clone(),
                                title: title.clone(),
                                artist: info.nickname.clone(),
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
                            });
                        } else if let (Some(&idx), Some(url)) = (id_to_index.get(&id), cover.as_ref()) {
                            backfill_sheet_cover(&mut sheets[idx], url);
                        }
                    }
                }
            }
        }

        // 2) Fetch full created playlists list.
        if let Ok(created) = self
            .get_fallback_json(
                &format!("{base}/rsc/fcgi-bin/fcg_user_created_diss"),
                &[
                    ("hostuin", uin.clone()),
                    ("sin", "0".to_string()),
                    ("size", "200".to_string()),
                    ("r", "1".to_string()),
                    ("g_tk", "5381".to_string()),
                    ("format", "json".to_string()),
                ],
                Some(ck),
            )
            .await
        {
            if let Some(list) = created
                .get("data")
                .and_then(|d| d.get("disslist"))
                .and_then(|v| v.as_array())
            {
                for d in list {
                    let Some(id) = id_string(d.get("tid")) else {
                        continue;
                    };
                    if id == "0" {
                        continue;
                    }
                    let title = d
                        .get("diss_name")
                        .and_then(|v| v.as_str())
                        .unwrap_or("QQ 音乐歌单")
                        .to_string();
                    let cover = first_valid_qq_cover(d, &["diss_cover", "picurl", "logo"]);
                    if let Some(&idx) = id_to_index.get(&id) {
                        if let Some(url) = cover.as_ref() {
                            backfill_sheet_cover(&mut sheets[idx], url);
                        }
                        continue;
                    }
                    id_to_index.insert(id.clone(), sheets.len());
                    sheets.push(MusicSheet {
                        plugin_id: PLATFORM_TX.to_string(),
                        raw_id: id.clone(),
                        title: title.clone(),
                        artist: info.nickname.clone(),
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
                    });
                }
            }
        }

        // 3) Fetch user's collected playlists list (best-effort).
        if let Ok(collected) = self
            .get_fallback_json(
                &format!("{base}/fav/fcgi-bin/fcg_get_profile_order_asset.fcg"),
                &[
                    ("ct", "20".to_string()),
                    ("cid", "205360956".to_string()),
                    ("reqtype", "3".to_string()),
                    ("sin", "0".to_string()),
                    ("ein", "100".to_string()),
                    ("userid", uin),
                    ("format", "json".to_string()),
                ],
                Some(ck),
            )
            .await
        {
            if let Some(list) = collected
                .get("data")
                .and_then(|d| d.get("cdlist"))
                .and_then(|v| v.as_array())
            {
                for d in list {
                    let Some(id) = id_string(d.get("dissid")) else {
                        continue;
                    };
                    if id == "0" {
                        continue;
                    }
                    let title = d
                        .get("dissname")
                        .and_then(|v| v.as_str())
                        .unwrap_or("QQ 收藏歌单")
                        .to_string();
                    let cover = first_valid_qq_cover(d, &["logo", "picurl"]);
                    if let Some(&idx) = id_to_index.get(&id) {
                        if let Some(url) = cover.as_ref() {
                            backfill_sheet_cover(&mut sheets[idx], url);
                        }
                        continue;
                    }
                    id_to_index.insert(id.clone(), sheets.len());
                    sheets.push(MusicSheet {
                        plugin_id: PLATFORM_TX.to_string(),
                        raw_id: id.clone(),
                        title: title.clone(),
                        artist: info.nickname.clone(),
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
                    });
                }
            }
        }

        // 4) Best-effort cover backfill & validation: always include "我喜欢" so stale/404 covers are
        // detected via lightweight HTTP HEAD probing and recovered from `dirinfo` or song album art.
        let is_test_mock = self.fallback_base.is_some();
        let backfill_indices: Vec<usize> = sheets
            .iter()
            .enumerate()
            .filter(|(_, s)| {
                s.cover_url.is_none()
                    || s.title.contains("我喜欢")
                    || s.title.contains("喜欢的音乐")
            })
            .take(12)
            .map(|(i, _)| i)
            .collect();
        if !backfill_indices.is_empty() {
            let futs = backfill_indices.iter().map(|&idx| {
                let disstid: i64 = sheets[idx].raw_id.parse().unwrap_or(0);
                let existing_cover = sheets[idx].cover_url.clone();
                let is_liked =
                    sheets[idx].title.contains("我喜欢") || sheets[idx].title.contains("喜欢的音乐");
                async move {
                    let mut dir_cover: Option<String> = None;
                    let mut song_covers: Vec<String> = Vec::new();
                    if disstid > 0 {
                        if let Ok(val) = self
                            .call_qq(
                                "music.srfDissInfo.aiDissInfo",
                                "uniform_get_Dissinfo",
                                json!({
                                    "disstid": disstid,
                                    "song_begin": 0,
                                    "song_num": 10,
                                    "onlysong": 0,
                                    "userinfo": 1,
                                    "tag": 1,
                                    "orderlist": 1,
                                    "ctx": 1
                                }),
                                Some(ck),
                            )
                            .await
                        {
                            let dirinfo = val.get("dirinfo").unwrap_or(&val);
                            dir_cover =
                                first_valid_qq_cover(dirinfo, &["picurl", "logo", "headurl"]);
                            if let Some(arr) = val.get("songlist").and_then(|v| v.as_array()) {
                                for song in arr {
                                    if let Some(track) = self.normalize_song(song) {
                                        if let Some(art) = track.artwork_url {
                                            push_unique_url(&mut song_covers, art);
                                            if song_covers.len() >= 10 {
                                                break;
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    let mut candidates: Vec<String> = Vec::new();
                    if is_liked {
                        // Prefer authoritative Dissinfo dirinfo -> homepage/created -> first 10 tracks -> cover_like.png
                        if let Some(dc) = dir_cover {
                            push_unique_url(&mut candidates, dc);
                        }
                        if let Some(url) = existing_cover {
                            push_unique_url(&mut candidates, url);
                        }
                    } else {
                        if let Some(url) = existing_cover {
                            push_unique_url(&mut candidates, url);
                        }
                        if let Some(dc) = dir_cover {
                            push_unique_url(&mut candidates, dc);
                        }
                    }
                    for art in song_covers {
                        push_unique_url(&mut candidates, art);
                    }
                    if is_liked {
                        push_unique_url(
                            &mut candidates,
                            "https://y.gtimg.cn/mediastyle/y/img/cover_love_300.jpg".to_string(),
                        );
                        push_unique_url(
                            &mut candidates,
                            "https://y.gtimg.cn/mediastyle/global/img/cover_like.png".to_string(),
                        );
                    }
                    let chosen = if is_test_mock {
                        candidates.into_iter().next()
                    } else {
                        let mut live_hit = None;
                        for cand in &candidates {
                            if self.is_live_image_url(cand).await {
                                live_hit = Some(cand.clone());
                                break;
                            }
                        }
                        live_hit.or_else(|| candidates.into_iter().next())
                    };
                    (idx, chosen)
                }
            });
            for (idx, resolved) in futures::future::join_all(futs).await {
                if let Some(url) = resolved {
                    set_sheet_cover(&mut sheets[idx], &url);
                }
            }
        }

        Ok(sheets)
    }

    /// Probes without a `Referer` header (matching ArkUI `Image(url)`) and verifies image magic bytes.
    async fn is_live_image_url(&self, url: &str) -> bool {
        let timeout = std::time::Duration::from_millis(2500);
        let Ok(resp) = self
            .http
            .get(url)
            .header("User-Agent", QQ_UA)
            .header("Range", "bytes=0-63")
            .timeout(timeout)
            .send()
            .await
        else {
            return false;
        };
        if !resp.status().is_success() {
            return false;
        }
        let Ok(bytes) = resp.bytes().await else {
            return false;
        };
        let b = bytes.as_ref();
        let is_jpeg = b.len() >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF;
        let is_png = b.len() >= 4 && &b[0..4] == b"\x89PNG";
        let is_webp = b.len() >= 12 && &b[0..4] == b"RIFF" && &b[8..12] == b"WEBP";
        let is_gif = b.len() >= 4 && &b[0..3] == b"GIF";
        is_jpeg || is_png || is_webp || is_gif
    }

    async fn get_fallback_json(
        &self,
        url: &str,
        query: &[(&str, String)],
        cookie: Option<&str>,
    ) -> Result<serde_json::Value, WhaleError> {
        let mut req = self
            .http
            .get(url)
            .header("User-Agent", QQ_UA)
            .header("Referer", "https://y.qq.com/")
            .query(query);
        if let Some(c) = cookie.map(str::trim).filter(|s| !s.is_empty()) {
            req = req.header("Cookie", c);
        }
        let resp = req
            .send()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("QQ音乐备用检索失败: {e}")))?;
        // HTTP 失败时响应体可能是缓存或网关的旧资料，不能据此确认登录。
        if !resp.status().is_success() {
            return Err(WhaleError::NetworkError(format!("QQ 音乐请求失败（{}）", resp.status())));
        }
        let bytes = resp
            .bytes()
            .await
            .map_err(|e| WhaleError::NetworkError(format!("QQ音乐备用检索读取失败: {e}")))?;
        // Use lossy UTF-8 decoding because legacy `c.y.qq.com` endpoints can emit non-UTF8 bytes.
        let text = String::from_utf8_lossy(&bytes);
        serde_json::from_str(&text)
            .map_err(|e| WhaleError::PluginError(format!("QQ音乐备用检索 JSON 解析失败: {e}")))
    }

    /// Searches via `c.y.qq.com` web endpoints when `u.y.qq.com` returns rate-limit code 2001.
    async fn search_fallback(
        &self,
        base: &str,
        query: &str,
        page_num: u32,
        search_type: SearchType,
        cookie: Option<&str>,
    ) -> Result<SearchResult, WhaleError> {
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
                let url = format!("{base}/soso/fcgi-bin/music_search_new_platform");
                let json = self
                    .get_fallback_json(
                        &url,
                        &[
                            ("format", "json".to_string()),
                            ("inCharset", "utf-8".to_string()),
                            ("outCharset", "utf-8".to_string()),
                            ("n", PAGE_SIZE.to_string()),
                            ("p", page_num.to_string()),
                            ("w", query.to_string()),
                            ("t", "0".to_string()),
                        ],
                        cookie,
                    )
                    .await?;
                if json.get("code").and_then(|v| v.as_i64()).unwrap_or(-1) != 0 {
                    return Err(WhaleError::PluginError("QQ音乐单曲备用检索返回非 0 状态".to_string()));
                }
                let list = json
                    .get("data")
                    .and_then(|d| d.get("song"))
                    .and_then(|s| s.get("list"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                out.tracks = list.iter().filter_map(normalize_new_platform_song).collect();
            }
            SearchType::Sheet => {
                let url = format!("{base}/soso/fcgi-bin/client_music_search_songlist");
                let page_zero = page_num.saturating_sub(1);
                let json = self
                    .get_fallback_json(
                        &url,
                        &[
                            ("remoteplace", "txt.yqq.playlist".to_string()),
                            ("page_no", page_zero.to_string()),
                            ("num_per_page", PAGE_SIZE.to_string()),
                            ("query", query.to_string()),
                            ("format", "json".to_string()),
                        ],
                        cookie,
                    )
                    .await?;
                if json.get("code").and_then(|v| v.as_i64()).unwrap_or(-1) != 0 {
                    return Err(WhaleError::PluginError("QQ音乐歌单备用检索返回非 0 状态".to_string()));
                }
                let list = json
                    .get("data")
                    .and_then(|d| d.get("list"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                out.is_end = list.len() < PAGE_SIZE;
                out.sheets = list.iter().filter_map(parse_qq_sheet_item).collect();
            }
            SearchType::Artist | SearchType::Album => {
                if page_num > 1 {
                    return Ok(out);
                }
                let url = format!("{base}/splcloud/fcgi-bin/smartbox_new.fcg");
                let json = self
                    .get_fallback_json(
                        &url,
                        &[("key", query.to_string()), ("format", "json".to_string())],
                        cookie,
                    )
                    .await?;
                if json.get("code").and_then(|v| v.as_i64()).unwrap_or(-1) != 0 {
                    return Err(WhaleError::PluginError("QQ音乐智能检索返回非 0 状态".to_string()));
                }
                let data = json.get("data").cloned().unwrap_or_else(|| json!({}));
                if matches!(search_type, SearchType::Artist) {
                    let list = data
                        .get("singer")
                        .and_then(|s| s.get("itemlist"))
                        .and_then(|v| v.as_array())
                        .cloned()
                        .unwrap_or_default();
                    for s in list {
                        let mid = s.get("mid").and_then(|v| v.as_str()).map(String::from);
                        let id = mid.clone().or_else(|| id_string(s.get("id")));
                        if let Some(id) = id {
                            let name = s
                                .get("name")
                                .and_then(|v| v.as_str())
                                .unwrap_or("未知歌手")
                                .to_string();
                            let avatar = s
                                .get("pic")
                                .and_then(|v| v.as_str())
                                .map(|u| u.replace("http://", "https://"))
                                .filter(|u| !u.is_empty())
                                .or_else(|| {
                                    mid.as_ref().map(|m| {
                                        format!("https://y.gtimg.cn/music/photo_new/T001R300x300M000{m}.jpg")
                                    })
                                });
                            let extra = json!({
                                "singerID": id_string(s.get("id")).unwrap_or_default(),
                                "singerMID": mid.unwrap_or_else(|| id.clone()),
                                "singerName": name,
                                "singerPic": avatar
                            })
                            .to_string();
                            out.artists.push(ArtistItem {
                                plugin_id: PLATFORM_TX.to_string(),
                                raw_id: id,
                                name,
                                avatar_url: avatar,
                                works_num: None,
                                extra_json: extra,
                            });
                        }
                    }
                } else {
                    let list = data
                        .get("album")
                        .and_then(|a| a.get("itemlist"))
                        .and_then(|v| v.as_array())
                        .cloned()
                        .unwrap_or_default();
                    for a in list {
                        let mid = a.get("mid").and_then(|v| v.as_str()).map(String::from);
                        let id = mid.clone().or_else(|| id_string(a.get("id")));
                        if let Some(id) = id {
                            let title = a
                                .get("name")
                                .and_then(|v| v.as_str())
                                .unwrap_or("未知专辑")
                                .to_string();
                            let artist = a
                                .get("singer")
                                .and_then(|v| v.as_str())
                                .map(String::from);
                            let artwork = a
                                .get("pic")
                                .and_then(|v| v.as_str())
                                .map(|u| u.replace("http://", "https://"))
                                .filter(|u| !u.is_empty())
                                .or_else(|| {
                                    mid.as_ref().map(|m| {
                                        format!("https://y.gtimg.cn/music/photo_new/T002R300x300M000{m}.jpg")
                                    })
                                });
                            let extra = json!({
                                "albumID": id_string(a.get("id")).unwrap_or_default(),
                                "albumMID": mid.unwrap_or_else(|| id.clone()),
                                "albumName": title,
                                "singerName": artist,
                                "albumPic": artwork
                            })
                            .to_string();
                            out.albums.push(AlbumItem {
                                plugin_id: PLATFORM_TX.to_string(),
                                raw_id: id,
                                title,
                                artist,
                                artwork_url: artwork,
                                date: None,
                                extra_json: extra,
                            });
                        }
                    }
                }
            }
        }

        Ok(out)
    }
}

fn parse_qq_sheet_item(p: &serde_json::Value) -> Option<MusicSheet> {
    let id = id_string(p.get("dissid"))?;
    Some(MusicSheet {
        plugin_id: PLATFORM_TX.to_string(),
        raw_id: id,
        title: p
            .get("dissname")
            .and_then(|v| v.as_str())
            .unwrap_or("未命名歌单")
            .to_string(),
        artist: p
            .get("creator")
            .and_then(|c| c.get("name"))
            .and_then(|v| v.as_str())
            .map(String::from),
        cover_url: p
            .get("imgurl")
            .and_then(|v| v.as_str())
            .map(|u| u.replace("http://", "https://")),
        description: p
            .get("introduction")
            .and_then(|v| v.as_str())
            .map(String::from),
        play_count: p.get("listennum").and_then(|v| v.as_u64()),
        tracks: Vec::new(),
        extra_json: p.to_string(),
    })
}

/// Parses legacy `c.y.qq.com/soso/fcgi-bin/music_search_new_platform` items whose
/// packed `f` pipe-delimited string stores songid, title, singer, album, duration,
/// songmid (`parts[20]`), and albumMid (`parts[22]`).
fn normalize_new_platform_song(raw: &serde_json::Value) -> Option<Track> {
    let parts: Vec<&str> = raw
        .get("f")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .split('|')
        .collect();
    let numeric_id = parts
        .first()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let mid = parts
        .get(20)
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let raw_id = mid.clone().or(numeric_id.clone())?;

    let title = raw
        .get("fsong")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .or_else(|| parts.get(1).map(|s| s.trim()).filter(|s| !s.is_empty()))
        .unwrap_or("未知歌曲")
        .to_string();

    let fsinger = raw
        .get("fsinger")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let fsinger2 = raw
        .get("fsinger2")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let artist = match (fsinger, fsinger2) {
        (Some(a), Some(b)) => format!("{a} / {b}"),
        (Some(a), None) => a.to_string(),
        _ => parts
            .get(3)
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
            .unwrap_or("未知歌手")
            .to_string(),
    };

    let album = parts
        .get(5)
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .or_else(|| {
            raw.get("albumName_hilight")
                .and_then(|v| v.as_str())
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
        });
    let duration_sec = parts.get(7).and_then(|s| s.trim().parse::<f64>().ok());
    let album_mid = parts
        .get(22)
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let artwork_url = album_mid
        .as_ref()
        .map(|amid| format!("https://y.gtimg.cn/music/photo_new/T002R300x300M000{amid}.jpg"));

    let mut extra = serde_json::Map::new();
    extra.insert("source".to_string(), json!(PLATFORM_TX));
    extra.insert("id".to_string(), json!(raw_id));
    extra.insert("songmid".to_string(), json!(mid.as_deref().unwrap_or(&raw_id)));
    if let Some(sid) = &numeric_id {
        extra.insert("songid".to_string(), json!(sid));
    }
    if let Some(amid) = &album_mid {
        extra.insert("albumMid".to_string(), json!(amid));
    }
    extra.insert("name".to_string(), json!(title));
    extra.insert("singer".to_string(), json!(artist));
    if let Some(alb) = &album {
        extra.insert("albumName".to_string(), json!(alb));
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
    extra.insert("fee".to_string(), json!(1));

    Some(Track {
        uid: Track::compute_uid(PLATFORM_TX, &raw_id),
        plugin_id: PLATFORM_TX.to_string(),
        raw_id,
        title,
        artist,
        album,
        duration_sec,
        artwork_url,
        extra_json: serde_json::Value::Object(extra).to_string(),
    })
}

fn normalize_qq_cover_url(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let normalized = if trimmed.starts_with("//") {
        format!("https:{trimmed}")
    } else if trimmed.starts_with("http://") {
        trimmed.replacen("http://", "https://", 1)
    } else if trimmed.starts_with("https://") {
        trimmed.to_string()
    } else {
        // Reject non-URL garbage strings such as "?n=1" or relative tokens.
        return None;
    };
    let host_part = normalized
        .strip_prefix("https://")
        .and_then(|rest| rest.split('/').next())
        .unwrap_or("");
    if host_part.is_empty() || !host_part.contains('.') || host_part.contains('?') {
        return None;
    }
    let lower = normalized.to_ascii_lowercase();
    if lower.contains("mediastyle/")
        || lower.contains("cover_like_300.png")
        || lower.contains("playlist_300.png")
        || lower.contains("default_cover")
        || lower.contains("cover_qzone_130.jpg")
        || lower.contains("player_cover.png")
        || lower.contains("t002r300x300m000.jpg")
        || lower.contains("t002r500x500m000.jpg")
        || lower.contains("music_cover/0/")
        || lower.ends_with("music_cover/")
    {
        return None;
    }
    Some(normalized)
}

fn first_valid_qq_cover(obj: &serde_json::Value, keys: &[&str]) -> Option<String> {
    keys.iter()
        .filter_map(|key| obj.get(*key).and_then(|v| v.as_str()))
        .find_map(normalize_qq_cover_url)
}

fn push_unique_url(list: &mut Vec<String>, url: String) {
    if !list.iter().any(|existing| existing == &url) {
        list.push(url);
    }
}

fn backfill_sheet_cover(sheet: &mut MusicSheet, url: &str) {
    if sheet.cover_url.is_some() {
        return;
    }
    set_sheet_cover(sheet, url);
}

fn set_sheet_cover(sheet: &mut MusicSheet, url: &str) {
    sheet.cover_url = Some(url.to_string());
    if let Ok(mut extra) = serde_json::from_str::<serde_json::Value>(&sheet.extra_json) {
        if let Some(obj) = extra.as_object_mut() {
            obj.insert("coverImg".to_string(), serde_json::Value::String(url.to_string()));
            sheet.extra_json = serde_json::Value::Object(obj.clone()).to_string();
        }
    }
}

fn id_string(val: Option<&serde_json::Value>) -> Option<String> {
    val.and_then(|v| match v {
        serde_json::Value::String(s) if !s.trim().is_empty() => Some(s.trim().to_string()),
        serde_json::Value::Number(n) => Some(n.to_string()),
        _ => None,
    })
}

/// 严格判定 QQ 音乐 `creator` 对象的真实有效会员状态：
/// `fcg_get_homepage_u.fcg` 对未开通/已过期账号同样会返回非空 `lvinfo` 数组（内含 `_g.png` 置灰图标或普通等级图标），
/// 因此绝不能以 `!lvinfo.is_empty()` 作为会员依据，必须校验实际点亮的会员图标或显式有效标志位。
fn parse_qq_vip_status(creator: &serde_json::Value) -> (bool, Option<String>) {
    // 1. 优先解析显式绿钻/VIP 标志对象（若接口下发）
    if let Some(green) = creator.get("green").and_then(|v| v.as_object()) {
        let active = green
            .get("is_green")
            .and_then(|v| v.as_i64())
            .unwrap_or(0)
            > 0;
        if active {
            return (true, Some("绿钻 VIP".to_string()));
        }
    }
    if creator.get("is_vip").and_then(|v| v.as_i64()).unwrap_or(0) > 0
        || creator.get("is_vip").and_then(|v| v.as_bool()).unwrap_or(false)
    {
        return (true, Some("绿钻 VIP".to_string()));
    }

    // 2. 逐项检查 `lvinfo` 图标列表，仅认有效点亮的会员图标，剔除所有置灰/未开通/过期项
    let mut best_label: Option<&'static str> = None;
    let mut best_rank: u8 = 0;

    if let Some(arr) = creator.get("lvinfo").and_then(|v| v.as_array()) {
        for item in arr {
            // 若该项携带显式失效/关闭标志，直接跳过
            if item.get("flag").and_then(|v| v.as_i64()) == Some(0)
                || item.get("valid").and_then(|v| v.as_i64()) == Some(0)
                || item.get("status").and_then(|v| v.as_i64()) == Some(0)
                || item.get("is_vip").and_then(|v| v.as_i64()) == Some(0)
                || item.get("is_green").and_then(|v| v.as_i64()) == Some(0)
                || item.get("expired").and_then(|v| v.as_bool()) == Some(true)
            {
                continue;
            }
            let Some(raw_url) = item.get("iconurl").and_then(|v| v.as_str()) else {
                continue;
            };
            let cleaned = raw_url.split('?').next().unwrap_or(raw_url).trim();
            let filename = cleaned
                .rsplit('/')
                .next()
                .unwrap_or(cleaned)
                .to_ascii_lowercase();
            let stem = filename
                .trim_end_matches(".png")
                .trim_end_matches(".webp")
                .trim_end_matches(".jpg")
                .trim_end_matches(".jpeg")
                .trim_end_matches(".svg");

            if stem.is_empty() || is_qq_inactive_icon_stem(stem) {
                continue;
            }

            // 按会员等级优先级识别：超级会员 > 豪华绿钻/绿钻 VIP > 付费音乐包
            if (stem.starts_with("svip") || stem.contains("_svip") || stem.contains("supervip"))
                && best_rank < 3
            {
                best_rank = 3;
                best_label = Some("超级会员");
            } else if (stem.starts_with("nsvip")
                || stem.starts_with("vip")
                || stem.starts_with("green")
                || stem.contains("greenvip")
                || stem.contains("nsvip"))
                && best_rank < 2
            {
                best_rank = 2;
                best_label = Some("绿钻 VIP");
            } else if (stem.starts_with("sui") || stem.contains("music_pkg")) && best_rank < 1 {
                best_rank = 1;
                best_label = Some("付费音乐包");
            }
        }
    }

    match best_label {
        Some(label) => (true, Some(label.to_string())),
        None => (false, None),
    }
}

fn is_qq_inactive_icon_stem(stem: &str) -> bool {
    // QQ 音乐置灰/未点亮/过期图标常见命名特征：*_g、*_g1、*_gray、*_grey、*_off、*_un、unvip、novip、*0
    if stem.ends_with("_g")
        || stem.ends_with("-g")
        || stem.ends_with("_gray")
        || stem.ends_with("_grey")
        || stem.ends_with("_off")
        || stem.ends_with("_un")
        || stem.ends_with("_disable")
        || stem.ends_with("_expired")
        || stem.contains("_g_")
        || stem.contains("_g.")
        || stem.contains("gray")
        || stem.contains("grey")
        || stem.contains("unvip")
        || stem.contains("novip")
        || stem.contains("expired")
    {
        return true;
    }
    // 例如 `nsvip_g1` / `svip_g2` / `vip_g0`
    if let Some((_, tail)) = stem.rsplit_once("_g") {
        if tail.chars().all(|c| c.is_ascii_digit()) {
            return true;
        }
    }
    // 0 级占位图标（如 `svip0` / `nsvip0` / `vip0` / `sui0`）代表未开通
    matches!(stem, "svip0" | "nsvip0" | "vip0" | "sui0" | "green0")
}

#[cfg(test)]
mod vip_tests {
    use super::{parse_qq_vip_status, QqPlatform};
    use serde_json::json;

    #[test]
    fn qq_uses_the_active_login_identity_regardless_of_field_order() {
        // 多种登录方式共用一个网页。带 o 的补零账号和服务端数值账号应指向同一人。
        for header in [
            "uin=o00012345",
            "uin=0; wxuin=12345",
            "uin=99999; wxuin=12345; login_type=2",
            "wxuin=99999; uin=12345; login_type=1",
            "p_uin=o12345",
            "qqmusic_uin=12345",
        ] {
            assert_eq!(QqPlatform::parse_uin(Some(header)), "12345");
        }
    }

    #[tokio::test]
    async fn qq_expired_session_does_not_allow_trial_files() {
        use super::{AudioQuality, Track};
        use wiremock::{Mock, MockServer, ResponseTemplate, matchers::method};
        let server = MockServer::start().await;
        let platform = QqPlatform::with_endpoints(reqwest::Client::new(), server.uri(), server.uri());
        let track = Track {
            uid: "tx:1".into(),
            plugin_id: "tx".into(),
            raw_id: "1".into(),
            title: "测试".into(),
            artist: "甲".into(),
            album: None,
            artwork_url: None,
            duration_sec: None,
            extra_json: json!({"media_mid":"abc"}).to_string(),
        };
        // 即使客户端有凭据，平台也可能只下发试听文件。
        for purl in ["RS02abc.mp3", "/audio/O4M0abc.m4a?token=test"] {
            server.reset().await;
            let body = json!({"req_0":{"code":0,"data":{"midurlinfo":[{"purl":purl}]}}});
            Mock::given(method("POST"))
                .respond_with(ResponseTemplate::new(200).set_body_json(body))
                .mount(&server).await;
            let result = platform.get_media_url(
                &track, AudioQuality::Standard, Some("uin=123; qm_keyst=expired")
            ).await.unwrap();
            assert!(result.is_none());
        }
    }

    #[test]
    fn qq_profile_requires_a_successful_matching_session() {
        // 即使返回了昵称，也要排除失效会话和其他用户的主页。
        for profile in [
            json!({"code": 1001, "data":{"creator":{"nick":"旧账号"}}}),
            json!({"code": 0, "data":{"creator":{}}}),
            json!({"code": 0, "data":{"isLogin":0,"creator":{"nick":"访客"}}}),
            json!({"code":"0","data":{"isOwner":"0","creator":{"nick":"其他账号"}}}),
            json!({"code":0,"data":{"isLogin":"false","creator":{"nick":"已过期"}}}),
            json!({"code":0,"data":{"isowner":0,"creator":{"nick":"公开主页"}}}),
            json!({"code": 0, "data":{"creator":{"nick":"他人","uin":456}}}),
        ] {
            assert!(!QqPlatform::account_from_profile(&profile, "123".into()).logged_in);
        }
        let profile = json!({"code":0,"data":{"creator":{"nick":"普通用户","uin":123}}});
        let account = QqPlatform::account_from_profile(&profile, "123".into());
        assert!(account.logged_in && !account.is_vip);

        // 本人主页也可能只展示加密标识，账号仍由本次会话提供。
        let masked = json!({"code":"0","data":{"creator":{"nick":"测试","uin":0,"encrypt_uin":"sample"}}});
        let account = QqPlatform::account_from_profile(&masked, "123".into());
        assert!(account.logged_in);
        assert_eq!(account.user_id.as_deref(), Some("123"));
    }

    #[tokio::test]
    async fn qq_profile_failure_never_authenticates_cookie_fields() {
        use wiremock::{Mock, MockServer, ResponseTemplate, matchers::method};
        let server = MockServer::start().await;
        Mock::given(method("GET")).respond_with(ResponseTemplate::new(503))
            .mount(&server).await;
        let platform = QqPlatform::new(reqwest::Client::new()).with_fallback_base(server.uri());
        for cookie in ["uin=123", "qm_keyst=test", "uin=123; qm_keyst=expired"] {
            let result = platform.get_account_info(Some(cookie)).await;
            assert!(!result.is_ok_and(|account| account.logged_in));
        }
    }

    #[test]
    fn qq_gray_and_non_vip_lvinfo_are_not_vip() {
        let creator = json!({
            "nick": "普通用户",
            "lvinfo": [
                { "iconurl": "https://y.gtimg.cn/music/icon/v1/h5/nsvip_g.png?max_age=2592000" },
                { "iconurl": "https://y.gtimg.cn/music/icon/v1/h5/sui_g.png" },
                { "iconurl": "https://y.gtimg.cn/music/icon/v1/h5/svip0.png" },
                { "iconurl": "https://y.gtimg.cn/music/icon/v1/h5/lv4.png" }
            ]
        });
        assert_eq!(parse_qq_vip_status(&creator), (false, None));
    }

    #[test]
    fn qq_lit_lvinfo_detects_active_vip_tier() {
        let green = json!({
            "lvinfo": [
                { "iconurl": "https://y.gtimg.cn/music/icon/v1/h5/nsvip7.png" },
                { "iconurl": "https://y.gtimg.cn/music/icon/v1/h5/sui_g.png" }
            ]
        });
        assert_eq!(
            parse_qq_vip_status(&green),
            (true, Some("绿钻 VIP".to_string()))
        );

        let svip = json!({
            "lvinfo": [
                { "iconurl": "https://y.gtimg.cn/music/icon/v1/h5/svip8.png" },
                { "iconurl": "https://y.gtimg.cn/music/icon/v1/h5/nsvip6.png" }
            ]
        });
        assert_eq!(
            parse_qq_vip_status(&svip),
            (true, Some("超级会员".to_string()))
        );
    }
}
