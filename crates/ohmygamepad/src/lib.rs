//! PC 原生手柄采样底座与统一业务能力引擎（零 SDL3）。
//!
//! - 跨平台共享 PlayStation HID（DualSense / Edge / DS4 USB & Bluetooth）
//! - macOS 纯 Rust `objc2-game-controller` + `objc2-core-haptics` 4-locality 震动
//! - Windows 纯 Rust `WGI` + `XInputGetStateEx` (Guide 键与 FSE 冷启动直连) + `GamingExperience.dll` FSE 探测
//! - 权威 Rust 业务引擎（归属状态机、单活跃仲裁、17+4 映射/组合吸收、5 路释放屏障、128/64ms FIFO、官方震动调度器）

pub mod business;
pub mod driver;
pub mod gcdb;
pub mod keyboard;
pub mod runtime;
pub mod sony_hid;
pub mod types;

pub use business::{HardwareOutputCommand, NativeInputController, NavigationDispatch, StepEffects};
pub use runtime::{NoopCallbacks, OhMyGamepadRuntime, RuntimeCallbacks};
pub use types::*;
