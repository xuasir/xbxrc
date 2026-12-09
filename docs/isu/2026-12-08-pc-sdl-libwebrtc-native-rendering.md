# PC SDL3、libwebrtc 与原生渲染路线评估

日期：2026-12-08。状态：方向探索。范围：Windows/macOS 桌面；依据仓库源码与历史文档，性能收益为待验证假设。

## 问题与机会

PC 原生路线技术可行。优先推荐保留 Tauri + Vue 产品界面，在 `rust` / Native WIP 中验证 SDL3 输入、libwebrtc 音视频接收与平台原生呈现。完整 SDL 客户端可作为后续产品形态决策。

预期价值集中在成熟接收恢复、解码后帧调度、硬解纹理共享和输入发送路径。完整替换应用界面另需重建游戏库、设置、登录、文本输入、无障碍与系统集成，其收益需要单独证明。

## 当前基础与有效约束

- 当前工作树属于 `release/test`。2026-11-02 发行隔离方案将 Browser stable/beta 放在 `main`，原生媒体与 SDL3 输入放在 `rust`，Native WIP 使用独立安装身份与更新源。
- 本轮读取的本地 `rust` 分支 HEAD 为 `4b250f17`。该分支使用 `rtc 0.9.0`、FFmpeg、cpal/Opus，已有 SDL3 手柄、D3D11 原生呈现、macOS 原生层及 wgpu 实现。
- 当前 iOS 源码已有 libwebrtc runtime、Metal renderer、NV12/CVPixelBuffer 输入、latest-only mailbox 与呈现诊断。共享 Rust 控制面、Xbox DataChannel 协议和生命周期经验可复用；Swift 实现与 iOS XCFramework 属于平台专用资产。
- 2026-05 的库评估提出用完整 libwebrtc 接收链验证成熟闭环；此记录提供动机。2026-11 的发行隔离和 iOS 行为对齐文档提供当前边界，后续桌面性能结论由 fresh trace 决定。
- 公共认证、Xbox API、会话、信令、配置与日志继续由 Rust 负责；几何导航及输入归属合同继续复用。macOS 最低版本保持 26.0。
- 技术栈、transport 与运行时边界调整经正式 RFC 固化后实施。本轮只产出评估文档。

## 可选方向

| 方向 | 收益 | 成本与适用性 |
| --- | --- | --- |
| 优化现有 Browser | 交付快，继承成熟浏览器媒体能力 | 媒体内部队列、纹理共享与上屏控制依赖 WebView 能力 |
| Tauri + Vue、SDL3 输入、libwebrtc、原生呈现 | 复用产品界面，获得完整成熟接收链与原生调度控制 | 需要桌面 SDK、FFI、硬解与呈现适配；推荐优先验证 |
| SDL3 全客户端、libwebrtc、原生呈现 | 主窗口与输入事件管理集中，可减少活动 WebView 的资源占用 | 需要选择 UI 技术并重建产品界面、导航、文本与无障碍；属于完整客户端迁移 |

## 推荐结构与职责

```text
Tauri + Vue：游戏库、设置、登录、串流菜单
Rust：认证、Xbox API、SessionFlowService、信令、配置、诊断
  ├─ SDL3 输入 → 既有逻辑手柄/归属 → Xbox 协议 → 同一 PeerConnection DataChannel
  └─ 桌面 libwebrtc adapter
       → RTP/RTX/NACK/抖动缓冲/解码调度/音频播放
       → 平台硬解输出 → latest-only mailbox → 原生呈现
          Windows：D3D11/NV12 → DXGI
          macOS：VideoToolbox/CVPixelBuffer → Metal
```

libwebrtc 应承担完整音视频接收职责。共享业务监督根据原生事实管理会话与质量动作；低层 NACK、关键帧请求和解码前连续性各自保持明确的唯一权威。现有 ReferenceChain/RecoveryLedger 等合同需通过事实映射审计其保留范围，避免重建重叠的接收调度。

SDL3 首阶段负责设备接入、热插拔、采样与基础震动。Tauri 保持窗口生命周期权威。SDL3 也能承接串流窗口，但视频子系统事件泵与 Tauri 的主线程协调需要单独验证；Windows/macOS 的视频与事件 API 具有线程约束。

原生渲染优先复用已有平台 presenter。SDL3 窗口或渲染 API 的选择取决于硬解纹理导入与同步能力；标准纹理上传路径、SDL GPU、D3D11/Metal 路径应按实际数据搬运成本比较。

## 收益判断

| 维度 | 相对当前 Rust WIP | 相对当前 Browser |
| --- | --- | --- |
| 弱网与恢复 | 高潜力：完整接收链接管大量自建恢复与调度职责 | 成熟接收能力已有基础，重点验证原生参数与平台行为 |
| 延迟与卡顿长尾 | 高潜力：统一解码后 mailbox、显示节拍与丢旧帧 | 原生路径可减少附加采样/复制与调度排队，收益依赖 Browser 当前路径 |
| CPU/GPU 与功耗 | 中高潜力：平台硬解与纹理共享 | Browser 已可硬解；收益取决于复制、效果、合成和隐藏 WebView 的资源成本 |
| 输入与掌机体验 | 中高潜力：原生采样与发送可直接衔接，增强热插拔/震动控制 | 完整 UI 重写额外收益集中在全屏与设备事件管理 |
| 画质与后处理 | 更直接控制色彩、缩放、超分与效果预算 | 源码流画质与源帧率由服务端供给；客户端负责呈现与独立效果 |
| 长期维护 | 接收恢复职责可减少，桌面 SDK/FFI/平台适配职责增加 | 获得调度控制，同时增加原生二进制供应链维护 |

