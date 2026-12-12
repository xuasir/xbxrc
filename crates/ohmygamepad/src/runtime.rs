//! 独立原生手柄采样线程：250Hz 活跃 / 100ms 空闲、跨驱动去重、256 突发保护、1Hz 采样健康统计与安全停震清理。

use crate::business::{
    HardwareOutputCommand, NativeInputController, NavigationDispatch, StepEffects,
};
use crate::driver::{deduplicate_devices, InputDriver};
use crate::types::{
    GamepadPreferences, InputOwner, LogicalPadState, NativeInputSnapshot, RumbleEffect,
    RumbleResult, RumbleSource, SamplingObservation, ShortcutTarget, StreamGamepadFrame,
};
use std::sync::{
    atomic::{AtomicBool, Ordering},
    mpsc, Arc, Mutex,
};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

const ACTIVE_POLL_INTERVAL: Duration = Duration::from_millis(4);
const IDLE_POLL_INTERVAL: Duration = Duration::from_millis(100);
const OBSERVATION_WINDOW_MS: u64 = 1_000;
const MAX_BURST_COMMANDS_PER_TICK: usize = 256;

/// 运行时向外推送的回调集合（Tauri 宿主或原生 WebRTC 消费者均可直接挂载）。
pub trait RuntimeCallbacks: Send + Sync + 'static {
    fn monotonic_now_ms(&self) -> u64 {
        now_epoch_ms()
    }
    fn on_snapshot(&self, _snapshot: NativeInputSnapshot) {}
    fn on_stream_frame(&self, _frame: StreamGamepadFrame) {}
    fn on_shortcut(&self, _target: ShortcutTarget) {}
    fn on_navigation(&self, _dispatch: NavigationDispatch) {}
    fn on_observation(&self, _observation: SamplingObservation) {}
    fn on_needs_resync(&self, _reason: &'static str) {}
}

#[derive(Default)]
pub struct NoopCallbacks;
impl RuntimeCallbacks for NoopCallbacks {}

enum RuntimeCommand {
    Configure(GamepadPreferences),
    SetBackground(Option<bool>),
    SetStreamReady(bool),
    SetUiCapture {
        key: String,
        active: bool,
        exclusive: bool,
    },
    SetKeyboardObservation {
        key: String,
        active: bool,
    },
    SetRawObservation(bool),
    SelectDevice {
        id: String,
        reply: mpsc::SyncSender<bool>,
    },
    SetKeyboardState {
        state: LogicalPadState,
        ui_state: Option<LogicalPadState>,
    },
    SetVirtualState(LogicalPadState),
    SetSystemHome(bool),
    Rumble {
        effect: RumbleEffect,
        source: RumbleSource,
        reply: mpsc::SyncSender<RumbleResult>,
    },
    StopRumble,
    Rescan,
    Shutdown,
}

/// 跨平台原生手柄运行时入口。
pub struct OhMyGamepadRuntime {
    tx: mpsc::Sender<RuntimeCommand>,
    latest_snapshot: Arc<Mutex<NativeInputSnapshot>>,
    running: Arc<AtomicBool>,
    worker: Mutex<Option<JoinHandle<()>>>,
}

impl OhMyGamepadRuntime {
    /// 启动包含当前平台所有原生驱动的后台采样线程。
    pub fn start(callbacks: Arc<dyn RuntimeCallbacks>) -> Self {
        Self::start_with_drivers(callbacks, build_platform_drivers)
    }

