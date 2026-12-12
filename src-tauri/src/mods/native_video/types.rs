//! 跨平台原生视频公共数据类型：帧身份、代际、画质与空间超分配置、双回执与诊断快照。

use serde::{Deserialize, Serialize};

/// 跨 FFI 与前端 IPC 复用的单帧呈现回执。
/// 保留原有字段布局并追加 GPU 完成时刻、三类代际及空间超分实际运行态。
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
    /// 0 = 关闭/直通, 1 = MetalFX Spatial, 2 = FSR1 EASU
    pub sr_active: u32,
    pub allocated_texture_bytes: u64,
    /// 0 = 真实原帧（进入 Xbox 反馈与 FPS），1 = 生成中间帧（仅进入本地显示统计与 Gen FPS）
    pub frame_kind: u32,
    /// 帧生成实际工作高度（0 = 关闭/原帧，540 / 720 / 1080）
    pub fg_work_height: u32,
    /// 单次光流+Warp GPU 耗时（毫秒）
    pub fg_gpu_ms: f32,
    /// 0 = 正常，1 = 本对命中场景切换跳过中间帧
    pub fg_scene_cut: u32,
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

/// 锐化算法选择（与 PC WebGL2 对齐）。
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

/// 空间超分后端偏好：Auto 在 Apple Silicon 优先 MetalFX、失败或 Windows 端自动走 FSR1 EASU。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SuperResolutionMode {
    #[default]
    Off,
    Auto,
    Fsr1,
}

impl SuperResolutionMode {
    pub fn from_wire(enabled: bool, algorithm: Option<&str>) -> Self {
        if !enabled {
            return Self::Off;
        }
        match algorithm
            .unwrap_or("auto")
            .trim()
            .to_ascii_lowercase()
            .as_str()
        {
            "fsr1" => Self::Fsr1,
            _ => Self::Auto,
        }
    }

    pub fn as_u32(self) -> u32 {
        match self {
            Self::Off => 0,
            Self::Auto => 1,
            Self::Fsr1 => 2,
        }
    }
}

/// 帧生成固定前瞻档位（以目标输出周期 S = 1000 / targetFps 计）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FrameGenerationPreset {
    LowLatency,
    #[default]
    Balanced,
    Smooth,
}

impl FrameGenerationPreset {
    pub fn from_wire(value: Option<&str>) -> Self {
        match value
            .unwrap_or("balanced")
            .trim()
            .to_ascii_lowercase()
            .as_str()
        {
            "lowlatency" | "low_latency" | "low-latency" | "1" | "1s" => Self::LowLatency,
            "smooth" | "3" | "3s" => Self::Smooth,
            _ => Self::Balanced,
        }
    }

    pub fn hold_slots(self) -> u8 {
        match self {
            Self::LowLatency => 1,
            Self::Balanced => 2,
            Self::Smooth => 3,
        }
    }
}

/// 帧生成工作分辨率偏好（Auto 为冷启动 540p + 540/720/1080 质量阶梯；手动档受源尺寸封顶）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FrameGenerationResolution {
    #[default]
    Auto,
    P540,
    P720,
    P1080,
}

impl FrameGenerationResolution {
    pub fn from_wire(value: Option<&str>) -> Self {
        match value.unwrap_or("auto").trim().to_ascii_lowercase().as_str() {
            "540p" | "p540" | "540" => Self::P540,
            "720p" | "p720" | "720" => Self::P720,
            "1080p" | "p1080" | "1080" => Self::P1080,
            _ => Self::Auto,
        }
    }

    pub fn work_height_hint(self) -> u32 {
        match self {
            Self::Auto => 0,
            Self::P540 => 540,
            Self::P720 => 720,
            Self::P1080 => 1080,
        }
    }
}

