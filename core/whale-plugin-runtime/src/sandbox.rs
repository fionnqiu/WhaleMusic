use crate::http_bridge::{HttpBridge, HttpBridgeRequest};
use crate::{LxSourceMeta, PluginLogCallback, RuntimeConfig, RuntimeError};
use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use flate2::read::{DeflateDecoder, ZlibDecoder};
use flate2::write::ZlibEncoder;
use flate2::Compression;
use rquickjs::prelude::{Async, Func};
use rquickjs::{async_with, AsyncContext, AsyncRuntime, CatchResultExt, Error as QjsError};
use std::io::{Read, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

const LX_SHIM_JS: &str = include_str!("../shim/dist/lx-shim.js");

/// Isolated QuickJS-NG runtime for LX Music custom source scripts.
///
/// Each inspection or `request` invocation creates a dedicated QuickJS
/// `AsyncRuntime` and `AsyncContext` inside a `spawn_blocking` thread with its
/// own current-thread Tokio runtime. That isolates script heap state (64 MB cap),
/// prevents `!Send` QuickJS values from leaking across async boundaries, and
/// guarantees an interrupt handler can break out of infinite JS loops cleanly.
#[derive(Clone)]
pub struct PluginRuntime {
    config: RuntimeConfig,
    http_bridge: HttpBridge,
    log_callback: Option<PluginLogCallback>,
}

impl PluginRuntime {
    pub fn new(
        config: RuntimeConfig,
        log_callback: Option<PluginLogCallback>,
    ) -> Result<Self, RuntimeError> {
        Ok(Self {
            config,
            http_bridge: HttpBridge::new()?,
            log_callback,
        })
    }

    pub fn http_client(&self) -> &reqwest::Client {
        self.http_bridge.client()
    }

    /// Evaluates an LX custom source script, waits for `EVENT_NAMES.inited`, and
    /// returns its header metadata and supported platform capability matrix.
    pub async fn inspect_lx_source(&self, code: &str) -> Result<LxSourceMeta, RuntimeError> {
        let code = code.to_string();
        let runtime = self.clone();

        tokio::task::spawn_blocking(move || runtime.run_in_sandbox(&code, SandboxTask::Inspect))
            .await
            .map_err(|e| RuntimeError::Execution(format!("sandbox join error: {e}")))?
            .and_then(|val| {
                serde_json::from_value(val).map_err(|e| {
                    RuntimeError::Serialization(format!("invalid LX source metadata JSON: {e}"))
                })
            })
    }

    /// Invokes the LX custom source's registered `EVENT_NAMES.request` handler
    /// with `{ source, action, info }`.
    pub async fn invoke_lx_request(
        &self,
        code: &str,
        source_key: &str,
        action: &str,
        info: serde_json::Value,
    ) -> Result<serde_json::Value, RuntimeError> {
        let code = code.to_string();
        let source_key = source_key.to_string();
        let action = action.to_string();
        let info_json =
            serde_json::to_string(&info).map_err(|e| RuntimeError::Serialization(e.to_string()))?;
        let runtime = self.clone();

        tokio::task::spawn_blocking(move || {
            runtime.run_in_sandbox(
                &code,
                SandboxTask::InvokeLx {
                    source_key,
                    action,
                    info_json,
                },
            )
        })
        .await
        .map_err(|e| RuntimeError::Execution(format!("sandbox join error: {e}")))?
    }

    fn run_in_sandbox(&self, code: &str, task: SandboxTask) -> Result<serde_json::Value, RuntimeError> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|e| RuntimeError::Execution(format!("failed building sandbox runtime: {e}")))?;

        let timeout_ms = self.config.timeout_ms;
        let memory_limit = self.config.memory_limit_bytes;
        let max_stack = self.config.max_stack_bytes;
        let http_bridge = self.http_bridge.clone();
        let log_callback = self.log_callback.clone();
        let code = code.to_string();

        rt.block_on(async move {
            let qjs_rt = AsyncRuntime::new()
                .map_err(|e| RuntimeError::Execution(format!("QuickJS runtime init failed: {e}")))?;
            qjs_rt.set_memory_limit(memory_limit).await;
            qjs_rt.set_max_stack_size(max_stack).await;

            let timed_out = Arc::new(AtomicBool::new(false));
            let timed_out_flag = timed_out.clone();
            let deadline = Instant::now() + Duration::from_millis(timeout_ms);

            qjs_rt
                .set_interrupt_handler(Some(Box::new(move || {
                    if Instant::now() >= deadline {
                        timed_out_flag.store(true, Ordering::SeqCst);
                        true
                    } else {
                        false
                    }
                })))
                .await;

            let qjs_ctx = AsyncContext::full(&qjs_rt)
                .await
                .map_err(|e| RuntimeError::Execution(format!("QuickJS context init failed: {e}")))?;

            let timed_out_exec = timed_out.clone();
            let exec_fut = async_with!(qjs_ctx => |ctx| {
                let globals = ctx.globals();
                let timed_out = timed_out_exec;

                // Inject host console sink.
                let log_cb = log_callback.clone();
                globals
                    .set(
                        "__whale_log",
                        Func::from(move |level: String, message: String| {
                            if let Some(cb) = &log_cb {
                                cb(&level, &message);
                            }
                        }),
                    )
                    .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;

                // Inject async HTTP bridge backed by reqwest.
                let bridge = http_bridge.clone();
                globals
                    .set(
                        "__whale_http_request",
                        Func::from(Async(move |req_json: String| {
                            let bridge = bridge.clone();
                            async move {
                                let req: HttpBridgeRequest = serde_json::from_str(&req_json)
                                    .map_err(|e| QjsError::new_from_js_message("string", "HttpRequest", e.to_string()))?;
                                match bridge.execute(req).await {
                                    Ok(resp) => serde_json::to_string(&resp)
                                        .map_err(|e| QjsError::new_from_js_message("object", "string", e.to_string())),
                                    Err(err) => Err(QjsError::new_from_js_message("HttpBridge", "Response", err.to_string())),
                                }
                            }
                        })),
                    )
                    .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;

                // Inject zlib inflate/deflate backed by flate2 so `lx.utils.zlib` works natively.
                globals
                    .set(
                        "__whale_zlib_inflate",
                        Func::from(move |b64: String| -> Result<String, QjsError> {
                            zlib_inflate_b64(&b64)
                                .map_err(|e| QjsError::new_from_js_message("string", "zlib_inflate", e))
                        }),
                    )
                    .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;

                globals
                    .set(
                        "__whale_zlib_deflate",
                        Func::from(move |b64: String| -> Result<String, QjsError> {
                            zlib_deflate_b64(&b64)
                                .map_err(|e| QjsError::new_from_js_message("string", "zlib_deflate", e))
                        }),
                    )
                    .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;

                // Timer bridge for QuickJS (no native event loop). `setTimeout`
                // in the shim awaits this host function so LX sources can use
                // request timeouts without blocking the sandbox thread.
                globals
                    .set(
                        "__whale_sleep",
                        Func::from(Async(move |ms: f64| async move {
                            let clamped = ms.max(0.0).min(60_000.0) as u64;
                            tokio::time::sleep(Duration::from_millis(clamped)).await;
                        })),
                    )
                    .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;

                // Evaluate pre-bundled pure LX Music compatibility shim.
                ctx.eval::<(), _>(LX_SHIM_JS)
                    .catch(&ctx)
                    .map_err(|e| map_caught_err(e, &timed_out, timeout_ms))?;

                // Load LX source and wait for its `inited` handshake.
                let load_fn: rquickjs::Function = globals
                    .get("__whale_load_lx")
                    .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;
                let load_promise: rquickjs::Promise = load_fn
                    .call::<_, rquickjs::Promise>((code.clone(),))
                    .catch(&ctx)
                    .map_err(|e| map_caught_err(e, &timed_out, timeout_ms))?;
                let _: bool = load_promise
                    .into_future::<bool>()
                    .await
                    .catch(&ctx)
                    .map_err(|e| map_caught_err(e, &timed_out, timeout_ms))?;

                match task {
                    SandboxTask::Inspect => {
                        let meta_fn: rquickjs::Function = globals
                            .get("__whale_get_lx_meta")
                            .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;
                        let meta_str: String = meta_fn
                            .call(())
                            .catch(&ctx)
                            .map_err(|e| map_caught_err(e, &timed_out, timeout_ms))?;
                        serde_json::from_str(&meta_str)
                            .map_err(|e| RuntimeError::Serialization(e.to_string()))
                    }
                    SandboxTask::InvokeLx {
                        source_key,
                        action,
                        info_json,
                    } => {
                        let invoke_fn: rquickjs::Function = globals
                            .get("__whale_invoke_lx")
                            .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;
                        let promise: rquickjs::Promise = invoke_fn
                            .call((source_key, action, info_json))
                            .catch(&ctx)
                            .map_err(|e| map_caught_err(e, &timed_out, timeout_ms))?;
                        let result_str: String = promise
                            .into_future::<String>()
                            .await
                            .catch(&ctx)
                            .map_err(|e| map_caught_err(e, &timed_out, timeout_ms))?;
                        serde_json::from_str(&result_str)
                            .map_err(|e| RuntimeError::Serialization(e.to_string()))
                    }
                }
            });

            // Also apply Tokio timeout so hung async operations cannot bypass the interrupt handler.
            let res = match tokio::time::timeout(Duration::from_millis(timeout_ms + 250), exec_fut).await {
                Ok(inner) => inner,
                Err(_) => Err(RuntimeError::Timeout(timeout_ms)),
            };

            if timed_out.load(Ordering::SeqCst) {
                return Err(RuntimeError::Timeout(timeout_ms));
            }
            res
        })
    }
}

