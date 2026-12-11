//! 单 Pass 执行计划编译：仿射色彩矩阵预计算、画幅比例换算与着色器专用化键。

use crate::mods::native_video::types::{
    NativeVideoRenderConfig, ShaderRenderParams, SharpeningAlgorithm, VideoFitMode,
    SHADER_FLAG_COLOR, SHADER_FLAG_DEBANDING, SHADER_FLAG_DITHER,
};

const LUMA_R: f32 = 0.2126;
const LUMA_G: f32 = 0.7152;
const LUMA_B: f32 = 0.0722;

/// 编译后的单 Pass 执行计划（Phase 0–2 保持 0 中间纹理单 Pass）。
#[derive(Clone, Debug, PartialEq)]
pub struct FrameExecutionPlan {
    pub program_key: String,
    pub passes: u8,
    pub fit_mode: VideoFitMode,
    pub sharpening: SharpeningAlgorithm,
    pub uses_color: bool,
    pub uses_debanding: bool,
    pub params: ShaderRenderParams,
}

impl FrameExecutionPlan {
    /// 根据当前画质与画幅配置编译确定性执行计划，与 PC WebGL M2 数学公式严格对齐。
    pub fn compile(config: &NativeVideoRenderConfig, effect_epoch: u32) -> Self {
        let fit_mode = config.fit_mode();
        let sharpen_strength = config.effective_sharpen_strength();
        let sharpening = config.effective_sharpening();
        let uses_debanding = config.debanding;

        let sat = (config.saturation.clamp(0, 200) as f32) / 100.0;
        let con = (config.contrast.clamp(0, 200) as f32) / 100.0;
        let bri = (config.brightness.clamp(0, 200) as f32) / 100.0;
        let uses_color =
            (sat - 1.0).abs() > 1e-4 || (con - 1.0).abs() > 1e-4 || (bri - 1.0).abs() > 1e-4;

        let (color_row0, color_row1, color_row2, color_offset) = if uses_color {
            precompute_color_affine(sat, con, bri)
        } else {
            (
                [1.0, 0.0, 0.0, 0.0],
                [0.0, 1.0, 0.0, 0.0],
                [0.0, 0.0, 1.0, 0.0],
                [0.0, 0.0, 0.0, 0.0],
            )
        };

        let mut flags = 0u32;
        if uses_color {
            flags |= SHADER_FLAG_COLOR;
        }
        if uses_debanding {
            flags |= SHADER_FLAG_DEBANDING | SHADER_FLAG_DITHER;
        }

        let program_key = format!(
            "nv12:fit={}:sharp={}:color={}:deband={}",
            fit_mode.as_u32(),
            sharpening.as_u32(),
            u8::from(uses_color),
            u8::from(uses_debanding)
        );

        let params = ShaderRenderParams {
            fit_mode: fit_mode.as_u32(),
            sharpen_mode: sharpening.as_u32(),
            flags,
            effect_epoch,
            sharpen_strength,
            _pad0: [0.0; 3],
            color_row0,
            color_row1,
            color_row2,
            color_offset,
        };

        Self {
            program_key,
            passes: 1,
            fit_mode,
            sharpening,
            uses_color,
            uses_debanding,
            params,
        }
    }
}

/// 将 `mix(luma, rgb, sat) -> (c - 0.5) * con + 0.5 -> c * bri` 折叠为单次 `M * rgb + offset`。
pub fn precompute_color_affine(
    saturation: f32,
    contrast: f32,
    brightness: f32,
) -> ([f32; 4], [f32; 4], [f32; 4], [f32; 4]) {
    let cb = contrast * brightness;
    let inv_sat = 1.0 - saturation;
    let r0 = [
        cb * (inv_sat * LUMA_R + saturation),
        cb * (inv_sat * LUMA_G),
        cb * (inv_sat * LUMA_B),
        0.0,
    ];
    let r1 = [
        cb * (inv_sat * LUMA_R),
        cb * (inv_sat * LUMA_G + saturation),
        cb * (inv_sat * LUMA_B),
        0.0,
    ];
    let r2 = [
        cb * (inv_sat * LUMA_R),
        cb * (inv_sat * LUMA_G),
        cb * (inv_sat * LUMA_B + saturation),
        0.0,
    ];
    let off = 0.5 * (1.0 - contrast) * brightness;
    (r0, r1, r2, [off, off, off, 0.0])
}

/// 根据源与目标尺寸计算顶点缩放系数（NDC 空间）。
pub fn compute_aspect_scale(
    src_w: u32,
    src_h: u32,
    dst_w: u32,
    dst_h: u32,
    fit: VideoFitMode,
) -> [f32; 2] {
    if src_w == 0 || src_h == 0 || dst_w == 0 || dst_h == 0 {
        return [1.0, 1.0];
    }
    let src_aspect = (src_w as f64) / (src_h as f64);
    let dst_aspect = (dst_w as f64) / (dst_h as f64);
    match fit {
        VideoFitMode::Stretch => [1.0, 1.0],
        VideoFitMode::Contain => {
            if dst_aspect > src_aspect {
                [(src_aspect / dst_aspect) as f32, 1.0]
            } else {
                [1.0, (dst_aspect / src_aspect) as f32]
            }
        }
        VideoFitMode::Cover => {
            if dst_aspect > src_aspect {
                [1.0, (dst_aspect / src_aspect) as f32]
            } else {
                [(src_aspect / dst_aspect) as f32, 1.0]
            }
        }
    }
}