具体改善幅度尚待桌面对照。60 Hz 的一个显示周期约 16.7 ms；若现有链路有额外排队，移除一层排队可带来相应量级的机会。实际节省取决于队列深度与阶段重叠，该量级作为解释参考。

## 决定成败的工程风险

1. **桌面硬解与纹理共享。** 固定 libwebrtc 构建需验证 H.264 profile、decoder factory、原生 frame buffer 和设备能力。Windows 的 D3D11 decoder/纹理共享通常需要专门适配；macOS 需验证 VideoToolbox 与 CVPixelBuffer 导入。CPU I420/RGBA 中转会消耗内存带宽，削弱预期收益。
2. **供应链与 ABI。** iOS XCFramework 的架构、平台和 API 面限定于 iOS。Windows/macOS 需要固定 revision、编译配置、C++ 运行库、架构、符号、许可与升级流程；跨 Rust/C++ 采用窄接口并明确回调线程和对象寿命。
3. **调度与协议。** libwebrtc 默认播放策略仍需面向游戏验证。Xbox SDP、payload/RTX apt、ICE/TURN、四条 DataChannel、Metadata、震动和麦克风需保持现有合同。输入发送按有界路径执行，UI 投影使用低频状态。
4. **产品集成。** 原生 surface 与串流菜单的层级、焦点、DPI、全屏、失活释放、恢复和退出需沿现有生命周期收口。音频优先让 libwebrtc 的设备模块持有采集/播放与同步责任，效果扩展明确唯一播放权威。

## 规划成本与未知项

以下为规划粗估，假设一名熟悉当前代码与 C++/Rust 集成的工程师、优先 Windows/macOS、复用现有协议与 presenter：

- 单平台可串流原型：约 2–4 周，主要验证 SDK、H.264/Opus、DataChannel 与硬解输出。
- 双平台达到可交付质量：约 2–4 个月，覆盖设备适配、生命周期、设置消费、诊断与包分发；硬解与供应链问题可能延长周期。
- 完整 SDL 产品界面：另需数月，工作量由功能清单、UI 技术选择和无障碍要求决定。

需确认的证据包括桌面 libwebrtc 产物来源、硬解覆盖的 GPU/驱动范围、现有 Browser 的直出/效果瓶颈，以及使用者是否以 Windows 掌机为主要平台。这些未知项可在 RFC 与原型阶段收敛。

## 候选后续任务与最小对照

1. `complex`：桌面 libwebrtc 接收链替换 RFC，明确公共事实映射、硬解接口、FFI、唯一 owner、旧链退出点与 Native WIP 发行边界。
2. `complex`：优先一个目标平台完成 1080p60、H.264/Opus、输入/震动、首帧与退出的端到端原型；沿同一运行时接入已有 presenter。
3. `complex`：原型达到门槛后补第二平台与产品集成，再评估完整 SDL 客户端的额外产品价值。

首轮仅执行一次预定对照验收：同机、同游戏、同请求档位，分别记录 Browser 和 libwebrtc 原型的稳定窗口与一个可重复的短暂网络扰动。六维结论覆盖网络健康、恢复链健康、media supply、steady supply、submit/present 长尾与帧供给 delta，同时记录首帧、freeze、音画同步、输入发送长尾、CPU/GPU 与功耗条件。

使用同语义的帧事实并标记观测来源。GPU command completion、真实 drawable/swapchain present 和 Browser rVFC 各自说明测量边界；glass-to-glass 与 input-to-photon 需要外部测量。原型采用的验收门槛在 RFC 中预先固定，依据结果决定迁移。

## 依据与本轮验收

- [Rust WebRTC 库重评](../rfcs/2026-05-19-rust-webrtc-library-reassessment.md)：完整接收闭环的替换动机。
- [iOS libwebrtc 运行时报告](../reports/2026-07-16-ios-libwebrtc-streaming-runtime.md)：Rust 控制面与平台媒体层的集成经验。
- [iOS 预编译供应链](../rfcs/2026-07-17-ios-webrtc-binary-supply-chain.md)：固定产物与校验流程。
- [iOS 串流行为对齐 PC](../rfcs/2026-11-19-ios-streaming-pc-behavior-parity.md)：当前公共行为、设置与原生媒体边界。
- [main/rust 发行隔离](../rfcs/2026-11-02-main-rust-release-isolation.md)：当前桌面开发与发布边界。
- `git show rust:Cargo.toml`、`git show rust:src-tauri/Cargo.toml`、`rust` 分支 `src-tauri/src/mods/native_video/`：桌面原生实现盘点。
- 当前 `iosapp/XBXRC/Platform/Streaming/LibWebRtcRuntime.swift`、`StreamingMetalRenderer.swift`、`StreamingRenderWorker.swift`：libwebrtc、原生帧与 mailbox/present 实现盘点。

本轮采用一次文档链接与格式冒烟，结果归档至 [验收记录](../../dev-docs/validation/2026-12-08-pc-sdl-libwebrtc-feasibility/README.md)。本轮临时产物为零。