    /// 使用自定义驱动工厂启动（便于单元测试注入模拟驱动）。
    pub fn start_with_drivers<F>(callbacks: Arc<dyn RuntimeCallbacks>, driver_factory: F) -> Self
    where
        F: FnOnce() -> Vec<Box<dyn InputDriver>> + Send + 'static,
    {
        let (tx, rx) = mpsc::channel();
        let latest_snapshot = Arc::new(Mutex::new(NativeInputSnapshot::default()));
        let running = Arc::new(AtomicBool::new(true));

        let snap_ref = Arc::clone(&latest_snapshot);
        let run_ref = Arc::clone(&running);

        let handle = thread::Builder::new()
            .name("ohmygamepad-runtime".to_string())
            .spawn(move || {
                let mut drivers = driver_factory();
                let mut controller = NativeInputController::new();
                let mut metrics = WindowMetrics::new(callbacks.monotonic_now_ms());
                let mut last_poll_instant = Instant::now();

                while run_ref.load(Ordering::Relaxed) {
                    let poll_start = Instant::now();
                    let gap_ms =
                        poll_start.duration_since(last_poll_instant).as_secs_f32() * 1000.0;
                    last_poll_instant = poll_start;
                    let now_ms = callbacks.monotonic_now_ms();

                    // 1. 排空控制命令（超过 256 突发则触发 needsResync 保护）
                    let mut cmd_count = 0usize;
                    let mut should_exit = false;
                    while let Ok(cmd) = rx.try_recv() {
                        cmd_count += 1;
                        if cmd_count > MAX_BURST_COMMANDS_PER_TICK {
                            metrics.resync_count += 1;
                            callbacks.on_needs_resync("command_burst_overflow");
                            break;
                        }
                        if handle_command(
                            cmd,
                            &mut controller,
                            &mut drivers,
                            &callbacks,
                            &snap_ref,
                            &mut metrics,
                            now_ms,
                        ) {
                            should_exit = true;
                            break;
                        }
                    }
                    if should_exit {
                        break;
                    }

                    // 2. 轮询全部原生驱动并跨驱动去重
                    let read_begin = Instant::now();
                    let mut all_devices = Vec::new();
                    let mut all_samples = Vec::new();
                    let mut fse_active = false;
                    for drv in drivers.iter_mut() {
                        let res = drv.poll(now_ms);
                        all_devices.extend(res.devices);
                        all_samples.extend(res.samples);
                        fse_active |= res.fse_active;
                    }
                    let read_ms = read_begin.elapsed().as_secs_f32() * 1000.0;
                    let (devices, samples) = deduplicate_devices(all_devices, all_samples);
                    let has_devices = !devices.is_empty();

                    // 3. 驱动权威业务控制器
                    let step = controller.ingest_hardware_snapshot(devices, samples, now_ms);
                    dispatch_effects(
                        step,
                        &mut controller,
                        &mut drivers,
                        &callbacks,
                        &snap_ref,
                        &mut metrics,
                        now_ms,
                    );

                    // 4. 推进震动调度器与 UI 导航连发定时器
                    let tick_step = controller.tick(now_ms);
                    dispatch_effects(
                        tick_step,
                        &mut controller,
                        &mut drivers,
                        &callbacks,
                        &snap_ref,
                        &mut metrics,
                        now_ms,
                    );

                    // 5. 采样健康统计（1Hz 窗口输出）
                    metrics.record_poll(gap_ms, read_ms, fse_active);
                    if now_ms.saturating_sub(metrics.window_start_ms) >= OBSERVATION_WINDOW_MS {
                        let (fifo_depth_max, fifo_expired) = controller.fifo_metrics();
                        let obs = metrics.finish_window(
                            now_ms,
                            fifo_depth_max,
                            fifo_expired,
                            controller.owner_transitions(),
                        );
                        controller.reset_fifo_metrics();
                        controller.set_sampling_observation(obs.clone());
                        update_latest_snapshot(&snap_ref, controller.snapshot());
                        callbacks.on_observation(obs);
                    }

                    // 串流归属维持 250Hz，键盘/虚拟输入同样持续交付；UI 无设备时空闲休眠。
                    let target_interval = if has_devices
                        || controller.owner() == InputOwner::Stream
                        || controller.snapshot().game_state.buttons.home > 0.5
                        || controller.has_pending_timers()
                    {
                        ACTIVE_POLL_INTERVAL
                    } else {
                        IDLE_POLL_INTERVAL
                    };
                    let elapsed = poll_start.elapsed();
                    if let Some(rem) = target_interval.checked_sub(elapsed) {
                        // 在空闲长睡时允许被命令立即唤醒
                        if target_interval >= IDLE_POLL_INTERVAL {
                            if let Ok(cmd) = rx.recv_timeout(rem) {
                                let wake_ms = callbacks.monotonic_now_ms();
                                if handle_command(
                                    cmd,
                                    &mut controller,
                                    &mut drivers,
                                    &callbacks,
                                    &snap_ref,
                                    &mut metrics,
                                    wake_ms,
                                ) {
                                    break;
                                }
                            }
                        } else {
                            thread::sleep(rem);
                        }
                    }
                }

                // 退出前彻底停震并关闭 LED
                let shutdown_cmds = controller.shutdown_commands();
                execute_hardware_commands(
                    &shutdown_cmds,
                    &mut drivers,
                    &mut metrics,
                    callbacks.monotonic_now_ms(),
                );
                for drv in drivers.iter_mut() {
                    drv.shutdown();
                }
            })
            .expect("failed to spawn ohmygamepad runtime thread");

        Self {
            tx,
            latest_snapshot,
            running,
            worker: Mutex::new(Some(handle)),
        }
    }

