use super::*;

fn sample(at: u64) -> RuntimeSupervisionSample {
    RuntimeSupervisionSample {
        now_ms: at,
        visible: true,
        connection_state: "connected".into(),
        connected_elapsed_ms: STABLE_WINDOW_MS,
        video_present_age_ms: Some(30.0),
        audio_observation: Some(RuntimeAudioObservation {
            identity: "audio-1".into(),
            generation: 1,
            sampled_at_ms: at,
            coverage_ms: 250,
            ready: true,
            progress: true,
            hint_supported: true,
            buffer_ms: Some(280.0),
            target_ms: Some(280.0),
            minimum_ms: Some(280.0),
            concealed_ratio: Some(0.0),
            window: None,
        }),
        ..RuntimeSupervisionSample::default()
    }
}

fn reduce(state: &mut AudioBufferState) -> RuntimeAudioBufferAction {
    for at in [1000, 2000, 3000] {
        assert!(state
            .observe(&sample(at), true, false, true)
            .action
            .is_none());
    }
    let action = state
        .observe(&sample(4000), true, false, true)
        .action
        .unwrap();
    assert_eq!(action.kind, "reduce");
    assert_eq!(action.target_ms, Some(40));
    action
}

#[test]
fn audio_buffer_target_is_bounded_and_ineffective_hint_restores() {
    let mut state = AudioBufferState::default();
    let action = reduce(&mut state);
    let mut observation = sample(5000);
    observation.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
        id: action.id,
        result: "applied".into(),
        identity: "audio-1".into(),
        generation: 1,
    });
    assert!(state
        .observe(&observation, true, false, true)
        .action
        .is_none());
    observation = sample(10000);
    let audio = observation.audio_observation.as_mut().unwrap();
    audio.target_ms = Some(40.0);
    audio.minimum_ms = Some(40.0);
    let decision = state.observe(&observation, true, false, true);
    assert_eq!(decision.effect.as_deref(), Some("neutral"));
    let restore = decision.action.unwrap();
    assert_eq!(restore.kind, "restore");
    observation = sample(11000);
    observation.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
        id: restore.id,
        result: "applied".into(),
        identity: "audio-1".into(),
        generation: 1,
    });
    assert!(state
        .observe(&observation, true, false, true)
        .action
        .is_none());
    assert!(state
        .observe(&sample(20000), true, false, true)
        .action
        .is_none());
}

#[test]
fn audio_buffer_waits_for_a_held_minimum_then_restores_at_the_bound() {
    let mut state = AudioBufferState::default();
    let action = reduce(&mut state);
    let mut observation = sample(5000);
    observation.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
        id: action.id,
        result: "applied".into(),
        identity: "audio-1".into(),
        generation: 1,
    });
    state.observe(&observation, true, false, true);
    for at in (6000..20000).step_by(1000) {
        let decision = state.observe(&sample(at), true, false, true);
        assert!(decision.action.is_none());
        assert!(decision.effect.is_none());
    }
    let decision = state.observe(&sample(20000), true, false, true);
    assert_eq!(decision.effect.as_deref(), Some("neutral"));
    let restore = decision.action.unwrap();
    assert_eq!(restore.kind, "restore");
    observation = sample(21000);
    observation.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
        id: restore.id,
        result: "applied".into(),
        identity: "audio-1".into(),
        generation: 1,
    });
    state.observe(&observation, true, false, true);
    assert!(state
        .observe(&sample(22000), true, false, true)
        .action
        .is_none());
}

