//! Built-in music platform providers (`wy` NetEase, `tx` QQ, `kg` Kugou).
//!
//! In WhaleMusic's two-layer LX architecture, built-in platforms provide
//! search, discovery (charts / recommended sheets / album / artist), playlist import,
//! bilingual/standard lyrics, standard LX `musicInfo` normalization, and free/cookie
//! direct-link fallback—leaving third-party LX custom sources to focus on `musicUrl`.

pub mod crypto;
pub mod kugou;
pub mod netease;
pub mod qq;

use crate::error::WhaleError;
use crate::models::{
    AudioQuality, MusicSheet, PlatformAccountInfo, PlayableSource, RecommendTag, SearchResult,
    SearchType, TopListGroup, Track,
};

pub const PLATFORM_WY: &str = "wy";
pub const PLATFORM_TX: &str = "tx";
pub const PLATFORM_KG: &str = "kg";

/// Maps legacy MusicFree built-in ids (`builtin_netease` / `builtin_qq`) and
/// LX platform codes onto canonical platform identifiers (`wy` / `tx` / `kg`).
pub fn canonical_platform_id(id: &str) -> &str {
    match id.trim() {
        "builtin_netease" | "wy" => PLATFORM_WY,
        "builtin_qq" | "tx" => PLATFORM_TX,
        "kg" | "kugou" => PLATFORM_KG,
        other => other,
    }
}

/// Returns `true` when `id` (or its canonical alias) refers to a built-in platform.
pub fn is_builtin_platform(id: &str) -> bool {
    matches!(
        canonical_platform_id(id),
        PLATFORM_WY | PLATFORM_TX | PLATFORM_KG
    )
}

/// Normalizes official audio stream CDN URLs (Pattern C from Meting-API audit)
/// so clients avoid HTTP mixed-content blocks, dead edge nodes, and stale tokens.
/// Non-official hosts (e.g. third-party HTTP sources or local proxies) keep their scheme intact.
pub fn clean_cdn_url(platform_id: &str, raw_url: &str) -> String {
    let trimmed = raw_url.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let host = url::Url::parse(trimmed)
        .ok()
        .and_then(|u| u.host_str().map(|h| h.to_ascii_lowercase()))
        .unwrap_or_default();

    match canonical_platform_id(platform_id) {
        PLATFORM_WY => {
            let is_official = host == "music.126.net"
                || host.ends_with(".music.126.net")
                || host == "music.163.com"
                || host.ends_with(".music.163.com");
            if !is_official {
                return trimmed.to_string();
            }
            let mut out = trimmed
                .replace("://m7c.", "://m7.")
                .replace("://m8c.", "://m8.")
                .replace("http://", "https://");
            if out.contains("vuutv=") {
                if let Ok(mut parsed) = url::Url::parse(&out) {
                    parsed.set_query(None);
                    out = parsed.to_string();
                }
            }
            out
        }
        PLATFORM_TX => {
            let is_official = host == "qqmusic.qq.com"
                || host.ends_with(".qqmusic.qq.com")
                || host == "qq.com"
                || host.ends_with(".qq.com");
            if !is_official {
                return trimmed.to_string();
            }
            trimmed
                .replace("http://", "https://")
                .replace("://ws.stream.qqmusic.qq.com", "://dl.stream.qqmusic.qq.com")
        }
        _ => trimmed.to_string(),
    }
}

/// Registry holding native Rust implementations for built-in platforms.
#[derive(Clone)]
pub struct PlatformRegistry {
    wy: netease::NeteasePlatform,
    tx: qq::QqPlatform,
    kg: kugou::KugouPlatform,
}

impl PlatformRegistry {
    pub fn new(http: reqwest::Client) -> Self {
        Self {
            wy: netease::NeteasePlatform::new(http.clone()),
            tx: qq::QqPlatform::new(http.clone()),
            kg: kugou::KugouPlatform::new(http),
        }
    }

    /// Test-only constructor allowing wiremock base URL injection so unit/integration
    /// tests never hit external music servers.
    pub fn with_endpoints(
        http: reqwest::Client,
        wy_base_url: String,
        tx_musicu_url: String,
        tx_lyric_url: String,
    ) -> Self {
        Self {
            wy: netease::NeteasePlatform::with_base_url(http.clone(), wy_base_url.clone()),
            tx: qq::QqPlatform::with_endpoints(http.clone(), tx_musicu_url, tx_lyric_url),
            kg: kugou::KugouPlatform::with_base_url(http, wy_base_url),
        }
    }

