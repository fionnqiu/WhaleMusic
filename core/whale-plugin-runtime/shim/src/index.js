/**
 * MusicFree JS Compatibility Shim for QuickJS-NG (`rquickjs`).
 *
 * Why this bundle exists:
 * MusicFree community plugins expect Node/Browser-like globals (`Buffer`, `URL`,
 * `TextEncoder`, `atob`/`btoa`, `console`, `env`) and CommonJS `require(...)`
 * for `axios`, `cheerio`, `crypto-js`, `dayjs`, `he`, `qs`, and `big-integer`.
 * QuickJS provides raw ES2020+, so we pre-bundle pure-JS polyfills and delegate
 * network I/O (`axios`) to the Rust `reqwest` bridge (`__whale_http_request`).
 */
import { Buffer as BufferPolyfill } from "buffer";
import * as cheerio from "cheerio";
import CryptoJS from "crypto-js";
import dayjs from "dayjs";
import he from "he";
import qs from "qs";
import bigInt from "big-integer";

// --- Base64 & UTF-8 TextEncoder/TextDecoder globals ---
const B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=";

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

const whaleConsole = {
  log: (...args) => globalThis.__whale_log?.("info", args.map(formatLogArg).join(" ")),
  info: (...args) => globalThis.__whale_log?.("info", args.map(formatLogArg).join(" ")),
  warn: (...args) => globalThis.__whale_log?.("warn", args.map(formatLogArg).join(" ")),
  error: (...args) => globalThis.__whale_log?.("error", args.map(formatLogArg).join(" ")),
  debug: (...args) => globalThis.__whale_log?.("debug", args.map(formatLogArg).join(" ")),
};
globalThis.console = whaleConsole;

// --- MusicFree `env` global ---
globalThis.__whale_user_vars = globalThis.__whale_user_vars || {};
const whaleEnv = {
  getUserVariables() {
    return { ...(globalThis.__whale_user_vars || {}) };
  },
};
globalThis.env = whaleEnv;

// --- Axios-compatible HTTP client backed by Rust `__whale_http_request` ---
function createInterceptorManager() {
  const handlers = [];
  return {
    handlers,
    use(fulfilled, rejected) {
      handlers.push({ fulfilled, rejected });
      return handlers.length - 1;
    },
    eject(id) {
      if (handlers[id]) handlers[id] = null;
    },
  };
}

function normalizeHeaders(headers = {}) {
  const out = {};
  if (!headers || typeof headers !== "object") return out;
  for (const [k, v] of Object.entries(headers)) {
    if (v !== undefined && v !== null) {
      out[k] = String(v);
    }
  }
  return out;
}

