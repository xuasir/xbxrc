# PC 原生手柄采样与业务能力重设计 RFC

> 说明：复杂任务在执行中的里程碑、状态、决策变更、阻塞项统一记录在本 RFC 内；仅在任务完全完成后再单独产出 Report。本 RFC 按用户评审确认的决策定稿：**方案 A（零 SDL3 原生 OS API + 成熟开源 HID 复用）**、**在 `codex/macos-hybrid-present` 分支实施**、**保留单一 `crates/ohmygamepad/`**、**纳入 DualSense 扳机震动模拟与 LED 状态灯**，并严守**不过度设计**原则。

## Status

- Completion: M0–M4 工程实现与自动化验证已完成，待 macOS / Windows 实机手动验收
- Current State: validation_pending
- Owner: 主窗口（单窗口直接执行）
- Last Updated: 2026-12-11
- Confirmed Decisions:
  1. 技术路线：**方案 A（零 SDL3）+ 合理复用成熟开源依赖/资产**；
  2. 落地位置与命名：**`codex/macos-hybrid-present` 分支**，保留 **`crates/ohmygamepad/`**（重构为单一精炼 crate，不拆多子 crate）；
  3. DualSense 增强特性：**首版纳入**（Xbox 扳机震动 → 自适应扳机脉冲转译 + 蓝牙 LED 复位与状态灯条，默认开启、提供设置开关）；
  4. 工程红线：**不过度设计**（纯 Rust、零手写 C/Obj-C 桥、无 4 槽位/多工厂过度抽象、一步到位收口业务核心）。
- Related Docs:
  - [PC 原生视频链路重设计 RFC](2026-12-11-pc-native-video-pipeline-redesign.md)
  - [PC 原生串流顶层规划 RFC](2026-12-08-pc-native-streaming-top-level-plan.md)
  - [Xbox 输出映射、图上录入与自动输入测试 RFC](2026-11-11-gamepad-locked-input-and-extra-buttons.md)
  - [统一手柄输入 RFC](2026-10-27-unified-gamepad-input.md)
  - [Windows SDL3 FSE 手柄输入排查报告](../reports/2026-06-29-windows-sdl3-fse-gamepad-input-audit.md)
  - [手柄几何导航规范](../../dev-docs/gamepad-navigation.md)

---

## Background

### 1. 现状与瓶颈
- **当前 `main` 分支（`src/shared/gamepad/`）** 业务能力已非常完整（单活动仲裁、17+4 Xbox 映射、`DeviceMapping` 扩展键/轴与 2–4 键组合吸收、四路震动曲线、官方 `delay/duration/repeat` 调度、5 路释放屏障、快捷键、锁定录入/自动识别测试、聚焦窗口键盘模拟），但底座绑定 Browser Gamepad API：
  - 隐藏 WebView（全屏直显）即节流/停摆，阻断原生视频链路低延迟终态；
  - 采样受前端主线程牵制，macOS 缺失四路扳机震动，缺少真实电量/连接方式/型号/Elite 与 Edge 背键，且无法屏蔽 macOS 按 Home/Menu 键呼出系统手势。
- **旧 `rust` 分支（`crates/ohmygamepad`）** 验证了 Windows WinRT WGI 四路震动、macOS `GCController + CoreHaptics` 四路 Locality 参数、Windows 掌机 FSE（`GamingExperience.dll` + `XInputDirect`）与掌机/Steam 虚拟设备分类去重，但因重度绑定 `sdl3` 源码静态编译且拆成 7 个子 crate，维护成本过高。
- **`psrc`（`crates/app-input`）** 验证了零 SDL3 原生直采 + 纯 Rust DualSense/DualSense Edge/DualShock 4 HID（USB `0x01/0x02`、BT `0x11/0x31` + CRC32、固件 2.24 前后震动、电量、Edge 四背键、自适应扳机、LED、macOS `preferredSystemGestureState` 手势抑制与溢出 `needsResync`），其中与 Xbox 无关的手柄音频流（CPAL/Opus/SpeexDSP）明确剥离。

---

## Goal

