use serde::{Deserialize, Serialize};

/// 串流引擎模式：仅允许在设置页（非串流态）切换。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum EngineMode {
    #[default]
    Browser,
    Native,
}

impl EngineMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Browser => "browser",
            Self::Native => "native",
        }
    }

    pub fn parse(raw: Option<&str>) -> Self {
        match raw.map(str::trim) {
            Some("native") => Self::Native,
            _ => Self::Browser,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RuntimeFeatureCapabilities {
    /// 保持向后兼容的旧字段，语义等同 `native_video`。
    pub native_media: bool,
    pub native_video: bool,
    pub native_gamepad: bool,
    pub native_rtc: bool,
    /// 三大核心（原生手柄 + 原生视频 + 真实 libwebrtc）全部编译就绪时为 true（仅测试版/WIP 构建开启）。
    pub pure_native_available: bool,
    /// 是否允许在设置页展示“纯浏览器 / 纯原生”切换开关（正式版锁定 false）。
    pub engine_switch_allowed: bool,
    pub requested_engine: EngineMode,
    pub effective_engine: EngineMode,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fallback_reason: Option<String>,
}

/// 当前构建是否具备完整纯原生引擎能力（正式版不启用 `pure-native` 特性，固定返回 false）。
pub const fn is_pure_native_compiled() -> bool {
    cfg!(all(
        feature = "native-gamepad",
        feature = "native-hybrid",
        feature = "native-rtc-libwebrtc"
    ))
}

/// 根据编译能力与用户配置意图计算最终生效引擎。
pub fn resolve_engine_mode(
    requested: EngineMode,
    pure_native_available: bool,
) -> (EngineMode, Option<String>) {
    match requested {
        EngineMode::Browser => (EngineMode::Browser, None),
        EngineMode::Native if pure_native_available => (EngineMode::Native, None),
        EngineMode::Native => (
            EngineMode::Browser,
            Some("pure_native_unavailable_in_build".to_string()),
        ),
    }
}

/// 运行时能力由编译装配特性与当前用户引擎偏好共同决定。
pub fn resolve_runtime_feature_capabilities(
    requested_raw: Option<&str>,
) -> RuntimeFeatureCapabilities {
    let native_video = cfg!(feature = "native-hybrid");
    let native_gamepad = cfg!(feature = "native-gamepad");
    let native_rtc = cfg!(feature = "native-rtc-libwebrtc");
    let pure_native_available = is_pure_native_compiled();
    let requested_engine = EngineMode::parse(requested_raw);
    let (effective_engine, fallback_reason) =
        resolve_engine_mode(requested_engine, pure_native_available);
    // 测试版启用 pure-native 时，按当前生效引擎严格隔离运行态模块，保证纯浏览器与纯原生互不干扰；
    // 单模块开发构建（非 pure-native）仍保持既有特性开关语义。
    let native_active = !pure_native_available || effective_engine == EngineMode::Native;

    RuntimeFeatureCapabilities {
        native_media: native_video && native_active,
        native_video: native_video && native_active,
        native_gamepad: native_gamepad && native_active,
        native_rtc: native_rtc && native_active,
        pure_native_available,
        engine_switch_allowed: pure_native_available,
        requested_engine,
        effective_engine,
        fallback_reason,
    }
}

/// 兼容默认查询入口（缺省按 `browser` 意图投影）。
pub fn runtime_feature_capabilities() -> RuntimeFeatureCapabilities {
    resolve_runtime_feature_capabilities(None)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolve_engine_falls_back_to_browser_when_pure_native_unavailable() {
        let (eff, reason) = resolve_engine_mode(EngineMode::Native, false);
        assert_eq!(eff, EngineMode::Browser);
        assert_eq!(reason.as_deref(), Some("pure_native_unavailable_in_build"));

        let (eff_ok, reason_ok) = resolve_engine_mode(EngineMode::Native, true);
        assert_eq!(eff_ok, EngineMode::Native);
        assert!(reason_ok.is_none());

        let (eff_browser, reason_browser) = resolve_engine_mode(EngineMode::Browser, true);
        assert_eq!(eff_browser, EngineMode::Browser);
        assert!(reason_browser.is_none());
    }
}