    pub fn snapshot(&self) -> NativeInputSnapshot {
        self.latest_snapshot
            .lock()
            .map(|guard| guard.clone())
            .unwrap_or_default()
    }

    pub fn configure(&self, preferences: GamepadPreferences) {
        let _ = self.tx.send(RuntimeCommand::Configure(preferences));
    }

    pub fn set_background(&self, is_background: Option<bool>) {
        let _ = self.tx.send(RuntimeCommand::SetBackground(is_background));
    }

    pub fn set_stream_ready(&self, ready: bool) {
        let _ = self.tx.send(RuntimeCommand::SetStreamReady(ready));
    }

    pub fn set_ui_capture(&self, key: String, active: bool, exclusive: bool) {
        let _ = self.tx.send(RuntimeCommand::SetUiCapture {
            key,
            active,
            exclusive,
        });
    }

    pub fn set_keyboard_observation(&self, key: String, active: bool) {
        let _ = self
            .tx
            .send(RuntimeCommand::SetKeyboardObservation { key, active });
    }

    pub fn set_raw_observation(&self, enabled: bool) {
        let _ = self.tx.send(RuntimeCommand::SetRawObservation(enabled));
    }

    pub fn select_device(&self, id: String) -> bool {
        let (reply, rx) = mpsc::sync_channel(1);
        if self
            .tx
            .send(RuntimeCommand::SelectDevice { id, reply })
            .is_err()
        {
            return false;
        }
        rx.recv_timeout(Duration::from_millis(500)).unwrap_or(false)
    }

    pub fn set_keyboard_state(&self, state: LogicalPadState, ui_state: Option<LogicalPadState>) {
        let _ = self
            .tx
            .send(RuntimeCommand::SetKeyboardState { state, ui_state });
    }

    pub fn set_virtual_state(&self, state: LogicalPadState) {
        let _ = self.tx.send(RuntimeCommand::SetVirtualState(state));
    }

    pub fn set_system_home(&self, pressed: bool) {
        let _ = self.tx.send(RuntimeCommand::SetSystemHome(pressed));
    }

    pub fn rumble(&self, effect: RumbleEffect, source: RumbleSource) -> RumbleResult {
        let (reply, rx) = mpsc::sync_channel(1);
        if self
            .tx
            .send(RuntimeCommand::Rumble {
                effect,
                source,
                reply,
            })
            .is_err()
        {
            return RumbleResult::Failed;
        }
        rx.recv_timeout(Duration::from_millis(500))
            .unwrap_or(RumbleResult::Failed)
    }

    pub fn stop_rumble(&self) {
        let _ = self.tx.send(RuntimeCommand::StopRumble);
    }

    pub fn rescan(&self) {
        let _ = self.tx.send(RuntimeCommand::Rescan);
    }

    pub fn shutdown(&self) {
        self.running.store(false, Ordering::Relaxed);
        let _ = self.tx.send(RuntimeCommand::Shutdown);
        if let Ok(mut guard) = self.worker.lock() {
            if let Some(handle) = guard.take() {
                let _ = handle.join();
            }
        }
    }
}