1. **基础能力**：以极轻的成熟开源依赖（纯 Rust、零 SDL3、零手写 C/Obj-C 桥），在 Windows x64 与 macOS arm64（26.0+）上提供独立线程原生采集、跨驱动去重、标准+原始双轨状态、真实电量/连接态，以及 Xbox 四路震动 + DualSense 自适应扳机/LED 原生输出。
2. **业务能力**：在 `crates/ohmygamepad` 内一步到位收口全部手柄业务核心（归属、单活动选择、映射、滤波、释放屏障、短按边沿 FIFO、官方震动调度、DualSense 扳机转译、快捷键、导航意图与按需锁定 raw 流），前端保留极薄代理与既有 Vue 几何寻路引擎，100% 兼容现有配置与交互。
3. **演进能力**：当前 `main` 分支混合态立即受益；为未来原生 WebRTC 与 `SurfaceHost::set_overlay_visible(bool)` 预留零返工 Rust Trait 接口。

---

## 开源复用策略（只借成熟轻轮子，不造重型构建链）

| 能力层 | 复用的成熟开源组件 / 既有资产 | 仓库现状 | 选型收益 |
| --- | --- | --- | --- |
| **Sony & 通用 HID 传输（双端统一）** | [`hidapi`](https://crates.io/crates/hidapi) `2.6`（`macos-native` / `windows-native`，底层为 `libusb/hidapi`） | 新增 1 个轻量依赖（复用已有 `cc 1.2.56`，单 C 文件 <1s 编译，零 CMake） | **Windows 与 macOS 共用同一份 Rust `hid_sony.rs` 代码**，省去手写 macOS `IOHIDManager` Obj-C 回调与 CFRunLoop |
| **macOS Xbox / Switch / MFi & 四路触觉** | `objc2` `0.6` + `objc2-foundation` `0.3` + `block2` `0.6` + **`objc2-game-controller` `0.3`** + **`objc2-core-haptics` `0.3`** | `objc2`/`foundation`/`block2` 已在 `Cargo.lock`，仅增 2 个同族官方绑定 | **纯 Rust 实现，零 `.m` 桥接文件、零 `build.rs`**；直接复用旧 `rust` 分支已验证的 CoreHaptics 四路 Locality 逻辑 |
| **Windows Xbox 四路 / 原始 HID / FSE** | 微软官方 [`windows`](https://crates.io/crates/windows) `0.61.3`（开启 `Gaming_Input`、`Devices_Power`、`Win32_UI_Input_XboxController`、`Win32_System_Com`、`Win32_System_LibraryLoader`） | **已在 `Cargo.lock` 中，零新增 crate** | 微软官方 WinRT + Win32 绑定，一次覆盖 WGI 四路震动、RawGameController 扩展键/非标准手柄、电量、XInput 与 `GamingExperience.dll` |
| **Bluetooth CRC32 校验** | [`crc32fast`](https://crates.io/crates/crc32fast) `1.5` | **已在 `Cargo.lock` 中，零新增 crate** | 替代手写逐位 CRC 循环，SIMD 加速，零代码维护 |
| **第三方通用手柄映射库** | 社区开源 `SDL_GameControllerDB`（仓库已有 [src-tauri/resources/gamecontrollerdb.txt](../../src-tauri/resources/gamecontrollerdb.txt)） | **仓库现成资产** | 内嵌/加载既有映射库，~120 行纯 Rust 解析器即覆盖上百款主流第三方手柄，无需引入 SDL3 |
| **Sony DualSense / DS4 协议** | 参考并精简 `psrc/crates/app-input/src/hid.rs`（公开 Linux `hid-playstation.c` 规范） | 内部复用，~260 行纯 Rust | 完整拿下 USB/BT 报文、校准、固件 2.24 兼容、电量、Edge 四背键、自适应扳机与 LED，不引入音频/Opus 重依赖 |

---

## 反过度设计约束（精简红线）

1. **单一 Crate**：整个 `crates/ohmygamepad/` 仅保留 **1 个 `Cargo.toml`**，彻底摒弃旧版 7 个子 crate 拆分。
2. **单活动控制器模型**：移除旧版无用的 4 槽位（`pad-0..pad-3`）、`Merged/Split` 绑定模式与复杂 `Profile` 继承，只服务真实的 **单活动物理手柄 + 聚焦窗口键盘 + 虚拟触屏 + SystemHome** 模型。
3. **不搞多余抽象层**：不做插件注册表、不做多 Backend 动态工厂、不留空壳 placeholder；平台代码用简洁的 `#[cfg(target_os = "...")]` 分派。
4. **一步到位收口业务**：Rust 直接持有完整业务控制器，前端 `src/shared/gamepad/` 收缩为薄代理（维持现有 `InputSnapshot` 消费接口不变，现有 Vue 设置页、锁定页、导航、串流页最小改动），保留 `BrowserGamepadBackend` 仅作回退开关与前端单测夹具。

### 精炼模块结构

```text
crates/ohmygamepad/
├── Cargo.toml                  # 单一 crate，极简依赖
└── src/
    ├── lib.rs                  # 公开门面 (OhMyGamepadRuntime)
    ├── types.rs                # 稳定 DTO：DeviceInfo / Capabilities / PadState / Config / Snapshot / Diagnostics
    ├── sony_hid.rs             # DualSense / Edge / DS4 USB & BT 协议编解码 + Xbox扳机→自适应扳机转译
    ├── gcdb.rs                 # 轻量 gamecontrollerdb.txt 解析（复用 src-tauri/resources/gamecontrollerdb.txt）
    ├── driver/
    │   ├── mod.rs              # DriverEvent / OutputCommand / 设备分类 / 跨驱动去重
    │   ├── hid_sony.rs         # macOS + Windows 共用一份 hidapi Sony 采集与输出驱动
    │   ├── macos.rs            # 纯 Rust objc2: GCController + CoreHaptics 四路 + 电量 + Elite背键 + 手势抑制
    │   └── windows.rs          # 纯 Rust windows-rs: WGI 四路/原始HID/电量 + XInput/Guide/FSE 兜底
    ├── business/
    │   ├── mod.rs              # NativeInputController (归属 / 单活动仲裁 / 合流 / 快捷键 / 导航意图)
    │   ├── mapping.rs          # 17+4 Xbox 映射 / DeviceMapping / 组合键吸收 / 死区与左右独立 Y 反转
    │   ├── barrier.rs          # 5 路独立释放屏障 + 128 项数字边沿 FIFO (64ms 过期)
    │   └── haptics.rs          # 四路预设曲线 + 官方 delay/duration/repeat 调度器 + DualSense转译 + UI轻震
    └── runtime.rs              # 独立采集线程 (250Hz 活动 / 100ms 空载 / 热插唤醒 / 溢出自愈 / 1Hz 诊断)
```

---

## Scope

### In Scope
- **Rust 原生手柄库**：`crates/ohmygamepad/`（基础能力 + 业务能力统一实现），加入根 [Cargo.toml](../../Cargo.toml) workspace members。
- **Tauri 宿主模块**：`src-tauri/src/mods/gamepad/`（RPC、低频状态与导航意图事件、按需锁定 raw 订阅、窗口焦点/Windows FSE 联动、配置同步、Schema v3 1 Hz 采样诊断）。
- **配置持久化扩展**：[src-tauri/src/mods/config/](../../src-tauri/src/mods/config/defaults.rs) 100% 兼容既有 9 个手柄配置键，仅新增 2 个带默认值的 DualSense 选项（`dualsense_trigger_rumble_emulation: true`、`gamepad_led_feedback: true`）与可选回退开关。
- **前端薄代理与设置页增强**：`src/shared/gamepad/` 接入原生后端，控制器设置页展示真实型号/连接方式/电量/能力标、DualSense 开关与「重新扫描设备」入口；保留现有几何导航、图上录入、锁定测试、串流页与 `BrowserGamepadBackend` 测试夹具。

### Out of Scope
- 不引入 PS5 手柄扬声器/耳机/麦克风音频流（CPAL / Opus / SpeexDSP）。
- 不引入 SDL3 源码静态编译。
- 不申请 macOS Input Monitoring 权限（桌面键盘继续由聚焦窗口注入）。
- 不改写 Vue 几何寻路引擎与 iOS Swift 链路；不改动 Xbox 串流 wire 协议语义。

---

## Part A：基础手柄能力设计（Foundation）

### A1. 独立采集线程与节拍
- **空载（0 设备）**：100 ms 低频探测 + OS 热插拔即时唤醒，闲置 CPU 接近 0%。
- **活动（≥1 设备）**：HID 非阻塞事件读取 / `GCController` 回调 + 4 ms（250 Hz）同步周期，彻底脱离 WebView `rAF`。
- **异常自愈与干净停机**：事件队列超 256 项触发全量设备与基线重同步（`resyncCount++`）；显式 `rescanDevices` 或停机时先发停震、复位 DualSense 扳机/LED、恢复 macOS 系统手势，再同步 `join()` 线程。

### A2. 统一设备模型、能力矩阵与跨驱动去重
- **双身份**：连接期 `deviceId`（`{driver}:{inst}:{gen}`）+ 持久化 `layoutKey`（稳定承载跨次插拔的 `DeviceMapping` 与背键配置）。
- **显式能力矩阵**：`standard`、`rumble`、`triggerRumble`、`adaptiveTriggers`、`battery`、`led`、`touchpad`、`extraButtons`（具名扩展键列表）。
- **真实元数据**：
  - `family`: `Xbox360 | XboxOne | XboxSeries | XboxElite | DualSense | DualSenseEdge | DualShock4 | SwitchPro | JoyCon | Generic`
  - `connection`: `Usb | Bluetooth | WirelessDongle | BuiltinHandheld | Unknown`
  - `power`: `PowerState { Wired, OnBattery, Charging, Charged, Unknown }` + `batteryPercent: Option<u8>`（硬件不上报即 `None`，绝不造假）
  - `classification`: 复用旧 `rust` 分支掌机 VID/PID 表（ROG Ally / Xbox Ally X / Steam Deck / Legion Go / MSI Claw）与 Steam Virtual 识别。
- **跨驱动互斥优先级**：`SonyHid` > `WGI / GCController` > `XInputDirect` > `GenericHid`：
  - macOS：`GCController` 跳过 `GCDualSenseGamepad` / `GCDualShockGamepad`（由 `hid_sony` 唯一接管）；
  - Windows：`hid_sony` 独占 Sony VID `0x054C` 已知 PID；WGI 活跃时自动退隐同 `PlayerIndex` 的 `XInputDirect`，仅在 FSE 冷启动或 WGI 钝态时由 XInput 顶上。

### A3. 双轨状态与原生硬件输出
- **`StandardPadState`**：17 标准按钮（`0.0..=1.0`）+ 2 模拟扳机（`0.0..=1.0`）+ 2 摇杆（`-1.0..=1.0`，上负下正）；PS 手柄按物理位置对齐 Xbox 标准键。
- **`RawPadState`**（≤128 按钮 / ≤64 轴）：标准槽 `0..16` + 厂商扩展槽 `17+`：
  - DualSense / Edge：`17 = Touchpad Click`、`18 = Mic Mute`、`19..22 = Edge FnL/FnR/LeftPaddle/RightPaddle`；
  - Xbox Elite / Series：`17 = Share`、`18..21 = Paddle 1..4`；
  - 非标准 HID：经内置 `gamecontrollerdb.txt` 尝试标准投影，同时保留完整原始槽供 `DeviceMapping` 标定。
- **平台硬件输出原语**：
  - **Windows Xbox**：WGI `Gamepad.SetVibration` 四路独立马达（失败退回 XInput 双马达）；`XInputGetStateEx`（动态 `GetProcAddress` ordinal 100）补齐 Xbox Guide 键；
  - **macOS Xbox / 通用**：`objc2-core-haptics` 四路 `GCHapticsLocality`（Left/Right Handle + Left/Right Trigger），沿用旧 `rust` 分支 8 ms 合并窗口、最小脉冲时长保护与安全强度封顶；游玩/锁定态置 `preferredSystemGestureState = GCSystemGestureStateDisabled`；
  - **双端 PlayStation (`hid_sony.rs` + `sony_hid.rs`)**：USB `0x02` / 蓝牙 `0x31`（`crc32fast` 校验 `0xA2` 前缀），支持固件 2.24 前后兼容震动、双侧自适应扳机效果块、LED/玩家灯与蓝牙首次 LED 动画复位（蓝牙写频 ≥10 ms 合并节流防阻塞）。

---

## Part B：手柄业务能力设计（Business — 单一 Rust 权威）

### B1. 归属门控与多源仲裁
- **三态归属**：`InputOwner = Ui | Stream | Blocked`（沿用 `backgroundPolicy`、Tauri 窗口焦点、Windows FSE 前台 HWND 与多 key 捕获集合，含 `exclusiveCapture`）。全屏直显隐藏 WebView 时，原生窗口仍聚焦，Rust 保持 `Stream` 归属不受节流。
- **单活动设备选择**：仅 1 台设备自动选中（物理 > 掌机内置 > Steam Virtual）；选中设备断开后等待其他设备新键上升沿接管或设置页显式切换。
- **多源合流**：
  - UI 分支：`merge(uiBarrier(physicalStandard), keyboardUiBarrier(keyboardUi))`；
  - 游戏分支：`Gamepad` 经 `applyGameControls` 或 `Keyboard` 经 `keyboardMapping`，与 `virtualBarrier(virtualTouch)` 合流；
  - `SystemHome`：非 `Blocked` / 非 `exclusive` / `streamReady` 时置位 `gameState.buttons.home = 1`。
  - 聚焦窗口键盘模拟保留现有前端 `keyboard-fallback-bridge` 捕获并注入 Rust 控制器，不申请 macOS 输入监控权限。

### B2. 映射、滤波、释放屏障与短按 FIFO
- **100% 兼容现有配置**：`gamepad_game_controls`（双射 17 按钮、最多 64 个 `DeviceMapping`、每布局最多 21 目标、单键/背键 `any` 与 2–4 键 `all` 组合及组成键吸收、`signed/positive/full` 轴、0–30% 独立圆形死区、0.03 扳机死区、左右独立 Y 反转）与 `gamepad_keyboard_mapping`（含 `chords`）。
- **防粘键与短按保真**：
  - 5 路独立释放屏障（`ui / keyboardUi / game / virtual / rawGame`），在归属、设备、配置、捕获变化时即时 `rearm()`；
  - **128 项数字边沿 FIFO（64 ms 过期进 neutral）+ 模拟轴 latest**，解决短按在轮询间隙被吞的问题。

### B3. 触觉业务调度（四路预设 + 官方时序 + DualSense 增强）
- **官方时序调度器**：在 Rust 独立时钟实现 `startDelayMs` + `durationMs` + `repeat (0..255)`，按 `generation` 原子取消旧震动并在切归属/切设备/断开/关开关时立即停震。
- **四路分通道强度曲线**：原样保留 `realistic / enhanced / full` 三档及 `leftGrip / rightGrip / leftTrigger / rightTrigger` 分通道 `gamma + scale` 计算。
- **DualSense 自适应扳机模拟 Xbox 扳机震动（首版纳入）**：
  - 当活动设备为 DualSense / Edge 且 `dualsense_trigger_rumble_emulation = true` 时，将 Xbox 下发的 `leftTrigger / rightTrigger` 震动映射为 DualSense 自适应扳机 `Vibration` 脉冲（30–50 Hz，振幅随强度线性映射，起点 0）；强度归零或停震时立即恢复 `Off`（零阻力）；握把通道继续独立驱动主马达。
- **LED 状态指示（首版纳入）**：
  - `gamepad_led_feedback = true` 时，DualSense / DS4 连接即复位蓝牙呼吸灯，常规显示 Xbox 品牌绿，低电量（≤15%）切琥珀提示，停机/关闭开关恢复默认。
- **UI 轻触觉与分通道试震**：支持 `ui_haptics`（焦点/确认短脉冲）及设置页四通道独立试震。

### B4. 快捷键、几何导航、锁定工作流与串流对接
- **快捷键（`stream_menu_shortcuts`）**：Rust 侧检测 `menu`（默认 `Menu + View`）与 `diagnostics`，按住仅触发一次并吸收组成键；触发时发事件给 Vue（未来全屏直显态同步唤醒 `SurfaceHost::set_overlay_visible(true)`）。
- **几何导航**：Rust 负责 450 ms / 140 ms 连发与意图边沿投影，Vue `inputDispatcher` + 几何寻路引擎继续作为唯一 DOM 焦点权威。
- **锁定测试与图上录入**：常态零高频 raw IPC；进入锁定页调用 `setRawObservation(sessionId, true)` 后按需推流 `physicalRaw` 与全设备样本，完整保留现有双出口（`Menu+View` 长按 1 s / `Ctrl+Shift+Esc`）与最近活动源自动识别。
- **两阶段串流发送**：
  - **Phase 1（当前 `main` 混合态）**：Rust 通过低开销事件/Channel 将差量 `GamepadFrame` 交付前端 `InputService / InputWorker`，并将 WebRTC 下行 `Vibration` 报文转发 Rust 播放；保留 `BrowserGamepadBackend` 作为回退开关/单测夹具。
  - **Phase 2（未来 `rust` 线直连预留）**：`NativeInputController` 暴露简洁 `StreamInputSink` 回调，后续零改动直连 `libwebrtc` DataChannel 与全屏直显。
- **UI 与诊断**：设置页展示真实型号/连接方式/电量/充电态/能力标、DualSense 两项开关与「重新扫描设备」；后台 1 Hz 输出 Schema v3 `input.sampling` 诊断摘要。

---

## Plan（精炼五步落地）

1. **M0 · 单 Crate 骨架与业务核心（`crates/ohmygamepad`）**
   - 建立 `crates/ohmygamepad/` 并加入根 workspace；落地 `types.rs`、`gcdb.rs` 与 `business/{mod,mapping,barrier,haptics}.rs`。
   - 用完整 Rust 单测对拍现有 TS 单测矩阵（映射/组合吸收/死区/Y反转/5路屏障/FIFO/官方震动调度/快捷键/配置兼容）。
2. **M1 · PlayStation 原生 HID（`sony_hid.rs` + `driver/hid_sony.rs`）**
   - 落地 DualSense / Edge / DualShock 4 USB & BT 编解码、`crc32fast` 校验、固件 2.24 兼容、电量/Edge 四背键、Xbox 扳机→自适应扳机转译与 LED 控制，以及双端共用 `hidapi` 驱动和协议向量单测。
3. **M2 · 双平台原生驱动（`driver/macos.rs` + `driver/windows.rs` + `runtime.rs`）**
   - macOS：纯 Rust `objc2-game-controller` + `objc2-core-haptics`（Xbox/Switch/MFi、四路 Locality 震动、电量、Elite 背键、系统手势抑制、与 Sony HID 严格互斥）。
   - Windows：纯 Rust `windows 0.61.3`（WGI 四路/RawGameController/电量 + `XInputGetStateEx` Guide 键 + `XInputDirect`/`GamingExperience.dll` FSE 兜底与去重）。
   - `runtime.rs` 独立采集线程（250 Hz 活动 / 100 ms 空载 / 热插唤醒 / 溢出自愈 / 1 Hz 统计）；验证 macOS arm64 编译链接与 `x86_64-pc-windows-msvc` 目标编译检查。
4. **M3 · Tauri 宿主与配置接入（`src-tauri/src/mods/gamepad/` & `config/`）**
   - 接入 RPC（snapshot / select / capture / rawObservation / keyboardState / virtualState / systemHome / rumble / stopRumble / rescan）、窗口焦点与 FSE 绑定、配置默认值/校验（新增 DualSense 2 个开关）与 Schema v3 1 Hz 诊断。
5. **M4 · 前端薄代理、设置页增强与整体验证**
   - 前端接入原生后端（保留 Browser 回退夹具），补齐设置页真实设备状态（型号/连接/电量/重扫）与 DualSense 两项开关；跑通全部 Rust 单测、前端 Vitest、几何导航覆盖、`cargo fmt`、`pnpm lint:fix`、`vue-tsc --noEmit` 与打包检查，交付用户进行 macOS / Windows 实机验收。

---

## Validation

- [x] **Rust 业务核心单测**：映射/组合吸收/死区/Y反转/5路释放屏障/128项 FIFO/官方震动调度/四路预设/快捷键/GCDB 解析全量通过（`cargo test -p ohmygamepad` 18/18）。
- [x] **Sony HID 向量单测**：DualSense/Edge/DS4 USB & BT（含 CRC32）、固件 2.24 前后、电量/充电、Edge 四背键、自适应扳机转译与 LED 复位通过。
- [x] **平台编译与静态门禁**：macOS arm64 完整编译与单测（`cargo test -p xbxrc --lib`、`--no-default-features`、`--features native-hybrid,native-gamepad`）、`cargo check -p ohmygamepad --target x86_64-pc-windows-msvc`、`cargo fmt --check`、`pnpm lint:fix`、`pnpm typecheck`、`pnpm test` 与 `pnpm test:navigation-coverage` 全部通过。
- [ ] **实机验收（用户手动验收）**：
  - [ ] macOS arm64：Xbox（USB/BT）四路震动/电量/手势抑制；DualSense/Edge（USB/BT）输入/背键/扳机模拟/电量/LED；热插拔与锁定录入/测试。
  - [ ] Windows x64（含 FSE 掌机）：WGI 四路震动 + Guide 键 + FSE XInput 兜底去重；DualSense USB/BT；第三方手柄标定。
  - [ ] 空载 100 ms 低功耗、实体 250 Hz 采样稳态与 1 Hz Schema v3 Trace 预算通过。

---

## Risks

1. **macOS `hidapi` 与 `GCController` 对 Sony 设备并发打开**：需确保 `hidapi` 使用非独占打开模式，同时 `GCController` 严格跳过 `GCDualSenseGamepad` / `GCDualShockGamepad`，避免双重响应或权限弹窗。
2. **Windows `XInputGetStateEx` 动态加载与 Steam Input 共存**：`ordinal 100` 缺失时安全回退 `XInputGetState`；开启 Steam Input 时通过 VID/PID 过滤 + `isSteamVirtual` 降权保证物理设备优先。
3. **DualSense 蓝牙 Output Report 写频**：强制 ≥10 ms 合并节流与脏标记下发，防止高频震动/扳机指令阻塞蓝牙 HID 写队列。
4. **Windows 交叉编译依赖**：`hidapi`（`windows-native`）在 macOS 交叉 check Windows 目标时如需 C 编译器工具链，需提前确认本机 `cargo check --target x86_64-pc-windows-msvc` 可过或隔离 C 编译门禁。

---

## Progress

- [x] M0: `crates/ohmygamepad` 单 crate 骨架、GCDB 与 Rust 业务核心
- [x] M1: PlayStation 纯 Rust HID 协议、扳机转译与双端共用 `hidapi` 驱动
- [x] M2: macOS (`objc2`) 与 Windows (`windows-rs`) 原生驱动及独立采集线程
- [x] M3: Tauri 宿主接线、配置扩展与 Schema v3 诊断
- [x] M4: 前端薄代理、设置页增强与自动化验证

---

## Execution Notes

- Date: 2026-12-11 | Status: planned
- Update: 按用户评审意见完成定稿瘦身——采用方案 A（零 SDL3）+ 成熟开源复用（`hidapi` 双端共用、`objc2-game-controller`/`objc2-core-haptics` 纯 Rust 零 Obj-C 桥、`windows 0.61.3`、`crc32fast`、仓库既有 `gamecontrollerdb.txt`）；当前 `main` 分支保留单一 `crates/ohmygamepad/`；纳入 DualSense 扳机震动模拟与 LED；砍掉 7 子 crate、4 槽位与多余抽象。
- Decision: 仅新增 3 个轻依赖（`hidapi` + macOS `objc2-game-controller`/`objc2-core-haptics`），纯 Rust 一步到位承接基础与业务能力。
- Risk/Blocker: 待用户最终确认后即按 M0–M4 启动实施。

- Date: 2026-12-11 | Status: validation_pending
- Update: M0–M4 已全部落地到 `codex/macos-hybrid-present` 工作区：`crates/ohmygamepad/`（单 crate 业务核心 + GCDB + Sony HID + macOS `objc2` + Windows `windows 0.61.3` + 250 Hz/100 ms 采集线程）、`src-tauri/src/mods/gamepad/`（RPC/事件/配置开关/窗口焦点同步/1 Hz Schema v3 诊断，默认开启 `native-gamepad` feature 且保留 `--no-default-features` 回退）与前端 `NativeGamepadBackend` 薄代理、设置页真实设备详情/重扫/DualSense 双开关及多语言文案。
- Validation: `cargo fmt -p ohmygamepad -p xbxrc -- --check`、`cargo test -p ohmygamepad`（18/18）、`cargo check -p ohmygamepad --target x86_64-pc-windows-msvc`、`cargo test -p xbxrc --lib`、`cargo check -p xbxrc --no-default-features`、`cargo check -p xbxrc --features native-hybrid,native-gamepad`、`pnpm lint:fix`、`pnpm typecheck`、`pnpm test`、`pnpm test:navigation-coverage` 全部通过。
- Risk/Blocker: macOS 主机无法为无关 C 依赖 `aws-lc-sys` 编译 Windows SDK 头文件，因此 `xbxrc` 整包 Windows 链接与实机手柄验收（macOS arm64 + Windows x64 / FSE 掌机）待用户实机手动验收。
