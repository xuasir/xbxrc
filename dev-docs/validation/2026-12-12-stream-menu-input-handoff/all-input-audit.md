# 串流全输入审计与 Xbox 持按修复

工作区：`codex/macos-hybrid-present`。日期：2026-12-12。运行路径：`pure-native → ohmygamepad → native_rtc → libwebrtc`。

## 已确认断点与修复

1. 菜单 Home 原先在 TypeScript 单独编码 38B 包，序列从 `0x40000000` 起；Rust 常规采样另用序列并发送中性态，会覆盖持按。现在 `NativeRuntime.pressHome → InputController.setSystemHome → gamepad RPC → Rust`，Home 与其他输入共用采样状态、编码器、序列及会话时钟。短按 150ms，长按 1000ms；重复请求延长持按，停止/重启/启动失败清理会释放 Home。
2. Rust 菜单捕获允许受控 Home 存在，原先仅 `owner=stream` 交付帧。现在当前或上一帧 Home 活跃时也交付，持续保留持按，并补松开中性帧。独占捕获、后台 blocked 与 streamReady 门禁保留；Home 活跃期间保持 4ms 采样。
3. Rust 已发送 `gamepad:shortcut`，NativeGamepadBackend 原先缺少监听。现在菜单/诊断事件经过公共 InputController 回到既有 `stream-menu-toggle-requested`；前端复用 Rust 权威组合判断，generation 隔离迟到事件，停止和初始化失败清理监听。
4. 进一步审计发现：Rust 已消费组合键，前端从 physicalState 重建 uiState 会再次透出 Menu/View 等导航键。新增 `authoritativeUiState` 投影并消费 Rust 已处理的 UI 态；公共层继续执行捕获与输入归属门禁。
5. InputController 停止时原先仅清本地 capture。现在先向 backend 设置 streamReady=false，再逐项释放 capture，随后停止 backend，覆盖热切换与 HMR 收尾。
6. 前一轮已修复变化帧被 8ms 节流丢尾：串流持续交付最新采样；模拟轴保持 8ms 合并，数字边沿/reset 即时提交。通道启动已补 ACK 后引导、成功提交确认/重试、control 授权及 removed→500ms added。

## 全输入矩阵

| 输入/功能 | 当前路径与行为 | 验证与边界 |
| --- | --- | --- |
| 物理手柄 ABXY、方向键、Menu/View、肩键、摇杆按下 | 原生驱动 → Rust 映射/释放屏障 → 38B 手柄编码 → input | 采样器与原生桥接通过；Xbox 响应待实流 |
| 双摇杆、双扳机、扩展/背键映射 | Rust 权威映射、死区/反转、数字 FIFO、合并状态 | 已有映射和 FIFO 用例通过；末次轴值联调通过 |
| 键盘模拟手柄 | controlSource=keyboard → fallback bridge → gamepad RPC → Rust 同一采样/发送路径 | 键盘桥测试通过；blur、隐藏、可编辑焦点与配置切换清键 |
| 虚拟状态入口 | GamepadDriver/InputController.setVirtualState → Rust merge | 共用归属、释放屏障；streamReady=false 清空 |
| 菜单“按下 Xbox”与“长按 Xbox” | 150ms/1000ms 受控 Home，统一 Rust 编码与序列 | 前端时序、菜单捕获、持续持按、松键为零及递增序列联调通过 |
| 右上 Xbox 按钮 | pointer、Enter/Space、手柄 nav-action → 600ms 长按识别 → 上述 Home | 组件/页面测试通过；消费补发 click，动作后归还输入 |
| 菜单/诊断组合键 | Rust check_menu_combo → shortcut 事件 → 公共菜单入口；Rust UI/game 态吸收组合键 | 监听、迟到事件、吸收 UI 投影测试通过 |
| B/Esc 返回、继续游戏、快捷区退出 | 既有 Focusable on-back/Escape → closeSheet/releaseUiInput → 游玩焦点 | 输入路由与页面交接测试通过 |
| 遮罩、文字面板、后台与退出 | capture/exclusive/blocked/streamReady 和各来源释放屏障 | 独占面板阻断受控 Home；停止显式清理 backend captures |
| 下行震动 | input 二进制 → Pre-V8/V8/Legacy 解码 → 原生手柄四路震动 | 宿主桥接通过，保持归属与用户震动设置 |
| 文本与 SystemUI | message 下行事务 → NativeRuntime/页面文本面板；sendText/sendTransaction 回传 | 工作区并发实现保留；NativeRuntime 定向测试覆盖 |
| input/control/message/chat | 四通道已创建；ACK/control/input bootstrap 门禁及提交计数已装配 | 旧实流 input/control/message open；chat 在 open 后8ms closed，按可选通道语义处理；历史真实 libwebrtc 四通道回环通过 |
| 原生鼠标键盘透传（MKB） | 现有 input_packet/input_bridge 覆盖手柄报告；MKB 编码/装配列于既有 RFC G12/M5 | 当前能力待实现；键盘模拟手柄走已接通路径 |

