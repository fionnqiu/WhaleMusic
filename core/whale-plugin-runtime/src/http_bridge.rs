use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use reqwest::{header::HeaderMap, header::HeaderName, header::HeaderValue, Method};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::str::FromStr;
use std::time::Duration;

use crate::RuntimeError;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HttpBridgeRequest {
    pub method: String,
    pub url: String,
    #[serde(default)]
    pub headers: HashMap<String, String>,
    #[serde(default)]
    pub body: Option<String>,
    #[serde(default)]
    pub body_base64: Option<String>,
    #[serde(default)]
    pub timeout_ms: Option<u64>,
    #[serde(default)]
    pub response_type: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HttpBridgeResponse {
    pub status: u16,
    pub status_text: String,
    pub final_url: String,
    pub headers: HashMap<String, String>,
    pub body_text: Option<String>,
    pub body_base64: Option<String>,
}

/// Shared rustls-backed HTTP bridge used by QuickJS's `axios` shim.
#[derive(Clone)]
pub struct HttpBridge {
    client: reqwest::Client,
}

impl HttpBridge {
    pub fn new() -> Result<Self, RuntimeError> {
        let client = reqwest::Client::builder()
            .cookie_store(true)
            .redirect(reqwest::redirect::Policy::limited(10))
            .connect_timeout(Duration::from_secs(10))
            .user_agent("WhaleMusic/0.1 (MusicFreeCompatible)")
            .build()
            .map_err(|e| RuntimeError::Http(format!("failed to create reqwest client: {e}")))?;
        Ok(Self { client })
    }

    pub fn client(&self) -> &reqwest::Client {
        &self.client
    }

    pub async fn execute(&self, req: HttpBridgeRequest) -> Result<HttpBridgeResponse, RuntimeError> {
        let method = Method::from_str(&req.method.to_uppercase())
            .map_err(|e| RuntimeError::Http(format!("invalid HTTP method {}: {e}", req.method)))?;

        let mut header_map = HeaderMap::new();
        for (k, v) in &req.headers {
            if let (Ok(name), Ok(val)) = (HeaderName::from_str(k), HeaderValue::from_str(v)) {
                header_map.insert(name, val);
            }
        }

        let timeout = Duration::from_millis(req.timeout_ms.unwrap_or(15_000).clamp(100, 60_000));
        let mut builder = self
            .client
            .request(method, &req.url)
            .headers(header_map)
            .timeout(timeout);

        if let Some(b64) = req.body_base64 {
            let bytes = B64
                .decode(b64)
                .map_err(|e| RuntimeError::Http(format!("invalid body_base64: {e}")))?;
            builder = builder.body(bytes);
        } else if let Some(body_text) = req.body {
            builder = builder.body(body_text);
        }

        let resp = builder
            .send()
            .await
            .map_err(|e| RuntimeError::Http(format!("HTTP request failed: {e}")))?;

        let status = resp.status().as_u16();
        let status_text = resp
            .status()
            .canonical_reason()
            .unwrap_or("")
            .to_string();
        let final_url = resp.url().to_string();

        let mut resp_headers = HashMap::new();
        for (k, v) in resp.headers() {
            if let Ok(val_str) = v.to_str() {
                resp_headers.insert(k.as_str().to_lowercase(), val_str.to_string());
            }
        }

        let bytes = resp
            .bytes()
            .await
            .map_err(|e| RuntimeError::Http(format!("failed reading response body: {e}")))?;

        let is_binary = req
            .response_type
            .as_deref()
            .map(|t| t.eq_ignore_ascii_case("arraybuffer"))
            .unwrap_or(false);

        let (body_text, body_base64) = if is_binary {
            (None, Some(B64.encode(&bytes)))
        } else {
            (Some(String::from_utf8_lossy(&bytes).into_owned()), None)
        };

        Ok(HttpBridgeResponse {
            status,
            status_text,
            final_url,
            headers: resp_headers,
            body_text,
            body_base64,
        })
    }
}
