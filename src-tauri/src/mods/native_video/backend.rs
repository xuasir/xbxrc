//! 平台无关原生视频后端 Trait：隔离 macOS (VideoToolbox/Metal) 与 Windows (MF MFT/D3D11/DirectComposition)。

use super::types::{
    CaptureFrame, DisplayClockSnapshot, EncodedAccessUnit, PresentReceipt, ShaderRenderParams,
};

/// 跨平台原生解码与呈现后端统一契约。
///
/// 上层 `core/` 拥有调度、代际、预算与回执语义；平台后端仅负责零拷贝硬件解码、
/// 单 Pass/离屏 GPU 执行、窗口表面宿主和只读显示时钟采样。
pub trait NativeVideoBackend: Send + Sync {
    /// 送入一帧 H.264 编码访问单元（4 字节大端长度前缀 NAL）进行实时硬件解码。
    fn decode_frame(&self, au: &EncodedAccessUnit, seed: &PresentReceipt) -> Result<(), String>;

    /// 下发编译后的单 Pass 画质与画幅参数，并同步 `effect_epoch`。
    fn update_render_params(&self, params: &ShaderRenderParams) -> Result<(), String>;

    /// 切换顶层 WebView 覆盖层显隐（混合态常驻可见；未来全原生全屏纯游玩设为 `false` 解锁直显）。
    /// 返回是否实际发生状态变更。
    fn set_overlay_visible(&self, visible: bool) -> Result<bool, String>;

    /// 异步截取当前增强后画面（RGBA8，零阻塞主呈现路径）。
    fn capture_frame(&self) -> Result<CaptureFrame, String>;

    /// 读取平台只读显示时钟快照。
    fn display_clock_snapshot(&self) -> DisplayClockSnapshot;

    /// 显式关闭硬件解码器并恢复窗口宿主状态。
    fn close(&self);
}