function combineUrl(baseURL, url) {
  if (!url) return baseURL || "";
  if (/^https?:\/\//i.test(url)) return url;
  if (!baseURL) return url;
  return `${baseURL.replace(/\/+$/, "")}/${url.replace(/^\/+/, "")}`;
}

function appendParams(url, params, paramsSerializer) {
  if (!params) return url;
  let serialized = "";
  if (typeof paramsSerializer === "function") {
    serialized = paramsSerializer(params);
  } else if (params instanceof globalThis.URLSearchParams) {
    serialized = params.toString();
  } else {
    serialized = qs.stringify(params, { arrayFormat: "repeat" });
  }
  if (!serialized) return url;
  return url.includes("?") ? `${url}&${serialized}` : `${url}?${serialized}`;
}

function createAxiosInstance(defaultConfig = {}) {
  const instance = function axios(configOrUrl, maybeConfig) {
    const cfg = typeof configOrUrl === "string"
      ? { ...(maybeConfig || {}), url: configOrUrl }
      : { ...(configOrUrl || {}) };
    return instance.request(cfg);
  };

  instance.defaults = {
    timeout: 15000,
    headers: { common: {}, get: {}, post: {} },
    ...defaultConfig,
  };
  instance.interceptors = {
    request: createInterceptorManager(),
    response: createInterceptorManager(),
  };

  instance.request = async function request(rawConfig = {}) {
    const method = String(rawConfig.method || instance.defaults.method || "GET").toUpperCase();
    const mergedHeaders = {
      ...normalizeHeaders(instance.defaults.headers?.common),
      ...normalizeHeaders(instance.defaults.headers?.[method.toLowerCase()]),
      ...normalizeHeaders(instance.defaults.headers),
      ...normalizeHeaders(rawConfig.headers),
    };
    // Remove nested axios default buckets if accidentally copied
    delete mergedHeaders.common;
    delete mergedHeaders.get;
    delete mergedHeaders.post;
    delete mergedHeaders.put;
    delete mergedHeaders.delete;
    delete mergedHeaders.head;

    let config = {
      ...instance.defaults,
      ...rawConfig,
      method,
      headers: mergedHeaders,
    };

    for (const h of instance.interceptors.request.handlers) {
      if (h && typeof h.fulfilled === "function") {
        config = await h.fulfilled(config);
      }
    }

    let finalUrl = combineUrl(config.baseURL, config.url);
    finalUrl = appendParams(finalUrl, config.params, config.paramsSerializer);

    let bodyText = null;
    let bodyBase64 = null;

    if (config.data !== undefined && config.data !== null) {
      if (typeof config.data === "string") {
        bodyText = config.data;
      } else if (config.data instanceof globalThis.URLSearchParams) {
        bodyText = config.data.toString();
        if (!Object.keys(config.headers).some((k) => k.toLowerCase() === "content-type")) {
          config.headers["Content-Type"] = "application/x-www-form-urlencoded";
        }
      } else if (BufferPolyfill.isBuffer(config.data)) {
        bodyBase64 = config.data.toString("base64");
      } else if (config.data instanceof ArrayBuffer || ArrayBuffer.isView(config.data)) {
        const u8 = config.data instanceof ArrayBuffer
          ? new Uint8Array(config.data)
          : new Uint8Array(config.data.buffer, config.data.byteOffset, config.data.byteLength);
        bodyBase64 = BufferPolyfill.from(u8).toString("base64");
      } else if (typeof config.data === "object") {
        const ctKey = Object.keys(config.headers).find((k) => k.toLowerCase() === "content-type");
        if (ctKey && config.headers[ctKey].includes("application/x-www-form-urlencoded")) {
          bodyText = qs.stringify(config.data);
        } else {
          bodyText = JSON.stringify(config.data);
          if (!ctKey) config.headers["Content-Type"] = "application/json";
        }
      }
    }

    const responseType = (config.responseType || "json").toLowerCase();
    const reqPayload = JSON.stringify({
      method: config.method,
      url: finalUrl,
      headers: config.headers,
      body: bodyText,
      body_base64: bodyBase64,
      timeout_ms: typeof config.timeout === "number" ? config.timeout : 15000,
      response_type: responseType,
    });

    const rawResStr = await globalThis.__whale_http_request(reqPayload);
    const rawRes = JSON.parse(rawResStr);

    let data;
    if (responseType === "arraybuffer") {
      const buf = BufferPolyfill.from(rawRes.body_base64 || "", "base64");
      data = buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength);
    } else if (responseType === "text") {
      data = rawRes.body_text ?? "";
    } else {
      const txt = rawRes.body_text ?? "";
      try {
        data = txt.length > 0 ? JSON.parse(txt) : null;
      } catch {
        data = txt;
      }
    }

    let response = {
      data,
      status: rawRes.status,
      statusText: rawRes.status_text || "",
      headers: rawRes.headers || {},
      config,
      request: { responseURL: rawRes.final_url || finalUrl },
    };

    const validateStatus = typeof config.validateStatus === "function"
      ? config.validateStatus
      : (status) => status >= 200 && status < 300;

    if (!validateStatus(response.status)) {
      const err = new Error(`Request failed with status code ${response.status}`);
      err.isAxiosError = true;
      err.config = config;
      err.response = response;
      for (const h of instance.interceptors.response.handlers) {
        if (h && typeof h.rejected === "function") {
          return await h.rejected(err);
        }
      }
      throw err;
    }

    for (const h of instance.interceptors.response.handlers) {
      if (h && typeof h.fulfilled === "function") {
        response = await h.fulfilled(response);
      }
    }

    return response;
  };

  for (const m of ["get", "delete", "head", "options"]) {
    instance[m] = (url, config = {}) => instance.request({ ...config, method: m.toUpperCase(), url });
  }
  for (const m of ["post", "put", "patch"]) {
    instance[m] = (url, data, config = {}) => instance.request({ ...config, method: m.toUpperCase(), url, data });
  }
  instance.create = (cfg = {}) => createAxiosInstance(cfg);
  instance.isAxiosError = (err) => Boolean(err && err.isAxiosError);
  instance.default = instance;

  return instance;
}

