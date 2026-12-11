use super::{
    budget::{CostWindow, MemoryBudget},
    clock::{DisplayClockBridge, PresentationClock},
    ingress::{FrameHistoryWindow, IngressWindowMode},
    render_plan::{
        compute_aspect_scale, precompute_color_affine, resolve_sr_target, FrameExecutionPlan,
    },
    scheduler::UnifiedPresentationScheduler,
    source_descriptor::{SourceDescriptor, TransportCadence},
};
use crate::mods::native_video::types::{
    NativeVideoRenderConfig, PresentReceipt, ShaderRenderParams, SharpeningAlgorithm, VideoFitMode,
    SHADER_FLAG_COLOR, SHADER_FLAG_DEBANDING, SHADER_FLAG_DITHER,
};

#[test]
fn color_affine_matches_scalar_formula() {
    let sat = 1.25f32;
    let con = 1.15f32;
    let bri = 0.92f32;
    let (r0, r1, r2, off) = precompute_color_affine(sat, con, bri);

    for rgb in [
        [0.0f32, 0.0, 0.0],
        [0.5, 0.5, 0.5],
        [0.82, 0.31, 0.14],
        [0.12, 0.67, 0.91],
        [1.0, 1.0, 1.0],
    ] {
        // 标量参考：mix(luma, rgb, sat) -> (c - 0.5)*con + 0.5 -> c*bri
        let luma = rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722;
        let expected = [
            (((luma + (rgb[0] - luma) * sat) - 0.5) * con + 0.5) * bri,
            (((luma + (rgb[1] - luma) * sat) - 0.5) * con + 0.5) * bri,
            (((luma + (rgb[2] - luma) * sat) - 0.5) * con + 0.5) * bri,
        ];
        let actual = [
            r0[0] * rgb[0] + r0[1] * rgb[1] + r0[2] * rgb[2] + off[0],
            r1[0] * rgb[0] + r1[1] * rgb[1] + r1[2] * rgb[2] + off[1],
            r2[0] * rgb[0] + r2[1] * rgb[1] + r2[2] * rgb[2] + off[2],
        ];
        for i in 0..3 {
            assert!(
                (expected[i] - actual[i]).abs() < 1e-5,
                "channel {i} mismatch: expected={} actual={}",
                expected[i],
                actual[i]
            );
        }
    }
}

#[test]
fn render_plan_compiles_specialization_flags_and_aspect_modes() {
    let neutral = NativeVideoRenderConfig::default();
    let plan = FrameExecutionPlan::compile(&neutral, 1);
    assert_eq!(plan.passes, 1);
    assert_eq!(plan.params.flags, 0);
    assert_eq!(plan.sharpening, SharpeningAlgorithm::None);

    let enhanced = NativeVideoRenderConfig {
        format: Some("Zoom".to_owned()),
        sharpness: 6,
        sharpen_strength: None,
        processing: Some("cas".to_owned()),
        saturation: 115,
        contrast: 100,
        brightness: 100,
        debanding: true,
        ..Default::default()
    };
    let plan2 = FrameExecutionPlan::compile(&enhanced, 2);
    assert_eq!(plan2.fit_mode, VideoFitMode::Cover);
    assert_eq!(plan2.sharpening, SharpeningAlgorithm::Cas);
    assert_eq!(
        plan2.params.flags,
        SHADER_FLAG_COLOR | SHADER_FLAG_DEBANDING | SHADER_FLAG_DITHER
    );
    assert!((plan2.params.sharpen_strength - 0.6).abs() < 1e-6);

    // 16:9 源在 16:10 窗口（例如 MacBook 内屏）的三种比例
    let contain = compute_aspect_scale(1920, 1080, 1920, 1200, VideoFitMode::Contain);
    assert!((contain[0] - 1.0).abs() < 1e-5 && (contain[1] - 0.9).abs() < 1e-5);
    let cover = compute_aspect_scale(1920, 1080, 1920, 1200, VideoFitMode::Cover);
    assert!((cover[0] - (10.0 / 9.0)).abs() < 1e-4 && (cover[1] - 1.0).abs() < 1e-5);
    let stretch = compute_aspect_scale(1920, 1080, 1920, 1200, VideoFitMode::Stretch);
    assert_eq!(stretch, [1.0, 1.0]);
}

