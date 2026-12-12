# 原生串流通道与输入交付

工作区：`codex/macos-hybrid-present`，2026-12-12，`pure-native / libwebrtc`。用户确认键盘和 USB 手柄只能操作 UI；最初菜单 UI 修复已撤回，本轮收敛到原生启动协议与输入交付。

## 实流事实

源日志：[runtime-trace-1797067686779-1.jsonl](../../../runtime-logs/runtime-trace-1797067686779-1.jsonl)，3130 行、64.442 秒。

| 通道 | 本次日志状态 | 证据 |
| --- | --- | --- |
| input | open | seq244，+14.803s |
| control | open | seq245，+14.803s |
| chat | open 后关闭 | seq246 open；4ms 后 closing；8ms 后 closed |
| message | open，有实际下行 | seq247 open；seq255 titleInfoChanged |

四通道创建 profile 与 Browser 保持相同标签、protocol 和 ordered 参数。共享 iOS 合同将 chat 关闭视为可选通道事件；其影响仍需在 Xbox 新实流中确认。输入 owner 存在 UI/stream 切换；旧 trace 的游戏输入提交证据缺失，远端游戏响应待实机验收。

## 本轮修复

PC Browser 当前在 `HandshakeAck` 后启动 control/input；control 依次授权、移除手柄，再延迟 500ms 添加。原生此前在各通道 open 时立即 bootstrap 并直接添加手柄。

原生现按 `ACK → 六条 post-handshake → control 授权/removed 与 input metadata → 500ms 到期 added` 执行。启动状态由成功提交确认，阶段内失败保留重试；独立 100ms 低频 tick 执行到期添加。游戏输入等待 ACK、control 和 input 引导完成；chat 沿可选通道语义处理。

`channelProtocolSend` 记录启动报文的通道、类别、长度、wasAdded、sent/error；`healthSnapshot` 增加四通道与 ACK/bootstrap 状态及 `inputPackets.attempted/sent/refused/failed`。记录保留提交事实，凭据和报文正文保持脱敏。

## 最小验证

- 协议单测：13/13 通过，覆盖 ACK 门禁、发送中状态、部分失败重试、重复 ACK、500ms 注册和 chat 关闭。
- pure-native 宿主与双向桥接：7/7 通过，覆盖 ACK 前拒绝、ACK 后输入提交、帧反馈合批、下行震动及热插拔。
- 真实 libwebrtc 双端回环：1/1 通过（0.20s），回环对端收到四通道数据、延迟注册和二进制输入。
- `cargo fmt --all`、`git diff --check` 通过。

首次宿主冒烟 6/7：video_bridge 旧夹具仅打开 input；补齐 control/message open 和 ACK 后通过。后续宿主编译遇到工作区新增截图接口缺口；补齐现有 DataProvider 字节保存接口和公开 LocalMedia 路径后通过。其他音频与截图改动保持。

本轮通过的 21 项属于原生路径验证。此前撤回方案的 22 项前端测试记录已由当前证据替换。完整机器摘要见 [summary.json](summary.json)。

## 实机待验与清理

更新后的开发版已编译并运行：`pure-native,native-gamepad`，本机 Node 22.23.5，Vite `localhost:1420`；应用构建耗时 34.76s。

更新后的 dev 进入原生串流；出画后松开切换按键，分别用 USB 手柄方向键/A 和已配置的键盘模拟输入确认 Xbox 游戏响应。新 trace 核对 ACK、authorizationRequest、wasAdded false→true，以及 inputPackets.sent 增量。回环对端收包和 Xbox 游戏响应分别保留验收证据。

本轮一次性脚本通过 heredoc 执行，临时文件新增为零；前阶段 Vitest results.json 和空 .vite-temp 已清理（15,409B）。本轮测试进程已结束，原始日志、共享 Cargo target/依赖及开发进程继续保留；开发进程创建的空 .vite-temp 保留；收尾时磁盘可用约 28GiB。

## 采样与发送追查（续）

故障日志原生采样约 206–207Hz，publishedCount 对应快照发布。代码确认业务层只在变化时交付串流帧：100ms 发出状态，104ms 的最后摇杆变化被 8ms 节流，108ms 同值采样缺少交付，导致末次状态丢失。新增恒定摇杆/持键/中性帧用例在修复前失败。

当前串流 owner 每次采样交付最新逻辑态，由现有 8ms 桥接节流发送；同值采样接住末次模拟轴值，数字按键边沿和 reset 立即提交。串流归属保持 4ms 采样，覆盖无物理设备的键盘/虚拟输入。原生 sink 持续消费帧；Tauri stream-frame 事件保留无 sink 回退。1Hz sampling 增加 routing，投影输入归属、UI 捕获和物理/键盘/游戏状态是否活跃。

本轮最小验证：ohmygamepad 19/19、权威采样控制器到 input 通道联调 1/1 通过，fmt/diff 通过。联调验证 104ms 节流后 108ms 的末次轴值与 south 持键成功入包，109ms 松键和111ms复位立即发送。dev 自动重编译完成（最后一轮21.41s），应用进程43847运行中。

刚检查的最新 trace 为 runtime-trace-1797070071471-1.jsonl，覆盖启动界面：owner=ui、streamReady=false、约9.6Hz空闲采样。更新后的 Xbox 实流发送效果待新会话验收：操作时 routing.owner=stream、gameActive 随操作变化、inputPackets.sent 递增，并核对游戏响应。本轮一次性脚本均通过 heredoc 执行，临时文件新增为零；dev、原日志和共享 target 继续保留，可用磁盘约28GiB。详见 [本轮机器证据](sampling-send-audit.json)。

## 全输入审计与 Xbox 持按（最终续查）

已修复独立 Home 发包/采样覆盖、菜单受控 Home 交付、原生菜单快捷事件、组合键 UI 投影吸收及 backend capture 退出清理。前端91/91、Rust采样20/20、原生宿主11/11与lint/typecheck/fmt通过。更新后的原生dev已编译（21.96s）并运行，session88255/PID47329；旧session23037已结束。

完整输入矩阵、RED/GREEN、原生MKB能力边界、实机验收和清理记录见 [全输入审计](all-input-audit.md) · [机器摘要](all-input-audit.json)。Xbox远端输入响应保持待验。
