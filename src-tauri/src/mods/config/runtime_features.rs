use serde::{Deserialize, Serialize};

/// native 开发线的固定引擎身份。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum EngineMode {
    #[default]
    Native,
}

impl EngineMode {
    pub fn as_str(self) -> &'static str {
        "native"
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RuntimeFeatureCapabilities {
    pub native_media: bool,
    pub native_video: bool,
    pub native_gamepad: bool,
    pub native_rtc: bool,
    pub pure_native_available: bool,
    pub engine_switch_allowed: bool,
    pub requested_engine: EngineMode,
    pub effective_engine: EngineMode,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fallback_reason: Option<String>,
}

pub const fn is_pure_native_compiled() -> bool {
    cfg!(all(
        feature = "native-gamepad",
        feature = "native-video",
        feature = "native-rtc-libwebrtc"
    ))
}

/// 旧引擎偏好由配置规范化清理，运行时始终装配原生链路。
pub fn resolve_runtime_feature_capabilities(
    _requested_raw: Option<&str>,
) -> RuntimeFeatureCapabilities {
    let native_video = cfg!(feature = "native-video");
    RuntimeFeatureCapabilities {
        native_media: native_video,
        native_video,
        native_gamepad: cfg!(feature = "native-gamepad"),
        native_rtc: cfg!(feature = "native-rtc-libwebrtc"),
        pure_native_available: is_pure_native_compiled(),
        engine_switch_allowed: false,
        requested_engine: EngineMode::Native,
        effective_engine: EngineMode::Native,
        fallback_reason: None,
    }
}

pub fn runtime_feature_capabilities() -> RuntimeFeatureCapabilities {
    resolve_runtime_feature_capabilities(None)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_only_runtime_keeps_native_active_for_legacy_preferences() {
        let features = resolve_runtime_feature_capabilities(Some("browser"));
        assert_eq!(features.effective_engine, EngineMode::Native);
        assert!(!features.engine_switch_allowed);
        assert_eq!(features.native_video, cfg!(feature = "native-video"));
        assert_eq!(features.native_gamepad, cfg!(feature = "native-gamepad"));
    }
}
