/**
 * Pure LX Music Custom-Source Runtime Shim for QuickJS-NG (`rquickjs`).
 *
 * Why this bundle exists:
 * WhaleMusic's core runs strictly on the LX Music two-layer architecture
 * (built-in Rust platform metadata providers + user-imported LX custom-source
 * scripts). QuickJS provides raw ES2020+, so we pre-bundle pure-JS Buffer /
 * TextEncoder / URL / CryptoJS / BigInt-RSA polyfills and delegate network I/O
 * and zlib compression to the Rust host bridges.
 */
import { Buffer as BufferPolyfill } from "buffer";
import CryptoJS from "crypto-js";

// --- Base64 & UTF-8 TextEncoder/TextDecoder globals ---
if (typeof globalThis.Buffer === "undefined") {
  globalThis.Buffer = BufferPolyfill;
}

if (typeof globalThis.atob === "undefined") {
  globalThis.atob = function (input) {
    return BufferPolyfill.from(String(input), "base64").toString("binary");
  };
}

if (typeof globalThis.btoa === "undefined") {
  globalThis.btoa = function (input) {
    return BufferPolyfill.from(String(input), "binary").toString("base64");
  };
}

if (typeof globalThis.TextEncoder === "undefined") {
  globalThis.TextEncoder = class TextEncoder {
    encode(str = "") {
      return new Uint8Array(BufferPolyfill.from(String(str), "utf8"));
    }
  };
}

if (typeof globalThis.TextDecoder === "undefined") {
  globalThis.TextDecoder = class TextDecoder {
    constructor(encoding = "utf-8") {
      this.encoding = String(encoding).toLowerCase();
    }
    decode(bytes) {
      if (!bytes) return "";
      if (bytes instanceof ArrayBuffer) {
        return BufferPolyfill.from(new Uint8Array(bytes)).toString("utf8");
      }
      if (ArrayBuffer.isView(bytes)) {
        return BufferPolyfill.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("utf8");
      }
      return String(bytes);
    }
  };
}

// --- Lightweight URL & URLSearchParams polyfill (pure JS, no Node deps) ---
if (typeof globalThis.URLSearchParams === "undefined") {
  globalThis.URLSearchParams = class URLSearchParams {
    constructor(init = "") {
      this._entries = [];
      if (typeof init === "string") {
        const clean = init.startsWith("?") ? init.slice(1) : init;
        if (clean.length > 0) {
          for (const part of clean.split("&")) {
            const idx = part.indexOf("=");
            if (idx === -1) {
              this._entries.push([decodeURIComponent(part.replace(/\+/g, " ")), ""]);
            } else {
              this._entries.push([
                decodeURIComponent(part.slice(0, idx).replace(/\+/g, " ")),
                decodeURIComponent(part.slice(idx + 1).replace(/\+/g, " ")),
              ]);
            }
          }
        }
      } else if (Array.isArray(init)) {
        for (const [k, v] of init) this._entries.push([String(k), String(v)]);
      } else if (init && typeof init === "object") {
        for (const k of Object.keys(init)) this._entries.push([k, String(init[k])]);
      }
    }
    append(k, v) { this._entries.push([String(k), String(v)]); }
    set(k, v) {
      const key = String(k);
      this._entries = this._entries.filter(([ek]) => ek !== key);
      this._entries.push([key, String(v)]);
    }
    get(k) {
      const found = this._entries.find(([ek]) => ek === String(k));
      return found ? found[1] : null;
    }
    getAll(k) { return this._entries.filter(([ek]) => ek === String(k)).map(([, v]) => v); }
    has(k) { return this._entries.some(([ek]) => ek === String(k)); }
    delete(k) { this._entries = this._entries.filter(([ek]) => ek !== String(k)); }
    entries() { return this._entries[Symbol.iterator](); }
    [Symbol.iterator]() { return this._entries[Symbol.iterator](); }
    toString() {
      return this._entries
        .map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`)
        .join("&");
    }
  };
}

if (typeof globalThis.URL === "undefined") {
  globalThis.URL = class URL {
    constructor(input, base) {
      let full = String(input);
      if (base && !/^[a-zA-Z][a-zA-Z\d+\-.]*:/.test(full)) {
        const b = new URL(base);
        if (full.startsWith("//")) {
          full = `${b.protocol}${full}`;
        } else if (full.startsWith("/")) {
          full = `${b.origin}${full}`;
        } else {
          const basePath = b.pathname.replace(/\/[^/]*$/, "/");
          full = `${b.origin}${basePath}${full}`;
        }
      }
      const m = /^([a-zA-Z][a-zA-Z\d+\-.]*:)\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/.exec(full);
      if (!m) {
        throw new TypeError(`Invalid URL: ${full}`);
      }
      this.protocol = m[1].toLowerCase();
      this.host = m[2];
      const colonIdx = this.host.lastIndexOf(":");
      if (colonIdx > -1 && !this.host.endsWith("]")) {
        this.hostname = this.host.slice(0, colonIdx);
        this.port = this.host.slice(colonIdx + 1);
      } else {
        this.hostname = this.host;
        this.port = "";
      }
      this.origin = `${this.protocol}//${this.host}`;
      this.pathname = m[3] || "/";
      this.search = m[4] || "";
      this.hash = m[5] || "";
      this.searchParams = new globalThis.URLSearchParams(this.search);
    }
    get href() {
      const sp = this.searchParams.toString();
      const search = sp ? `?${sp}` : "";
      return `${this.origin}${this.pathname}${search}${this.hash}`;
    }
    toString() { return this.href; }
  };
}