#[test]
fn audio_buffer_accepts_late_improvement_and_restores_during_the_extended_window() {
    for degraded in [false, true] {
        let mut state = AudioBufferState::default();
        let action = reduce(&mut state);
        let mut observation = sample(5000);
        observation.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
            id: action.id,
            result: "applied".into(),
            identity: "audio-1".into(),
            generation: 1,
        });
        state.observe(&observation, true, false, true);
        for at in (6000..11000).step_by(1000) {
            assert!(state
                .observe(&sample(at), true, false, true)
                .action
                .is_none());
        }
        observation = sample(11000);
        let audio = observation.audio_observation.as_mut().unwrap();
        audio.buffer_ms = Some(70.0);
        audio.target_ms = Some(40.0);
        audio.minimum_ms = Some(40.0);
        if degraded {
            audio.concealed_ratio = Some(0.03);
        }
        let decision = state.observe(&observation, true, false, true);
        assert_eq!(
            decision.effect.as_deref(),
            Some(if degraded { "degraded" } else { "improved" })
        );
        if degraded {
            assert_eq!(decision.action.unwrap().kind, "restore");
        } else {
            assert!(decision.action.is_none());
        }
    }
}

#[test]
fn audio_buffer_concealment_and_visibility_restore_the_original_hint() {
    for hidden in [false, true] {
        let mut state = AudioBufferState::default();
        let action = reduce(&mut state);
        let mut observation = sample(5000);
        observation.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
            id: action.id,
            result: "applied".into(),
            identity: "audio-1".into(),
            generation: 1,
        });
        state.observe(&observation, true, false, true);
        observation = sample(6000);
        if hidden {
            observation.visible = false;
        } else {
            observation
                .audio_observation
                .as_mut()
                .unwrap()
                .concealed_ratio = Some(0.03);
        }
        assert_eq!(
            state
                .observe(&observation, true, false, true)
                .action
                .unwrap()
                .kind,
            "restore"
        );
    }
}

#[test]
fn audio_buffer_requires_supported_fresh_healthy_audio_and_accepts_improvement() {
    let mut state = AudioBufferState::default();
    for at in [1000, 2000, 3000, 4000, 5000] {
        let mut observation = sample(at);
        observation
            .audio_observation
            .as_mut()
            .unwrap()
            .hint_supported = false;
        assert!(state
            .observe(&observation, true, false, true)
            .action
            .is_none());
    }
    state = AudioBufferState::default();
    let action = reduce(&mut state);
    let mut observation = sample(5000);
    observation.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
        id: action.id,
        result: "applied".into(),
        identity: "audio-1".into(),
        generation: 1,
    });
    state.observe(&observation, true, false, true);
    observation = sample(10000);
    let audio = observation.audio_observation.as_mut().unwrap();
    audio.buffer_ms = Some(70.0);
    audio.target_ms = Some(40.0);
    audio.minimum_ms = Some(40.0);
    let decision = state.observe(&observation, true, false, true);
    assert_eq!(decision.effect.as_deref(), Some("improved"));
    assert!(decision.action.is_none());
}

#[test]
fn audio_buffer_identity_and_sample_gap_reset_eligibility() {
    let mut state = AudioBufferState::default();
    state.observe(&sample(1000), true, false, true);
    state.observe(&sample(2000), true, false, true);
    assert!(state
        .observe(&sample(5000), true, false, true)
        .action
        .is_none());
    let mut next = sample(6000);
    next.audio_observation.as_mut().unwrap().identity = "audio-2".into();
    assert!(state.observe(&next, true, false, true).action.is_none());
    assert!(state.observe(&next, true, true, true).action.is_none());
}

#[test]
fn audio_buffer_completions_require_current_identity_and_deadlines_restore() {
    let mut state = AudioBufferState::default();
    let action = reduce(&mut state);
    let mut next = sample(5000);
    next.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
        id: action.id,
        result: "applied".into(),
        identity: "retired".into(),
        generation: 1,
    });
    assert!(state.observe(&next, true, false, true).action.is_none());
    let restore = state
        .observe(&sample(6000), true, false, true)
        .action
        .unwrap();
    assert_eq!(restore.kind, "restore");
    state.reset();
    assert!(reduce(&mut state).id > restore.id);
}

