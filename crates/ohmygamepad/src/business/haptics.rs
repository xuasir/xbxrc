//! 四通道震动曲线、官方 startDelayMs/durationMs/repeat 调度器、DualSense 自适应扳机转译与 LED 状态。

use crate::types::{
    clamp_button, DeviceFamily, PowerState, RumbleEffect, VibrationChannels, VibrationStrength,
};

#[derive(Clone, Copy, Debug)]
struct CurvePreset {
    handle_scale: f32,
    handle_gamma: f32,
    trigger_scale: f32,
    trigger_gamma: f32,
}

fn preset_for(strength: VibrationStrength) -> CurvePreset {
    match strength {
        VibrationStrength::Realistic => CurvePreset {
            handle_scale: 0.66,
            handle_gamma: 1.32,
            trigger_scale: 0.58,
            trigger_gamma: 1.26,
        },
        VibrationStrength::Enhanced => CurvePreset {
            handle_scale: 0.82,
            handle_gamma: 1.18,
            trigger_scale: 0.74,
            trigger_gamma: 1.14,
        },
        VibrationStrength::Full => CurvePreset {
            handle_scale: 1.0,
            handle_gamma: 1.0,
            trigger_scale: 1.0,
            trigger_gamma: 1.0,
        },
    }
}

/// 按四通道独立档位应用非线性震动曲线（对齐前端 `gameRumbleEffect`）。
pub fn scale_game_rumble(
    effect: RumbleEffect,
    fallback_strength: VibrationStrength,
    channels: Option<VibrationChannels>,
) -> RumbleEffect {
    let ch = channels.unwrap_or_else(|| VibrationChannels::uniform(fallback_strength));
    let scale_motor = |value: f32, is_trigger: bool, strength: VibrationStrength| -> f32 {
        let p = preset_for(strength);
        let base = clamp_button(value);
        if base <= 0.0 {
            return 0.0;
        }
        let (gamma, scale) = if is_trigger {
            (p.trigger_gamma, p.trigger_scale)
        } else {
            (p.handle_gamma, p.handle_scale)
        };
        base.powf(gamma) * scale
    };

    RumbleEffect {
        start_delay_ms: effect.start_delay_ms,
        duration_ms: effect.duration_ms,
        strong_magnitude: scale_motor(effect.strong_magnitude, false, ch.left_grip),
        weak_magnitude: scale_motor(effect.weak_magnitude, false, ch.right_grip),
        left_trigger: scale_motor(effect.left_trigger, true, ch.left_trigger),
        right_trigger: scale_motor(effect.right_trigger, true, ch.right_trigger),
        repeat: effect.repeat,
    }
}

/// DualSense 自适应扳机单侧效果模式。
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum AdaptiveTriggerEffect {
    #[default]
    Off,
    /// 将 Xbox 扳机震动转译为 DualSense 连续脉冲振动。
    Vibration {
        position: u8,
        amplitude: u8,
        frequency: u8,
    },
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct AdaptiveTriggersState {
    pub left: AdaptiveTriggerEffect,
    pub right: AdaptiveTriggerEffect,
}

impl AdaptiveTriggersState {
    pub fn off() -> Self {
        Self::default()
    }
}

/// 将 Xbox 扳机震动（0.0..=1.0）转译为 DualSense 自适应扳机振动效果。
pub fn translate_trigger_rumble_to_adaptive(
    left_trigger: f32,
    right_trigger: f32,
    enabled: bool,
) -> AdaptiveTriggersState {
    if !enabled {
        return AdaptiveTriggersState::off();
    }
    let map_side = |intensity: f32| -> AdaptiveTriggerEffect {
        let v = clamp_button(intensity);
        if v < 0.04 {
            return AdaptiveTriggerEffect::Off;
        }
        // 起始位设在轻触行程（position=1），振幅 1..8，频率 22..52 Hz 模拟马达震感。
        let amplitude = ((v * 8.0).round() as u8).clamp(1, 8);
        let frequency = (22.0 + v * 30.0).round() as u8;
        AdaptiveTriggerEffect::Vibration {
            position: 1,
            amplitude,
            frequency,
        }
    };
    AdaptiveTriggersState {
        left: map_side(left_trigger),
        right: map_side(right_trigger),
    }
}

/// 控制器 LED 状态（用于 DualSense / DS4）。
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct LedColor {
    pub r: u8,
    pub g: u8,
    pub b: u8,
    /// DualSense 5 颗玩家灯位掩码（bit0..bit4）。
    pub player_leds: u8,
}

impl LedColor {
    pub const OFF: Self = Self {
        r: 0,
        g: 0,
        b: 0,
        player_leds: 0,
    };
}

/// 根据设备状态和偏好推导 LED 反馈颜色。
pub fn derive_led_color(
    family: DeviceFamily,
    enabled: bool,
    connected: bool,
    streaming: bool,
    power_state: PowerState,
    battery_percent: Option<u8>,
) -> LedColor {
    if !enabled || !connected || !family.is_sony() {
        return LedColor::OFF;
    }
    // 玩家 1 指示灯（DualSense 中央灯 0x04）。
    let player_leds = if family.is_dualsense() { 0x04 } else { 0x00 };

    if matches!(power_state, PowerState::OnBattery) && battery_percent.is_some_and(|pct| pct <= 15)
    {
        // 低电告警：柔和琥珀红
        return LedColor {
            r: 0x38,
            g: 0x10,
            b: 0x00,
            player_leds,
        };
    }
    if matches!(power_state, PowerState::Charging) {
        // 充电中：柔和暖橙
        return LedColor {
            r: 0x2A,
            g: 0x16,
            b: 0x00,
            player_leds,
        };
    }
    if streaming {
        // 串流游玩中：Xbox 翡翠绿低亮灯条
        return LedColor {
            r: 0x06,
            g: 0x2C,
            b: 0x12,
            player_leds,
        };
    }
    // 已连接待机：柔和冰蓝
    LedColor {
        r: 0x04,
        g: 0x18,
        b: 0x34,
        player_leds,
    }
}

/// 调度器待派发给底层驱动的震动命令。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct DispatchedRumble {
    pub device_id_hash: u64,
    pub effect: RumbleEffect,
    pub is_stop: bool,
}

