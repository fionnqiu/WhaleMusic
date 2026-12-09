use crate::bridge;
use napi_derive_ohos::napi;
use napi_ohos::threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode};
use napi_ohos::{Error as NapiError, Result as NapiResult, Status};

#[napi]
pub fn ping() -> String {
    bridge::ping()
}

#[napi]
pub fn version() -> String {
    bridge::version()
}

#[napi]
pub async fn init_engine(data_dir: String, secret_key_hex: Option<String>) -> NapiResult<String> {
    // 将 SQLite 打开、迁移与 4+16 内置音源注册移至 tokio 阻塞线程池，避免阻塞鸿蒙冷启动 UI 主线程
    bridge::runtime()
        .spawn_blocking(move || bridge::init_engine(&data_dir, secret_key_hex))
        .await
        .map_err(|e| NapiError::new(Status::GenericFailure, e.to_string()))?
        .map_err(|e| NapiError::new(Status::GenericFailure, e))
}

#[napi]
pub async fn invoke(op: String, payload_json: String) -> NapiResult<String> {
    bridge::runtime()
        .spawn(async move { bridge::dispatch_async(&op, &payload_json).await })
        .await
        .map_err(|e| NapiError::new(Status::GenericFailure, e.to_string()))?
        .map_err(|e| NapiError::new(Status::GenericFailure, e))
}

#[napi(ts_args_type = "callback: (err: Error | null, eventJson: string) => void")]
pub fn subscribe_events(callback: ThreadsafeFunction<String>) -> NapiResult<()> {
    let mut rx = bridge::subscribe_events()
        .map_err(|e| NapiError::new(Status::GenericFailure, e))?;
    bridge::runtime().spawn(async move {
        while let Ok(ev) = rx.recv().await {
            if let Ok(json) = serde_json::to_string(&ev) {
                callback.call(Ok(json), ThreadsafeFunctionCallMode::NonBlocking);
            }
        }
    });
    Ok(())
}