// --- Console redirection to Rust ring log buffer ---
function formatLogArg(arg) {
  if (typeof arg === "string") return arg;
  try { return JSON.stringify(arg); } catch { return String(arg); }
}

if (typeof globalThis.console === "undefined") {
  globalThis.console = {};
}
for (const level of ["log", "info", "warn", "error", "debug"]) {
  globalThis.console[level] = (...args) => {
    const msg = args.map(formatLogArg).join(" ");
    if (typeof globalThis.__whale_log === "function") {
      globalThis.__whale_log(level, msg);
    }
  };
}

// --- Promise-based timers backed by the Rust host ---
// QuickJS has no event loop timers, while LX sources use setTimeout for request
// timeouts. `__whale_sleep` awaits Tokio's timer so calls stay cancellable.
const whaleTimerSeq = { value: 0 };
const whaleTimeouts = new Map();

if (typeof globalThis.setTimeout === "undefined") {
  globalThis.setTimeout = function (handler, timeout, ...args) {
    const id = ++whaleTimerSeq.value;
    if (typeof handler !== "function") return id;
    const delay = Math.max(0, Number(timeout) || 0);
    const record = { cancelled: false };
    whaleTimeouts.set(id, record);
    globalThis.__whale_sleep(delay).then(() => {
      whaleTimeouts.delete(id);
      if (record.cancelled) return;
      try {
        handler(...args);
      } catch (err) {
        globalThis.__whale_log?.("error", `setTimeout callback failed: ${String(err)}`);
      }
    });
    return id;
  };
  globalThis.clearTimeout = function (id) {
    const record = whaleTimeouts.get(id);
    if (!record) return;
    record.cancelled = true;
    whaleTimeouts.delete(id);
  };
}

// --- LX Music custom-source protocol host ---
const LX_EVENT_NAMES = {
  request: "request",
  inited: "inited",
  updateAlert: "updateAlert",
};

const LX_SIGNATURE_RE = /(?:globalThis|window|self)\s*\.\s*lx\b|\bEVENT_NAMES\b/;

function parseLxScriptHeader(code) {
  const text = String(code || "");
  const pick = (tag) => {
    const match = new RegExp(`@${tag}\\s+([^\\r\\n*]+)`).exec(text);
    return match ? match[1].trim() : null;
  };
  return {
    name: pick("name"),
    description: pick("description"),
    version: pick("version"),
    author: pick("author"),
    homepage: pick("homepage"),
    rawScript: text,
  };
}

function toBuffer(value, encoding) {
  if (BufferPolyfill.isBuffer(value)) return value;
  if (value instanceof Uint8Array) return BufferPolyfill.from(value);
  if (value instanceof ArrayBuffer) return BufferPolyfill.from(new Uint8Array(value));
  return BufferPolyfill.from(value == null ? "" : String(value), encoding || "utf8");
}

function toCryptoWordArray(value) {
  if (value && value.words && typeof value.sigBytes === "number") return value;
  if (BufferPolyfill.isBuffer(value)) return CryptoJS.enc.Hex.parse(value.toString("hex"));
  if (value instanceof Uint8Array) return CryptoJS.enc.Hex.parse(BufferPolyfill.from(value).toString("hex"));
  return CryptoJS.enc.Utf8.parse(String(value == null ? "" : value));
}

