use crate::error::WhaleError;
use crate::logging::RedactingLogBuffer;
use crate::models::{BackupSummary, LanSyncHostInfo, LanSyncResult, SyncSnapshot};
use crate::storage::{Database, MergeReport};
use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use argon2::Argon2;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::StatusCode;
use axum::routing::post;
use axum::{Json, Router};
use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use chrono::Utc;
use hkdf::Hkdf;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use std::io::{Read, Write};
use std::net::{IpAddr, SocketAddr, UdpSocket};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::sync::oneshot;
use url::Url;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

const LAN_SYNC_TTL_MS: i64 = 5 * 60 * 1000;
const HKDF_INFO: &[u8] = b"whalemusic-lan-sync-v1";

#[derive(Debug, Serialize, Deserialize)]
struct EncryptedEnvelope {
    nonce_b64: String,
    ciphertext_b64: String,
}

#[derive(Debug, Serialize, Deserialize)]
struct BackupManifest {
    schema_version: u32,
    created_at_ms: i64,
    encrypted: bool,
    salt_b64: Option<String>,
    nonce_b64: Option<String>,
}

struct ActiveLanHost {
    info: LanSyncHostInfo,
    shutdown_tx: Option<oneshot::Sender<()>>,
    progress: Arc<Mutex<LanProgress>>,
}

/// 只在合并事务提交后递增，主机轮询时无需反复读取整份曲库。
#[derive(Clone, Default)]
pub struct LanProgress {
    pub revision: u64,
    pub latest: Option<MergeReport>,
}

#[derive(Clone)]
struct LanServerState {
    db: Database,
    progress: Arc<Mutex<LanProgress>>,
    session_token: String,
    pairing_pin: String,
    expires_at_ms: i64,
}

/// Manages temporary encrypted LAN P2P sync hosting/pairing and `.whalebkp`
/// offline backup packages (zero cloud dependencies).
#[derive(Clone)]
pub struct SyncManager {
    db: Database,
    /// 专用无代理直连 HTTP 客户端：局域网 P2P 同步严禁走系统/Clash HTTP 代理，防止请求被代理转发或拒绝。
    lan_client: reqwest::Client,
    logs: RedactingLogBuffer,
    active_host: Arc<Mutex<Option<ActiveLanHost>>>,
}

impl SyncManager {
    pub fn new(db: Database, http_client: reqwest::Client, logs: RedactingLogBuffer) -> Self {
        let lan_client = reqwest::Client::builder()
            .no_proxy()
            .connect_timeout(Duration::from_secs(6))
            .build()
            .unwrap_or(http_client);
        Self {
            db,
            lan_client,
            logs,
            active_host: Arc::new(Mutex::new(None)),
        }
    }

    pub async fn start_lan_sync_host(&self) -> Result<LanSyncHostInfo, WhaleError> {
        self.stop_lan_sync_host().await?;

        let mut token_bytes = [0u8; 16];
        rand::thread_rng().fill_bytes(&mut token_bytes);
        let session_token = hex::encode(token_bytes);
        let pin_num = (rand::thread_rng().next_u32() % 900_000) + 100_000;
        let pairing_pin = format!("{pin_num:06}");
        let expires_at_ms = Utc::now().timestamp_millis() + LAN_SYNC_TTL_MS;

        self.logs
            .register_secrets([session_token.clone(), pairing_pin.clone()]);

        let listener = tokio::net::TcpListener::bind("0.0.0.0:0")
            .await
            .map_err(|e| WhaleError::SyncError(format!("failed binding LAN sync port: {e}")))?;
        let local_addr: SocketAddr = listener
            .local_addr()
            .map_err(|e| WhaleError::SyncError(e.to_string()))?;
        let port = local_addr.port();
        let host_ip = detect_lan_ipv4().unwrap_or_else(|| "127.0.0.1".to_string());

        let progress = Arc::new(Mutex::new(LanProgress::default()));
        let state = LanServerState {
            db: self.db.clone(),
            progress: progress.clone(),
            session_token: session_token.clone(),
            pairing_pin: pairing_pin.clone(),
            expires_at_ms,
        };

        let app = Router::new()
            .route("/whale-sync/v1/exchange", post(handle_lan_exchange))
            // 解除 Axum 默认 2MB 请求体限制，避免歌单/收藏较多的设备同步时触发 HTTP 413 异常
            .layer(DefaultBodyLimit::max(64 * 1024 * 1024))
            .with_state(state);

        let (shutdown_tx, mut shutdown_rx) = oneshot::channel::<()>();
        let active_ref = self.active_host.clone();
        let serving_token = session_token.clone();

        tokio::spawn(async move {
            let server = axum::serve(listener, app).with_graceful_shutdown(async move {
                tokio::select! {
                    _ = &mut shutdown_rx => {},
                    _ = tokio::time::sleep(Duration::from_millis(LAN_SYNC_TTL_MS as u64)) => {},
                }
            });
            let _ = server.await;
            if let Ok(mut guard) = active_ref.lock() {
                // 旧服务优雅退出时，新会话可能已开启。
                if guard.as_ref().is_some_and(|host| host.info.session_token == serving_token) {
                    *guard = None;
                }
            }
        });

        let qr_payload = format!(
            "whalemusic://sync?ip={host_ip}&port={port}&token={session_token}&pin={pairing_pin}&exp={expires_at_ms}"
        );
        let info = LanSyncHostInfo {
            host_ip,
            port,
            session_token,
            pairing_pin,
            qr_payload,
            expires_at_ms,
        };

        if let Ok(mut guard) = self.active_host.lock() {
            *guard = Some(ActiveLanHost {
                info: info.clone(),
                progress,
                shutdown_tx: Some(shutdown_tx),
            });
        }

        Ok(info)
    }

