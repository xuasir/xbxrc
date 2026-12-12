/// 保持唤醒只随活跃会话与休眠事实变化，聚焦与 HUD 独立。
#[derive(Default)]
pub struct SystemEnvironmentMonitor {
    pub active: bool,
    pub sleeping: bool,
    pub compute_pressure: u8,
    pub power_saver: bool,
    pub last_restart_ms: Option<f64>,
}

impl SystemEnvironmentMonitor {
    pub fn keepawake(&self) -> bool {
        self.active && !self.sleeping
    }
    pub fn constrained(&self) -> bool {
        self.compute_pressure >= 2 || self.power_saver
    }
    pub fn allow_restart(&mut self, now_ms: f64) -> bool {
        if !self.active
            || self.sleeping
            || self
                .last_restart_ms
                .is_some_and(|last| now_ms - last < 2_000.0)
        {
            return false;
        }
        self.last_restart_ms = Some(now_ms);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn session_sleep_close_and_roaming_are_bounded() {
        let mut monitor = SystemEnvironmentMonitor::default();
        assert!(!monitor.keepawake());
        monitor.active = true;
        assert!(monitor.keepawake());
        assert!(monitor.allow_restart(100.0));
        assert!(!monitor.allow_restart(101.0));
        monitor.sleeping = true;
        assert!(!monitor.keepawake());
        assert!(!monitor.allow_restart(3000.0));
        monitor.sleeping = false;
        assert!(monitor.keepawake());
        assert!(monitor.allow_restart(3000.0));
        monitor.compute_pressure = 2;
        assert!(monitor.constrained());
        monitor.compute_pressure = 0;
        monitor.power_saver = true;
        assert!(monitor.constrained());
        monitor.active = false;
        assert!(!monitor.keepawake());
    }
}