#[derive(Clone, Debug)]
struct ActiveSchedule {
    generation: u64,
    device_id: String,
    playback: RumbleEffect,
    interval_ms: u64,
    remaining_repeats: u16,
    next_fire_at_ms: u64,
    stop_at_ms: Option<u64>,
}

/// 官方游戏震动调度器：支持 `startDelayMs`、`durationMs`、`repeat`、世代取消与自动停震。
#[derive(Clone, Debug, Default)]
pub struct RumbleScheduler {
    generation: u64,
    active: Option<ActiveSchedule>,
}

impl RumbleScheduler {
    /// 排入一条新的游戏震动；立即取消旧世代。若 `startDelayMs == 0` 返回立即可派发的单次效果。
    pub fn schedule(
        &mut self,
        device_id: String,
        effect: RumbleEffect,
        now_ms: u64,
    ) -> Option<(String, RumbleEffect)> {
        self.generation = self.generation.wrapping_add(1);
        let delay = u64::from(effect.start_delay_ms);
        let duration = u64::from(effect.duration_ms);
        let repeat = u16::from(effect.repeat);
        let playback = RumbleEffect {
            start_delay_ms: 0,
            duration_ms: effect.duration_ms,
            strong_magnitude: clamp_button(effect.strong_magnitude),
            weak_magnitude: clamp_button(effect.weak_magnitude),
            left_trigger: clamp_button(effect.left_trigger),
            right_trigger: clamp_button(effect.right_trigger),
            repeat: 0,
        };

        let interval_ms = duration.saturating_add(delay).max(1);
        if delay == 0 {
            let stop_at_ms = if duration > 0 {
                Some(now_ms.saturating_add(duration))
            } else {
                None
            };
            if repeat > 0 {
                self.active = Some(ActiveSchedule {
                    generation: self.generation,
                    device_id: device_id.clone(),
                    playback,
                    interval_ms,
                    remaining_repeats: repeat,
                    next_fire_at_ms: now_ms.saturating_add(interval_ms),
                    stop_at_ms,
                });
            } else if stop_at_ms.is_some() {
                self.active = Some(ActiveSchedule {
                    generation: self.generation,
                    device_id: device_id.clone(),
                    playback,
                    interval_ms,
                    remaining_repeats: 0,
                    next_fire_at_ms: u64::MAX,
                    stop_at_ms,
                });
            } else {
                self.active = None;
            }
            Some((device_id, playback))
        } else {
            self.active = Some(ActiveSchedule {
                generation: self.generation,
                device_id,
                playback,
                interval_ms,
                // 首次延迟触发也计入待触发次数（1 + repeat）
                remaining_repeats: repeat.saturating_add(1),
                next_fire_at_ms: now_ms.saturating_add(delay),
                stop_at_ms: None,
            });
            None
        }
    }

    /// 推进调度器时钟，返回此刻应触发的震动或归零停震指令。
    pub fn tick(&mut self, now_ms: u64) -> Vec<(String, Option<RumbleEffect>)> {
        let mut actions = Vec::new();
        let Some(mut sched) = self.active.take() else {
            return actions;
        };
        if sched.generation != self.generation {
            return actions;
        }

        // 先检查是否到了下一次重复触发点
        if sched.remaining_repeats > 0 && now_ms >= sched.next_fire_at_ms {
            actions.push((sched.device_id.clone(), Some(sched.playback)));
            sched.remaining_repeats -= 1;
            let duration = u64::from(sched.playback.duration_ms);
            sched.stop_at_ms = if duration > 0 {
                Some(now_ms.saturating_add(duration))
            } else {
                None
            };
            if sched.remaining_repeats > 0 {
                sched.next_fire_at_ms = now_ms.saturating_add(sched.interval_ms);
            } else {
                sched.next_fire_at_ms = u64::MAX;
            }
            if sched.remaining_repeats > 0 || sched.stop_at_ms.is_some() {
                self.active = Some(sched);
            }
            return actions;
        }

        // 再检查当前脉冲是否已到期需要自动停震
        if let Some(stop_at) = sched.stop_at_ms {
            if now_ms >= stop_at {
                actions.push((sched.device_id.clone(), None));
                sched.stop_at_ms = None;
            }
        }

        if sched.remaining_repeats > 0 || sched.stop_at_ms.is_some() {
            self.active = Some(sched);
        }
        actions
    }

    pub fn cancel(&mut self) -> Option<String> {
        self.generation = self.generation.wrapping_add(1);
        self.active.take().map(|s| s.device_id)
    }

    pub fn has_pending(&self) -> bool {
        self.active.is_some()
    }
}