impl Drop for OhMyGamepadRuntime {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn build_platform_drivers() -> Vec<Box<dyn InputDriver>> {
    let mut drivers: Vec<Box<dyn InputDriver>> = Vec::new();
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    drivers.push(Box::new(crate::driver::hid_sony::SonyHidDriver::new()));
    #[cfg(target_os = "macos")]
    drivers.push(Box::new(crate::driver::macos::MacosGcDriver::new()));
    #[cfg(target_os = "windows")]
    drivers.push(Box::new(crate::driver::windows::WindowsDriver::new()));
    drivers
}

fn handle_command(
    cmd: RuntimeCommand,
    controller: &mut NativeInputController,
    drivers: &mut [Box<dyn InputDriver>],
    callbacks: &Arc<dyn RuntimeCallbacks>,
    snap_ref: &Arc<Mutex<NativeInputSnapshot>>,
    metrics: &mut WindowMetrics,
    now_ms: u64,
) -> bool {
    match cmd {
        RuntimeCommand::Configure(prefs) => {
            let eff = controller.configure(prefs, now_ms);
            dispatch_effects(
                eff, controller, drivers, callbacks, snap_ref, metrics, now_ms,
            );
        }
        RuntimeCommand::SetBackground(bg) => {
            let eff = controller.set_background(bg, now_ms);
            dispatch_effects(
                eff, controller, drivers, callbacks, snap_ref, metrics, now_ms,
            );
        }
        RuntimeCommand::SetStreamReady(ready) => {
            let eff = controller.set_stream_ready(ready, now_ms);
            dispatch_effects(
                eff, controller, drivers, callbacks, snap_ref, metrics, now_ms,
            );
        }
        RuntimeCommand::SetUiCapture {
            key,
            active,
            exclusive,
        } => {
            let eff = controller.set_ui_capture(key, active, exclusive, now_ms);
            dispatch_effects(
                eff, controller, drivers, callbacks, snap_ref, metrics, now_ms,
            );
        }
        RuntimeCommand::SetKeyboardObservation { key, active } => {
            let eff = controller.set_keyboard_observation(key, active, now_ms);
            dispatch_effects(
                eff, controller, drivers, callbacks, snap_ref, metrics, now_ms,
            );
        }
        RuntimeCommand::SetRawObservation(enabled) => {
            controller.set_raw_observation(enabled);
            let snap = controller.snapshot().clone();
            update_latest_snapshot(snap_ref, &snap);
            callbacks.on_snapshot(snap);
        }
        RuntimeCommand::SelectDevice { id, reply } => {
            let (ok, eff) = controller.select_device(&id, now_ms);
            dispatch_effects(
                eff, controller, drivers, callbacks, snap_ref, metrics, now_ms,
            );
            let _ = reply.send(ok);
        }
        RuntimeCommand::SetKeyboardState { state, ui_state } => {
            let eff = controller.set_keyboard_state(state, ui_state, now_ms);
            dispatch_effects(
                eff, controller, drivers, callbacks, snap_ref, metrics, now_ms,
            );
        }
        RuntimeCommand::SetVirtualState(state) => {
            let eff = controller.set_virtual_state(state, now_ms);
            dispatch_effects(
                eff, controller, drivers, callbacks, snap_ref, metrics, now_ms,
            );
        }
        RuntimeCommand::SetSystemHome(pressed) => {
            let eff = controller.set_system_home(pressed, now_ms);
            dispatch_effects(
                eff, controller, drivers, callbacks, snap_ref, metrics, now_ms,
            );
        }
        RuntimeCommand::Rumble {
            effect,
            source,
            reply,
        } => {
            let (res, hw_cmds) = controller.request_rumble(effect, source, now_ms);
            execute_hardware_commands(&hw_cmds, drivers, metrics, now_ms);
            let _ = reply.send(res);
        }
        RuntimeCommand::StopRumble => {
            let hw_cmds = controller.stop_rumble();
            execute_hardware_commands(&hw_cmds, drivers, metrics, now_ms);
        }
        RuntimeCommand::Rescan => {
            for drv in drivers.iter_mut() {
                drv.rescan(now_ms);
            }
        }
        RuntimeCommand::Shutdown => return true,
    }
    false
}

fn dispatch_effects(
    eff: StepEffects,
    controller: &mut NativeInputController,
    drivers: &mut [Box<dyn InputDriver>],
    callbacks: &Arc<dyn RuntimeCallbacks>,
    snap_ref: &Arc<Mutex<NativeInputSnapshot>>,
    metrics: &mut WindowMetrics,
    now_ms: u64,
) {
    execute_hardware_commands(&eff.hardware_commands, drivers, metrics, now_ms);
    if eff.snapshot_changed {
        let snap = controller.snapshot().clone();
        update_latest_snapshot(snap_ref, &snap);
        callbacks.on_snapshot(snap);
        metrics.published_count += 1;
    }
    if let Some(frame) = eff.stream_frame {
        callbacks.on_stream_frame(frame);
    }
    for shortcut in eff.shortcuts {
        callbacks.on_shortcut(shortcut);
    }
    for nav in eff.navigations {
        callbacks.on_navigation(nav);
    }
}

fn execute_hardware_commands(
    cmds: &[HardwareOutputCommand],
    drivers: &mut [Box<dyn InputDriver>],
    metrics: &mut WindowMetrics,
    now_ms: u64,
) {
    for cmd in cmds {
        match cmd {
            HardwareOutputCommand::Rumble {
                device_id,
                effect,
                adaptive_triggers,
            } => {
                metrics.rumble_dispatched += 1;
                let mut ok = false;
                for drv in drivers.iter_mut() {
                    if drv.apply_rumble(device_id, *effect, *adaptive_triggers, now_ms) {
                        ok = true;
                        break;
                    }
                }
                if !ok {
                    metrics.rumble_fallback_count += 1;
                }
            }
            HardwareOutputCommand::StopRumble { device_id } => {
                for drv in drivers.iter_mut() {
                    if drv.stop_rumble(device_id, now_ms) {
                        break;
                    }
                }
            }
            HardwareOutputCommand::SetLed { device_id, color } => {
                for drv in drivers.iter_mut() {
                    if drv.set_led(device_id, *color, now_ms) {
                        break;
                    }
                }
            }
        }
    }
}

fn update_latest_snapshot(
    target: &Arc<Mutex<NativeInputSnapshot>>,
    snapshot: &NativeInputSnapshot,
) {
    if let Ok(mut guard) = target.lock() {
        *guard = snapshot.clone();
    }
}

fn now_epoch_ms() -> u64 {
    static ORIGIN: std::sync::OnceLock<Instant> = std::sync::OnceLock::new();
    ORIGIN
        .get_or_init(Instant::now)
        .elapsed()
        .as_millis()
        .min(u128::from(u64::MAX)) as u64
}

struct WindowMetrics {
    window_start_ms: u64,
    poll_count: u64,
    published_count: u64,
    gaps_ms: Vec<f32>,
    reads_ms: Vec<f32>,
    resync_count: u64,
    rumble_dispatched: u64,
    rumble_fallback_count: u64,
    fse_active: bool,
}

impl WindowMetrics {
    fn new(now_ms: u64) -> Self {
        Self {
            window_start_ms: now_ms,
            poll_count: 0,
            published_count: 0,
            gaps_ms: Vec::with_capacity(260),
            reads_ms: Vec::with_capacity(260),
            resync_count: 0,
            rumble_dispatched: 0,
            rumble_fallback_count: 0,
            fse_active: false,
        }
    }