#[test]
fn source_descriptor_handles_32bit_rtp_wraparound_and_cadence() {
    let mut desc = SourceDescriptor::default();
    let mut rtp = u32::MAX - 2500;
    for _ in 0..6 {
        desc.observe_decoded(7, rtp);
        rtp = rtp.wrapping_add(1500); // 60 FPS @ 90 kHz
    }
    assert_eq!(desc.cadence, TransportCadence::Fps60);
    assert!((desc.estimated_fps.unwrap() - 60.0).abs() < 0.1);

    // 缺帧跨度 3 帧触发 source_gap 计数但不误切 30 FPS
    let gap = desc.observe_decoded(7, rtp.wrapping_add(4500));
    assert!(gap.source_gap);
    assert_eq!(desc.source_gap_count, 1);
    assert_eq!(desc.cadence, TransportCadence::Fps60);
}

#[test]
fn display_clock_requires_3_samples_and_presentation_clock_calibrates_both_modes() {
    let mut bridge = DisplayClockBridge::default();
    bridge.reset(120);
    bridge.observe(100.0, 108.333);
    bridge.observe(108.333, 116.666);
    assert_eq!(bridge.refresh_hz(110.0), 0);
    bridge.observe(116.666, 125.0);
    assert_eq!(bridge.refresh_hz(120.0), 120);
    // 超过 250 ms 过期
    assert_eq!(bridge.refresh_hz(400.0), 0);

    let mut pclock = PresentationClock::default();
    for (req, pres) in [(10.0, 34.0), (26.0, 50.2), (42.0, 65.8), (58.0, 82.0)] {
        pclock.observe(req, pres);
    }
    assert!((pclock.advance_ms() - 24.0).abs() < 0.5);
    // 切换全屏直显后重置并重学 ~7.7 ms 尾段
    pclock.reset();
    for (req, pres) in [(100.0, 107.6), (116.0, 123.7), (132.0, 139.8)] {
        pclock.observe(req, pres);
    }
    assert!((pclock.advance_ms() - 7.7).abs() < 0.2);
}

#[test]
fn cost_window_retains_confirmed_value_on_staleness_and_memory_budget_releases_on_drop() {
    let mut win = CostWindow::default();
    for i in 0..8 {
        win.observe(1.5 + (i as f64) * 0.1, 100.0 + (i as f64) * 80.0);
    }
    let fresh = win.estimate(700.0, 9.9, 1_000.0);
    assert!((2.0..=2.3).contains(&fresh), "unexpected fresh p95={fresh}");
    // 超过 1 秒后仍保留上次确认值，避免周期性回退到 initial 触发震荡
    let stale = win.estimate(5_000.0, 9.9, 1_000.0);
    assert_eq!(stale, fresh);

    let budget = MemoryBudget::new(1024);
    {
        let lease1 = budget.try_reserve(600).expect("lease1");
        assert!(budget.try_reserve(500).is_none());
        let lease2 = budget.try_reserve(424).expect("lease2");
        assert_eq!(budget.allocated_bytes(), 1024);
        assert_eq!(lease1.bytes() + lease2.bytes(), 1024);
    }
    assert_eq!(budget.allocated_bytes(), 0);
}

#[test]
fn ingress_window_supports_latest_only_and_pinned_4_slot_rtp_window() {
    let mut latest = FrameHistoryWindow::new(IngressWindowMode::LatestOnly);
    assert!(latest.push(1500, "A").is_none());
    assert_eq!(latest.push(3000, "B"), Some("A"));
    assert_eq!(latest.overwritten_count, 1);

    let mut fg = FrameHistoryWindow::new(IngressWindowMode::OrderedRtpWindow { capacity: 4 });
    fg.push(1500, "A");
    fg.push(3000, "B");
    fg.push(4500, "C");
    fg.push(6000, "D");
    fg.pin_rtp(1500, true);
    fg.pin_rtp(3000, true);
    // 满载入队 E：保住 pinned 的 A、B，淘汰最旧未 pinned 的 C
    let evicted = fg.push(7500, "E");
    assert_eq!(evicted, Some("C"));
    assert_eq!(fg.rtps(), vec![1500, 3000, 6000, 7500]);
}

