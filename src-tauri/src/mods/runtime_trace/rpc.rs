use crate::error::{AppError, AppResult};
use crate::mods::runtime_trace::{
    RuntimeTraceCategory, RuntimeTraceRecorderRef, TraceDimension, TraceImportance, TraceMetadata,
    TraceRecordDisposition,
};
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RecordEventParams {
    event: String,
    payload: Value,
    session_id: Option<String>,
    category: Option<String>,
    dimension: Option<String>,
    importance: Option<String>,
}

#[derive(Deserialize)]
struct RecordBatchParams {
    records: Vec<RecordEventParams>,
}

// 验证只累计字节，避免为了边界检查再分配整批 JSON。
struct BatchByteLimit(usize);
impl std::io::Write for BatchByteLimit {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.0 = self.0.saturating_add(bytes.len());
        if self.0 > 65536 {
            return Err(std::io::Error::other("runtimeTrace batch exceeds 64KiB"));
        }
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

fn record_event(params: RecordEventParams, runtime_trace: &RuntimeTraceRecorderRef) -> Value {
    let category = params
        .category
        .as_deref()
        .and_then(RuntimeTraceCategory::parse)
        .unwrap_or(RuntimeTraceCategory::Event);
    let metadata = params
        .dimension
        .as_deref()
        .and_then(TraceDimension::parse)
        .zip(
            params
                .importance
                .as_deref()
                .and_then(TraceImportance::parse),
        )
        .map(|(dimension, importance)| TraceMetadata::new(dimension, importance))
        .unwrap_or_else(|| {
            super::policy::default_trace_metadata(
                params.category.as_deref().unwrap_or("event"),
                "streaming-runtime-host",
                &params.event,
                &params.payload,
            )
        });
    let disposition = runtime_trace.try_record_value_with_metadata(
        category,
        "streaming-runtime-host",
        &params.event,
        params.session_id.as_deref(),
        params.payload,
        metadata,
    );
    json!({ "accepted": disposition == TraceRecordDisposition::Enqueued, "disposition": disposition })
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SaveBundleParams {
    issue_id: Option<String>,
    capture_id: Option<String>,
    session_record_id: Option<String>,
    #[serde(default)]
    all_records: bool,
}

impl SaveBundleParams {
    fn validate(&self) -> AppResult<()> {
        let references = [&self.issue_id, &self.capture_id, &self.session_record_id]
            .iter()
            .filter(|id| id.is_some())
            .count();
        if references + usize::from(self.all_records) > 1 {
            return Err(AppError::InvalidParams(
                "Choose one diagnostic export scope".into(),
            ));
        }
        Ok(())
    }
}

pub async fn save_bundle(
    params: Option<Value>,
    runtime_trace: RuntimeTraceRecorderRef,
    configuration: Value,
) -> AppResult<Value> {
    let params: SaveBundleParams = serde_json::from_value(params.unwrap_or_else(|| json!({})))
        .map_err(|error| AppError::InvalidParams(error.to_string()))?;
    params.validate()?;
    tokio::task::spawn_blocking(move || {
        runtime_trace.save_diagnostic_bundle(
            params.issue_id.as_deref(),
            params.capture_id.as_deref(),
            params.session_record_id.as_deref(),
            params.all_records,
            configuration,
        )
    })
    .await
    .map_err(|error| AppError::Internal(error.to_string()))?
    .map_err(|error| AppError::Internal(error.to_string()))
}

#[cfg(test)]
#[path = "rpc.test.rs"]
mod tests;

pub async fn handle_rpc(
    method: &str,
    params: Option<Value>,
    runtime_trace: RuntimeTraceRecorderRef,
) -> AppResult<Value> {
    match method {
        "reportIssue" => {
            let operation = params
                .as_ref()
                .and_then(|params| params["operation"].as_str())
                .filter(|operation| {
                    matches!(
                        *operation,
                        "login" | "settings" | "update" | "library" | "stream"
                    )
                })
                .ok_or_else(|| AppError::InvalidParams("Invalid diagnostic operation".into()))?;
            let id = runtime_trace.record_request_failure(
                &format!("frontend.{operation}"),
                "FRONTEND_ERROR",
                super::service::now_ms(),
                0,
                json!({}),
            );
            Ok(json!({"issueId":id}))
        }
        "startCapture" => runtime_trace
            .start_capture()
            .map(|capture| json!(capture))
            .map_err(|error| AppError::Internal(error.to_string())),
        "stopCapture" => {
            let id = params
                .as_ref()
                .and_then(|params| params["captureId"].as_str())
                .ok_or_else(|| AppError::InvalidParams("Missing captureId".into()))?;
            runtime_trace
                .stop_capture(id)
                .map(|capture| json!(capture))
                .map_err(|error| AppError::Internal(error.to_string()))
        }
        "recordEvent" => {
            let params = params.ok_or_else(|| {
                AppError::InvalidParams("Missing runtimeTrace.recordEvent params".to_string())
            })?;
            let params: RecordEventParams = serde_json::from_value(params).map_err(|e| {
                AppError::InvalidParams(format!("Invalid runtimeTrace recordEvent params: {}", e))
            })?;
            Ok(record_event(params, &runtime_trace))
        }
        "recordBatch" => {
            let params = params.ok_or_else(|| {
                AppError::InvalidParams("Missing runtimeTrace.recordBatch params".into())
            })?;
            let rows = params["records"]
                .as_array()
                .ok_or_else(|| AppError::InvalidParams("Missing runtimeTrace records".into()))?;
            if rows.is_empty() || rows.len() > 16 {
                return Err(AppError::InvalidParams(
                    "runtimeTrace batch requires 1..16 records".into(),
                ));
            }
            serde_json::to_writer(BatchByteLimit(0), &params)
                .map_err(|error| AppError::InvalidParams(error.to_string()))?;
            // 整批结构验证先完成，参数错误保持零副作用；入队结果逐条返回。
            let params: RecordBatchParams = serde_json::from_value(params)
                .map_err(|error| AppError::InvalidParams(error.to_string()))?;
            let results = params
                .records
                .into_iter()
                .map(|params| record_event(params, &runtime_trace))
                .collect::<Vec<_>>();
            Ok(json!({ "results": results }))
        }
        "getPolicy" => Ok(runtime_trace.producer_policy()),
        "getStatus" => Ok(runtime_trace.status()),
        "exportBundle" => tokio::task::spawn_blocking(move || runtime_trace.export_bundle())
            .await
            .map_err(|error| AppError::Internal(error.to_string()))?
            .map_err(|error| AppError::Internal(error.to_string())),
        "flush" => {
            let result = tokio::task::spawn_blocking(move || {
                let status = runtime_trace.flush();
                json!({ "status": status, "backend": runtime_trace.status()["backend"] })
            })
            .await
            .map_err(|error| AppError::Internal(error.to_string()))?;
            Ok(result)
        }
        other => Err(AppError::Internal(format!(
            "Unknown runtimeTrace method: {}",
            other
        ))),
    }
}
