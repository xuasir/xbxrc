# PC 串流从浏览器向原生移交视频的可行性

2026-12-11 · 架构评估 · Windows x64、macOS 26+ Apple Silicon

**优先验证浏览器接收 H.264、Rust 原生硬解与上屏。** 目标是改善真实上屏节拍，让超分、可选帧生成和原帧共享可控的 GPU 预算。稳定版的标准 WebRTC、Opus 播放、Xbox DataChannel、输入与 Vue 界面有独立保留价值。此次复评将 SDL3 + 标准 webrtc-rs 定为备选接收端，两种接收端可以复用同一套解码和呈现代码。

## 现有条件

`main` 的 WebView 持有 PeerConnection。增强路径从视频轨读出 `VideoFrame`，交给 WebGL 做锐化、去色带、超分和色彩处理。应用已经按引用转移浏览器内的帧，并按能力使用 Worker。HTML video 兜底可在同一会话单独用作原画基准。[接收入口](../../src/player/infra/webrtc/WebRtcTransport.ts) · [渲染器](../../src/player/infra/render/Renderers.ts) · [导入和排队现状](../reports/2026-12-09-pc-import-queue-implementation.md)

本地 `rust` 分支已有旧 `xbxengine` 的 FFmpeg 硬解、D3D11 呈现、macOS 原生视频层和调度代码。12 月 8 日的规划涵盖整个原生 Peer、桌面 libwebrtc 供应链、自持解码器适配和 SDL3 输入，工程状态仍为 planned。本次把投资收窄到接收之后，旧文中的硬解工期与全栈交付范围属于不同估算。原生代码仍沿 Native WIP 开发线，公共认证、信令与 Tauri 宿主沿用现有实现。[原生路线历史](2026-12-08-pc-sdl-libwebrtc-native-rendering.md) · [12 月 8 日规划](../rfcs/2026-12-08-pc-native-streaming-top-level-plan.md)

## 四种数据边界

| 路线 | 每帧怎样走 | 适用判断 |
| --- | --- | --- |
| 当前 Browser | WebRTC 解码 → 浏览器内的 video 或 WebGL → 合成 | 继续作为稳定版和实机基准。无效果 video 能直接衡量平台已有播放能力。 |
| 图中 A，移交解码帧 | WebView 解码 → 导出解码表面 → Rust 导入并呈现 | 只有宿主能取得解码表面的原生句柄、生产完成信号和释放协议时才值得投入。WebCodecs 的 `VideoFrame` 提供浏览器侧转移和 `copyTo()`，公开标准缺少导出 IOSurface 或 DXGI handle 给 Tauri 的接口。 |
| 图中 B，移交编码帧 | 浏览器 RTP 解包 → Dedicated Worker 的接收端 Encoded Transform → 二进制 IPC → 原生硬解和呈现 | 首选原型。沿用标准网络与音频，新增压缩帧交接、时钟校准及反馈回程。在实际 WebView2 / WKWebView 分别准入。 |
| SDL3 + 标准 webrtc-rs | 原生 Peer → 标准 RTP/H.264 组帧和 Opus 播放 → 同一解码与呈现模块 | 当目标 WebView 长期缺少同步依据、活性或 IPC 预算时采用。可取得 RTP/RTCP SR、音频设备播放进度，省去 WebView 媒体 IPC。需补齐桌面接收、音频及 Xbox 通道集成。 |

