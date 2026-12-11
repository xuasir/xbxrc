//! 跨平台原生视频公共数据类型：帧身份、代际、画质配置、双回执与诊断快照。

use serde::{Deserialize, Serialize};

/// 跨 FFI 与前端 IPC 复用的单帧呈现回执。
/// 保留原有字段布局并追加 GPU 完成时刻与三类运行时代际，向后兼容既有统计逻辑。
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PresentReceipt {
    pub rtp: u32,
    pub ssrc: u32,
    pub width: u32,
    pub height: u32,
    pub decoded_count: u32,
    pub replaced_count: u32,
    pub submit_count: u32,
    pub status: i32,
    pub ingress: f64,
    pub decode_start: f64,
    pub decoded: f64,
    pub submitted: f64,
    pub gpu_completed: f64,
    pub presented: f64,
    pub target: f64,
    pub format_epoch: u32,
    pub effect_epoch: u32,
    pub display_clock_epoch: u32,
}

/// 画面缩放/填充模式。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VideoFitMode {
    #[default]
    Contain,
    Cover,
    Stretch,
}

impl VideoFitMode {
    pub fn from_wire(value: Option<&str>) -> Self {
        match value
            .unwrap_or("Contain")
            .trim()
            .to_ascii_lowercase()
            .as_str()
        {
            "stretch" | "fill" => Self::Stretch,
            "zoom" | "cover" => Self::Cover,
            _ => Self::Contain,
        }
    }

    pub fn as_u32(self) -> u32 {
        match self {
            Self::Contain => 0,
            Self::Cover => 1,
            Self::Stretch => 2,
        }
    }
}

/// 单 Pass 锐化算法选择（与 PC WebGL2 对齐）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SharpeningAlgorithm {
    #[default]
    None,
    Usm,
    Cas,
}

impl SharpeningAlgorithm {
    pub fn from_wire(value: Option<&str>) -> Self {
        match value.unwrap_or("none").trim().to_ascii_lowercase().as_str() {
            "usm" => Self::Usm,
            "cas" => Self::Cas,
            _ => Self::None,
        }
    }

    pub fn as_u32(self) -> u32 {
        match self {
            Self::None => 0,
            Self::Usm => 1,
            Self::Cas => 2,
        }
    }
}

/// 前端下发的原生画质与画幅配置。
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeVideoRenderConfig {
    #[serde(default)]
    pub format: Option<String>,
    /// 锐化档位 0..=10；若提供 `sharpen_strength` (0..=1) 则优先使用。
    #[serde(default)]
    pub sharpness: i16,
    #[serde(default)]
    pub sharpen_strength: Option<f32>,
    #[serde(default)]
    pub processing: Option<String>,
    /// 百分比 0..=200，默认 100。
    #[serde(default = "default_percent")]
    pub saturation: i16,
    #[serde(default = "default_percent")]
    pub contrast: i16,
    #[serde(default = "default_percent")]
    pub brightness: i16,
    #[serde(default)]
    pub debanding: bool,
}

fn default_percent() -> i16 {
    100
}

impl Default for NativeVideoRenderConfig {
    fn default() -> Self {
        Self {
            format: Some("Contain".to_owned()),
            sharpness: 0,
            sharpen_strength: None,
            processing: Some("usm".to_owned()),
            saturation: 100,
            contrast: 100,
            brightness: 100,
            debanding: false,
        }
    }
}

impl NativeVideoRenderConfig {
    pub fn fit_mode(&self) -> VideoFitMode {
        VideoFitMode::from_wire(self.format.as_deref())
    }

    pub fn effective_sharpen_strength(&self) -> f32 {
        if let Some(strength) = self.sharpen_strength {
            if strength.is_finite() {
                return strength.clamp(0.0, 1.0);
            }
        }
        (self.sharpness.clamp(0, 10) as f32) / 10.0
    }

    pub fn effective_sharpening(&self) -> SharpeningAlgorithm {
        if self.effective_sharpen_strength() <= 1e-4 {
            return SharpeningAlgorithm::None;
        }
        match SharpeningAlgorithm::from_wire(self.processing.as_deref()) {
            SharpeningAlgorithm::None => SharpeningAlgorithm::Usm,
            algo => algo,
        }
    }
}

