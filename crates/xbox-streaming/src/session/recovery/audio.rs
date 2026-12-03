use super::{RuntimeSupervisionSample, SOFT_WINDOW_MS, STABLE_WINDOW_MS};
use serde::{Deserialize, Serialize};

const AUDIO_TARGET_MS: u64 = 40;
const EFFECT_WINDOW_MS: u64 = 5000;
const MINIMUM_HELD_EFFECT_WINDOW_MS: u64 = 15000;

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
        if let Some(completion) = &sample.audio_buffer_completion {
            if let Some((id, reducing, _)) = self.pending {
                if id == completion.id
                    && self.identity.as_ref()
                        == Some(&(completion.identity.clone(), completion.generation))
                {
                    self.pending = None;
                    if completion.result == "applied" {
                        self.hinted = reducing;
                        self.applied_at_ms = reducing.then_some(sample.now_ms);
                    } else {
                        self.effect = Some("unknown".into());
                        self.applied_at_ms = None;
                        self.restore_failed = !reducing;
                    }
                }
            }
        }
        let mut decision = RuntimeAudioBufferDecision {
            phase: "unavailable".into(),
            identity: self.identity.as_ref().map(|(identity, _)| identity.clone()),
            generation: self
                .identity
                .as_ref()
                .map_or(0, |(_, generation)| *generation),
            effect: self.effect.clone(),
            action: None,
        };
        if duplicate {
            return decision;
        }
        if identity_restore {
            decision.action = Some(self.action(false, sample.now_ms));
            return decision;
        }
        if self
            .pending
            .is_some_and(|(_, _, at)| sample.now_ms.saturating_sub(at) > 1500)
        {
            let (_, reducing, _) = self.pending.take().unwrap();
            self.effect = Some("unknown".into());
            self.hinted |= reducing;
            self.restore_failed = !reducing;
            if reducing {
                decision.action = Some(self.action(false, sample.now_ms));
                return decision;
            }
        }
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
                && audio.sampled_at_ms <= sample.now_ms
                && sample.now_ms.saturating_sub(audio.sampled_at_ms) <= 1000
                && audio.buffer_ms.is_some_and(|n| n.is_finite() && n >= 0.0)
                && audio.target_ms.is_some_and(|n| n.is_finite() && n >= 0.0)
                && audio.minimum_ms.is_some_and(|n| n.is_finite() && n >= 0.0)
                && audio
                    .concealed_ratio
                    .is_some_and(|n| n.is_finite() && (0.0..=1.0).contains(&n))
        });
        if !valid {
            self.healthy_since_ms = None;
            if self.hinted && self.pending.is_none() && !self.restore_failed {
                decision.action = Some(self.action(false, sample.now_ms));
            }
            return decision;
        }
        let audio = audio.unwrap();
        let buffer = audio.buffer_ms.unwrap();
        let target = audio.target_ms.unwrap();
        let minimum = audio.minimum_ms.unwrap();
        let concealment = audio.concealed_ratio.unwrap();
        if self
            .last_sample_ms
            .is_some_and(|last| audio.sampled_at_ms <= last)
        {
            self.healthy_since_ms = None;
            if self.hinted && self.pending.is_none() && !self.restore_failed {
                decision.action = Some(self.action(false, sample.now_ms));
            }
            return decision;
        }
        decision.phase = if buffer > target + 20.0 {
            "catchingUp"
        } else if target > 100.0 {
            "targetHeld"
        } else {
            "stable"
        }
        .into();
        if self
            .last_sample_ms
            .is_some_and(|last| audio.sampled_at_ms.saturating_sub(last) > 1500)
        {
            self.healthy_since_ms = None;
        }
        self.last_sample_ms = Some(audio.sampled_at_ms);
        let healthy = network_healthy
            && sample.video_present_age_ms.is_some_and(|n| n < 100.0)
            && concealment <= 0.005;
        self.healthy_since_ms = if healthy {
            Some(self.healthy_since_ms.unwrap_or(audio.sampled_at_ms))
        } else {
            None
        };
        if self.pending.is_some() {
            return decision;
        }
        if self.restore_failed {
            decision.phase = "restoreFailed".into();
            return decision;
        }
        if self.hinted {
            if !network_healthy || concealment > (self.baseline_concealed + 0.01).max(0.02) {
                self.effect = Some("degraded".into());
                decision.action = Some(self.action(false, sample.now_ms));
            } else if self
                .applied_at_ms
                .is_some_and(|at| sample.now_ms.saturating_sub(at) >= EFFECT_WINDOW_MS)
            {
                if buffer <= self.baseline_buffer_ms - 20.0 {
                    self.applied_at_ms = None;
                    self.effect = Some("improved".into());
                } else if minimum <= 100.0
                    || target > minimum + 20.0
                    || self.applied_at_ms.is_some_and(|at| {
                        sample.now_ms.saturating_sub(at) >= MINIMUM_HELD_EFFECT_WINDOW_MS
                    })
                {
                    // 宿主最低缓冲维持时保留有界观察，给自适应回落留出时间。
                    self.applied_at_ms = None;
                    self.effect = Some("neutral".into());
                    decision.action = Some(self.action(false, sample.now_ms));
                }
            }
        } else if !self.attempted
            && audio.hint_supported
            && sample.connected_elapsed_ms >= STABLE_WINDOW_MS
            && (buffer > 150.0 || target > 150.0)
            && self
                .healthy_since_ms
                .is_some_and(|at| audio.sampled_at_ms.saturating_sub(at) >= SOFT_WINDOW_MS)
        {
            self.attempted = true;
            self.baseline_buffer_ms = buffer;
            self.baseline_concealed = concealment;
            decision.action = Some(self.action(true, sample.now_ms));
        }
        decision.effect = self.effect.clone();
        decision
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
