use crate::http_bridge::{HttpBridge, HttpBridgeRequest};
use crate::{PluginLogCallback, RawPluginMeta, RuntimeConfig, RuntimeError};
use rquickjs::prelude::{Async, Func};
use rquickjs::{async_with, AsyncContext, AsyncRuntime, CatchResultExt, Error as QjsError, Value};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

const MUSICFREE_SHIM_JS: &str = include_str!("../shim/dist/musicfree-shim.js");

/// Isolated QuickJS-NG plugin runtime.
///
/// Each inspection or method call creates a dedicated QuickJS `AsyncRuntime` and
/// `AsyncContext` inside a `spawn_blocking` thread with its own current-thread
/// Tokio runtime. That isolates plugin heap state (64 MB cap), prevents `!Send`
/// QuickJS values from leaking across async boundaries, and guarantees an
/// interrupt handler can break out of infinite JS loops cleanly.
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

    pub async fn inspect_plugin(
        &self,
        code: &str,
        user_vars: &HashMap<String, String>,
    ) -> Result<RawPluginMeta, RuntimeError> {
        let code = code.to_string();
        let user_vars_json = serde_json::to_string(user_vars)
            .map_err(|e| RuntimeError::Serialization(e.to_string()))?;
        let runtime = self.clone();

        tokio::task::spawn_blocking(move || {
            runtime.run_in_sandbox(&code, &user_vars_json, SandboxTask::Inspect)
        })
        .await
        .map_err(|e| RuntimeError::Execution(format!("sandbox join error: {e}")))?
        .and_then(|val| {
            serde_json::from_value(val).map_err(|e| {
                RuntimeError::Serialization(format!("invalid plugin metadata JSON: {e}"))
            })
        })
    }

    pub async fn invoke_method(
        &self,
        code: &str,
        user_vars: &HashMap<String, String>,
        method: &str,
        args: Vec<serde_json::Value>,
    ) -> Result<serde_json::Value, RuntimeError> {
        let code = code.to_string();
        let method = method.to_string();
        let user_vars_json = serde_json::to_string(user_vars)
            .map_err(|e| RuntimeError::Serialization(e.to_string()))?;
        let args_json = serde_json::to_string(&args)
            .map_err(|e| RuntimeError::Serialization(e.to_string()))?;
        let runtime = self.clone();

        tokio::task::spawn_blocking(move || {
            runtime.run_in_sandbox(
                &code,
                &user_vars_json,
                SandboxTask::Invoke { method, args_json },
            )
        })
        .await
        .map_err(|e| RuntimeError::Execution(format!("sandbox join error: {e}")))?
    }

    fn run_in_sandbox(
        &self,
        code: &str,
        user_vars_json: &str,
        task: SandboxTask,
    ) -> Result<serde_json::Value, RuntimeError> {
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
        let user_vars_json = user_vars_json.to_string();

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

                // Evaluate pre-bundled MusicFree compatibility shim.
                ctx.eval::<(), _>(MUSICFREE_SHIM_JS)
                    .catch(&ctx)
                    .map_err(|e| map_caught_err(e, &timed_out, timeout_ms))?;

                // Load plugin source with user variables.
                let load_fn: rquickjs::Function = globals
                    .get("__whale_load_plugin")
                    .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;
                load_fn
                    .call::<_, Value>((code.clone(), user_vars_json.clone()))
                    .catch(&ctx)
                    .map_err(|e| map_caught_err(e, &timed_out, timeout_ms))?;

                match task {
                    SandboxTask::Inspect => {
                        let meta_fn: rquickjs::Function = globals
                            .get("__whale_get_meta")
                            .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;
                        let meta_str: String = meta_fn
                            .call(())
                            .catch(&ctx)
                            .map_err(|e| map_caught_err(e, &timed_out, timeout_ms))?;
                        serde_json::from_str(&meta_str)
                            .map_err(|e| RuntimeError::Serialization(e.to_string()))
                    }
                    SandboxTask::Invoke { method, args_json } => {
                        let invoke_fn: rquickjs::Function = globals
                            .get("__whale_invoke")
                            .map_err(|e| map_qjs_err(&ctx, e, &timed_out, timeout_ms))?;
                        let promise: rquickjs::Promise = invoke_fn
                            .call((method, args_json))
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
    Invoke { method: String, args_json: String },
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