// --- ASN.1 DER RSA Public Key Parser + BigInt ModPow (RSA_NO_PADDING) ---
function readDerNode(bytes, offset) {
  if (offset >= bytes.length) throw new Error("Unexpected end of DER data");
  const tag = bytes[offset];
  let cursor = offset + 1;
  if (cursor >= bytes.length) throw new Error("Unexpected end of DER length");
  const firstLen = bytes[cursor++];
  let length = 0;
  if ((firstLen & 0x80) === 0) {
    length = firstLen;
  } else {
    const numBytes = firstLen & 0x7f;
    if (numBytes === 0 || cursor + numBytes > bytes.length) {
      throw new Error("Unsupported indefinite or truncated DER length");
    }
    for (let i = 0; i < numBytes; i++) {
      length = (length << 8) | bytes[cursor++];
    }
  }
  const end = cursor + length;
  if (end > bytes.length) throw new Error("DER node exceeds input length");
  return { tag, start: cursor, end, next: end };
}

function parseDerChildren(bytes, start, end) {
  const children = [];
  let cursor = start;
  while (cursor < end) {
    const node = readDerNode(bytes, cursor);
    children.push(node);
    cursor = node.next;
  }
  return children;
}

function parseRsaPublicKeyPem(pemOrB64) {
  const cleaned = String(pemOrB64 || "")
    .replace(/-----BEGIN [^-]+-----/g, "")
    .replace(/-----END [^-]+-----/g, "")
    .replace(/\s+/g, "");
  if (!cleaned) throw new Error("RSA public key is empty");
  const der = BufferPolyfill.from(cleaned, "base64");
  const root = readDerNode(der, 0);
  if (root.tag !== 0x30) throw new Error("Invalid RSA DER root: expected SEQUENCE");

  let keySeqChildren = parseDerChildren(der, root.start, root.end);
  // SPKI (`BEGIN PUBLIC KEY`): SEQUENCE { SEQUENCE(AlgorithmIdentifier), BIT STRING(RSAPublicKey) }
  if (
    keySeqChildren.length === 2
    && keySeqChildren[0].tag === 0x30
    && keySeqChildren[1].tag === 0x03
  ) {
    const bitNode = keySeqChildren[1];
    // Skip the leading unused-bits count byte inside BIT STRING.
    const innerDer = der.subarray(bitNode.start + 1, bitNode.end);
    const innerRoot = readDerNode(innerDer, 0);
    if (innerRoot.tag !== 0x30) throw new Error("Invalid SPKI inner RSAPublicKey");
    keySeqChildren = parseDerChildren(innerDer, innerRoot.start, innerRoot.end);
    return extractModulusExponent(innerDer, keySeqChildren);
  }

  return extractModulusExponent(der, keySeqChildren);
}

function extractModulusExponent(bytes, children) {
  if (children.length < 2 || children[0].tag !== 0x02 || children[1].tag !== 0x02) {
    throw new Error("Invalid RSAPublicKey: expected modulus and exponent INTEGERs");
  }
  let nBytes = bytes.subarray(children[0].start, children[0].end);
  while (nBytes.length > 1 && nBytes[0] === 0x00) {
    nBytes = nBytes.subarray(1);
  }
  const eBytes = bytes.subarray(children[1].start, children[1].end);
  const nHex = BufferPolyfill.from(nBytes).toString("hex") || "0";
  const eHex = BufferPolyfill.from(eBytes).toString("hex") || "0";
  return {
    n: BigInt(`0x${nHex}`),
    e: BigInt(`0x${eHex}`),
    keySizeBytes: nBytes.length,
  };
}

function modPow(base, exp, mod) {
  if (mod === 1n) return 0n;
  let result = 1n;
  let b = base % mod;
  let e = exp;
  while (e > 0n) {
    if ((e & 1n) === 1n) {
      result = (result * b) % mod;
    }
    e >>= 1n;
    b = (b * b) % mod;
  }
  return result;
}

