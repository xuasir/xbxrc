//! Probe 2 · Windows Media Foundation H.264 MFT 低延迟 1 进 1 出与动态分辨率探针说明。
//!
//! 在 Windows 主机上直接调用 `xbxrc_lib::mods::native_video::windows::{d3d11_engine::D3d11Engine, decoder_mf::MfH264Decoder}`
//! 喂入连续无 B 帧 H.264 AVCC 访问单元（先 1440p IDR+P 序列，再切 720p IDR+P 序列），
//! 断言：
//! 1. 每送入 1 个 IDR/P 帧立即返回 `Ok(Some(DecodedD3d11Frame))`（不攒帧）；
//! 2. 输出的 `DecodedD3d11Frame` 为硬件 `ID3D11Texture2D`（零 CPU 回读）；
//! 3. 分辨率从 2560x1440 切到 1280x720 自动通过 `MF_E_TRANSFORM_STREAM_CHANGE` 完成重建并输出正确宽高。

pub fn probe2_acceptance_criteria() -> &'static str {
    "1-in-1-out under CODECAPI_AVLowLatencyMode, zero CPU readback (IMFDXGIBuffer), seamless 1440p<->720p stream change"
}