/// 四类正交代际：任一边界变化仅退役受影响资源，不连坐无辜状态。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PipelineEpochs {
    pub session: u32,
    pub format: u32,
    pub effect: u32,
    pub display_clock: u32,
}

/// 统一编码视频访问单元（来自 WebView Encoded Transform 或未来原生 WebRTC）。
#[derive(Clone, Debug)]
pub struct EncodedAccessUnit {
    pub epoch: u32,
    pub rtp: u32,
    pub ssrc: u32,
    pub is_key: bool,
    pub ingress_ms: f64,
    pub target_ms: f64,
    pub data: Vec<u8>,
}

/// 原生异步截图结果（RGBA8 紧密排列，top-down）。
#[derive(Clone, Debug)]
pub struct CaptureFrame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

impl CaptureFrame {
    /// 打包为 `tauri::ipc::Response` 二进制布局：8 字节小端 (width, height) + RGBA8 像素。
    pub fn into_ipc_bytes(self) -> Vec<u8> {
        let mut out = Vec::with_capacity(8 + self.rgba.len());
        out.extend_from_slice(&self.width.to_le_bytes());
        out.extend_from_slice(&self.height.to_le_bytes());
        out.extend_from_slice(&self.rgba);
        out
    }
}

/// 平台显示时钟只读快照（零 drawable 获取、零渲染派发）。
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DisplayClockSnapshot {
    pub epoch: u32,
    pub sample_count: u32,
    pub maximum_hz: u32,
    pub sampled_at_ms: f64,
    pub next_display_at_ms: f64,
    pub interval_ms: f64,
}

/// 跨 FFI 传递给 Metal / D3D11 着色器的编译后参数（单 Pass 零多余分支）。
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ShaderRenderParams {
    /// 0 = Contain, 1 = Cover, 2 = Stretch
    pub fit_mode: u32,
    /// 0 = None, 1 = USM, 2 = CAS
    pub sharpen_mode: u32,
    /// bit0 = color, bit1 = debanding, bit2 = dither
    pub flags: u32,
    pub effect_epoch: u32,
    pub sharpen_strength: f32,
    pub _pad0: [f32; 3],
    /// CPU 预计算的 3×3 色彩仿射矩阵（按行存储，每行 4 个 float 对齐 float3/float4）。
    pub color_row0: [f32; 4],
    pub color_row1: [f32; 4],
    pub color_row2: [f32; 4],
    pub color_offset: [f32; 4],
}

pub const SHADER_FLAG_COLOR: u32 = 1 << 0;
pub const SHADER_FLAG_DEBANDING: u32 = 1 << 1;
pub const SHADER_FLAG_DITHER: u32 = 1 << 2;

impl Default for ShaderRenderParams {
    fn default() -> Self {
        Self {
            fit_mode: VideoFitMode::Contain.as_u32(),
            sharpen_mode: SharpeningAlgorithm::None.as_u32(),
            flags: 0,
            effect_epoch: 0,
            sharpen_strength: 0.0,
            _pad0: [0.0; 3],
            color_row0: [1.0, 0.0, 0.0, 0.0],
            color_row1: [0.0, 1.0, 0.0, 0.0],
            color_row2: [0.0, 0.0, 1.0, 0.0],
            color_offset: [0.0, 0.0, 0.0, 0.0],
        }
    }
}

/// 调度与资源治理诊断快照（供 trace / 面板低频读取）。
#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PipelineDiagnosticsSnapshot {
    pub epochs: PipelineEpochs,
    pub overlay_visible: bool,
    pub render_plan_key: String,
    pub source_fps_estimate: Option<f64>,
    pub source_gap_count: u64,
    pub display_refresh_hz: u32,
    pub presentation_advance_ms: f64,
    pub present_tail_p95_ms: f64,
    pub prepare_cost_p95_ms: f64,
    pub allocated_texture_bytes: u64,
    pub texture_budget_bytes: u64,
}
