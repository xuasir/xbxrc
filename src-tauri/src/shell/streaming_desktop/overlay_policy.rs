use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize)]
pub enum OverlayState {
    PureDirect,
    #[default]
    HudOverlay,
    InteractiveModal,
    Background,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DesktopUiFacts {
    pub session_id: String,
    pub ready: bool,
    pub hud_visible: bool,
    pub modal_visible: bool,
    pub mkb_enabled: bool,
}

#[derive(Default)]
pub struct OverlayCoordinator {
    pub active: bool,
    pub ready: bool,
    pub focused: bool,
    pub fullscreen: bool,
    pub hud_visible: bool,
    pub modal_visible: bool,
    pub wake_pending: bool,
    pub wake_armed: bool,
    pub direct_input_ready: bool,
}

impl OverlayCoordinator {
    pub fn state(&self) -> OverlayState {
        if self.active && !self.focused {
            return OverlayState::Background;
        }
        if self.active && (self.modal_visible || self.wake_pending) {
            return OverlayState::InteractiveModal;
        }
        if self.active
            && self.ready
            && self.fullscreen
            && self.wake_armed
            && self.direct_input_ready
            && !self.hud_visible
        {
            OverlayState::PureDirect
        } else {
            OverlayState::HudOverlay
        }
    }

    pub fn wake(&mut self) {
        if self.active {
            self.wake_pending = true;
        }
    }

    pub fn update_ui(&mut self, facts: &DesktopUiFacts) {
        self.ready = facts.ready;
        self.hud_visible = facts.hud_visible;
        self.modal_visible = facts.modal_visible;
        // 菜单真正挂载后才确认原生唤醒，旧的 HUD RPC 保持唤醒锁存。
        if facts.modal_visible {
            self.wake_pending = false;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn hidden_webview_wake_survives_stale_ui_and_focus_roundtrip() {
        let mut coordinator = OverlayCoordinator {
            active: true,
            ready: true,
            focused: true,
            fullscreen: true,
            wake_armed: true,
            direct_input_ready: true,
            ..Default::default()
        };
        assert_eq!(coordinator.state(), OverlayState::PureDirect);
        coordinator.wake();
        let mut facts = DesktopUiFacts {
            session_id: "s".into(),
            ready: true,
            hud_visible: false,
            modal_visible: false,
            mkb_enabled: false,
        };
        coordinator.update_ui(&facts);
        assert_eq!(coordinator.state(), OverlayState::InteractiveModal);
        coordinator.focused = false;
        assert_eq!(coordinator.state(), OverlayState::Background);
        coordinator.focused = true;
        facts.modal_visible = true;
        coordinator.update_ui(&facts);
        assert_eq!(coordinator.state(), OverlayState::InteractiveModal);
        facts.modal_visible = false;
        coordinator.update_ui(&facts);
        assert_eq!(coordinator.state(), OverlayState::PureDirect);
        coordinator.wake_armed = false;
        assert_eq!(coordinator.state(), OverlayState::HudOverlay);
        coordinator.active = false;
        assert_eq!(coordinator.state(), OverlayState::HudOverlay);
    }
}
