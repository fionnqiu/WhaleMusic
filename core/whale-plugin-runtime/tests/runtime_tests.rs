use whale_plugin_runtime::{PluginRuntime, RuntimeConfig, RuntimeError};

#[tokio::test]
async fn test_lx_runtime_crypto_zlib_and_music_url() {
    let runtime = PluginRuntime::new(RuntimeConfig::default(), None).unwrap();

    let script = r#"
/**
 * @name TestLXSource
 * @description Test LX runtime crypto and zlib
 * @version v1.2.3
 * @author WhaleTest
 * @homepage https://example.com/lx
 */
const { EVENT_NAMES, on, send, utils } = globalThis.lx;

const PUB_KEY = `-----BEGIN PUBLIC KEY-----
MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDQQVW0ECox3aJlAzupwQOncslV
C0RXec7b7khKSZtlQa0/NPYcG8siJBZ41AsefQBzmczUB7vaLCuhFIZtgN+ap5h1
x3qwaWg5VDQbxEwIEAapE3CoztFv7oQMZ9sa8kOQJ4aZLSsRWYzshMzX1/Ja3e+x
K8Lslvwa3BgbJC/rZwIDAQAB
-----END PUBLIC KEY-----`;

on(EVENT_NAMES.request, async ({ source, action, info }) => {
  if (action !== "musicUrl") throw new Error("unexpected action: " + action);

  // 1. MD5 & randomBytes
  const md5Hex = utils.crypto.md5("whale-lx");
  const randBuf = utils.crypto.randomBytes(16);
  if (!Buffer.isBuffer(randBuf) || randBuf.length !== 16) {
    throw new Error("randomBytes must return Buffer(16)");
  }

  // 2. AES-128-ECB
  const aesBuf = utils.crypto.aesEncrypt(
    utils.buffer.from("hello-lx", "utf8"),
    "aes-128-ecb",
    "1234567890123456"
  );
  if (!Buffer.isBuffer(aesBuf) || aesBuf.length === 0) {
    throw new Error("aesEncrypt failed");
  }

  // 3. RSA_NO_PADDING verified against OpenSSL test vector
  const rsaBuf = utils.crypto.rsaEncrypt(
    utils.buffer.from("WhaleMusic-LX-RSA-Test-12345678", "utf8"),
    PUB_KEY
  );
  const rsaHex = utils.buffer.bufToString(rsaBuf, "hex");
  const expectedRsaHex = "ba59ab1670e5eb8c646edc42f7c60198d8ce3d9af78bb57930a72d83781b789e81ec3988f5f9a2d50a0f17141d6f69fd438edb3d9a00a03e98613a206c544547f5b0ebfe2a478798c13c65d53673cb0fd360ba43b1957eab67102cc0e3b7c20669da2753214f4f3a868fe369cc8dfbef850408d5f6be06b3d8c33c6813a579f2";
  if (rsaHex !== expectedRsaHex) {
    throw new Error("rsaEncrypt mismatch: " + rsaHex);
  }

  // 4. zlib deflate -> inflate roundtrip
  const deflated = await utils.zlib.deflate(utils.buffer.from("whalemusic-zlib-roundtrip", "utf8"));
  const inflated = await utils.zlib.inflate(deflated);
  const roundtrip = utils.buffer.bufToString(inflated, "utf8");
  if (roundtrip !== "whalemusic-zlib-roundtrip") {
    throw new Error("zlib roundtrip mismatch: " + roundtrip);
  }

  return `https://cdn.example.com/${source}/${info.type}/${info.musicInfo.songmid}.mp3?m=${md5Hex}`;
});

send(EVENT_NAMES.inited, {
  openDevTools: false,
  sources: {
    wy: {
      name: "网易云音乐",
      type: "music",
      actions: ["musicUrl"],
      qualitys: ["128k", "320k", "flac"],
    },
    tx: {
      name: "QQ音乐",
      type: "music",
      actions: ["musicUrl"],
      qualitys: ["128k", "320k"],
    },
  },
});
"#;

    let meta = runtime.inspect_lx_source(script).await.unwrap();
    assert_eq!(meta.name, "TestLXSource");
    assert_eq!(meta.version, "1.2.3");
    assert_eq!(meta.author.as_deref(), Some("WhaleTest"));
    assert!(meta.sources.contains_key("wy"));
    assert!(meta.sources.contains_key("tx"));

    let url_val = runtime
        .invoke_lx_request(
            script,
            "wy",
            "musicUrl",
            serde_json::json!({
                "type": "flac",
                "musicInfo": { "songmid": "123456", "name": "Test" }
            }),
        )
        .await
        .unwrap();
    let url = url_val.as_str().unwrap();
    assert!(url.starts_with("https://cdn.example.com/wy/flac/123456.mp3?m="));
}

#[tokio::test]
async fn test_rejects_legacy_musicfree_commonjs_plugin() {
    let runtime = PluginRuntime::new(RuntimeConfig::default(), None).unwrap();
    let legacy_code = r#"
module.exports = {
  platform: "LegacyMF",
  async search() { return { isEnd: true, data: [] }; }
};
"#;
    let err = runtime.inspect_lx_source(legacy_code).await.unwrap_err();
    assert!(
        err.to_string().contains("LX Music") || err.to_string().contains("落雪"),
        "unexpected error: {err}"
    );
}

#[tokio::test]
async fn test_lx_sandbox_timeout_isolation() {
    let mut cfg = RuntimeConfig::default();
    cfg.timeout_ms = 150;
    let runtime = PluginRuntime::new(cfg, None).unwrap();

    let infinite_loop = r#"
const { EVENT_NAMES, on, send } = globalThis.lx;
while (true) {}
send(EVENT_NAMES.inited, { sources: {} });
"#;
    let err = runtime.inspect_lx_source(infinite_loop).await.unwrap_err();
    assert!(
        matches!(err, RuntimeError::Timeout(_)),
        "expected Timeout error, got: {err}"
    );
}