    /// 到期后即使仍有连接正在关闭，也应允许界面重新配对。
    pub fn lan_host_progress(&self) -> Option<LanProgress> {
        let guard = self.active_host.lock().ok()?;
        let host = guard.as_ref()?;
        if Utc::now().timestamp_millis() >= host.info.expires_at_ms {
            return None;
        }
        let progress = host.progress.lock().ok()?.clone();
        Some(progress)
    }

    pub async fn stop_lan_sync_host(&self) -> Result<(), WhaleError> {
        let tx = if let Ok(mut guard) = self.active_host.lock() {
            guard.take().and_then(|h| h.shutdown_tx)
        } else {
            None
        };
        if let Some(tx) = tx {
            let _ = tx.send(());
        }
        Ok(())
    }

    /// Connects to a peer LAN sync host using either `whalemusic://sync?...` QR
    /// URI or JSON `LanSyncHostInfo`, encrypts local metadata snapshot, performs
    /// one-handshake bidirectional merge, and atomically applies merged result.
    pub async fn sync_with_lan_peer(&self, pairing_payload: &str) -> Result<LanSyncResult, WhaleError> {
        let counts = self.sync_with_lan_peer_report(pairing_payload).await?.counts;
        Ok(LanSyncResult {
            merged_plugins: counts.plugins,
            merged_subscriptions: counts.subscriptions,
            merged_playlists: counts.playlists,
            merged_favorites: counts.favorites,
            merged_settings: counts.settings,
        })
    }

    /// 保留旧端结果结构，新增明细用于展示本机缺失的文件。
    pub async fn sync_with_lan_peer_report(&self, pairing_payload: &str) -> Result<MergeReport, WhaleError> {
        let cleaned_payload = pairing_payload.trim().replace("&amp;", "&");
        if cleaned_payload.len() == 6 && cleaned_payload.bytes().all(|b| b.is_ascii_digit()) {
            return Err(WhaleError::SyncError("请在对端复制完整配对信息并粘贴到此处".into()));
        }
        let peer = parse_pairing_payload(&cleaned_payload)?;
        if Utc::now().timestamp_millis() >= peer.expires_at_ms {
            return Err(WhaleError::SyncError("局域网配对会话已过期，请在对端重新开启同步服务".to_string()));
        }

        let key = derive_session_key(&peer.session_token, &peer.pairing_pin);
        let local_snapshot = self.db.export_sync_snapshot()?;
        let payload_bytes = serde_json::to_vec(&local_snapshot)
            .map_err(|e| WhaleError::SyncError(e.to_string()))?;
        let env = encrypt_aes_gcm(&key, &payload_bytes)?;

        let url = format!("http://{}:{}/whale-sync/v1/exchange", peer.host_ip, peer.port);
        let resp = self
            .lan_client
            .post(&url)
            .json(&env)
            .timeout(Duration::from_secs(45))
            .send()
            .await
            .map_err(|e| {
                WhaleError::SyncError(format!(
                    "连接对端({}:{})失败：{e}。请确认两台设备处于同一 Wi-Fi 并允许本地网络访问",
                    peer.host_ip, peer.port
                ))
            })?;

        if resp.status() == StatusCode::UNAUTHORIZED {
            return Err(WhaleError::SyncError(
                "局域网配对校验失败（配对码无效或已过期）".to_string(),
            ));
        }
        if !resp.status().is_success() {
            return Err(WhaleError::SyncError(format!(
                "对端同步服务返回 HTTP {}",
                resp.status().as_u16()
            )));
        }

        let resp_env: EncryptedEnvelope = resp
            .json()
            .await
            .map_err(|e| WhaleError::SyncError(format!("invalid peer response: {e}")))?;
        let decrypted = decrypt_aes_gcm(&key, &resp_env)?;
        let merged_remote: SyncSnapshot = serde_json::from_slice(&decrypted)
            .map_err(|e| WhaleError::SyncError(format!("corrupt peer snapshot: {e}")))?;
        self.db.merge_sync_report(&merged_remote)
    }

