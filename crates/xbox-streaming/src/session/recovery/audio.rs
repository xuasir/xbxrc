use super::{RuntimeSupervisionSample, SOFT_WINDOW_MS, STABLE_WINDOW_MS};
use serde::{Deserialize, Serialize};
use std::collections::VecDeque;

const AUDIO_TARGET_MS: u64 = 40;
const EFFECT_WINDOW_MS: u64 = 5000;
const MINIMUM_HELD_EFFECT_WINDOW_MS: u64 = 15000;
const RETRY_COOLDOWN_MS: u64 = 5000;
const ATTEMPT_WINDOW_MS: u64 = 60000;
const ATTEMPT_BUDGET: usize = 3;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct RuntimeAudioRecoveryWindow {
    pub coverage_ms: u64,
    pub sample_count: u64,
    pub max_sample_gap_ms: u64,
    pub concealed_ratio: Option<f64>,
    pub max_concealed_ratio: Option<f64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct RuntimeAudioObservation {
    pub identity: String,
    pub generation: u64,
    pub sampled_at_ms: u64,
    pub coverage_ms: u64,
    pub ready: bool,
    pub progress: bool,
    pub hint_supported: bool,
    pub buffer_ms: Option<f64>,
    pub target_ms: Option<f64>,
    pub minimum_ms: Option<f64>,
    pub concealed_ratio: Option<f64>,
    pub window: Option<RuntimeAudioRecoveryWindow>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RuntimeAudioBufferAction {
    pub id: u64,
    pub kind: String,
    pub target_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RuntimeAudioBufferCompletion {
    pub id: u64,
    pub result: String,
    pub identity: String,
    pub generation: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RuntimeAudioBufferDecision {
    pub phase: String,
    pub identity: Option<String>,
    pub generation: u64,
    pub effect: Option<String>,
    pub action: Option<RuntimeAudioBufferAction>,
    pub reason: String,
    pub attempt_count: u64,
    pub retry_armed: bool,
    pub cooldown_remaining_ms: u64,
}

#[derive(Debug, Clone, Default)]
pub(super) struct AudioBufferState {
    identity: Option<(String, u64)>,
    sequence: u64,
    pending: Option<(u64, bool, u64)>,
    last_sample_ms: Option<u64>,
    healthy_since_ms: Option<u64>,
    attempted: bool,
    hinted: bool,
    applied_at_ms: Option<u64>,
    baseline_buffer_ms: f64,
    baseline_concealed: f64,
    effect: Option<String>,
    restore_failed: bool,
    attempts: VecDeque<u64>,
    retry_armed: bool,
    restored_at_ms: Option<u64>,
    soft_concealment_since_ms: Option<u64>,
}

impl AudioBufferState {
    pub fn reset(&mut self) {
        *self = Self {
            sequence: self.sequence,
            ..Self::default()
        };
    }

    pub fn observe(
        &mut self,
        sample: &RuntimeSupervisionSample,
        fresh: bool,
        duplicate: bool,
        network_healthy: bool,
    ) -> RuntimeAudioBufferDecision {
        let now = sample.now_ms;
        let audio = sample.audio_observation.as_ref();
        let mut identity_restore = false;
        if let Some(audio) = audio.filter(|_| fresh && !duplicate) {
            let identity = (audio.identity.clone(), audio.generation);
            if self.identity.as_ref() != Some(&identity) {
                let sequence = self.sequence;
                // 接收统计切换时，先结算原接收器提示，再为新身份累计资格。
                identity_restore =
                    self.hinted || self.pending.is_some_and(|(_, reducing, _)| reducing);
                *self = Self {
                    identity: Some(identity),
                    sequence,
                    hinted: identity_restore,
                    ..Self::default()
                };
            }
        }
        while self
            .attempts
            .front()
            .is_some_and(|at| now.saturating_sub(*at) >= ATTEMPT_WINDOW_MS)
        {
            self.attempts.pop_front();
        }
        if let Some(completion) = &sample.audio_buffer_completion {
            if let Some((id, reducing, _)) = self.pending {
                if id == completion.id
                    && self.identity.as_ref()
                        == Some(&(completion.identity.clone(), completion.generation))
                {
                    self.pending = None;
                    if completion.result == "applied" {
                        self.hinted = reducing;
                        self.applied_at_ms = reducing.then_some(now);
                        if !reducing {
                            self.restored_at_ms = Some(now);
                            self.healthy_since_ms = None;
                        }
                    } else {
                        self.effect = Some("unknown".into());
                        self.applied_at_ms = None;
                        self.restore_failed = !reducing;
                    }
                }
            }
        }
        if duplicate {
            return self.decision("unavailable", "duplicateObservation", None, now);
        }
        if identity_restore {
            return self.restore_decision("unavailable", "identityChanged", now);
        }
        if self
            .pending
            .is_some_and(|(_, _, at)| now.saturating_sub(at) > 1500)
        {
            let (_, reducing, _) = self.pending.take().unwrap();
            self.effect = Some("unknown".into());
            self.hinted |= reducing;
            self.restore_failed = !reducing;
            if reducing {
                return self.restore_decision("unavailable", "actionTimeout", now);
            }
        }
        let ratio_valid =
            |n: Option<f64>| n.is_some_and(|n| n.is_finite() && (0.0..=1.0).contains(&n));
        let valid = audio.is_some_and(|audio| {
            fresh
                && sample.visible
                && !sample.is_closing
                && sample.connection_state == "connected"
                && audio.ready
                && audio.progress
                && !audio.identity.is_empty()
                && audio.identity.len() <= 256
                && audio.coverage_ms > 0
                && audio.coverage_ms <= 1500
                && audio.sampled_at_ms <= now
                && now.saturating_sub(audio.sampled_at_ms) <= 1000
                && audio.buffer_ms.is_some_and(|n| n.is_finite() && n >= 0.0)
                && audio.target_ms.is_some_and(|n| n.is_finite() && n >= 0.0)
                && audio.minimum_ms.is_some_and(|n| n.is_finite() && n >= 0.0)
                && ratio_valid(audio.concealed_ratio)
                && audio.window.as_ref().is_none_or(|window| {
                    window.coverage_ms > 0
                        && window.coverage_ms <= 1500
                        && (1..=32).contains(&window.sample_count)
                        && window.max_sample_gap_ms > 0
                        && window.max_sample_gap_ms <= window.coverage_ms
                        && ratio_valid(window.concealed_ratio)
                        && ratio_valid(window.max_concealed_ratio)
                        && window
                            .max_concealed_ratio
                            .zip(window.concealed_ratio)
                            .is_some_and(|(peak, average)| peak + 1e-9 >= average)
                })
        });
        if !valid {
            self.healthy_since_ms = None;
            self.soft_concealment_since_ms = None;
            if self.hinted && self.pending.is_none() && !self.restore_failed {
                return self.restore_decision("unavailable", "audioObservationUnavailable", now);
            }
            return self.decision("unavailable", "audioObservationUnavailable", None, now);
        }
        let audio = audio.unwrap();
        let buffer = audio.buffer_ms.unwrap();
        let target = audio.target_ms.unwrap();
        let minimum = audio.minimum_ms.unwrap();
        if self
            .last_sample_ms
            .is_some_and(|last| audio.sampled_at_ms <= last)
        {
            self.healthy_since_ms = None;
            self.soft_concealment_since_ms = None;
            if self.hinted && self.pending.is_none() && !self.restore_failed {
                return self.restore_decision("unavailable", "audioSampleNotAdvancing", now);
            }
            return self.decision("unavailable", "audioSampleNotAdvancing", None, now);
        }
        let phase = if buffer > target + 20.0 {
            "catchingUp"
        } else if target > 100.0 {
            "targetHeld"
        } else {
            "stable"
        };
        if self
            .last_sample_ms
            .is_some_and(|last| audio.sampled_at_ms.saturating_sub(last) > 1500)
        {
            self.healthy_since_ms = None;
            self.soft_concealment_since_ms = None;
        }
        self.last_sample_ms = Some(audio.sampled_at_ms);
        if self.pending.is_some() {
            return self.decision(phase, "actionPending", None, now);
        }
        if self.restore_failed {
            return self.decision("restoreFailed", "restoreFailed", None, now);
        }
        if audio
            .window
            .as_ref()
            .is_some_and(|window| window.coverage_ms < 1000 || window.max_sample_gap_ms > 500)
        {
            self.healthy_since_ms = None;
            self.soft_concealment_since_ms = None;
            if self.hinted {
                return self.restore_decision(phase, "audioWindowIncomplete", now);
            }
            return self.decision(phase, "audioWindowIncomplete", None, now);
        }
        let concealment = audio
            .window
            .as_ref()
            .and_then(|window| window.concealed_ratio)
            .unwrap_or(audio.concealed_ratio.unwrap());
        let peak = audio
            .window
            .as_ref()
            .and_then(|window| window.max_concealed_ratio)
            .unwrap_or(concealment);
        let severe = audio.window.is_some() && (concealment >= 0.05 || peak >= 0.20);
        let healthy = network_healthy
            && sample.video_present_age_ms.is_some_and(|n| n < 100.0)
            && concealment <= 0.005
            && !severe;
        self.healthy_since_ms = if healthy {
            Some(self.healthy_since_ms.unwrap_or(audio.sampled_at_ms))
        } else {
            None
        };
        if self.hinted {
            let soft = concealment > (self.baseline_concealed + 0.01).max(0.02);
            self.soft_concealment_since_ms = if soft {
                Some(
                    self.soft_concealment_since_ms
                        .unwrap_or(audio.sampled_at_ms),
                )
            } else {
                None
            };
            // 完整窗给孤立轻微补偿留出观察；严重短窗与网络恶化立即保护。
            if !network_healthy
                || severe
                || (soft
                    && (audio.window.is_none()
                        || self.soft_concealment_since_ms.is_some_and(|at| {
                            audio.sampled_at_ms.saturating_sub(at) >= SOFT_WINDOW_MS
                        })))
            {
                self.effect = Some("degraded".into());
                let reason = if !network_healthy {
                    "networkDegraded"
                } else if severe {
                    "severeConcealment"
                } else {
                    "sustainedConcealment"
                };
                return self.restore_decision(phase, reason, now);
            }
            if soft {
                return self.decision(phase, "concealmentObserving", None, now);
            }
            if self
                .applied_at_ms
                .is_some_and(|at| now.saturating_sub(at) >= EFFECT_WINDOW_MS)
            {
                if buffer <= self.baseline_buffer_ms - 20.0 {
                    self.applied_at_ms = None;
                    self.effect = Some("improved".into());
                    return self.decision(phase, "hintImproved", None, now);
                }
                if minimum <= 100.0
                    || target > minimum + 20.0
                    || self
                        .applied_at_ms
                        .is_some_and(|at| now.saturating_sub(at) >= MINIMUM_HELD_EFFECT_WINDOW_MS)
                {
                    self.applied_at_ms = None;
                    self.effect = Some("neutral".into());
                    let action = self.action(false, now);
                    return self.decision(phase, "hintNeutral", Some(action), now);
                }
            }
            return self.decision(phase, "hintActive", None, now);
        }
        self.soft_concealment_since_ms = None;
        if audio.window.is_some() && (!network_healthy || severe || concealment > 0.02) {
            self.retry_armed = true;
        }
        if self.attempted && !(audio.window.is_some() && self.retry_armed) {
            return self.decision(phase, "awaitingDisturbance", None, now);
        }
        if self.attempts.len() >= ATTEMPT_BUDGET {
            return self.decision(phase, "attemptBudget", None, now);
        }
        if self.cooldown_remaining_ms(now) > 0 {
            return self.decision(phase, "retryCooldown", None, now);
        }
        if !audio.hint_supported
            || sample.connected_elapsed_ms < STABLE_WINDOW_MS
            || self
                .healthy_since_ms
                .is_none_or(|at| audio.sampled_at_ms.saturating_sub(at) < SOFT_WINDOW_MS)
        {
            return self.decision(phase, "healthyQualification", None, now);
        }
        if buffer <= 150.0 && target <= 150.0 {
            return self.decision(phase, "bufferWithinRange", None, now);
        }
        self.attempted = true;
        self.retry_armed = false;
        self.attempts.push_back(now);
        self.effect = None;
        self.baseline_buffer_ms = buffer;
        self.baseline_concealed = concealment;
        let action = self.action(true, now);
        self.decision(phase, "hintRequested", Some(action), now)
    }

    fn restore_decision(
        &mut self,
        phase: &str,
        reason: &str,
        now: u64,
    ) -> RuntimeAudioBufferDecision {
        self.retry_armed = true;
        let action = self.action(false, now);
        self.decision(phase, reason, Some(action), now)
    }

    fn cooldown_remaining_ms(&self, now: u64) -> u64 {
        self.restored_at_ms.map_or(0, |at| {
            at.saturating_add(RETRY_COOLDOWN_MS).saturating_sub(now)
        })
    }

    fn decision(
        &self,
        phase: &str,
        reason: &str,
        action: Option<RuntimeAudioBufferAction>,
        now: u64,
    ) -> RuntimeAudioBufferDecision {
        RuntimeAudioBufferDecision {
            phase: phase.into(),
            identity: self.identity.as_ref().map(|(identity, _)| identity.clone()),
            generation: self
                .identity
                .as_ref()
                .map_or(0, |(_, generation)| *generation),
            effect: self.effect.clone(),
            action,
            reason: reason.into(),
            attempt_count: self.attempts.len() as u64,
            retry_armed: self.retry_armed,
            cooldown_remaining_ms: self.cooldown_remaining_ms(now),
        }
    }

    fn action(&mut self, reducing: bool, now_ms: u64) -> RuntimeAudioBufferAction {
        self.sequence += 1;
        self.pending = Some((self.sequence, reducing, now_ms));
        RuntimeAudioBufferAction {
            id: self.sequence,
            kind: if reducing { "reduce" } else { "restore" }.into(),
            target_ms: reducing.then_some(AUDIO_TARGET_MS),
        }
    }
}

#[cfg(test)]
#[path = "audio.test.rs"]
mod tests;
