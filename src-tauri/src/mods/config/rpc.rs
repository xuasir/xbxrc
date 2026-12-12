use crate::error::AppResult;
use crate::AppState;
use serde::Deserialize;
use serde_json::Value;
use tauri::Manager;

fn apply_release_runtime_trace_patch_clamp(
    patch: serde_json::Map<String, Value>,
) -> serde_json::Map<String, Value> {
    #[cfg(not(debug_assertions))]
    {
        let mut patch = patch;
        if let Some(mode) = patch.get("runtime_trace_mode").and_then(Value::as_str) {
            let effective_mode = crate::mods::runtime_trace::effective_runtime_trace_mode(mode);
            patch.insert(
                "runtime_trace_mode".to_string(),
                Value::String(effective_mode),
            );
        }
        patch.remove("runtime_trace_dimensions");
        patch
    }
    #[cfg(debug_assertions)]
    {
        patch
    }
}

fn apply_runtime_trace_config_live(app_handle: &tauri::AppHandle, config: &Value) -> AppResult<()> {
    let stored_mode = config
        .get("runtime_trace_mode")
        .and_then(Value::as_str)
        .unwrap_or_else(|| {
            if cfg!(debug_assertions) {
                "dev"
            } else {
                "production"
            }
        });
    let mode = crate::mods::runtime_trace::effective_runtime_trace_mode(stored_mode);
    let dimensions = if cfg!(debug_assertions) {
        std::env::var("XBX_TRACE_DIMENSIONS")
            .ok()
            .filter(|value| !value.trim().is_empty())
            .or_else(|| {
                config
                    .get("runtime_trace_dimensions")
                    .and_then(Value::as_str)
                    .map(std::string::ToString::to_string)
            })
    } else {
        None
    };
    let state = app_handle.state::<AppState>();
    state
        .runtime_trace
        .apply_trace_config(&mode, dimensions.as_deref())
        .map_err(|error| {
            crate::error::AppError::Internal(format!("runtime trace mode apply failed: {error}"))
        })?;
    log::debug!(
        "Runtime trace mode applied live (mode={}, dimensions={})",
        mode,
        state.runtime_trace.trace_dimensions().expression()
    );
    Ok(())
}

#[derive(Debug, Deserialize)]
#[serde(tag = "method", content = "params", rename_all = "camelCase")]
pub enum ConfigCommand {
    Get {
        keys: Vec<String>,
    },
    Set {
        patch: serde_json::Map<String, Value>,
    },
    GetGroups,
    GetRuntimeFeatures,
}

pub async fn handle_rpc(
    method: &str,
    params: Option<Value>,
    app_handle: tauri::AppHandle,
) -> AppResult<Value> {
    let state = app_handle.state::<AppState>();
    let service = state.config.clone();

    // 转换到强类型命令
    let json_cmd = match params {
        Some(p) => serde_json::json!({ "method": method, "params": p }),
        None => serde_json::json!({ "method": method }),
    };

    let command: ConfigCommand = serde_json::from_value(json_cmd).map_err(|e| {
        crate::error::AppError::InvalidParams(format!("Invalid config command params: {}", e))
    })?;

    match command {
        ConfigCommand::Get { keys } => service.get_by_keys(&keys).map_err(Into::into),
        ConfigCommand::Set { patch } => {
            let mut patch = apply_release_runtime_trace_patch_clamp(patch);
            if let Some(requested_raw) = patch.get("streaming_engine").and_then(Value::as_str) {
                let current_mode = service.get_requested_engine_mode();
                let next_mode = super::runtime_features::EngineMode::parse(Some(requested_raw));
                let active_stream = has_active_streaming_session(&state).await;
                validate_streaming_engine_patch(
                    current_mode,
                    next_mode,
                    active_stream,
                    super::runtime_features::is_pure_native_compiled(),
                )?;
                if !super::runtime_features::is_pure_native_compiled() {
                    patch.insert(
                        "streaming_engine".to_string(),
                        Value::String("browser".to_string()),
                    );
                }
            }
            let touch_runtime_trace = patch.contains_key("runtime_trace_mode")
                || patch.contains_key("runtime_trace_dimensions");
            let lightweight = patch
                .get("diagnostics_lightweight")
                .and_then(Value::as_bool);
            let result = service
                .set_by_patch(&patch)
                .map_err(crate::error::AppError::from)?;
            if touch_runtime_trace {
                apply_runtime_trace_config_live(&app_handle, &result)?;
            }
            if let Some(enabled) = lightweight {
                state.runtime_trace.apply_lightweight(enabled);
            }
            Ok(result)
        }
        ConfigCommand::GetGroups => service.get_groups().map_err(Into::into),
        ConfigCommand::GetRuntimeFeatures => {
            let requested = service.get_requested_engine_mode();
            Ok(serde_json::to_value(
                super::runtime_features::resolve_runtime_feature_capabilities(Some(
                    requested.as_str(),
                )),
            )?)
        }
    }
}

async fn has_active_streaming_session(state: &AppState) -> bool {
    let flow_active = state
        .streaming
        .list_active_sessions(crate::mods::streaming::StreamingListActiveSessionsParams::default())
        .await
        .map(|res| !res.sessions.is_empty())
        .unwrap_or(false);
    if flow_active {
        return true;
    }
    #[cfg(feature = "native-rtc")]
    if state.native_rtc.snapshot().active_session_id.is_some() {
        return true;
    }
    false
}

/// 校验串流引擎切换合法性：串流进行中禁止切换，正式版仅允许浏览器模式。
fn validate_streaming_engine_patch(
    current: super::runtime_features::EngineMode,
    requested: super::runtime_features::EngineMode,
    has_active_stream: bool,
    pure_native_available: bool,
) -> AppResult<()> {
    if requested != current && has_active_stream {
        return Err(crate::error::AppError::InvalidParams(
            "串流进行中不允许切换引擎，请先退出当前串流后再在设置页切换".to_string(),
        ));
    }
    if requested == super::runtime_features::EngineMode::Native && !pure_native_available {
        return Err(crate::error::AppError::InvalidParams(
            "当前发行版本仅支持浏览器引擎，不支持切换到纯原生引擎".to_string(),
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mods::config::runtime_features::EngineMode;

    #[test]
    fn engine_switch_guard_blocks_during_active_stream_and_in_browser_only_build() {
        assert!(validate_streaming_engine_patch(
            EngineMode::Browser,
            EngineMode::Native,
            true,
            true
        )
        .is_err());
        assert!(validate_streaming_engine_patch(
            EngineMode::Browser,
            EngineMode::Browser,
            true,
            true
        )
        .is_ok());
        assert!(validate_streaming_engine_patch(
            EngineMode::Browser,
            EngineMode::Native,
            false,
            true
        )
        .is_ok());
        assert!(validate_streaming_engine_patch(
            EngineMode::Browser,
            EngineMode::Native,
            false,
            false
        )
        .is_err());
    }
}