    fn record_poll(&mut self, gap_ms: f32, read_ms: f32, fse_active: bool) {
        self.poll_count += 1;
        if self.gaps_ms.len() < 512 {
            self.gaps_ms.push(gap_ms);
            self.reads_ms.push(read_ms);
        }
        self.fse_active = fse_active;
    }

    fn finish_window(
        &mut self,
        now_ms: u64,
        fifo_depth_max: usize,
        fifo_expired_count: u64,
        owner_transitions: u64,
    ) -> SamplingObservation {
        let elapsed_secs = ((now_ms.saturating_sub(self.window_start_ms)).max(1) as f32) / 1000.0;
        let obs = SamplingObservation {
            source: "native-rust".to_string(),
            sampled_at_ms: now_ms,
            poll_count: self.poll_count,
            published_count: self.published_count,
            polling_hz: self.poll_count as f32 / elapsed_secs,
            published_hz: self.published_count as f32 / elapsed_secs,
            gap_p95_ms: percentile(&mut self.gaps_ms, 0.95),
            gap_max_ms: self.gaps_ms.iter().copied().fold(0.0f32, f32::max),
            read_p95_ms: percentile(&mut self.reads_ms, 0.95),
            fifo_depth_max,
            fifo_expired_count,
            resync_count: self.resync_count,
            rumble_dispatched: self.rumble_dispatched,
            rumble_fallback_count: self.rumble_fallback_count,
            owner_transitions,
            fse_active: self.fse_active,
        };
        self.window_start_ms = now_ms;
        self.poll_count = 0;
        self.published_count = 0;
        self.gaps_ms.clear();
        self.reads_ms.clear();
        self.resync_count = 0;
        self.rumble_dispatched = 0;
        self.rumble_fallback_count = 0;
        obs
    }
}

fn percentile(values: &mut [f32], q: f32) -> f32 {
    if values.is_empty() {
        return 0.0;
    }
    values.sort_by(|a, b| a.total_cmp(b));
    let idx = (((values.len() - 1) as f32) * q).round() as usize;
    values[idx.min(values.len() - 1)]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::driver::DriverPollResult;
    use crate::types::{DeviceFamily, DeviceSample, DriverKind, InputDeviceInfo};
    use std::sync::atomic::AtomicUsize;

    struct MockDriver {
        rumble_calls: Arc<AtomicUsize>,
        stop_calls: Arc<AtomicUsize>,
        state: Arc<Mutex<LogicalPadState>>,
    }

    impl InputDriver for MockDriver {
        fn name(&self) -> &'static str {
            "mock"
        }
        fn rescan(&mut self, _now_ms: u64) {}
        fn poll(&mut self, _now_ms: u64) -> DriverPollResult {
            let st = *self.state.lock().unwrap();
            DriverPollResult {
                devices: vec![InputDeviceInfo {
                    id: "mock-1".to_string(),
                    name: "Mock Pad".to_string(),
                    standard: true,
                    rumble: true,
                    driver: DriverKind::SonyHid,
                    family: DeviceFamily::DualSense,
                    ..Default::default()
                }],
                samples: vec![DeviceSample {
                    device_id: "mock-1".to_string(),
                    state: st,
                    raw: None,
                }],
                fse_active: false,
            }
        }
        fn apply_rumble(
            &mut self,
            _id: &str,
            _effect: RumbleEffect,
            _adaptive: crate::business::haptics::AdaptiveTriggersState,
            _now_ms: u64,
        ) -> bool {
            self.rumble_calls.fetch_add(1, Ordering::Relaxed);
            true
        }
        fn stop_rumble(&mut self, _id: &str, _now_ms: u64) -> bool {
            self.stop_calls.fetch_add(1, Ordering::Relaxed);
            true
        }
        fn set_led(
            &mut self,
            _id: &str,
            _color: crate::business::haptics::LedColor,
            _now_ms: u64,
        ) -> bool {
            true
        }
        fn shutdown(&mut self) {
            self.stop_calls.fetch_add(1, Ordering::Relaxed);
        }
    }