MKB 规划：[现有 RFC G12](../../../docs/rfcs/2026-12-12-pc-pure-native-architecture-and-engine-switch.md)。通道与采样前两轮证据见 [README](README.md) 和 [sampling-send-audit.json](sampling-send-audit.json)。

## 最小验证

- RED：`holds Home` 150ms/1000ms 用例在修复前失败；Rust `system_home_survives_menu_capture_and_releases_with_a_neutral_frame` 在修复前缺少 stream_frame。
- RED：`keeps Rust-consumed shortcut buttons out of UI navigation` 复现前端 Menu/View=1，Rust UI 态已为中性。
- GREEN：8 个前端定向文件，91/91（1.60s），覆盖 NativeRuntime、NativeBackend、InputController、键盘桥、Xbox 按钮、输入路由、页面交接和后端生命周期。
- GREEN：`cargo test -p ohmygamepad --lib` 20/20；`cargo test -p xbxrc --features pure-native --lib mods::native_rtc` 11/11（其中 4 项为工作区并发 coordinator 测试）。Home 桥接核对 held mask=2、递增序列、release mask=0。
- `pnpm lint:fix`、vue-tsc、cargo fmt、git diff --check 通过。
- 页面测试首轮 81/82：并发截图接口变更增加 currentTitleId/saveNativeStreamScreenshot，旧夹具缺字段；夹具同步后全绿。
- dev 首次编译出现并发音频字段 local_audio_track_bound 的 Mock 初始化缺项；补齐初始化和麦克风切换后编译通过，耗时 21.96s。

## dev 与实机验收

更新后的 dev 已运行：session=88255，应用 PID=47329，Vite=http://localhost:1420/，features=pure-native,native-gamepad。新 trace：`runtime-logs/runtime-trace-1797071904016-1.jsonl`；当前记录用于启动检查，Xbox 远端输入响应由用户实机验收。

重新进入原生串流，分别执行：菜单短按 Xbox、长按 Xbox、B/Esc/继续游戏、USB 手柄方向/A/摇杆/扳机，以及已配置的键盘模拟输入。松开菜单切换键后观察游戏响应。新 trace 核对 `nativeHomeStateRequested`、`input.sampling.routing`、`healthSnapshot.inputPackets.sent/refused/failed`；请求事件表示 Home 请求，sent 表示本地提交，Xbox 画面响应提供远端证据。

## 清理

本轮一次性编辑使用 heredoc，临时脚本为零。前端测试与 lint/typecheck 已结束，删除本轮 Vitest results.json；保留运行中 dev 的 .vite-temp、依赖/共享 target、原始 runtime trace 和本目录最终证据。清理量与可用磁盘写入 [all-input-audit.json](all-input-audit.json)。