    pub async fn search(
        &self,
        platform_id: &str,
        query: &str,
        page: u32,
        search_type: SearchType,
        cookie: Option<&str>,
    ) -> Result<SearchResult, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.search(query, page, search_type, cookie).await,
            PLATFORM_TX => self.tx.search(query, page, search_type, cookie).await,
            PLATFORM_KG => self.kg.search(query, page, search_type, cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn get_top_lists(
        &self,
        platform_id: &str,
        cookie: Option<&str>,
    ) -> Result<Vec<TopListGroup>, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.get_top_lists(cookie).await,
            PLATFORM_TX => self.tx.get_top_lists(cookie).await,
            PLATFORM_KG => self.kg.get_top_lists(cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn get_top_list_detail(
        &self,
        platform_id: &str,
        extra_json: &str,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<Vec<Track>, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.get_top_list_detail(extra_json, page, cookie).await,
            PLATFORM_TX => self.tx.get_top_list_detail(extra_json, page, cookie).await,
            PLATFORM_KG => self.kg.get_top_list_detail(extra_json, page, cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn get_recommend_sheet_tags(
        &self,
        platform_id: &str,
        cookie: Option<&str>,
    ) -> Result<Vec<RecommendTag>, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.get_recommend_sheet_tags(cookie).await,
            PLATFORM_TX => self.tx.get_recommend_sheet_tags(cookie).await,
            PLATFORM_KG => self.kg.get_recommend_sheet_tags(cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn get_recommend_sheets(
        &self,
        platform_id: &str,
        tag_id: Option<&str>,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.get_recommend_sheets(tag_id, page, cookie).await,
            PLATFORM_TX => self.tx.get_recommend_sheets(tag_id, page, cookie).await,
            PLATFORM_KG => self.kg.get_recommend_sheets(tag_id, page, cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn get_music_sheet_info(
        &self,
        platform_id: &str,
        extra_json: &str,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<MusicSheet, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.get_music_sheet_info(extra_json, page, cookie).await,
            PLATFORM_TX => self.tx.get_music_sheet_info(extra_json, page, cookie).await,
            PLATFORM_KG => self.kg.get_music_sheet_info(extra_json, page, cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn get_album_info(
        &self,
        platform_id: &str,
        extra_json: &str,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<MusicSheet, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.get_album_info(extra_json, page, cookie).await,
            PLATFORM_TX => self.tx.get_album_info(extra_json, page, cookie).await,
            PLATFORM_KG => self.kg.get_album_info(extra_json, page, cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn get_artist_works(
        &self,
        platform_id: &str,
        extra_json: &str,
        page: u32,
        cookie: Option<&str>,
    ) -> Result<MusicSheet, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.get_artist_works(extra_json, page, cookie).await,
            PLATFORM_TX => self.tx.get_artist_works(extra_json, page, cookie).await,
            PLATFORM_KG => self.kg.get_artist_works(extra_json, page, cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn import_music_sheet(
        &self,
        platform_id: &str,
        url_like: &str,
        cookie: Option<&str>,
    ) -> Result<(String, Vec<Track>), WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.import_music_sheet(url_like, cookie).await,
            PLATFORM_TX => self.tx.import_music_sheet(url_like, cookie).await,
            PLATFORM_KG => self.kg.import_music_sheet(url_like, cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn get_lyric(
        &self,
        platform_id: &str,
        track: &Track,
        cookie: Option<&str>,
    ) -> Result<(Option<String>, Option<String>), WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.get_lyric(track, cookie).await,
            PLATFORM_TX => self.tx.get_lyric(track, cookie).await,
            PLATFORM_KG => self.kg.get_lyric(track, cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn get_media_url(
        &self,
        platform_id: &str,
        track: &Track,
        quality: AudioQuality,
        cookie: Option<&str>,
    ) -> Result<Option<PlayableSource>, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.get_media_url(track, quality, cookie).await,
            PLATFORM_TX => self.tx.get_media_url(track, quality, cookie).await,
            PLATFORM_KG => self.kg.get_media_url(track, quality, cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    /// Ensures LX `musicInfo` contains platform-specific identifiers (such as
    /// QQ Music's `strMediaMid`) before handing off to an LX custom source.
    pub async fn enrich_music_info(
        &self,
        platform_id: &str,
        track: &Track,
        cookie: Option<&str>,
    ) -> Result<serde_json::Value, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_TX => self.tx.enrich_music_info(track, cookie).await,
            _ => Ok(crate::resolver::build_lx_music_item(track)),
        }
    }

    pub async fn get_account_info(
        &self,
        platform_id: &str,
        cookie: Option<&str>,
    ) -> Result<PlatformAccountInfo, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.get_account_info(cookie).await,
            PLATFORM_TX => self.tx.get_account_info(cookie).await,
            PLATFORM_KG => self.kg.get_account_info(cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }

    pub async fn list_account_playlists(
        &self,
        platform_id: &str,
        cookie: Option<&str>,
    ) -> Result<Vec<MusicSheet>, WhaleError> {
        match canonical_platform_id(platform_id) {
            PLATFORM_WY => self.wy.list_account_playlists(cookie).await,
            PLATFORM_TX => self.tx.list_account_playlists(cookie).await,
            PLATFORM_KG => self.kg.list_account_playlists(cookie).await,
            other => Err(WhaleError::PluginError(format!("未知内置平台: {other}"))),
        }
    }
}

/// Extracts a named cookie value from an HTTP `Cookie` header string.
pub(crate) fn cookie_value(cookie: Option<&str>, key: &str) -> Option<String> {
    let raw = cookie?.trim();
    if raw.is_empty() {
        return None;
    }
    for pair in raw.split(';') {
        let trimmed = pair.trim();
        if let Some((k, v)) = trimmed.split_once('=') {
            if k.trim().eq_ignore_ascii_case(key) {
                let val = v.trim();
                if !val.is_empty() {
                    return Some(val.to_string());
                }
            }
        }
    }
    None
}

/// Formats seconds as `MM:SS` for LX `musicInfo.interval`.
pub(crate) fn format_interval(seconds: Option<f64>) -> Option<String> {
    let sec = seconds?.round().max(0.0) as u64;
    if sec == 0 {
        return None;
    }
    Some(format!("{:02}:{:02}", sec / 60, sec % 60))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn qq_web_login_verifies_the_current_session_before_replacing_an_account() {
        use crate::{EngineConfig, WhaleEngine};
        use serde_json::json;
        use std::collections::HashMap;
        use wiremock::{matchers::path, Mock, MockServer, ResponseTemplate};

        // 用临时库贯通弹窗调用的校验、写入和下次刷新。所有资料请求只能发往本机。
        let server = MockServer::start().await;
        let mut platforms = PlatformRegistry::with_endpoints(
            reqwest::Client::new(), server.uri(), server.uri(), server.uri(),
        );
        platforms.tx = platforms.tx.with_fallback_base(server.uri());
        let directory = tempfile::tempdir().unwrap();
        let mut config = EngineConfig::with_data_dir(directory.path());
        config.register_builtin_lx_sources = false;
        let engine = WhaleEngine::with_platforms(config, platforms).unwrap();
        let previous = "uin=54321; qm_keyst=old";
        let candidate = "uin=o0012345; qm_keyst=fixture";
        engine.set_plugin_user_vars("tx", HashMap::from([("cookie".into(), previous.into())])).unwrap();
        let stored = || {
            let tx = engine.list_plugins().unwrap().into_iter().find(|p| p.id == "tx").unwrap();
            tx.user_vars_values["cookie"].clone()
        };
        let endpoint = "/rsc/fcgi-bin/fcg_get_profile_homepage.fcg";
        let profile = json!({"code":0, "data":{"creator":{"nick":"测试账号","uin":12345}}});
        for response in [
            ResponseTemplate::new(503).set_body_json(&profile),
            ResponseTemplate::new(200).set_body_json(json!({"code":1000,"data":{}})),
            ResponseTemplate::new(200).set_body_json(json!({
                "code":0,"data":{"creator":{"nick":"其他账号","uin":54321}}
            })),
        ] {
            server.reset().await;
            Mock::given(path(endpoint)).respond_with(response).mount(&server).await;
            let result = engine.verify_and_save_platform_cookie("tx", candidate, false).await.unwrap();
            assert!(!result.verified);
            assert_eq!(stored(), previous);
        }

        server.reset().await;
        Mock::given(path(endpoint))
            .respond_with(ResponseTemplate::new(200).set_body_json(profile))
            .mount(&server).await;
        let result = engine.verify_and_save_platform_cookie("tx", candidate, false).await.unwrap();
        assert!(result.verified && result.account.logged_in);
        assert_eq!(stored(), candidate);
        let refreshed = engine.get_platform_account_info("tx").await.unwrap();
        assert_eq!(refreshed.user_id.as_deref(), Some("12345"));
        let requests = server.received_requests().await.unwrap();
        assert_eq!(requests.len(), 2);
        for request in requests {
            // 个人中心以 userid=0 指代当前登录人，loginUin 才是具体账号。
            let query = request.url.query_pairs().collect::<HashMap<_, _>>();
            assert_eq!(query["userid"], "0");
            assert_eq!(query["loginUin"], "12345");
            assert_eq!(query["ct"], "24");
            assert_eq!(request.headers["cookie"], candidate);
        }
    }

    #[test]
    fn test_clean_cdn_url_rules() {
        assert_eq!(
            clean_cdn_url("wy", "http://m7c.music.126.net/a/b.mp3?vuutv=12345"),
            "https://m7.music.126.net/a/b.mp3"
        );
        assert_eq!(
            clean_cdn_url("wy", "http://m8c.music.126.net/a/b.mp3?auth=1"),
            "https://m8.music.126.net/a/b.mp3?auth=1"
        );
        assert_eq!(
            clean_cdn_url("tx", "http://ws.stream.qqmusic.qq.com/M500001.mp3?vkey=abc"),
            "https://dl.stream.qqmusic.qq.com/M500001.mp3?vkey=abc"
        );
        assert_eq!(
            clean_cdn_url("wy", "http://127.0.0.1:8080/a.mp3"),
            "http://127.0.0.1:8080/a.mp3"
        );
    }
}
