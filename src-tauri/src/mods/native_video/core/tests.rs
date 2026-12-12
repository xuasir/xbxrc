use super::{
    budget::{CostWindow, MemoryBudget},
    clock::{DisplayClockBridge, PresentationClock},
    frame_generation::{
        fixed_hold_ms, resolve_fg_work_size, BudgetGovernor, FrameGenerationMode, PlayoutFrameKind,
        GOVERNOR_DOWNGRADE_WINDOW_MS, GOVERNOR_UPGRADE_WINDOW_MS,
    },
    ingress::{FrameHistoryWindow, IngressWindowMode},
    render_plan::{
        compute_aspect_scale, precompute_color_affine, resolve_sr_target, FrameExecutionPlan,
    },
    scheduler::{SchedulerMode, UnifiedPresentationScheduler},
    source_descriptor::{SourceDescriptor, TransportCadence},
};
use crate::mods::native_video::types::{
    FrameGenerationPreset, FrameGenerationResolution, NativeVideoRenderConfig, PresentReceipt,
    ShaderRenderParams, SharpeningAlgorithm, VideoFitMode, SHADER_FLAG_COLOR,
    SHADER_FLAG_DEBANDING, SHADER_FLAG_DITHER, SHADER_FLAG_FG,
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
    assert_eq!(std::mem::size_of::<PresentReceipt>(), 128);
    assert_eq!(std::mem::size_of::<ShaderRenderParams>(), 120);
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

fn seed_display_clock(sch: &mut UnifiedPresentationScheduler, hz: u32, start_ms: f64) {
    let interval = 1000.0 / f64::from(hz);
    sch.display_clock.reset(hz);
    for i in 0..4 {
        let ts = start_ms + f64::from(i) * interval;
        sch.display_clock.observe(ts, ts + interval);
    }
    sch.epochs.display_clock = sch.display_clock.snapshot().epoch;
}

#[test]
fn fg_fixed_playout_30to60_and_60to120_wraparound_and_clean_disable() {
    // 1) 30 -> 60 @ 60 Hz，覆盖 32-bit RTP 回绕
    let mut sch = UnifiedPresentationScheduler::new(10);
    seed_display_clock(&mut sch, 60, 0.0);
    let mut cfg = NativeVideoRenderConfig::default();
    cfg.frame_generation_enabled = true;
    cfg.frame_generation_preset = Some("balanced".to_owned());
    cfg.frame_generation_resolution = Some("auto".to_owned());
    let plan = sch.update_config(cfg.clone()).expect("fg enabled");
    assert_ne!(plan.params.flags & SHADER_FLAG_FG, 0);
    assert_eq!(plan.params.fg_hold_slots, 2);
    assert_eq!(plan.params.fg_work_height, 540); // Auto 冷启动从 540p 起步

    let mut rtp = u32::MAX - 5000;
    let mut t_ms = 50.0;
    let mut generated_count = 0usize;
    let mut last_target = 0.0f64;
    for _ in 0..12 {
        sch.display_clock.observe(t_ms, t_ms + 1000.0 / 60.0);
        let admitted = sch.admit_decoded_frame(1, rtp, 1920, 1080, t_ms);
        if admitted.mode == FrameGenerationMode::Fps30To60 {
            assert_eq!(
                sch.mode,
                SchedulerMode::FixedPlayout {
                    hold_slots: 2,
                    target_fps: 60
                }
            );
            assert_eq!(
                sch.fg_ingress.mode(),
                IngressWindowMode::OrderedRtpWindow { capacity: 4 }
            );
            if let Some(g) = admitted.generated_ticket {
                assert_eq!(g.kind, PlayoutFrameKind::Generated);
                assert_eq!(g.work_height, 540);
                assert!(g.target_present_ms > last_target);
                assert!(g.target_present_ms < admitted.original_ticket.target_present_ms);
                assert!(admitted.prepare_job.is_some());
                generated_count += 1;
            }
            last_target = admitted.original_ticket.target_present_ms;
        }
        // 消费所有到期票据，保证顺序递增
        while let Some(ticket) = sch.pop_due_ticket(t_ms + 100.0) {
            assert!(ticket.target_present_ms > 0.0);
        }
        rtp = rtp.wrapping_add(3000); // 30 FPS @ 90 kHz
        t_ms += 33.333_333;
    }
    assert!(
        generated_count >= 5,
        "expected generated tickets in 30->60, got {generated_count}"
    );

    // 2) 60 -> 120 @ 144 Hz（非整倍高刷通过分数余量适配）
    let mut sch120 = UnifiedPresentationScheduler::new(11);
    seed_display_clock(&mut sch120, 144, 0.0);
    cfg.frame_generation_preset = Some("lowLatency".to_owned());
    cfg.frame_generation_resolution = Some("720p".to_owned());
    sch120.update_config(cfg.clone());
    assert!(
        (fixed_hold_ms(
            FrameGenerationPreset::LowLatency,
            FrameGenerationMode::Fps60To120
        ) - 8.3333)
            .abs()
            < 0.05
    );

    let mut rtp60 = 90_000u32;
    let mut t60 = 40.0;
    let mut gen120 = 0usize;
    for _ in 0..14 {
        sch120.display_clock.observe(t60, t60 + 1000.0 / 144.0);
        let admitted = sch120.admit_decoded_frame(2, rtp60, 2560, 1440, t60);
        if admitted.mode == FrameGenerationMode::Fps60To120 {
            if let Some(g) = admitted.generated_ticket {
                assert_eq!(g.work_height, 720);
                assert!(g.target_present_ms < admitted.original_ticket.target_present_ms);
                gen120 += 1;
            }
        }
        while sch120.pop_due_ticket(t60 + 40.0).is_some() {}
        rtp60 = rtp60.wrapping_add(1500);
        t60 += 16.666_667;
    }
    assert!(
        gen120 >= 6,
        "expected generated tickets in 60->120, got {gen120}"
    );

    // 3) 关闭帧生成 1 帧内恢复零前瞻 DirectImmediate + 1 槽 LatestOnly
    cfg.frame_generation_enabled = false;
    let off_plan = sch120.update_config(cfg).expect("disable fg");
    assert_eq!(off_plan.params.fg_enabled, 0);
    assert_eq!(
        sch120.mode,
        SchedulerMode::DirectImmediate { max_in_flight: 2 }
    );
    assert_eq!(sch120.fg_ingress.mode(), IngressWindowMode::LatestOnly);
    let direct = sch120.admit_decoded_frame(2, rtp60.wrapping_add(1500), 2560, 1440, t60 + 16.67);
    assert_eq!(direct.mode, FrameGenerationMode::Off);
    assert!(direct.generated_ticket.is_none());
    assert!((direct.original_ticket.target_present_ms - (t60 + 16.67)).abs() < 1e-6);
}

#[test]
fn fg_bidirectional_reanchor_scene_cut_and_format_switch() {
    let mut sch = UnifiedPresentationScheduler::new(12);
    seed_display_clock(&mut sch, 60, 0.0);
    let mut cfg = NativeVideoRenderConfig::default();
    cfg.frame_generation_enabled = true;
    cfg.frame_generation_preset = Some("balanced".to_owned());
    cfg.frame_generation_resolution = Some("1080p".to_owned());
    sch.update_config(cfg);

    let mut rtp = 3000u32;
    let mut t = 50.0;
    for _ in 0..6 {
        sch.display_clock.observe(t, t + 1000.0 / 60.0);
        sch.admit_decoded_frame(5, rtp, 1920, 1080, t);
        while sch.pop_due_ticket(t + 100.0).is_some() {}
        rtp += 3000;
        t += 33.333_333;
    }

    // 模拟 450 ms 交付停顿（仍在 500 ms 连续窗内，RTP 落后于最早可提交时刻 -> Behind 重定锚）
    t += 420.0;
    sch.display_clock.observe(t, t + 1000.0 / 60.0);
    let behind = sch.admit_decoded_frame(5, rtp, 1920, 1080, t);
    assert!(behind.timeline.expect("timeline").reanchored);
    assert!(sch.fg_reanchor_behind_count >= 1);
    assert!(behind.generated_ticket.is_none()); // 重定锚帧直通原帧不强插

    // 恢复正常一帧后，再模拟突发超前（RTP 步进 240 ms 但仅过 16 ms -> Ahead 重定锚）
    rtp += 3000;
    t += 33.333_333;
    sch.display_clock.observe(t, t + 1000.0 / 60.0);
    let normal = sch.admit_decoded_frame(5, rtp, 1920, 1080, t);
    let gen_ticket = normal.generated_ticket.expect("normal pair generates");
    // 场景切换：跳过 G 票据，不拖垮重定锚原帧与当前原帧 B
    assert!(sch.skip_generated_ticket(gen_ticket.ticket_id, true));
    assert_eq!(sch.fg_scene_cut_count, 1);
    let popped_prev = sch
        .pop_due_ticket(t + 200.0)
        .expect("reanchored original still presentable");
    assert_eq!(popped_prev.kind, PlayoutFrameKind::Original);
    assert_eq!(popped_prev.rtp, rtp - 3000);
    let popped = sch
        .pop_due_ticket(t + 200.0)
        .expect("original B still presentable");
    assert_eq!(popped.kind, PlayoutFrameKind::Original);
    assert_eq!(popped.rtp, rtp);
    rtp += 27_000;
    t += 10.0;
    sch.display_clock.observe(t, t + 1000.0 / 60.0);
    let ahead = sch.admit_decoded_frame(5, rtp, 1920, 1080, t);
    assert!(ahead.timeline.expect("ahead timeline").reanchored);
    assert!(sch.fg_reanchor_ahead_count >= 1);

    // 动态切分辨率：仅递增 format_epoch，首张新分辨率原帧不生成脏帧对
    rtp += 3000;
    t += 33.333_333;
    let prev_format_epoch = sch.epochs.format;
    sch.display_clock.observe(t, t + 1000.0 / 60.0);
    let resized = sch.admit_decoded_frame(5, rtp, 1280, 720, t);
    assert_eq!(sch.epochs.format, prev_format_epoch + 1);
    assert!(resized.generated_ticket.is_none());
}

#[test]
fn fg_governor_3s_downgrade_5s_upgrade_forced_degrade_and_receipt_separation() {
    // 校验工作尺寸对齐逻辑
    assert_eq!(resolve_fg_work_size(1920, 1080, 720), Some((1280, 720)));
    assert_eq!(resolve_fg_work_size(1280, 720, 1080), Some((1280, 720))); // 手动档受源高度封顶
    assert_eq!(resolve_fg_work_size(1920, 1080, 0), None);

    let mut gov = BudgetGovernor::default();
    gov.reset_for_config(FrameGenerationResolution::Auto);
    assert_eq!(
        gov.effective_work_height(FrameGenerationResolution::Auto, 1080),
        540
    );

    // 连续 5s 健康 -> 从 540p 升至 720p，再 5s 升至 1080p
    assert!(!gov.observe(0.0, 2.0, 8.0, false, FrameGenerationResolution::Auto));
    assert!(gov.observe(
        GOVERNOR_UPGRADE_WINDOW_MS + 10.0,
        2.0,
        8.0,
        false,
        FrameGenerationResolution::Auto
    ));
    assert_eq!(
        gov.effective_work_height(FrameGenerationResolution::Auto, 1080),
        720
    );
    assert!(!gov.observe(6_000.0, 2.5, 8.0, false, FrameGenerationResolution::Auto));
    assert!(gov.observe(
        6_000.0 + GOVERNOR_UPGRADE_WINDOW_MS + 10.0,
        2.5,
        8.0,
        false,
        FrameGenerationResolution::Auto
    ));
    assert_eq!(
        gov.effective_work_height(FrameGenerationResolution::Auto, 1080),
        1080
    );

    // 连续 3s 超预算 -> 1080 -> 720 -> 540 -> SourceOnly(0)
    assert!(!gov.observe(12_000.0, 11.0, 8.0, false, FrameGenerationResolution::Auto));
    assert!(gov.observe(
        12_000.0 + GOVERNOR_DOWNGRADE_WINDOW_MS + 10.0,
        11.0,
        8.0,
        false,
        FrameGenerationResolution::Auto
    ));
    assert_eq!(
        gov.effective_work_height(FrameGenerationResolution::Auto, 1080),
        720
    );

    // 校验 Scheduler 中原帧与生成帧回执严格分离，且强制降级立即可用
    let mut sch = UnifiedPresentationScheduler::new(13);
    seed_display_clock(&mut sch, 60, 0.0);
    let mut cfg = NativeVideoRenderConfig::default();
    cfg.frame_generation_enabled = true;
    cfg.frame_generation_resolution = Some("auto".to_owned());
    sch.update_config(cfg);

    let mut rtp = 3000u32;
    let mut t = 100.0;
    for _ in 0..6 {
        let mut orig = PresentReceipt {
            rtp,
            ssrc: 9,
            width: 1920,
            height: 1080,
            submitted: t,
            gpu_completed: t + 1.5,
            presented: t + 18.0,
            frame_kind: 0,
            ..Default::default()
        };
        sch.observe_receipt(&mut orig);
        let mut gen = PresentReceipt {
            rtp,
            ssrc: 9,
            width: 1920,
            height: 1080,
            submitted: t + 8.0,
            gpu_completed: t + 10.0,
            presented: t + 26.0,
            frame_kind: 1,
            fg_work_height: 540,
            fg_gpu_ms: 2.0,
            ..Default::default()
        };
        sch.observe_receipt(&mut gen);
        rtp += 3000;
        t += 33.333_333;
    }
    let diag = sch.diagnostics(t);
    assert!(diag.fg_enabled);
    assert_eq!(diag.fg_original_presented_count, 6);
    assert_eq!(diag.fg_generated_presented_count, 6);
    // 生成帧绝不污染源帧率估算（保持 ~30 FPS 而非 60 FPS）
    assert!((diag.source_fps_estimate.unwrap() - 30.0).abs() < 1.0);

    // 强制降级后进入 SourceOnly 且触发参数脏标记
    sch.set_forced_fg_degraded(true);
    let dirty = sch
        .take_dirty_shader_params()
        .expect("dirty after forced degrade");
    assert_eq!(dirty.fg_degrade_level, 3);
    assert_eq!(dirty.fg_work_height, 0);
}

#[test]
fn fg_source_only_reopens_after_cooldown_on_original_receipts() {
    let mut sch = UnifiedPresentationScheduler::new(14);
    let mut cfg = NativeVideoRenderConfig::default();
    cfg.frame_generation_enabled = true;
    cfg.frame_generation_resolution = Some("auto".to_owned());
    sch.update_config(cfg);
    assert!(!sch
        .fg_governor
        .observe(100.0, 6.0, 4.6, false, FrameGenerationResolution::Auto));
    assert!(sch
        .fg_governor
        .observe(3_100.0, 6.0, 4.6, false, FrameGenerationResolution::Auto));
    assert_eq!(sch.effective_shader_params().fg_work_height, 0);
    seed_display_clock(&mut sch, 120, 8_100.0);
    for i in 0..6 {
        let now = 8_100.0 + f64::from(i) * (1000.0 / 60.0);
        sch.display_clock.observe(now, now + (1000.0 / 120.0));
        let mut original = PresentReceipt {
            rtp: 1500 * (i + 1),
            ssrc: 1,
            width: 2560,
            height: 1440,
            submitted: now - 2.0,
            gpu_completed: now - 1.0,
            presented: now,
            ..Default::default()
        };
        sch.observe_receipt(&mut original);
    }
    let params = sch
        .take_dirty_shader_params()
        .expect("probe must refresh platform params");
    assert_eq!(params.fg_work_height, 540);
    assert_eq!(params.fg_degrade_level, 2);
    // 原帧只开启探测；两份真实合格生成回执才能恢复持续工作。
    assert_eq!(sch.fg_governor.upgrade_count, 0);
    let mut missing_cost = PresentReceipt {
        rtp: 9000,
        ssrc: 1,
        width: 2560,
        height: 1440,
        frame_kind: 1,
        submitted: 8_218.0,
        gpu_completed: 8_219.0,
        presented: 8_220.0,
        target: 8_220.0,
        fg_work_height: 540,
        fg_gpu_ms: 0.0,
        ..Default::default()
    };
    sch.observe_receipt(&mut missing_cost);
    assert!(sch.fg_governor.is_source_only());
    assert_eq!(sch.fg_governor.upgrade_count, 0);
    assert!(sch
        .fg_governor
        .tick_recovery(13_220.0, true, FrameGenerationResolution::Auto));
    for i in 0..2 {
        let now = 13_240.0 + f64::from(i) * 16.7;
        let mut generated = PresentReceipt {
            rtp: 9000,
            ssrc: 1,
            width: 2560,
            height: 1440,
            frame_kind: 1,
            submitted: now - 3.0,
            gpu_completed: now - 1.0,
            presented: now,
            target: now,
            fg_work_height: 540,
            fg_gpu_ms: 2.0,
            ..Default::default()
        };
        sch.observe_receipt(&mut generated);
    }
    assert_eq!(sch.fg_governor.upgrade_count, 1);
    assert_eq!(sch.diagnostics(13_260.0).fg_generated_presented_count, 3);
    assert_eq!(sch.diagnostics(13_260.0).fg_generated_failed_count, 0);
    assert_eq!(sch.diagnostics(13_260.0).fg_last_gpu_ms, 2.0);
}

#[test]
fn fg_source_only_probe_rejects_missing_cost_overrun_and_timeout() {
    for (cost, missed) in [(0.0, false), (f64::NAN, false), (6.0, false), (2.0, true)] {
        let mut gov = BudgetGovernor::default();
        gov.reset_for_config(FrameGenerationResolution::Auto);
        gov.observe(100.0, 6.0, 4.6, false, FrameGenerationResolution::Auto);
        gov.observe(3_100.0, 6.0, 4.6, false, FrameGenerationResolution::Auto);
        assert!(!gov.tick_recovery(8_099.0, true, FrameGenerationResolution::Auto));
        assert!(gov.tick_recovery(8_100.0, true, FrameGenerationResolution::Auto));
        assert!(gov.observe(8_120.0, cost, 4.6, missed, FrameGenerationResolution::Auto));
        assert!(gov.is_source_only());
        assert!(!gov.tick_recovery(13_119.0, true, FrameGenerationResolution::Auto));
        assert!(gov.tick_recovery(13_120.0, true, FrameGenerationResolution::Auto));
        assert!(gov.tick_recovery(13_370.0, true, FrameGenerationResolution::Auto));
        assert!(gov.is_source_only());
        gov.set_forced_degraded(true);
        assert!(!gov.tick_recovery(20_000.0, true, FrameGenerationResolution::Auto));
        assert_eq!(
            gov.effective_work_height(FrameGenerationResolution::Auto, 1440),
            0
        );
    }
}