enum SandboxTask {
    Inspect,
    InvokeLx {
        source_key: String,
        action: String,
        info_json: String,
    },
}

fn zlib_inflate_b64(b64: &str) -> Result<String, String> {
    let bytes = B64.decode(b64).map_err(|e| format!("invalid base64: {e}"))?;
    let mut out = Vec::new();
    // Prefer standard zlib wrapper; fall back to raw deflate if header is absent.
    let mut zlib_dec = ZlibDecoder::new(&bytes[..]);
    if zlib_dec.read_to_end(&mut out).is_ok() {
        return Ok(B64.encode(out));
    }
    out.clear();
    let mut raw_dec = DeflateDecoder::new(&bytes[..]);
    raw_dec
        .read_to_end(&mut out)
        .map_err(|e| format!("zlib inflate failed: {e}"))?;
    Ok(B64.encode(out))
}

fn zlib_deflate_b64(b64: &str) -> Result<String, String> {
    let bytes = B64.decode(b64).map_err(|e| format!("invalid base64: {e}"))?;
    let mut encoder = ZlibEncoder::new(Vec::new(), Compression::default());
    encoder
        .write_all(&bytes)
        .map_err(|e| format!("zlib write failed: {e}"))?;
    let out = encoder
        .finish()
        .map_err(|e| format!("zlib finish failed: {e}"))?;
    Ok(B64.encode(out))
}

fn map_qjs_err(
    ctx: &rquickjs::Ctx<'_>,
    err: QjsError,
    timed_out: &AtomicBool,
    timeout_ms: u64,
) -> RuntimeError {
    if timed_out.load(Ordering::SeqCst) {
        return RuntimeError::Timeout(timeout_ms);
    }
    if matches!(err, QjsError::Exception) {
        let exc = ctx.catch();
        return RuntimeError::Execution(format!("JS exception: {:?}", exc));
    }
    RuntimeError::Execution(err.to_string())
}

fn map_caught_err(
    err: rquickjs::CaughtError<'_>,
    timed_out: &AtomicBool,
    timeout_ms: u64,
) -> RuntimeError {
    if timed_out.load(Ordering::SeqCst) {
        return RuntimeError::Timeout(timeout_ms);
    }
    RuntimeError::Execution(err.to_string())
}