WebRTC Encoded Transform 的接收点位于 depacketizer 与 decoder 之间。输出是已解包的编码帧，包级 RTP、RTX、RTCP 和拥塞控制继续由浏览器管理。Windows 的 WebView2 SharedBuffer 允许宿主向页面共享一块内存，适合评估编码字节传送。解码器拥有的 GPU 纹理及同步凭据需要独立的导出接口。[W3C Encoded Transform](https://www.w3.org/TR/webrtc-encoded-transform/) · [W3C WebCodecs](https://www.w3.org/TR/webcodecs/#videoframe-interface) · [微软 SharedBuffer](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/win32/icorewebview2_17#postsharedbuffertoscript)

## 通信与性能

以 2560×1440、60 FPS 为例，采用十进制 MB。编码码率取示例值，像素量按紧密排列的单份有效载荷计算。

| 传递内容 | 每帧 | 每秒 |
| --- | ---: | ---: |
| 40 Mbit/s 的压缩视频 | 平均 83 kB，关键帧可显著更大 | 5.0 MB |
| 8-bit NV12 像素 | 5.53 MB | 331.8 MB |
| RGBA8 像素 | 14.75 MB | 884.7 MB |

共享纹理句柄传输的是引用，表中像素量适用于实际搬运像素的路径。GPU 读回、CPU 读写和重新上传会增加流量与同步。压缩路径可以先接受一次有界二进制复制。更值得量的是 Worker 到宿主的派发、关键帧突发、解码排队和等待下一次刷新。60 Hz 和 120 Hz 下，错过一次刷新分别会推迟约 16.7 ms 和 8.3 ms。共享内存也有唤醒和所有权交接成本。

一份 Windows 1440p 历史实机记录中，241 秒窗口的接收和解码均为 59.60 FPS，WebGL 提交为 58.34 FPS。一次 Reader 等待为 797.6 ms，随后接收至提交约 2.5 ms。另一份 macOS Home 会话有 2.018 秒仅收到 RTX 包，完整视频帧与解码增量均为零。原生呈现直接影响解码之后的帧龄、排队与功耗，供给空洞要沿接收与参考链排查。两份记录均缺少新版原生与 Browser 的同机显示对照。[Windows 实机记录](../reports/2026-12-08-pc-flicker-review-1796653237477.md) · [macOS 链路审计](../../dev-docs/validation/2026-12-02-pc-core-pipeline-health-audit/README.md)

同一台机器上两个后端都可能调用同一硬解单元。原生有机会省去 `VideoFrame` 导入、重复色彩转换、额外中间目标以及部分合成等待。软件解码、跨显卡复制、SDK 播放队列与应用再次排队都可能吃掉收益。判断净收益看同画质下的原帧实际上屏间隔、P95/P99、按键到屏幕延迟和持续功耗。

## 编码帧能否独占交接

本机 Apple Silicon 的 WKWebView 以两个本地 Peer 传输合成 H.264 30 FPS 和 Opus。在接收端持续读取视频 transform、暂停向浏览器解码器回写，取得 **78 张非空编码帧**，均为预测帧。排空后的观测窗内浏览器视频解码增量 0，音频收包增量 121，PLI 增量 0。恢复回写时按接口能力尝试请求关键帧，随后浏览器解码增量 36。此处测量到 Worker 能持续取出字节，Rust 硬解、二进制桥性能、隐藏 WebView 和 Xbox 真流属于下一阶段。[WKWebView 实测](../../dev-docs/validation/2026-12-11-pc-browser-native-media-handoff/wkwebview-av-feedback.json)

产品启动可先沿 Browser 播放并校准相位，从带有可用 SPS/PPS 的下一个 H.264 IDR 起独占交给 Rust，首张原生原帧就绪后交替画面。同一 Peer 保持音频、控制与输入。编码侧按参考依赖有序交付，按字节数和帧龄限流。参考链断裂时通过既有接收端请求关键帧。解码后再执行 latest-only。原型还应确认动态分辨率、切回 Browser 的关键帧时间和菜单撤出后的活性。本机独占窗中浏览器 `framesReceived` 增量也为 0，健康检查和首帧判定需要改读编码入口与原生解码/显示事实。[现有健康采样](../../src/streaming/runtime/playback-health.ts)

## Xbox 反馈可以怎样接续

| 协议字段或行为 | 混合方案的来源与资格 |
| --- | --- |
| 原帧身份 `serverDataKey` | 使用 `RTCEncodedVideoFrame.getMetadata().rtpTimestamp` 的原始 32 位值。WKWebView 基线 13 个不同 rVFC 的 RTP 时间戳与编码侧逐个匹配。用会话代次、SSRC 和展开后的 RTP 标识管理内部帧票据，wire 保留原值，0 亦是合法值。字段缺失时，只有经过同帧匹配的运行时别名可接入。 |
| 到达、送解、解码完成 | 从 Worker 完整编码帧入口、原生 decoder 提交和解码回调计时。规范中的 `receiveTime` 表示组成本帧的**最后一个包**到达时间，本机两轨该字段均缺省。现有 Browser 已将 rVFC 的 receiveTime 用于到达/送解，iOS 已有 `encodedFrameIngress` 代理。PC 使用代理要标明来源，并在 xHome/xCloud 验证服务端画质行为。只有逐包接收端才有条件精确报告首包。 |
| 渲染与发送 | 每张实际采用的原帧出一份反馈，生成帧、retained 重绘和本地丢弃各计自己的统计。可用时绑定原帧 present，采用 GPU 完成代理时记录其语义，物理显示独立计量。Rust 只回传小型记录，已有 Input Worker 负责编码、次序、背压、最后两个打包时间和 DataChannel 发送。 |

当前 wire 每帧 7 个小端 uint32，共 28 B，60 原帧/秒对应 **1.68 kB/s 元数据载荷**。回程风险是等待派发。沿用现有 8 ms 合批、16 ms 发送年龄预算、100 ms 过期和手柄释放优先规则。逻辑上的入队时间从原帧反馈可用时开始，跨 Rust→WebView→Input Worker 共用一次期限。将原生单调时间用短往返取样映射到现有主页面 wire 时基，记录时钟误差、事件迟到和重复/缺失数。现有防降档开关只在发送副本上把超过 10 ms 的解码差额从 decoded/rendered 两个时刻扣除，原始观测保留。客户端能正确组包，服务端是否接受代理时序及是否维持分辨率要分别取证。[PC 反馈入口](../../src/player/app/media/PlaybackService.ts) · [发送队列](../../src/player/app/input/InputCore.ts) · [编码布局](../../src/player/protocol/input/InputPacketEncoder.ts) · [规范化策略](../../src/player/app/input/frame-feedback.ts) · [iOS 代理先例](../../iosapp/XBXRC/Platform/Streaming/StreamingFrameFeedback.swift)

## 音画同步可以怎样接续

音画同步要确定同一段游戏内容何时出声、何时显示。H.264 的 90 kHz RTP 和 Opus 的 48 kHz RTP 各有独立起点。IPC 往返校准能统一 JS 和 Rust 的本地时钟，两条媒体流还需要共同的源时间或一个已知同步的播放参考。

**有共同源时间时**，可用已验证属于同一时基的 capture 元数据，或使用接收端实际暴露的 RTP↔发送端时间对应关系。音频的 `estimatedPlayoutTimestamp` 提供发送端 NTP 时基上的播放估计，驱动视频前还需把视频原帧映射到同一源时基，再把目标换算到本地显示时钟。标准浏览器接口对这些数据的覆盖取决于引擎、协商和源。音频同步源的 `timestamp` 表示交付到 MediaStreamTrack 的本地时刻。Web Audio 的 `getOutputTimestamp()` 映射特定 AudioContext 的图采样位置与设备输出估计，使用该图及已知媒体样本对应关系时才有意义。当前 direct 音频走独立媒体元素。[WebRTC 同步源](https://www.w3.org/TR/webrtc/#dom-rtcrtpcontributingsource-timestamp) · [WebRTC 播放统计](https://www.w3.org/TR/webrtc-stats/#dom-rtcinboundrtpstreamstats-estimatedplayouttimestamp) · [Web Audio 输出时钟](https://www.w3.org/TR/webaudio-1.1/#dom-audiocontext-getoutputtimestamp) · [现有音频统计](../../src/player/app/stats/audio-stats.ts)

**缺少共同源时间时，保留浏览器已经建立的播放相位。** 暖机时同时记录视频原帧 RTP 与 rVFC 预计显示时刻，以及音频同步源 RTP 与轨道交付时刻。本机 24 个统计快照中，音频 estimated playout 可用 0 次，音视频编码帧的 captureTime 均缺省。另有 23 个不同的音频同步源 RTP 全部与编码音频匹配。音频 transform 只在探针中观测身份，产品可直接读取同步源，沿现有浏览器音轨播放。

选取校准窗的一对参考 RTP 值 `V0/A0`，每张编码视频原帧 V 入站时读取就近音频锚点 `A/La`。预测视频的本地显示时刻如下。RTP 差按 32 位回绕展开，结果单位为毫秒。常数 C 从校准窗的浏览器预计显示时刻拟合。正式实现将跨域时间投到同一单调时基并保留误差上界。

```text
原帧目标显示时刻 = La + (V − V0) / 90 − (A − A0) / 48 + C
```

第二个合成回环用 62 张原帧校准，随后固定参数。只保留编码帧到达时已拿到音频锚点、并且观察早于参考显示时刻的样本。独立留出段 67/67 张配对，预测相对浏览器预计显示的绝对误差 P50 **3 ms**、P95 **5 ms**、最大 **6 ms**。中间独占取帧约 2 秒，恢复浏览器参考后 56/56 张配对，P95 **3 ms**。两段预测中位提前量均为 12 ms。独占期间缺少浏览器显示标签，两个评分段均在回写浏览器时取真值。这验证短窗的相位交接，物理声画偏差、实际 GPU 期限、Windows 和长时间漂移仍待测。[探针结果与口径](../../dev-docs/validation/2026-12-11-pc-browser-native-media-handoff/wkwebview-av-feedback.json)

**需要重校准的变化**包括音频输出/蓝牙路由、音频图重建、SSRC/Peer 更替、系统休眠、长时断供或音频追赶。独立源时钟相差 50 ppm 时，按名义频率外推每分钟可积累 3 ms 误差，此数是量级示例。保持音频连续播放，视频优先新原帧，限制为对齐音频而新增的等待，超期先放弃生成帧。源锚点长期缺失或偏差失去约束时，在同一 Peer 的关键帧边界回到 Browser 同步播放并重建相位。浏览器音频驻留 200 ms 只表示接收缓冲，单凭该数字增加视频延迟会直接损害按键手感。把 Opus 也交给原生可直接取得音频设备时钟，但同时带来去抖、PLC/FEC、设备路由和麦克风回声参考等成本，共同源相位仍需取得。[历史音频与供帧证据](../../dev-docs/validation/2026-12-02-pc-core-pipeline-health-audit/README.md)

独占时音频锚点只能观测音频相对本地时钟的变化。两端采集时钟的相对漂移、蓝牙设备新增的实际输出延迟，都可能对这个估算器不可见。因此在只有启动校准的档位，按设备实测漂移与容差设置相位有效期，过期后重新取参考。所需重校准频率过高，或接回 Browser 会产生明显停顿时，采用能读取 RTCP SR 和音频设备播放头的标准原生接收路线。

## 调度、画质与界面融合

| 能力 | 原生落点与限制 |
| --- | --- |
| 硬解、调度、恢复 | Windows 优先试用旧 FFmpeg/D3D11VA 的 NV12 纹理与 D3D11 presenter。旧后端也有硬解表面转 CPU 再转 BGRA 的兼容路径，要验证实际选路。macOS 复用 VideoToolbox 的 CVPixelBuffer，再接 Metal 与 CAMetalLayer。记录 GPU copy、fence 等待和表面寿命。60 Hz 原画以单帧在途起步，原帧优先，高刷按预算增加。 |
| 后处理与帧生成 | 保留色彩/范围、USM/CAS 锐化、去色带、按需高精度中间纹理和 FSR1 空间超分的算法与配置语义。桌面 shader 需要跨平台等效验证。规划中的光流插帧可复用 iOS Metal 成果，Windows 需同算法 HLSL 实现。两帧插值要等后一张原帧，需限制等待与 GPU 预算。原帧、生成帧、重复显示分别计数，Xbox 反馈绑定原帧。 |
| Vue 叠层、输入和截图 | 同一 Tauri 顶层窗口，底层原生视频。纯游玩态撤出 WebView 覆盖，菜单/HUD 出现时恢复透明 Vue 层。Vue 继续负责几何导航、设置和菜单。宿主管布局、点击命中/穿透、焦点归属、DPI、全屏与多屏，确保唤出菜单的按键只交给一个接收方。截图由原生异步捕获处理后的画面，再交给现有相册，是否含菜单要定义。 |

项目锁定的 Wry 0.54.2 在 Windows 创建普通 HWND WebView2 controller，当前窗口背景不透明。透明合成、层级和点击穿透需要宿主原型。同窗分区域显示可作为兼容布局。在 Windows，菜单出现后可能转为 DWM 合成，也可能通过 MPO 保持独立翻转。用 PresentMon/ETW 分开观测纯游玩和菜单态，VRR 资格还取决于系统、驱动与显示器。macOS 用 drawable presented 观测原生呈现，按键到物理发光用外部测量。[依赖锁](../../Cargo.lock) · [当前窗口配置](../../src-tauri/tauri.conf.json) · [截图合同](../../src/streaming/runtime/runtime-contract.ts) · [微软 Flip Model](https://learn.microsoft.com/en-us/windows/win32/direct3ddxgi/for-best-performance--use-dxgi-flip-model)

显示设备丢失时优先重绑 surface 和纹理池。混合路线切回 Browser 渲染可沿用相同 Peer、音频和输入；要量实际关键帧等待。另选原生 Peer 的版本切换接收后端时需要重建会话媒体状态。混合模式还须验证纯游玩时撤出 WebView 覆盖后，Worker、音轨和手柄轮询继续推进，退出菜单的按键按既有归属路由。

## 投入顺序与最小决策依据

| 投入 | 混合路线 | SDL3 + 标准 webrtc-rs |
| --- | --- | --- |
| 双平台共同的大项 | H.264 profile/封装与格式变化，硬解表面寿命，同设备纹理，原生 present，单窗与菜单合成，截图与设备丢失恢复。超分和插帧共用一套后端。 | 复用左列全部工作。SDL3 可供输入、音频或窗口适配，GPU 效果和帧期限仍由同一套后端负责。 |
| 各自的增量 | 编码帧单向二进制桥、音频锚点和反馈回程。等待 GPU 时继续接纳数据，避免主线程逐帧同步往返。 | 接管 ICE/DTLS/SRTP 与通道对接，使用库的标准拦截器和 RTP/RTCP 工具，验证重排/组帧、NACK/关键帧、Sender Report 映射、Opus 播放与设备时钟、Xbox 协商和四条 DataChannel。旧 `rust` 使用 `rtc = 0.9.0`，其定制恢复策略可独立于可复用的平台模块。 |

1. **简单，先做目标设备取证。** 在 Windows/Z2E 的实际 WebView2 补编码帧身份、独占、音频锚点与关键帧恢复。以近期 Browser 原画和增强为基准。给混合路线独有风险的验证预留 **3–5 人日**，假设一名熟悉仓库的工程师、两端设备和 Xbox 会话可用。这是首批试验预算。
2. **复杂，做原画纵向样本。** 复用一个解码后端，在 Native WIP 打通 H.264→硬解纹理→真实 present，以及返回原 `InputCore` 的反馈。计关键帧峰值、IPC P95/P99、音频/手柄活性、原帧反馈覆盖、发送年龄和实际分辨率。再用同一源的一组闪光/声响，比较稳定 Browser 与混合路线的屏幕/扬声器有符号偏差，优先覆盖有线、一次蓝牙切换或重连。可用同步录音录像或光电探头与麦克风共采样。合成相位误差和物理 A/V 各自判定。建议以同画质下相对 Browser 的物理同步误差增量处于一个源帧周期内、且按键到屏幕延迟没有明显回退，作为首轮目标。
3. **复杂，扩展 GPU 效果。** 在真实 1440p 场景先比原画和同等锐化，再接空间超分，最后增加独立预算的帧生成。比较稳态实际原帧率、帧龄、submit→present P95/P99、GPU 时间与持续功耗，同窗核对网络、关键帧恢复、供给和接收→解码→原帧显示的数量差。Windows 用 PresentMon/ETW，macOS 用 drawable presented，物理输入延迟单测。若 WebView2 时钟长期无法约束或 P99 抵消显示收益，再把同一个后端接到标准 webrtc-rs。[本轮证据](../../dev-docs/validation/2026-12-11-pc-browser-native-media-handoff/wkwebview-av-feedback.json)

在旧的两端 FFmpeg 构建可用、硬解纹理可采样、复用同一窗口与输入合同的前提下，建议把**双平台原画原型总预算设为 2–4 人周，含前述 3–5 人日**。范围到单窗原画、最小菜单和反馈闭环。驱动兼容、隐藏状态保活、真实长期 A/V、超分与帧生成的产品化按后续证据另估。立项前重点核实 Windows 是否走回读、窗口能否按需合成，以及编码帧独占后 Xbox 真实会话的关键帧请求频率和分辨率走势。