    pub fn export_backup(
        &self,
        path: &str,
        passphrase: Option<&str>,
    ) -> Result<BackupSummary, WhaleError> {
        let out_path = Path::new(path);
        if let Some(parent) = out_path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| WhaleError::StorageError(e.to_string()))?;
            }
        }

        let mut snapshot = self.db.export_sync_snapshot()?;
        // Offline backup default scope: local self-created playlists + favorites only
        // (exclude cloud synced playlists, plugins, subscriptions, and settings).
        snapshot.plugins.clear();
        snapshot.subscriptions.clear();
        snapshot.settings.clear();
        snapshot.playlists.retain(|p| {
            p.deleted_at.is_none() && !p.source_url.as_deref().unwrap_or("").starts_with("cloud:")
        });
        let kept_playlist_ids: std::collections::HashSet<String> =
            snapshot.playlists.iter().map(|p| p.id.clone()).collect();
        snapshot
            .playlist_tracks
            .retain(|pt| pt.deleted_at.is_none() && kept_playlist_ids.contains(&pt.playlist_id));
        snapshot.favorites.retain(|f| f.deleted_at.is_none());
        let mut kept_track_uids: std::collections::HashSet<String> = snapshot
            .playlist_tracks
            .iter()
            .map(|pt| pt.track_uid.clone())
            .collect();
        for fav in &snapshot.favorites {
            kept_track_uids.insert(fav.track_uid.clone());
        }
        snapshot
            .tracks
            .retain(|t| kept_track_uids.contains(&t.uid));

        let snapshot_bytes =
            serde_json::to_vec_pretty(&snapshot).map_err(|e| WhaleError::SyncError(e.to_string()))?;

        let file = std::fs::File::create(out_path)
            .map_err(|e| WhaleError::StorageError(format!("cannot create backup file: {e}")))?;
        let mut zip = ZipWriter::new(file);
        let options = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);

        let clean_pass = passphrase.map(str::trim).filter(|s| !s.is_empty());
        let (manifest, entry_name, entry_bytes) = if let Some(pass) = clean_pass {
            let mut salt = [0u8; 16];
            rand::thread_rng().fill_bytes(&mut salt);
            let key = derive_argon2_key(pass, &salt)?;
            let env = encrypt_aes_gcm(&key, &snapshot_bytes)?;
            let manifest = BackupManifest {
                schema_version: 1,
                created_at_ms: Utc::now().timestamp_millis(),
                encrypted: true,
                salt_b64: Some(B64.encode(salt)),
                nonce_b64: Some(env.nonce_b64),
            };
            let cipher_bytes = B64
                .decode(&env.ciphertext_b64)
                .map_err(|e| WhaleError::SyncError(e.to_string()))?;
            (manifest, "snapshot.enc", cipher_bytes)
        } else {
            let manifest = BackupManifest {
                schema_version: 1,
                created_at_ms: Utc::now().timestamp_millis(),
                encrypted: false,
                salt_b64: None,
                nonce_b64: None,
            };
            (manifest, "snapshot.json", snapshot_bytes)
        };

        let manifest_bytes =
            serde_json::to_vec_pretty(&manifest).map_err(|e| WhaleError::SyncError(e.to_string()))?;

        zip.start_file("manifest.json", options)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        zip.write_all(&manifest_bytes)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;

        zip.start_file(entry_name, options)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;
        zip.write_all(&entry_bytes)
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;

        zip.finish()
            .map_err(|e| WhaleError::StorageError(e.to_string()))?;

        Ok(BackupSummary {
            path: path.to_string(),
            encrypted: clean_pass.is_some(),
            plugins_count: snapshot.plugins.len(),
            subscriptions_count: snapshot.subscriptions.len(),
            playlists_count: snapshot.playlists.len(),
            favorites_count: snapshot.favorites.len(),
        })
    }

    pub fn import_backup(
        &self,
        path: &str,
        passphrase: Option<&str>,
    ) -> Result<BackupSummary, WhaleError> {
        Ok(self.import_backup_report(path, passphrase)?.0)
    }

    /// 摘要与跳过数来自同一事务，避免导入前后另查数据库造成计数偏差。
    pub fn import_backup_report(
        &self,
        path: &str,
        passphrase: Option<&str>,
    ) -> Result<(BackupSummary, MergeReport), WhaleError> {
        let file = std::fs::File::open(path)
            .map_err(|e| WhaleError::StorageError(format!("cannot open backup file: {e}")))?;
        let mut archive = ZipArchive::new(file)
            .map_err(|e| WhaleError::SyncError(format!("invalid .whalebkp zip archive: {e}")))?;

        let manifest: BackupManifest = {
            let mut mf = archive
                .by_name("manifest.json")
                .map_err(|e| WhaleError::SyncError(format!("missing manifest.json: {e}")))?;
            let mut buf = Vec::new();
            mf.read_to_end(&mut buf)
                .map_err(|e| WhaleError::SyncError(e.to_string()))?;
            serde_json::from_slice(&buf)
                .map_err(|e| WhaleError::SyncError(format!("invalid manifest.json: {e}")))?
        };

        let snapshot_bytes = if manifest.encrypted {
            let pass = passphrase
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or_else(|| {
                    WhaleError::SyncError("backup is encrypted; passphrase required".to_string())
                })?;
            let salt_b64 = manifest
                .salt_b64
                .as_deref()
                .ok_or_else(|| WhaleError::SyncError("missing salt in manifest".to_string()))?;
            let nonce_b64 = manifest
                .nonce_b64
                .as_deref()
                .ok_or_else(|| WhaleError::SyncError("missing nonce in manifest".to_string()))?;
            let salt = B64
                .decode(salt_b64)
                .map_err(|e| WhaleError::SyncError(format!("invalid salt: {e}")))?;

            let mut enc_file = archive
                .by_name("snapshot.enc")
                .map_err(|e| WhaleError::SyncError(format!("missing snapshot.enc: {e}")))?;
            let mut cipher = Vec::new();
            enc_file
                .read_to_end(&mut cipher)
                .map_err(|e| WhaleError::SyncError(e.to_string()))?;

            let key = derive_argon2_key(pass, &salt)?;
            decrypt_aes_gcm(
                &key,
                &EncryptedEnvelope {
                    nonce_b64: nonce_b64.to_string(),
                    ciphertext_b64: B64.encode(cipher),
                },
            )?
        } else {
            let mut plain_file = archive
                .by_name("snapshot.json")
                .map_err(|e| WhaleError::SyncError(format!("missing snapshot.json: {e}")))?;
            let mut buf = Vec::new();
            plain_file
                .read_to_end(&mut buf)
                .map_err(|e| WhaleError::SyncError(e.to_string()))?;
            buf
        };

        let snapshot: SyncSnapshot = serde_json::from_slice(&snapshot_bytes)
            .map_err(|e| WhaleError::SyncError(format!("invalid snapshot JSON: {e}")))?;
        let report = self.db.merge_sync_report(&snapshot)?;

        let summary = BackupSummary {
            path: path.to_string(),
            encrypted: manifest.encrypted,
            plugins_count: report.counts.plugins,
            subscriptions_count: report.counts.subscriptions,
            playlists_count: report.counts.playlists,
            favorites_count: report.counts.favorites,
        };
        Ok((summary, report))
    }
}