function createLxUtils() {
  const buffer = {
    from(value, encoding) {
      return toBuffer(value, encoding);
    },
    bufToString(value, format) {
      return toBuffer(value).toString(format || "utf8");
    },
  };

  const crypto = {
    md5(input) {
      return CryptoJS.MD5(toCryptoWordArray(input)).toString();
    },
    aesEncrypt(data, mode, key, iv) {
      const normalizedMode = String(mode || "aes-128-ecb").toLowerCase();
      const isEcb = normalizedMode.includes("ecb");
      const noPadding = normalizedMode.includes("nopadding");
      const encrypted = CryptoJS.AES.encrypt(
        toCryptoWordArray(data),
        toCryptoWordArray(key),
        {
          iv: iv != null && !isEcb ? toCryptoWordArray(iv) : undefined,
          mode: isEcb ? CryptoJS.mode.ECB : CryptoJS.mode.CBC,
          padding: noPadding ? CryptoJS.pad.NoPadding : CryptoJS.pad.Pkcs7,
        }
      );
      return BufferPolyfill.from(encrypted.ciphertext.toString(CryptoJS.enc.Base64), "base64");
    },
    randomBytes(size) {
      const len = Math.max(0, Number(size) || 0);
      const buf = BufferPolyfill.allocUnsafe(len);
      for (let i = 0; i < len; i += 1) {
        buf[i] = Math.floor(Math.random() * 256);
      }
      return buf;
    },
    // Matches Node `crypto.publicEncrypt({ key, padding: RSA_NO_PADDING }, buffer)`.
    rsaEncrypt(data, pubKey) {
      const buf = toBuffer(data);
      const { n, e, keySizeBytes } = parseRsaPublicKeyPem(pubKey);
      if (buf.length > keySizeBytes) {
        throw new Error(`RSA input (${buf.length} bytes) exceeds key size (${keySizeBytes} bytes)`);
      }
      const mHex = buf.toString("hex") || "0";
      const m = BigInt(`0x${mHex}`);
      const c = modPow(m, e, n);
      const outHex = c.toString(16).padStart(keySizeBytes * 2, "0");
      return BufferPolyfill.from(outHex, "hex");
    },
  };

  const zlib = {
    async inflate(data) {
      const b64 = toBuffer(data).toString("base64");
      const resB64 = await globalThis.__whale_zlib_inflate(b64);
      return BufferPolyfill.from(resB64, "base64");
    },
    async deflate(data) {
      const b64 = toBuffer(data).toString("base64");
      const resB64 = await globalThis.__whale_zlib_deflate(b64);
      return BufferPolyfill.from(resB64, "base64");
    },
  };

  return { buffer, crypto, zlib };
}

