//! 执行计划编译：仿射色彩矩阵预计算、画幅比例换算、空间超分尺寸与显存门禁、着色器专用化键。

use crate::mods::native_video::core::budget::DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES;
use crate::mods::native_video::types::{
    FrameGenerationPreset, FrameGenerationResolution, NativeVideoRenderConfig, ShaderRenderParams,
    SharpeningAlgorithm, SuperResolutionMode, VideoFitMode, SHADER_FLAG_COLOR,
    SHADER_FLAG_DEBANDING, SHADER_FLAG_DITHER, SHADER_FLAG_FG, SHADER_FLAG_SR,
};
const LUMA_R: f32 = 0.2126;
const LUMA_G: f32 = 0.7152;
const LUMA_B: f32 = 0.0722;
pub const SR_MAX_OUTPUT_WIDTH: u32 = 3840;
pub const SR_MAX_OUTPUT_HEIGHT: u32 = 2160;
const RGBA16F_BYTES_PER_PIXEL: u64 = 8;

/// 编译后的渲染执行计划：未启用超分或无需放大时保持 0 中间纹理单 Pass；
/// 真实放大时执行 `离屏预处理(RGBA16F) → 空间超分(MetalFX/FSR1) → 放大后锐化短呈现`。
#[derive(Clone, Debug, PartialEq)]
pub struct FrameExecutionPlan {
    pub program_key: String,
    pub passes: u8,
    pub fit_mode: VideoFitMode,
    pub sharpening: SharpeningAlgorithm,
    pub sr_mode: SuperResolutionMode,
    pub fg_enabled: bool,
    pub fg_preset: FrameGenerationPreset,
    pub fg_resolution: FrameGenerationResolution,
    pub uses_color: bool,
    pub uses_debanding: bool,
    pub params: ShaderRenderParams,
}

impl FrameExecutionPlan {
    /// 根据当前画质、画幅与超分配置编译确定性执行计划，与 PC WebGL M2 数学公式严格对齐。
    pub fn compile(config: &NativeVideoRenderConfig, effect_epoch: u32) -> Self {
        Self::compile_with_budget(config, effect_epoch, DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES)
    }

    pub fn compile_with_budget(
        config: &NativeVideoRenderConfig,
        effect_epoch: u32,
        sr_budget_bytes: u64,
    ) -> Self {
        let fit_mode = config.fit_mode();
        let sharpen_strength = config.effective_sharpen_strength();
        let sharpening = config.effective_sharpening();
        let sr_mode = config.super_resolution_mode();
        let fg_enabled = config.frame_generation_enabled;
        let fg_preset = config.frame_generation_preset();
        let fg_resolution = config.frame_generation_resolution();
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
        if sr_mode != SuperResolutionMode::Off {
            flags |= SHADER_FLAG_SR;
        }
        if fg_enabled {
            flags |= SHADER_FLAG_FG;
        }
        let sr_output_width = config
            .super_resolution_output_width
            .unwrap_or(0)
            .min(SR_MAX_OUTPUT_WIDTH);
        let sr_output_height = config
            .super_resolution_output_height
            .unwrap_or(0)
            .min(SR_MAX_OUTPUT_HEIGHT);

        let program_key = format!(
            "nv12:fit={}:sharp={}:color={}:deband={}:sr={}:fg={}:{}:{}",
            fit_mode.as_u32(),
            sharpening.as_u32(),
            u8::from(uses_color),
            u8::from(uses_debanding),
            sr_mode.as_u32(),
            u8::from(fg_enabled),
            fg_preset.hold_slots(),
            fg_resolution.work_height_hint()
        );
        let params = ShaderRenderParams {
            fit_mode: fit_mode.as_u32(),
            sharpen_mode: sharpening.as_u32(),
            flags,
            effect_epoch,
            sharpen_strength,
            sr_mode: sr_mode.as_u32(),
            sr_output_width,
            sr_output_height,
            sr_budget_bytes,
            color_row0,
            color_row1,
            color_row2,
            color_offset,
            fg_enabled: u32::from(fg_enabled),
            fg_hold_slots: u32::from(fg_preset.hold_slots()),
            fg_work_height: fg_resolution.work_height_hint(),
            fg_degrade_level: if fg_enabled && fg_resolution == FrameGenerationResolution::Auto {
                2
            } else {
                0
            },
        };
        Self {
            program_key,
            passes: if sr_mode == SuperResolutionMode::Off {
                1
            } else {
                3
            },
            fit_mode,
            sharpening,
            sr_mode,
            fg_enabled,
            fg_preset,
            fg_resolution,
            uses_color,
            uses_debanding,
            params,
        }
    }
}

/// 判定某帧是否应当启用离屏空间超分，并返回受预算与 4K 封顶后的 `(out_w, out_h, required_bytes)`。
/// 仅在目标严格大于源尺寸且 RGBA16F 私有纹理池不超 `budget_bytes` 时激活。
pub fn resolve_sr_target(
    src_w: u32,
    src_h: u32,
    drawable_w: u32,
    drawable_h: u32,
    params: &ShaderRenderParams,
) -> Option<(u32, u32, u64)> {
    if params.sr_mode == 0 || src_w < 64 || src_h < 64 || drawable_w < 64 || drawable_h < 64 {
        return None;
    }
    let (desired_w, desired_h) = if params.sr_output_width > 0 && params.sr_output_height > 0 {
        (params.sr_output_width, params.sr_output_height)
    } else if params.fit_mode == 2 {
        (drawable_w, drawable_h)
    } else {
        let sx = (drawable_w as f64) / (src_w as f64);
        let sy = (drawable_h as f64) / (src_h as f64);
        let scale = if params.fit_mode == 1 {
            sx.max(sy)
        } else {
            sx.min(sy)
        };
        let w = (((src_w as f64) * scale).round() as u32).max(2) & !1;
        let h = (((src_h as f64) * scale).round() as u32).max(2) & !1;
        (w.max(src_w), h.max(src_h))
    };
    let out_w = desired_w.min(SR_MAX_OUTPUT_WIDTH).max(src_w);
    let out_h = desired_h.min(SR_MAX_OUTPUT_HEIGHT).max(src_h);
    // 1440p 源播在 1080p 窗口（无需放大）时严格走 0 中间纹理单 Pass。
    if out_w <= src_w && out_h <= src_h {
        return None;
    }
    let in_bytes = (src_w as u64) * (src_h as u64) * RGBA16F_BYTES_PER_PIXEL;
    let out_bytes = (out_w as u64) * (out_h as u64) * RGBA16F_BYTES_PER_PIXEL;
    let total = in_bytes.saturating_add(out_bytes);
    if params.sr_budget_bytes > 0 && total > params.sr_budget_bytes {
        return None;
    }
    Some((out_w, out_h, total))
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
