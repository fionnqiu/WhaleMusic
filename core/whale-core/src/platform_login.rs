use std::collections::HashMap;

use crate::models::PlatformLoginConfig;
use crate::platforms::canonical_platform_id;

/// Returns the shared web-login configuration (entry URLs, cookie capture domains,
/// auto-dialog script, and UI hints) for a built-in music platform or fallback plugin.
pub fn login_config_for(
    plugin_id: &str,
    plugin_name: Option<&str>,
    fallback_src_url: Option<&str>,
) -> PlatformLoginConfig {
    let pid = canonical_platform_id(plugin_id);
    match pid {
        "wy" => PlatformLoginConfig {
            platform_id: "wy".to_string(),
            display_name: plugin_name.unwrap_or("网易云音乐").to_string(),
            mobile_url: "https://y.music.163.com/m/login".to_string(),
            desktop_url: "https://music.163.com/#/login".to_string(),
            default_desktop: true,
            auto_click_login: true,
            auto_click_script: auto_click_script_for("wy"),
            cookie_urls: vec![
                "https://music.163.com".to_string(),
                "https://y.music.163.com".to_string(),
                "https://interface.music.163.com".to_string(),
            ],
            cookie_domains: vec!["163.com".to_string()],
            cookie_tutorial_host: "music.163.com".to_string(),
            required_keys_hint: "MUSIC_U".to_string(),
            tip: "默认已开启网页版登录，完成扫码或手机号登录后将自动抓取 MUSIC_U 并回填".to_string(),
        },
        "tx" => PlatformLoginConfig {
            platform_id: "tx".to_string(),
            display_name: plugin_name.unwrap_or("QQ 音乐").to_string(),
            // 移动版采用 QQ 音乐现行 QQ 互联 OAuth2 通道（appid=100497308 -> wx_redirect.html），
            // 避免旧版 ptlogin2?appid=1006102 出现“应用版本过低”“未获得QQ登录权限”与扫码无反应问题
            mobile_url: "https://graph.qq.com/connect/?appid=100497308&redirect_uri=https%253A%252F%252Fy.qq.com%252Fportal%252Fwx_redirect.html%253Flogin_type%253D1%2526surl%253Dhttps%25253A%25252F%25252Fy.qq.com%25252Fn%25252Fryqq%25252Fprofile&scope=get_user_info%2Cget_app_friends&response_type=code&state=state&redirect_type=self&color_theme=light".to_string(),
            desktop_url: "https://y.qq.com/n/ryqq/profile".to_string(),
            default_desktop: true,
            auto_click_login: true,
            auto_click_script: auto_click_script_for("tx"),
            cookie_urls: vec![
                "https://y.qq.com".to_string(),
                "https://u.y.qq.com".to_string(),
                "https://c.y.qq.com".to_string(),
                "https://graph.qq.com".to_string(),
                "https://ptlogin2.qq.com".to_string(),
            ],
            cookie_domains: vec!["qq.com".to_string()],
            cookie_tutorial_host: "y.qq.com".to_string(),
            required_keys_hint: "qm_keyst 或 qqmusic_key，以及对应的 QQ 或微信账号标识".to_string(),
            tip: "默认已开启网页版登录，支持 QQ / 微信扫码或 QQ 账号登录并自动抓取 Cookie".to_string(),
        },
        "kg" => PlatformLoginConfig {
            platform_id: "kg".to_string(),
            display_name: plugin_name.unwrap_or("酷狗音乐").to_string(),
            mobile_url: "https://m.kugou.com/".to_string(),
            desktop_url: "https://www.kugou.com/".to_string(),
            default_desktop: true,
            auto_click_login: true,
            auto_click_script: auto_click_script_for("kg"),
            cookie_urls: vec![
                "https://www.kugou.com".to_string(),
                "https://m.kugou.com".to_string(),
                "https://wwwapi.kugou.com".to_string(),
            ],
            cookie_domains: vec!["kugou.com".to_string()],
            cookie_tutorial_host: "www.kugou.com".to_string(),
            required_keys_hint: "userid 与 t（或 token）".to_string(),
            tip: "已为您拉起酷狗登录弹窗，完成扫码或账号登录后将自动回填".to_string(),
        },
        _ => {
            let fallback = fallback_src_url
                .map(str::trim)
                .filter(|u| !u.is_empty())
                .unwrap_or("https://music.163.com")
                .to_string();
            let cookie_urls = if fallback_src_url.is_some() {
                vec![fallback.clone()]
            } else {
                Vec::new()
            };
            PlatformLoginConfig {
                platform_id: pid.to_string(),
                display_name: plugin_name.unwrap_or("音乐平台").to_string(),
                mobile_url: fallback.clone(),
                desktop_url: fallback,
                default_desktop: true,
                auto_click_login: false,
                auto_click_script: String::new(),
                cookie_urls,
                cookie_domains: Vec::new(),
                cookie_tutorial_host: "music.163.com".to_string(),
                required_keys_hint: "完整登录 Cookie".to_string(),
                tip: "在下方完成登录后点击「提取 Cookie」即可自动回填".to_string(),
            }
        }
    }
}