const axios = createAxiosInstance();

// --- CommonJS require registry ---
const MODULE_REGISTRY = {
  axios,
  cheerio,
  "crypto-js": CryptoJS,
  dayjs,
  he,
  qs,
  "big-integer": bigInt,
  buffer: { Buffer: BufferPolyfill },
};

function whaleRequire(name) {
  if (Object.prototype.hasOwnProperty.call(MODULE_REGISTRY, name)) {
    return MODULE_REGISTRY[name];
  }
  const normalized = String(name).replace(/^node:/, "");
  if (Object.prototype.hasOwnProperty.call(MODULE_REGISTRY, normalized)) {
    return MODULE_REGISTRY[normalized];
  }
  throw new Error(`Unsupported CommonJS module in WhaleMusic sandbox: ${name}`);
}

// --- Plugin loader & invocation harness ---
globalThis.__whale_plugin = null;

globalThis.__whale_load_plugin = function (code, userVarsJson) {
  try {
    globalThis.__whale_user_vars = userVarsJson ? JSON.parse(userVarsJson) : {};
  } catch {
    globalThis.__whale_user_vars = {};
  }

  const module = { exports: {} };
  const exports = module.exports;
  const fn = new Function("module", "exports", "require", "env", "console", "Buffer", code);
  fn(module, exports, whaleRequire, whaleEnv, whaleConsole, BufferPolyfill);

  const exported = module.exports && module.exports.__esModule && module.exports.default
    ? module.exports.default
    : module.exports;

  if (!exported || typeof exported !== "object") {
    throw new Error("MusicFree plugin must export an object");
  }
  globalThis.__whale_plugin = exported;
  return true;
};

globalThis.__whale_get_meta = function () {
  const p = globalThis.__whale_plugin;
  if (!p) throw new Error("Plugin is not loaded");
  const meta = {
    platform: p.platform ? String(p.platform) : "",
    version: p.version ? String(p.version) : "0.0.0",
    author: p.author ? String(p.author) : null,
    srcUrl: p.srcUrl ? String(p.srcUrl) : null,
    primaryKey: Array.isArray(p.primaryKey) ? p.primaryKey.map(String) : [],
    supportedSearchType: Array.isArray(p.supportedSearchType) ? p.supportedSearchType.map(String) : ["music"],
    userVariables: Array.isArray(p.userVariables) ? p.userVariables : [],
    hints: p.hints && typeof p.hints === "object" ? p.hints : null,
    whaleExt: p.whaleExt && typeof p.whaleExt === "object" ? p.whaleExt : null,
    capabilities: [
      "search",
      "getMediaSource",
      "getLyric",
      "getAlbumInfo",
      "getMusicSheetInfo",
      "getArtistWorks",
      "importMusicSheet",
      "importMusicItem",
      "getTopLists",
      "getTopListDetail",
      "getRecommendSheetTags",
      "getRecommendSheetsByTag",
    ].filter((name) => typeof p[name] === "function"),
  };
  return JSON.stringify(meta);
};

globalThis.__whale_invoke = async function (method, argsJson) {
  const p = globalThis.__whale_plugin;
  if (!p) throw new Error("Plugin is not loaded");
  const fn = p[method];
  if (typeof fn !== "function") {
    throw new Error(`Plugin does not implement method: ${method}`);
  }
  const args = argsJson ? JSON.parse(argsJson) : [];
  const res = await fn.apply(p, args);
  return JSON.stringify(res === undefined ? null : res);
};