    #[test]
    fn runtime_polls_dispatches_rumble_and_cleans_up_on_shutdown() {
        let rumble_calls = Arc::new(AtomicUsize::new(0));
        let stop_calls = Arc::new(AtomicUsize::new(0));
        let pad_state = Arc::new(Mutex::new(LogicalPadState::neutral()));

        let rc = Arc::clone(&rumble_calls);
        let sc = Arc::clone(&stop_calls);
        let ps = Arc::clone(&pad_state);
        let rt = OhMyGamepadRuntime::start_with_drivers(Arc::new(NoopCallbacks), move || {
            vec![Box::new(MockDriver {
                rumble_calls: rc,
                stop_calls: sc,
                state: ps,
            })]
        });

        // 等待首次采样将 mock-1 选为活跃设备
        for _ in 0..50 {
            if rt.snapshot().active_device_id.as_deref() == Some("mock-1") {
                break;
            }
            thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(rt.snapshot().active_device_id.as_deref(), Some("mock-1"));

        let res = rt.rumble(
            RumbleEffect {
                duration_ms: 80,
                strong_magnitude: 0.7,
                ..Default::default()
            },
            RumbleSource::Test,
        );
        assert_eq!(res, RumbleResult::Applied);
        assert_eq!(rumble_calls.load(Ordering::Relaxed), 1);

        rt.shutdown();
        assert!(stop_calls.load(Ordering::Relaxed) >= 1);
    }
}