/// Parses a `Cookie` header string and evaluates whether it carries the mandatory
/// credential keys for the target platform.
pub fn is_cookie_authenticated(plugin_id: &str, cookie_header: &str) -> bool {
    let platform = canonical_platform_id(plugin_id);
    // 网页分批写入会话，自动提交和远端校验须使用同一套账号识别规则。
    if platform == "tx" {
        return crate::platforms::qq::QqPlatform::login_uin(cookie_header).is_some();
    }
    let mut map: HashMap<String, String> = HashMap::new();
    for piece in cookie_header.split(';') {
        let trimmed = piece.trim();
        if let Some(eq_idx) = trimmed.find('=') {
            let name = trimmed[..eq_idx].trim();
            let val = trimmed[eq_idx + 1..].trim();
            if !name.is_empty() && !val.is_empty() {
                map.insert(name.to_string(), val.to_string());
            }
        }
    }

    let val = |k: &str| map.get(k).map(|s| s.trim()).unwrap_or("");
    match platform {
        "wy" => !val("MUSIC_U").is_empty(),
        "kg" => {
            let uid = val("userid");
            let kugoo_id = val("KugooID");
            let has_uid = (!uid.is_empty() && uid != "0") || (!kugoo_id.is_empty() && kugoo_id != "0");
            has_uid && (val("t").len() >= 16 || !val("token").is_empty())
        }
        _ => !map.is_empty(),
    }
}

fn auto_click_script_for(platform_id: &str) -> String {
    match platform_id {
        "wy" => r#"(function(){
  if(document.querySelector('div.m-layer.z-show')||document.querySelector('canvas')) return;
  var tries=0;
  function fire(){
    if(document.querySelector('div.m-layer.z-show')) return;
    var el=document.querySelector('[data-action="login"]')||document.querySelector('a.link.s-fc3')||Array.from(document.querySelectorAll('a,button')).find(function(n){return (n.textContent||'').trim()==='登录'&&n.offsetParent!==null;});
    if(el&&el.offsetParent!==null){el.click();return;}
    if(++tries<5){setTimeout(fire,350);}
  }
  setTimeout(fire,300);
})();"#
            .to_string(),
        "tx" => r#"(function(){
  var host=(location.hostname||'').toLowerCase();
  if(host.indexOf('graph.qq.com')>=0||host.indexOf('ptlogin2.qq.com')>=0) return;
  var tries=0;
  function fire(){
    var btn=document.querySelector('.top_login__link')||Array.from(document.querySelectorAll('a,button,span')).find(function(n){return (n.textContent||'').trim()==='登录'&&n.offsetParent!==null;});
    if(btn&&btn.offsetParent!==null){btn.click();return;}
    if(++tries<5){setTimeout(fire,350);}
  }
  setTimeout(fire,350);
})();"#
            .to_string(),
        "kg" => r#"(function(){
  var tries=0;
  function fire(){
    var el=document.querySelector('._login')||document.querySelector('.login_btn')||document.querySelector('[class*="login"]');
    if(el&&el.offsetParent!==null){el.click();return;}
    if(++tries<5){setTimeout(fire,350);}
  }
  setTimeout(fire,300);
})();"#
            .to_string(),
        _ => String::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn qq_login_config_uses_modern_oauth_for_mobile_and_profile_for_desktop() {
        let cfg = login_config_for("tx", None, None);
        assert!(cfg.default_desktop);
        assert!(cfg.mobile_url.contains("graph.qq.com/connect/"));
        assert!(cfg.mobile_url.contains("100497308"));
        assert_eq!(cfg.desktop_url, "https://y.qq.com/n/ryqq/profile");
        assert!(cfg.cookie_domains.iter().any(|d| d == "qq.com"));
    }

    #[test]
    fn cookie_auth_predicate_matches_all_builtin_platforms() {
        assert!(is_cookie_authenticated("wy", "os=pc; MUSIC_U=abc123"));
        assert!(!is_cookie_authenticated("wy", "os=pc"));
        assert!(is_cookie_authenticated("tx", "uin=o12345; qm_keyst=xyz"));
        assert!(is_cookie_authenticated("tx", "qqmusic_uin=12345; qqmusic_key=xyz"));
        assert!(!is_cookie_authenticated("tx", "uin=o12345"));
        assert!(is_cookie_authenticated("kg", "userid=123; t=0123456789abcdef"));
        assert!(!is_cookie_authenticated("kg", "userid=0; t=0123456789abcdef"));
    }

    #[test]
    fn qq_waits_for_both_the_music_session_and_an_account() {
        // 扫码回跳期间账号和会话可能分两次写入。中间状态不能触发自动提交。
        for partial in [
            "qqmusic_key=test",
            "uin=o0000; qm_keyst=test",
            "uin=123invalid; qm_keyst=test",
            "uin=12345; qm_keyst= ",
        ] {
            assert!(!is_cookie_authenticated("tx", partial));
        }
        for complete in [
            "uin=o0012345; qm_keyst=test",
            "login_type=2; uin=0; wxuin=12345; qqmusic_key=test",
            "p_uin=o12345; qm_keyst=test",
        ] {
            assert!(is_cookie_authenticated("builtin_qq", complete));
        }
    }
}
