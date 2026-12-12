# PC 纯原生串流 M5 实施报告

M5 工程完成，四态直显、会话按需系统治理、原生 MKB 与键盘模拟手柄已接入当前 `native` 分支。双端物理上屏、硬件输入和 60s 六维 A/B 沿用 M6 真机验收。

- RFC：[PC 纯原生串流架构](../rfcs/2026-12-12-pc-pure-native-architecture-and-engine-switch.md)
- 证据：[M5 定向冒烟](../../dev-docs/validation/2026-12-12-pc-pure-native-m5/README.md)

## 交付

1. `DesktopStreamHost` 用 Rust `OverlayCoordinator` 管理 `PureDirect / HudOverlay / InteractiveModal / Background`。全屏、媒体就绪、HUD/弹窗关闭且原生唤醒注册成功时隐藏 WebView；手柄快捷键和 Ctrl+Shift+M 先恢复原生视频叠层，再交付菜单事件。唤醒锁存等待弹窗挂载确认，旧 HUD RPC 保持锁存；快捷事件由进程内 sink 统一交付。
2. `keepawake` 随活跃 RTC 会话启停；休眠时释放键鼠和键盘状态，唤醒/网络变更带冷却和去重执行当前会话 ICE Restart，失败复用既有重连监督。macOS 消费系统 thermalState/低电量，Windows 消费系统 CPU 频率上限和省电状态；压力升高关闭 SR/FG，恢复后重新应用保存的显示意图。
3. `xbox-streaming-protocol` 补齐 Mouse/Keyboard 编码和通用 28B 原帧反馈合批，所有原生输入共用会话序列。MKB 受标题能力、用户启用、聚焦和 UI 归属门控；背压保留边沿，UI/失焦释放按键并吸收持键。
4. 参考 `rust` 分支 `OhMyGamepadKeyboardMapper`、`keyboard_desktop` 和 `macos_keyboard_hid`，将聚焦键盘采样与映射接入 Rust。现有自定义映射、2–4 键组合吸收、固定 UI 映射、编辑焦点抑制、失焦释放沿用公共合同；键盘模拟手柄持续注入现有 `ohmygamepad` 250Hz 采样。前端提交文本编辑焦点事实，原生快照明确键盘权威状态。

## 验证

协议 15 项、键盘映射 1 项、桌面状态/生命周期/背压 3 项、RTC 13 项、前端 33 项定向测试通过。额外复核同会话 Restart 和原生 Trace 4096B 预算；`cargo fmt --all --check`、`pnpm lint:fix`、`pnpm typecheck`、原生 macOS 构建及无默认特性编译通过。Windows 原生事件源通过缓存 Windows SDK 的 C++ 语法检查。

协议向量由 `main@b374d7659de9318e402c8d9d4d8ed808df34f3fa` 的原始 `InputPacketEncoder.ts` 实际执行生成，覆盖负相对位移、滚轮、多条 Mouse/Keyboard 报告、按键边沿和序列边界。Trace 门禁根据当前源码入口选用原生 Rust 预算测试，main 浏览器入口继续沿用原测试。

## 实机边界

- macOS 26.0：菜单唤醒耗时、隐藏 WebView 后的 Metal 直显、键盘持续输入、休眠/漫游和 SR/FG 压力恢复需要实际串流取证。
- Windows x64：完整 MSVC/libwebrtc 链接、Raw Input/焦点/鼠标锁定、Independent Flip/VRR、MFT NV12 SRV 回归及系统频率限制的设备支持进入 M6。CPU 频率上限是系统功耗/温控压力代理，硬件温度值保持独立。
- 既有 `target/native` 和 Windows SDK 缓存继续供开发使用。本轮一次性编包脚本、浏览器参考副本和日志位于 `/private/tmp/xbxrc-m5-20261212`，验收后清理；保留仓库证据和协议向量。

下一步执行 M6 双端真机专项与 60s 六维 A/B 验收。