#[test]
fn audio_buffer_identity_change_restores_and_failed_restore_is_bounded() {
    let mut state = AudioBufferState::default();
    let action = reduce(&mut state);
    let mut next = sample(5000);
    next.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
        id: action.id,
        result: "applied".into(),
        identity: "audio-1".into(),
        generation: 1,
    });
    state.observe(&next, true, false, true);
    next = sample(6000);
    next.audio_observation.as_mut().unwrap().identity = "audio-2".into();
    let restore = state.observe(&next, true, false, true).action.unwrap();
    assert_eq!(restore.kind, "restore");
    next = sample(7000);
    next.audio_observation.as_mut().unwrap().identity = "audio-2".into();
    next.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
        id: restore.id,
        result: "failed".into(),
        identity: "audio-2".into(),
        generation: 1,
    });
    let decision = state.observe(&next, true, false, true);
    assert_eq!(decision.phase, "restoreFailed");
    assert!(decision.action.is_none());
    next = sample(8000);
    next.audio_observation.as_mut().unwrap().identity = "audio-2".into();
    assert!(state.observe(&next, true, false, true).action.is_none());
}

fn window_sample(at: u64, average: f64, peak: f64) -> RuntimeSupervisionSample {
    let mut observation = sample(at);
    observation.audio_observation.as_mut().unwrap().window = Some(RuntimeAudioRecoveryWindow {
        coverage_ms: 1000,
        sample_count: 4,
        max_sample_gap_ms: 250,
        concealed_ratio: Some(average),
        max_concealed_ratio: Some(peak),
    });
    observation
}

fn window_reduce(state: &mut AudioBufferState, start: u64) -> RuntimeAudioBufferAction {
    for at in [start, start + 1000, start + 2000] {
        assert!(state
            .observe(&window_sample(at, 0.0, 0.0), true, false, true)
            .action
            .is_none());
    }
    state
        .observe(&window_sample(start + 3000, 0.0, 0.0), true, false, true)
        .action
        .unwrap()
}

fn complete_window_action(
    state: &mut AudioBufferState,
    at: u64,
    action: &RuntimeAudioBufferAction,
) -> RuntimeAudioBufferDecision {
    let mut observation = window_sample(at, 0.0, 0.0);
    observation.audio_buffer_completion = Some(RuntimeAudioBufferCompletion {
        id: action.id,
        result: "applied".into(),
        identity: "audio-1".into(),
        generation: 1,
    });
    state.observe(&observation, true, false, true)
}

#[test]
fn complete_audio_window_keeps_the_hint_after_one_lost_packet() {
    let mut state = AudioBufferState::default();
    let action = window_reduce(&mut state, 1000);
    complete_window_action(&mut state, 5000, &action);
    let mut observation = window_sample(6000, 867.0 / 48480.0, 867.0 / 12000.0);
    observation
        .audio_observation
        .as_mut()
        .unwrap()
        .concealed_ratio = Some(867.0 / 12000.0);
    let decision = state.observe(&observation, true, false, true);
    assert!(decision.action.is_none());
    assert_eq!(decision.reason, "hintActive");
    assert_ne!(decision.effect.as_deref(), Some("degraded"));
    assert!(state
        .observe(&window_sample(7000, 0.0, 0.0), true, false, true)
        .action
        .is_none());
}

#[test]
fn complete_audio_window_restores_on_severe_recent_or_sustained_compensation() {
    for (average, peak) in [(0.01, 0.30), (0.05, 0.05)] {
        let mut state = AudioBufferState::default();
        let action = window_reduce(&mut state, 1000);
        complete_window_action(&mut state, 5000, &action);
        let decision = state.observe(&window_sample(6000, average, peak), true, false, true);
        assert_eq!(decision.action.unwrap().kind, "restore");
        assert_eq!(decision.reason, "severeConcealment");
    }
    let mut state = AudioBufferState::default();
    let action = window_reduce(&mut state, 1000);
    complete_window_action(&mut state, 5000, &action);
    for at in [6000, 7000, 8000] {
        let decision = state.observe(&window_sample(at, 0.03, 0.03), true, false, true);
        assert_eq!(decision.reason, "concealmentObserving");
        assert!(decision.action.is_none());
    }
    let decision = state.observe(&window_sample(9000, 0.03, 0.03), true, false, true);
    assert_eq!(decision.action.unwrap().kind, "restore");
    assert_eq!(decision.reason, "sustainedConcealment");
}