#[test]
fn scheduler_tracks_epochs_overlay_switch_and_receipts() {
    let mut sch = UnifiedPresentationScheduler::new(42);
    assert_eq!(sch.epochs.session, 42);
    assert!(sch.set_overlay_visible(false));
    assert!(!sch.set_overlay_visible(false));
    assert_eq!(sch.epochs.display_clock, 2);

    let mut cfg = NativeVideoRenderConfig::default();
    cfg.debanding = true;
    cfg.sharpness = 4;
    assert!(sch.update_config(cfg.clone()).is_some());
    assert_eq!(sch.epochs.effect, 2);
    assert!(sch.update_config(cfg).is_none());

    let mut r1 = PresentReceipt {
        ssrc: 9,
        rtp: 1500,
        width: 1920,
        height: 1080,
        submitted: 100.0,
        gpu_completed: 101.2,
        presented: 124.0,
        ..Default::default()
    };
    sch.observe_receipt(&mut r1);
    assert_eq!(r1.format_epoch, 1);
    assert_eq!(r1.effect_epoch, 2);
    assert_eq!(r1.display_clock_epoch, 2);

    // 动态切到 1440p 仅递增 format_epoch
    let mut r2 = PresentReceipt {
        ssrc: 9,
        rtp: 3000,
        width: 2560,
        height: 1440,
        submitted: 116.7,
        gpu_completed: 118.0,
        presented: 140.5,
        ..Default::default()
    };
    sch.observe_receipt(&mut r2);
    assert_eq!(r2.format_epoch, 2);
    assert_eq!(sch.epochs.format, 2);
}

#[test]
fn sr_target_activates_only_on_upscale_within_budget() {
    let mut cfg = NativeVideoRenderConfig::default();
    cfg.super_resolution_enabled = true;
    cfg.super_resolution_output_width = Some(2560);
    cfg.super_resolution_output_height = Some(1440);
    let plan = FrameExecutionPlan::compile(&cfg, 3);
    assert_eq!(plan.passes, 3);

    // 720p -> 1440p 允许激活，RGBA16F 占用 = (1280*720 + 2560*1440)*8 = 36,864,000 B
    let (w, h, bytes) = resolve_sr_target(1280, 720, 2560, 1440, &plan.params).expect("sr active");
    assert_eq!((w, h), (2560, 1440));
    assert_eq!(bytes, (1280 * 720 + 2560 * 1440) * 8);

    // 1440p 源播在 1440p 目标（无需放大）自动跳过 SR，保持 0 中间纹理单 Pass
    assert!(resolve_sr_target(2560, 1440, 2560, 1440, &plan.params).is_none());

    // 超出硬显存预算自动退回单 Pass
    let tight = FrameExecutionPlan::compile_with_budget(&cfg, 4, 8 * 1024 * 1024);
    assert!(resolve_sr_target(1280, 720, 2560, 1440, &tight.params).is_none());
}

#[test]
fn sr_auto_fit_preserves_aspect_and_caps_at_4k_and_projects_diagnostics() {
    let mut cfg = NativeVideoRenderConfig::default();
    cfg.super_resolution_enabled = true;
    // 未指定固定输出宽高时按目标 drawable 与画幅模式保持源纵横比
    let plan = FrameExecutionPlan::compile(&cfg, 5);
    let (w, h, _) = resolve_sr_target(1280, 720, 3000, 1440, &plan.params).expect("contain fit");
    assert_eq!((w, h), (2560, 1440));

    // 超大 5K 窗口自动封顶 4K (3840x2160)
    let (w4k, h4k, _) = resolve_sr_target(1920, 1080, 5120, 2880, &plan.params).expect("4k cap");
    assert_eq!((w4k, h4k), (3840, 2160));

    // 校验跨 FFI 布局字节数与 macos.h 对齐
    assert_eq!(std::mem::size_of::<PresentReceipt>(), 112);
    assert_eq!(std::mem::size_of::<ShaderRenderParams>(), 104);

    // 校验调度器投影 sr_active_backend 与显存占用
    let mut sch = UnifiedPresentationScheduler::new(1);
    let mut r = PresentReceipt {
        rtp: 90_000,
        ssrc: 1,
        width: 1280,
        height: 720,
        submitted: 100.0,
        gpu_completed: 102.0,
        presented: 108.0,
        sr_active: 1,
        allocated_texture_bytes: 73_728_000,
        ..Default::default()
    };
    sch.observe_receipt(&mut r);
    let diag = sch.diagnostics(110.0);
    assert_eq!(diag.sr_active_backend, "metalfx");
    assert_eq!(diag.allocated_texture_bytes, 73_728_000);

    r.sr_active = 2;
    sch.observe_receipt(&mut r);
    assert_eq!(sch.diagnostics(115.0).sr_active_backend, "fsr1");

    r.sr_active = 0;
    r.allocated_texture_bytes = 0;
    sch.observe_receipt(&mut r);
    let diag_off = sch.diagnostics(120.0);
    assert_eq!(diag_off.sr_active_backend, "off");
    assert_eq!(diag_off.allocated_texture_bytes, 0);
}