#[cfg(test)]
mod lan_tests {
    use super::*;

    #[tokio::test]
    async fn expired_host_hides_pairing_before_shutdown_finishes() {
        let (events, _) = tokio::sync::broadcast::channel(4);
        let sync = SyncManager::new(
            Database::open_in_memory().unwrap(),
            reqwest::Client::new(),
            RedactingLogBuffer::new(events),
        );
        sync.start_lan_sync_host().await.unwrap();
        // 模拟已过期但服务器尚未清理的时间窗口。
        sync.active_host.lock().unwrap().as_mut().unwrap().info.expires_at_ms = 0;
        assert!(sync.lan_host_progress().is_none());
        sync.start_lan_sync_host().await.unwrap();
        assert_eq!(sync.lan_host_progress().unwrap().revision, 0);
        sync.stop_lan_sync_host().await.unwrap();
    }
}

async fn handle_lan_exchange(
    State(state): State<LanServerState>,
    Json(env): Json<EncryptedEnvelope>,
) -> Result<Json<EncryptedEnvelope>, (StatusCode, String)> {
    if Utc::now().timestamp_millis() >= state.expires_at_ms {
        return Err((StatusCode::UNAUTHORIZED, "session expired".to_string()));
    }
    let key = derive_session_key(&state.session_token, &state.pairing_pin);
    let plain = decrypt_aes_gcm(&key, &env)
        .map_err(|e| (StatusCode::UNAUTHORIZED, e.to_string()))?;
    let remote: SyncSnapshot = serde_json::from_slice(&plain)
        .map_err(|e| (StatusCode::BAD_REQUEST, format!("invalid snapshot: {e}")))?;

    let report = state
        .db
        .merge_sync_report(&remote)
        .map_err(|e| (StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    if let Ok(mut progress) = state.progress.lock() {
        progress.revision += 1;
        progress.latest = Some(report);
    }
    let merged = state
        .db
        .export_sync_snapshot()
        .map_err(|e| (StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    let merged_bytes = serde_json::to_vec(&merged)
        .map_err(|e| (StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    let resp_env = encrypt_aes_gcm(&key, &merged_bytes)
        .map_err(|e| (StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    Ok(Json(resp_env))
}

fn derive_session_key(session_token: &str, pairing_pin: &str) -> [u8; 32] {
    let hk = Hkdf::<Sha256>::new(Some(pairing_pin.as_bytes()), session_token.as_bytes());
    let mut okm = [0u8; 32];
    hk.expand(HKDF_INFO, &mut okm)
        .expect("32-byte HKDF expansion never fails");
    okm
}

fn derive_argon2_key(passphrase: &str, salt: &[u8]) -> Result<[u8; 32], WhaleError> {
    let mut out = [0u8; 32];
    Argon2::default()
        .hash_password_into(passphrase.as_bytes(), salt, &mut out)
        .map_err(|e| WhaleError::SyncError(format!("Argon2id key derivation failed: {e}")))?;
    Ok(out)
}

fn encrypt_aes_gcm(key: &[u8; 32], plaintext: &[u8]) -> Result<EncryptedEnvelope, WhaleError> {
    let cipher = Aes256Gcm::new_from_slice(key)
        .map_err(|e| WhaleError::SyncError(format!("AES key init failed: {e}")))?;
    let mut nonce_bytes = [0u8; 12];
    rand::thread_rng().fill_bytes(&mut nonce_bytes);
    let nonce = Nonce::from_slice(&nonce_bytes);
    let ct = cipher
        .encrypt(nonce, plaintext)
        .map_err(|e| WhaleError::SyncError(format!("AES encryption failed: {e}")))?;
    Ok(EncryptedEnvelope {
        nonce_b64: B64.encode(nonce_bytes),
        ciphertext_b64: B64.encode(ct),
    })
}

fn decrypt_aes_gcm(key: &[u8; 32], env: &EncryptedEnvelope) -> Result<Vec<u8>, WhaleError> {
    let nonce_bytes = B64
        .decode(&env.nonce_b64)
        .map_err(|e| WhaleError::SyncError(format!("invalid nonce base64: {e}")))?;
    if nonce_bytes.len() != 12 {
        return Err(WhaleError::SyncError("invalid AES-GCM nonce length".to_string()));
    }
    let ct = B64
        .decode(&env.ciphertext_b64)
        .map_err(|e| WhaleError::SyncError(format!("invalid ciphertext base64: {e}")))?;
    let cipher = Aes256Gcm::new_from_slice(key)
        .map_err(|e| WhaleError::SyncError(format!("AES key init failed: {e}")))?;
    cipher
        .decrypt(Nonce::from_slice(&nonce_bytes), ct.as_slice())
        .map_err(|_| WhaleError::SyncError("AES-GCM authentication failed (wrong PIN/passphrase)".to_string()))
}

fn parse_pairing_payload(payload: &str) -> Result<LanSyncHostInfo, WhaleError> {
    let trimmed = payload.trim();
    if trimmed.starts_with('{') {
        return serde_json::from_str(trimmed)
            .map_err(|e| WhaleError::SyncError(format!("invalid pairing JSON: {e}")));
    }
    let parsed = Url::parse(trimmed)
        .map_err(|e| WhaleError::SyncError(format!("invalid pairing URI: {e}")))?;
    if parsed.scheme() != "whalemusic" {
        return Err(WhaleError::SyncError("unsupported pairing URI scheme".to_string()));
    }
    let mut host_ip = None;
    let mut port = None;
    let mut token = None;
    let mut pin = None;
    let mut exp = None;
    for (k, v) in parsed.query_pairs() {
        match k.as_ref() {
            "ip" => host_ip = Some(v.into_owned()),
            "port" => port = v.parse::<u16>().ok(),
            "token" => token = Some(v.into_owned()),
            "pin" => pin = Some(v.into_owned()),
            "exp" => exp = v.parse::<i64>().ok(),
            _ => {}
        }
    }
    let host_ip = host_ip.ok_or_else(|| WhaleError::SyncError("missing ip in pairing URI".to_string()))?;
    let port = port.ok_or_else(|| WhaleError::SyncError("missing port in pairing URI".to_string()))?;
    let session_token = token.ok_or_else(|| WhaleError::SyncError("missing token in pairing URI".to_string()))?;
    let pairing_pin = pin.ok_or_else(|| WhaleError::SyncError("missing pin in pairing URI".to_string()))?;
    let expires_at_ms = exp.unwrap_or_else(|| Utc::now().timestamp_millis() + LAN_SYNC_TTL_MS);

    Ok(LanSyncHostInfo {
        host_ip: host_ip.clone(),
        port,
        session_token: session_token.clone(),
        pairing_pin: pairing_pin.clone(),
        qr_payload: trimmed.to_string(),
        expires_at_ms,
    })
}

/// 通过内核路由探测真实局域网 IPv4：优先试探常见私网网关网段（绕开系统代理/VPN 默认路由对 8.8.8.8 分配的 TUN 虚拟 IP 如 198.18.x.x），
/// 若均未命中再回退公网探测。
fn detect_lan_ipv4() -> Option<String> {
    let is_usable_lan_v4 = |ip: std::net::Ipv4Addr| -> bool {
        if ip.is_loopback() || ip.is_link_local() || ip.is_unspecified() || ip.is_multicast() {
            return false;
        }
        let oct = ip.octets();
        // 排除代理 TUN 常见的 Fake-IP 网段 (198.18.0.0/15)
        if oct[0] == 198 && (oct[1] == 18 || oct[1] == 19) {
            return false;
        }
        true
    };

    let mut fallback: Option<String> = None;
    for target in [
        "192.168.1.254:80",
        "192.168.0.254:80",
        "10.0.0.254:80",
        "172.16.0.254:80",
        "223.5.5.5:80",
        "8.8.8.8:80",
    ] {
        let Ok(sock) = UdpSocket::bind("0.0.0.0:0") else {
            continue;
        };
        if sock.connect(target).is_err() {
            continue;
        }
        if let Ok(local) = sock.local_addr() {
            if let IpAddr::V4(ip) = local.ip() {
                if !is_usable_lan_v4(ip) {
                    continue;
                }
                if ip.is_private() {
                    return Some(ip.to_string());
                }
                if fallback.is_none() {
                    fallback = Some(ip.to_string());
                }
            }
        }
    }
    fallback
}