#[test]
fn complete_audio_window_retries_with_cooldown_and_a_rolling_budget() {
    let mut state = AudioBufferState::default();
    let mut action = window_reduce(&mut state, 1000);
    for (apply, degrade, restored, retry) in
        [(5000, 6000, 7000, 12000), (13000, 14000, 15000, 20000)]
    {
        complete_window_action(&mut state, apply, &action);
        let restore = state
            .observe(&window_sample(degrade, 0.10, 0.10), true, false, true)
            .action
            .unwrap();
        let completion = complete_window_action(&mut state, restored, &restore);
        assert_eq!(completion.cooldown_remaining_ms, 5000);
        for at in (restored + 1000..retry).step_by(1000) {
            assert!(state
                .observe(&window_sample(at, 0.0, 0.0), true, false, true)
                .action
                .is_none());
        }
        action = state
            .observe(&window_sample(retry, 0.0, 0.0), true, false, true)
            .action
            .unwrap();
        assert_eq!(action.kind, "reduce");
        assert!(action.id > restore.id);
    }
    complete_window_action(&mut state, 21000, &action);
    let restore = state
        .observe(&window_sample(22000, 0.10, 0.10), true, false, true)
        .action
        .unwrap();
    complete_window_action(&mut state, 23000, &restore);
    for at in (24000..64000).step_by(1000) {
        let decision = state.observe(&window_sample(at, 0.0, 0.0), true, false, true);
        assert!(decision.action.is_none());
        assert_eq!(decision.reason, "attemptBudget");
        assert_eq!(decision.attempt_count, 3);
    }
    let decision = state.observe(&window_sample(64000, 0.0, 0.0), true, false, true);
    assert_eq!(decision.action.unwrap().kind, "reduce");
    assert_eq!(decision.attempt_count, 3);
}

#[test]
fn neutral_audio_hint_waits_for_new_disturbance_before_retrying() {
    let mut state = AudioBufferState::default();
    let action = window_reduce(&mut state, 1000);
    complete_window_action(&mut state, 5000, &action);
    for at in [6000, 7000, 8000, 9000] {
        state.observe(&window_sample(at, 0.0, 0.0), true, false, true);
    }
    let mut observation = window_sample(10000, 0.0, 0.0);
    let audio = observation.audio_observation.as_mut().unwrap();
    audio.target_ms = Some(40.0);
    audio.minimum_ms = Some(40.0);
    let neutral = state.observe(&observation, true, false, true);
    assert_eq!(neutral.reason, "hintNeutral");
    complete_window_action(&mut state, 11000, &neutral.action.unwrap());
    for at in (12000..21000).step_by(1000) {
        let decision = state.observe(&window_sample(at, 0.0, 0.0), true, false, true);
        assert_eq!(decision.reason, "awaitingDisturbance");
        assert!(decision.action.is_none());
    }
    state.observe(&window_sample(21000, 0.10, 0.10), true, false, true);
    let action = window_reduce(&mut state, 22000);
    assert_eq!(action.kind, "reduce");
}

#[test]
fn incomplete_audio_window_blocks_qualification_and_restores_a_held_hint() {
    for (coverage, gap) in [(250, 250), (1250, 750)] {
        let mut state = AudioBufferState::default();
        let action = window_reduce(&mut state, 1000);
        complete_window_action(&mut state, 5000, &action);
        let mut observation = window_sample(6000, 0.0, 0.0);
        let window = observation
            .audio_observation
            .as_mut()
            .unwrap()
            .window
            .as_mut()
            .unwrap();
        window.coverage_ms = coverage;
        window.max_sample_gap_ms = gap;
        let decision = state.observe(&observation, true, false, true);
        assert_eq!(decision.action.unwrap().kind, "restore");
        assert_eq!(decision.reason, "audioWindowIncomplete");
        state = AudioBufferState::default();
        for at in [1000, 2000, 3000, 4000] {
            observation.now_ms = at;
            observation
                .audio_observation
                .as_mut()
                .unwrap()
                .sampled_at_ms = at;
            assert!(state
                .observe(&observation, true, false, true)
                .action
                .is_none());
        }
    }
}