function createLxRequest() {
  return function lxRequest(url, options, callback) {
    let opts = options;
    let cb = callback;
    if (typeof opts === "function") {
      cb = opts;
      opts = {};
    }
    opts = opts || {};

    let cancelled = false;
    const method = String(opts.method || "GET").toUpperCase();
    const headers = {};
    if (opts.headers && typeof opts.headers === "object") {
      for (const key of Object.keys(opts.headers)) {
        const value = opts.headers[key];
        if (value !== undefined && value !== null) headers[key] = String(value);
      }
    }

    let body = opts.body;
    let bodyBase64 = null;
    if (BufferPolyfill.isBuffer(body) || body instanceof Uint8Array) {
      bodyBase64 = BufferPolyfill.from(body).toString("base64");
      body = null;
    } else if (opts.form && typeof opts.form === "object") {
      body = new globalThis.URLSearchParams(opts.form).toString();
      if (!headers["Content-Type"] && !headers["content-type"]) {
        headers["Content-Type"] = "application/x-www-form-urlencoded";
      }
    }

    const isBinary = Boolean(opts.binary || opts.responseType === "arraybuffer");
    const payload = {
      method,
      url: String(url),
      headers,
      response_type: isBinary ? "arraybuffer" : "text",
    };
    if (opts.timeout) payload.timeout_ms = Number(opts.timeout) || undefined;
    if (bodyBase64 !== null) {
      payload.body_base64 = bodyBase64;
    } else if (body !== undefined && body !== null) {
      payload.body = typeof body === "string" ? body : JSON.stringify(body);
    }

    globalThis.__whale_http_request(JSON.stringify(payload))
      .then((raw) => {
        if (cancelled) return;
        const resp = JSON.parse(raw);
        let parsedBody;
        if (isBinary && resp.body_base64 != null) {
          parsedBody = BufferPolyfill.from(resp.body_base64, "base64");
        } else {
          const text = resp.body_text == null ? "" : resp.body_text;
          const contentType = String((resp.headers && resp.headers["content-type"]) || "").toLowerCase();
          parsedBody = text;
          if (contentType.includes("json") || /^\s*[\[{]/.test(text)) {
            try {
              parsedBody = JSON.parse(text);
            } catch {
              parsedBody = text;
            }
          }
        }
        const result = {
          statusCode: resp.status,
          status: resp.status,
          headers: resp.headers || {},
          body: parsedBody,
        };
        if (typeof cb === "function") {
          try {
            cb(null, result, parsedBody);
          } catch (err) {
            globalThis.__whale_log?.("warn", `lx.request callback failed: ${String(err)}`);
          }
        }
      })
      .catch((err) => {
        if (cancelled) return;
        if (typeof cb === "function") {
          try {
            cb(err, null, null);
          } catch {
            // A broken callback must not crash the host bridge.
          }
        }
      });

    return function cancelRequest() {
      cancelled = true;
    };
  };
}

function createLxHost(rawCode) {
  let resolveInited;
  let rejectInited;
  const initedPromise = new Promise((resolve, reject) => {
    resolveInited = resolve;
    rejectInited = reject;
  });
  const handlers = {};
  let sources = null;
  const header = parseLxScriptHeader(rawCode);

  const lx = {
    version: "2.11.0",
    env: "desktop",
    currentScriptInfo: header,
    EVENT_NAMES: LX_EVENT_NAMES,
    on(eventName, handler) {
      if (typeof handler !== "function") return;
      const key = String(eventName);
      (handlers[key] || (handlers[key] = [])).push(handler);
    },
    send(eventName, data) {
      const evt = String(eventName);
      if (evt === LX_EVENT_NAMES.updateAlert) {
        const msg = (data && (data.log || data.updateUrl)) || JSON.stringify(data || {});
        globalThis.__whale_log?.("info", `LX 音源更新提示: ${msg}`);
        return;
      }
      if (evt !== LX_EVENT_NAMES.inited) return;
      if (data && data.sources && typeof data.sources === "object") {
        sources = data.sources;
        resolveInited(data);
      } else {
        rejectInited(new Error("LX 音源初始化失败：inited 事件缺少 sources 声明"));
      }
    },
    request: createLxRequest(),
    utils: createLxUtils(),
  };

  return { lx, header, handlers, initedPromise, getSources: () => sources };
}

// --- Pure LX loader & invocation harness ---
globalThis.__whale_lx_host = null;

globalThis.__whale_load_lx = async function (code) {
  const text = String(code || "");
  if (!LX_SIGNATURE_RE.test(text)) {
    throw new Error("仅支持落雪 (LX Music) 自定义音源脚本，不再支持 MusicFree 插件");
  }

  const host = createLxHost(text);
  globalThis.lx = host.lx;
  let initTimer = null;
  try {
    // LX scripts execute with zero formal parameters so destructuring `env`
    // or `version` from `globalThis.lx` never collides with function parameters.
    new Function(text)();

    const initTimeout = new Promise((_, reject) => {
      initTimer = globalThis.setTimeout(
        () => reject(new Error("LX 音源初始化超时：12 秒内未收到 inited 事件")),
        12000
      );
    });
    await Promise.race([host.initedPromise, initTimeout]);
    globalThis.__whale_lx_host = host;
    return true;
  } finally {
    if (initTimer !== null) globalThis.clearTimeout(initTimer);
    delete globalThis.lx;
  }
};

globalThis.__whale_get_lx_meta = function () {
  const host = globalThis.__whale_lx_host;
  if (!host) throw new Error("LX 音源尚未加载");
  const rawSources = host.getSources() || {};
  const cleanSources = {};
  for (const key of Object.keys(rawSources)) {
    const entry = rawSources[key];
    if (!entry || typeof entry !== "object") continue;
    cleanSources[key] = {
      name: entry.name ? String(entry.name) : key,
      type: entry.type ? String(entry.type) : "music",
      actions: Array.isArray(entry.actions) ? entry.actions.map(String) : [],
      qualitys: Array.isArray(entry.qualitys) ? entry.qualitys.map(String) : [],
    };
  }
  const firstEntry = Object.values(cleanSources)[0];
  const fallbackName = firstEntry ? firstEntry.name : "LX 音源";
  return JSON.stringify({
    name: (host.header.name && host.header.name.trim()) || fallbackName,
    version: (host.header.version && host.header.version.replace(/^v/i, "")) || "0.0.0",
    author: host.header.author || null,
    description: host.header.description || null,
    homepage: host.header.homepage || null,
    sources: cleanSources,
  });
};

globalThis.__whale_invoke_lx = async function (sourceKey, action, infoJson) {
  const host = globalThis.__whale_lx_host;
  if (!host) throw new Error("LX 音源尚未加载");
  const list = host.handlers[LX_EVENT_NAMES.request] || [];
  if (!list.length) {
    throw new Error("LX 音源未注册 request 事件处理器");
  }
  const info = infoJson ? JSON.parse(infoJson) : {};
  let lastError = null;
  for (const handler of list) {
    try {
      const result = await handler({
        source: String(sourceKey),
        action: String(action),
        info,
      });
      if (result !== undefined) {
        return JSON.stringify(result === undefined ? null : result);
      }
    } catch (err) {
      lastError = err;
    }
  }
  if (lastError) throw lastError;
  return JSON.stringify(null);
};