/// 前端下发的原生画质、画幅与空间超分配置。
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
    #[serde(default)]
    pub super_resolution_enabled: bool,
    #[serde(default)]
    pub super_resolution_algorithm: Option<String>,
    #[serde(default)]
    pub super_resolution_output_width: Option<u32>,
    #[serde(default)]
    pub super_resolution_output_height: Option<u32>,
    #[serde(default)]
    pub frame_generation_enabled: bool,
    #[serde(default)]
    pub frame_generation_preset: Option<String>,
    #[serde(default)]
    pub frame_generation_resolution: Option<String>,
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
            super_resolution_enabled: false,
            super_resolution_algorithm: None,
            super_resolution_output_width: None,
            super_resolution_output_height: None,
            frame_generation_enabled: false,
            frame_generation_preset: None,
            frame_generation_resolution: None,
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

    pub fn super_resolution_mode(&self) -> SuperResolutionMode {
        SuperResolutionMode::from_wire(
            self.super_resolution_enabled,
            self.super_resolution_algorithm.as_deref(),
        )
    }

    pub fn frame_generation_preset(&self) -> FrameGenerationPreset {
        FrameGenerationPreset::from_wire(self.frame_generation_preset.as_deref())
    }

    pub fn frame_generation_resolution(&self) -> FrameGenerationResolution {
        FrameGenerationResolution::from_wire(self.frame_generation_resolution.as_deref())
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

/// 跨 FFI 传递给 Metal / D3D11 着色器的编译后参数（含单 Pass 与离屏空间超分配置）。
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ShaderRenderParams {
    /// 0 = Contain, 1 = Cover, 2 = Stretch
    pub fit_mode: u32,
    /// 0 = None, 1 = USM, 2 = CAS
    pub sharpen_mode: u32,
    /// bit0 = color, bit1 = debanding, bit2 = dither, bit3 = srRequested
    pub flags: u32,
    pub effect_epoch: u32,
    pub sharpen_strength: f32,
    /// 0 = Off, 1 = Auto (MetalFX 优先 / FSR1 回退), 2 = FSR1
    pub sr_mode: u32,
    /// 目标超分尺寸（0 表示按实际 drawable/backbuffer 尺寸且不超过 4K，并要求严格大于源尺寸）
    pub sr_output_width: u32,
    pub sr_output_height: u32,
    /// 私有增强纹理硬字节预算（默认 256 MiB）
    pub sr_budget_bytes: u64,
    /// CPU 预计算的 3×3 色彩仿射矩阵（按行存储，每行 4 个 float 对齐 float3/float4）。
    pub color_row0: [f32; 4],
    pub color_row1: [f32; 4],
    pub color_row2: [f32; 4],
    pub color_offset: [f32; 4],
    /// 0 = 关闭帧生成，1 = 开启固定前瞻帧生成（Tier 1 桌面增强双向光流）
    pub fg_enabled: u32,
    /// 固定前瞻目标周期数：1 (低延迟) / 2 (平衡) / 3 (流畅优先)
    pub fg_hold_slots: u32,
    /// 帧生成工作高度：0 = Auto，否则 540 / 720 / 1080（运行时受源高度封顶）
    pub fg_work_height: u32,
    /// 治理降档等级（0 = 1080p, 1 = 720p, 2 = 540p, 3 = SourceOnly 仅输出原帧）
    pub fg_degrade_level: u32,
}

pub const SHADER_FLAG_COLOR: u32 = 1 << 0;
pub const SHADER_FLAG_DEBANDING: u32 = 1 << 1;
pub const SHADER_FLAG_DITHER: u32 = 1 << 2;
pub const SHADER_FLAG_SR: u32 = 1 << 3;
pub const SHADER_FLAG_FG: u32 = 1 << 4;

impl Default for ShaderRenderParams {
    fn default() -> Self {
        Self {
            fit_mode: VideoFitMode::Contain.as_u32(),
            sharpen_mode: SharpeningAlgorithm::None.as_u32(),
            flags: 0,
            effect_epoch: 0,
            sharpen_strength: 0.0,
            sr_mode: SuperResolutionMode::Off.as_u32(),
            sr_output_width: 0,
            sr_output_height: 0,
            sr_budget_bytes:
                crate::mods::native_video::core::budget::DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES,
            color_row0: [1.0, 0.0, 0.0, 0.0],
            color_row1: [0.0, 1.0, 0.0, 0.0],
            color_row2: [0.0, 0.0, 1.0, 0.0],
            color_offset: [0.0, 0.0, 0.0, 0.0],
            fg_enabled: 0,
            fg_hold_slots: 2,
            fg_work_height: 0,
            fg_degrade_level: 0,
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
    pub sr_active_backend: &'static str,
    pub source_fps_estimate: Option<f64>,
    pub source_gap_count: u64,
    pub display_refresh_hz: u32,
    pub presentation_advance_ms: f64,
    pub present_tail_p95_ms: f64,
    pub prepare_cost_p95_ms: f64,
    pub allocated_texture_bytes: u64,
    pub texture_budget_bytes: u64,
    pub fg_enabled: bool,
    pub fg_mode: &'static str,
    pub fg_hold_slots: u8,
    pub fg_work_height: u32,
    pub fg_degrade_level: u8,
    pub fg_reanchor_ahead_count: u64,
    pub fg_reanchor_behind_count: u64,
    pub fg_scene_cut_count: u64,
    pub fg_generated_presented_count: u64,
    pub fg_original_presented_count: u64,
    pub fg_generated_failed_count: u64,
    pub fg_last_gpu_ms: f64,
}
