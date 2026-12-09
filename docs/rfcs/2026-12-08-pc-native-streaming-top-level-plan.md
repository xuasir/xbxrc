# PC Rust 原生串流版顶层规划

## 状态与结论

- 日期：2026-12-08（2026-12-09 评审修订）。
- 负责人：主窗口，单窗口直接执行。
- 方案状态：完成（已完成首轮架构评审与 12-09 基线对齐）；工程状态：planned。
- 用户确定边界：开源 WebRTC、SDL3 手柄、原生解码/调度/呈现、Vue 主界面与融合串流页，目标平台 Windows x64 与 macOS Apple Silicon（`arm64`，**macOS Intel 不投入**）；**macOS 帧生成直接复用后续 iOS 纯 Metal 轻量光流插帧成果**。
- 源码与发行落点：沿用[发行隔离 RFC](2026-11-02-main-rust-release-isolation.md)的双开发线与双 edition 隔离机制。`main` / `release/test` 保持 Browser 基线；原生新架构基于最新 `main` 公共基线在 `rust` 开发线演进，冻结旧 `xbxengine` 并按里程碑切换至 `xbx-native-media`，不新增第三套孤立分支。
- 推荐主线：**Tauri + Vue 产品壳、Rust 公共业务与宿主、libwebrtc 完整 RTC 媒体链（含自定义 `VideoDecoderFactory` 反馈包装与 Windows MFT D3D11 硬解）、SDL3 输入、D3D11/Metal 原生呈现与同源纯 Compute 轻量光流插帧**。
- 交付顺序：双平台依赖/硬解/两态融合原型 → 原生基本串流 → 输入/设置/基础画质/生命周期 → 空间超分和显示模式 → 可选轻量光流帧生成 → 原生版交付。

## 1. 产品目标与边界

### 1.1 产品形态

游戏库、主机、个人资料、登录、设置与导航继续使用现有 Vue 3 + TypeScript。Tauri/Rust 负责窗口、系统集成、存储、安全凭据、更新、公共认证、Xbox API、会话和信令。

串流页复用 `src/pages/Stream.vue` 的菜单、提示、音频控制、诊断与操作流程。原生媒体画面由原生 surface 提供；前端通过现有运行时门面收发命令与低频状态。音视频像素、逐帧调度和游戏输入发送位于原生路径。

每个活动串流只有一个 `NativeStreamSession`，管理控制会话、PeerConnection、输入通道租约、呈现 surface、配置与关闭。Vue 页面通过 session identity 订阅状态；页面状态从原生权威事实派生。

### 1.2 范围

| 范围 | 首版目标 | 后续扩展 |
| --- | --- | --- |
| Windows | Windows 10/11 x64；先以 Windows 11 与当前 AMD 掌机取证 | Windows ARM64 按 SDK 与硬解能力单独扩展 |
| macOS | macOS 26.0+ Apple Silicon（`arm64`）；**Intel（`x86_64`）不投入**，不纳入供应链、CI 与发行门禁 | 外接显示器、高刷适配与扩展色彩配置 |
| 串流 | xCloud / xHome、H.264 / Opus、720p/1080p/1080HQ/1440p 请求档位 | 其他 codec、HDR 与更高请求档位依服务端和 SDK 能力进入独立阶段 |
| 输入 | SDL3 标准手柄、四路震动（含扳机）与官方 `delay/duration/repeat` 调度、聚焦窗口键盘模拟、现有选择/映射/背键/组合键/死区/快捷键与锁定测试 | 厂商增强触觉、原生鼠标/键盘协议按公共 wire 支持逐项开放 |
| 呈现 | SDR 原画、比例/裁切、颜色、结构门限 USM/CAS 锐化、方向保护去色带（含固定抖动）、`RGBA16F` 中间精度与原生低延迟调度 | 空间超分（FSR1 / MetalFX Spatial）、VRR/高刷、轻量光流视频帧生成 |

请求档位、协商结果、实际解码尺寸、处理尺寸与显示尺寸分别记账。远端游戏实际 source FPS 由入站事实确定。

### 1.3 唯一权威

| 责任 | 唯一权威 |
| --- | --- |
| create/state/token/SDP/ICE/keepalive/close | 现有 Rust `SessionFlowService` / `SessionScheduler` |
| ICE/DTLS/SRTP、RTP/RTX/RTCP、抖动缓冲、NACK、低层关键帧恢复、解码调度 | libwebrtc |
| H.264 硬解执行、输出池与 `serverDataKey` 解码时序采集 | libwebrtc 自定义 `VideoDecoderFactory` wrapper、Windows MFT D3D11 decoder / macOS VideoToolbox decoder |
| 解码后新鲜度、效果准入、显示期限与 surface 恢复 | 原生 RenderQueue / PresentPolicy |
| 物理设备采集 | SDL3 source |
| UI/stream/capture 归属、映射、逻辑状态、输入发送顺序 | 单一 Rust NativeInputController |
| 几何焦点、DOM 导航与界面录入 | 现有 Vue geometric pathfinding engine |
| 视频与 Vue 层的位置、尺寸、可见性、焦点、全屏 | Tauri native surface host |
| 生产采集与会话归档 | 现有 Rust trace writer |

libwebrtc 使用成熟完整接收链。Rust 消费业务事实、SDK 状态与原生媒体事实，负责应用级监督与会话恢复。通用 WebRTC 行为沿 SDK 主线；Xbox DataChannel 和服务端 SDP/ICE 业务适配沿现有公共协议。

## 2. Browser 迭代形成的设计依据

| 已有证据或经验 | 本方案吸收的约束 | 证据资格 |
| --- | --- | --- |
| 独立 VideoFrame 供给可高于 rVFC；timestamp 恒为 0 曾造成本地过滤 | frameId 使用本地单调序号，media timestamp 负责媒体时序；decoder completion、sink delivery 和 present 分别记录 | 已有源码修复与本地回归；平台实际行为逐机取证 [B1] |
| 跨执行域时钟、ACK 与代理 GPU 完成具有各自范围 | 原生使用统一单调时间服务；事件附来源、scope、精度与窗口；真实 present 单列 | 已有本地时钟/成本验证；物理显示证据独立 [B2] |
| 200ms 级供给空洞和恢复微突发可与高平均 FPS 同时存在 | 统计同窗 arrival/decode/sink/submit/present delta、当前年龄、P95/P99 和最强异常；latest-only 控制追赶队列 | 历史空洞事实成立；修复效果包含离线机制模型 [B3] |
| 输入反馈跨线程已用掉合批时间，随后再次等 8ms | 从原始入队时刻计算一个绝对 deadline，跨队列共同消费预算；数字边沿和释放有明确优先级 | 实际源码回放成立，设备改善量接续验收 [B4] |
| 零到达窗中出站、输入和部分 UI 活动继续；首帧导入与强制错误查询共同出现 406ms | 网络、SDK接收、解码、导入、提交、present分别留证；预热与首个真实纹理导入分开；热路径采用异步 GPU 验证 | 历史接收空洞与计时边界成立，最终系统触发点继续取证 [B5] |
| Windows 花帧需要同帧源像素、导入结果与屏幕输出配对 | 硬解纹理的写读同步、引用寿命与 device identity 属于首版合同；低延迟显示模式具有图像完整性门 | 历史像素原因持续调查，原生版按独立路径验证 [B6] |
| 1Hz 连续健康、预算、损失计数与整次日志决定复盘质量 | 原生事实直接进入同一 Rust writer，保留会话归档、生产预算和缺口说明 | 现有工程与成本门已建立 [B7] |
| iOS RIFE 实测 P95 49.26ms、Metal 4 FrameInterpolator M2 Pro 6.80ms 后，12-09 切换纯 Metal 轻量双向光流 + 高分原帧/可调低分中间帧解耦（M2 Pro 1080p→720p 0.58–0.68ms、1440p→720p 0.63ms、1440p→1080p 1.23ms） | 高级效果区分 ready/processing/submitted/presented；macOS 直接复用 iOS 纯 Metal 轻量光流与双槽超分缓存成果，Windows 采用同源 HLSL Compute 轻量光流 | M2 Pro GPU 冒烟通过，真机与 Windows 实测待验 [B8] |
| 12-09 PC Browser 已完成方向保护去色带、USM/CAS 结构门限、`RGBA16F` 中间精度及稳定执行计划/同步 shader 专用化；Z2E 混帧修复已实测确认 | 基础原生呈现（M2/M3）直接承接完整锐化/去色带/高精度合同避免功能倒退；原生 vs Browser 对照以最新 12-09 Browser 构建为基线 | 已有 WebGL 像素与定向验证；设备定标接续实机 [B9] |

早期原生恢复 RFC 提供问题历史。ReferenceChain、RecoveryLedger、cleanAnchorCommitted、DisplayStable 等诊断语义按新 SDK 的事实覆盖逐项映射。可证明项保留明确事实来源，覆盖有限项使用 partial/unknown/unsupported，显示稳定由原帧实际呈现与连续新帧证明。

## 3. 技术选型与原生数据流

### 3.1 WebRTC：libwebrtc

选择可追溯的固定 libwebrtc revision 和薄 C ABI adapter。Rust 持有 opaque handles、DTO、异步命令与有界事实；C++/Objective-C++ 层只对接 SDK、decoder、平台 buffer 与回调。

M0 固定 SDK 来源、版本、GN 配置（显式启用 `proprietary_codecs=true` 与 `rtc_use_h264=true`）、目标架构（**Windows x64 与 macOS arm64，不含 macOS x86_64**）、H.264/Opus、符号、编译工具链、C++ 运行库、许可与 checksum。优先评估可审计预编译产物；满足项目能力的来源落定后统一开发、Release 和 CI。iOS XCFramework 的校验经验复用到桌面 artifact manifest。

上游开源 `libwebrtc` 在 macOS 自带 VideoToolbox 硬解并产出 `CVPixelBuffer`，但在 **Windows 上默认仅包含 OpenH264 软解，不包含零拷贝 D3D11 硬解**。因此 M0 将 Windows 硬解拆为两项显式交付：（1）固定带 H.264 支持的桌面 libwebrtc 静态库供应链；（2）在 `crates/xbx-native-media/ffi/` 自持薄 C++ `webrtc::VideoDecoder`（基于 Windows Media Foundation `CLSID_CMSH264DecoderMFT` + `IMFDXGIDeviceManager` + D3D11 Video Device）直接输出 NV12 `ID3D11Texture2D`，并保留同一 SDK 内 software decoder 作为兼容档。

两平台均在 C++ adapter 层包装自定义 `webrtc::VideoDecoderFactory`（沿用 iOS `StreamingFeedbackVideoDecoderFactory` 模式），在 `Decode()` 与解码完成回调中拦截 `EncodedImage`/`VideoFrame` 提取 `serverDataKey`（RTP timestamp）及 `arrival/submitted/decoded` 单调时间戳，并随 `NativeFrame` 透传至呈现完成与 `InputQueue`，确保 Xbox 逐帧反馈与 `prevent_resolution_drops` 在原生链完整闭环。

SDK 默认视频 sink 回调可能已经包含播放调度。M1 测量 `decodeComplete → sinkReady` 与 SDK buffering，同 Peer 的音画同步、最低播放延迟与远端提示共同确定低延迟配置。SDK 的 decode scheduling 和 Rust 的 post-decode present scheduling 各自只执行本层预算。

### 3.2 两平台媒体路径

| 环节 | Windows | macOS |
| --- | --- | --- |
| H.264 | libwebrtc + 自研薄 MFT D3D11 `VideoDecoder`（含反馈 wrapper）→ D3D11 NV12 texture | libwebrtc + VideoToolbox（含反馈 wrapper）→ CVPixelBuffer/IOSurface |
| 原生导入 | 优先同 adapter/device texture view；跨设备使用可核验 shared handle/fence | CVMetalTextureCache 映射 NV12 planes，保存 CVPixelBuffer 与 texture refs |
| 效果与绘制 | D3D11 shader/compute，HLSL（含同源轻量光流） | Metal render/compute，MSL（直接复用 iOS `Streaming.metal` 效果与轻量光流）；MetalFX Spatial 按设备能力接入 |
| 输出 | DXGI flip-model swap chain / DirectComposition host（纯净态零覆盖保 Independent Flip/VRR） | CAMetalLayer（`framebufferOnly = true`）/ Metal drawable |
| 音频 | libwebrtc AudioDeviceModule / WASAPI（关麦不启录音、下行免语音处理干预、支持热切换） | libwebrtc AudioDeviceModule / CoreAudio（关麦不启录音、下行免语音处理干预、支持热切换） |
| 系统事实 | DXGI、GPU timestamp 与 ETW/PresentMon 离线旁证 | commandBuffer GPU time、drawable presented callback 与系统 display link |

原生兼容路径通过同一个 decoder/render interface 表达：software decode、受控 CPU upload、关闭效果、固定刷新。实际路径与 copy count/bytes/frame 必须进入诊断。

### 3.3 总体数据流

```mermaid
flowchart LR
  Vue[Vue 主界面与串流菜单] --> Host[Tauri / NativeStreamSession]
  Host --> Flow[Rust 会话与信令]
  Flow <--> Xbox[Xbox 服务]
  Host --> Peer[libwebrtc PeerConnection]
  Peer --> Decode[平台硬解与原生 buffer]
  Decode --> Mailbox[最新帧槽 / PresentPolicy]
  Mailbox --> Effects[空间效果 / 可选帧生成]
  Effects --> Surface[D3D11/DXGI 或 Metal]
  SDL[SDL3 设备采集] --> Input[Rust NativeInputController]
  Input --> Peer
  Input --> Nav[Vue 几何导航投影]
  Peer --> Audio[WASAPI / CoreAudio]
  Surface --> Facts[有界原生事实]
  Peer --> Facts
  Input --> Facts
  Facts --> Health[监督快照 / Rust trace writer]
  Health --> Vue
```

## 4. 线程与执行域规划

线程规划先明确状态 owner 与队列，再按 profiling 决定物理线程数量。SDK 内部网络、worker、signaling、codec、audio 线程由 SDK 管理。

| 执行域 | 执行方式 | 持有的状态与工作 | 优先级与边界 |
| --- | --- | --- | --- |
| Tauri/UI 主线程 | 平台主循环；Vue 使用 WebView 自有执行域 | 窗口/NSView/HWND、surface布局、焦点、菜单、权限和配置提交 | 主线程做短小宿主操作；媒体与GPU等待在所属原生队列执行 |
| SessionActor | Rust 串行 actor，挂在现有 Tokio runtime | 单一活动会话、启动/取消/协商/恢复/关闭、scope、能力快照 | 控制任务；阻塞工作移交专属队列 |
| PeerAdapter | SDK signaling thread/task queue | Peer/transceiver/channel操作、SDK API affinity、SDK生命周期 | 窄异步入口；输入发送按SDK实际线程合同接入 |
| libwebrtc SDK | SDK 自有线程池/TaskQueue | 传输、接收、buffer、RTCP、decode scheduling、音频同步 | 沿上游调度；M0记录构建和线程事实 |
| SDL Source | 一个采集 owner，按固定SDK线程合同运行 | 枚举、设备句柄、events/snapshot、基础rumble | M0验证joystick-only模式；要求主线程的event操作由宿主泵执行 |
| InputQueue | 一个高优先级串行原生执行域 | 映射/死区、源选择、数字FIFO、轴最新值、input/Metadata编码、发送与背压 | 首版8ms绝对节拍约125Hz；按设备实测评估更高采样档 |
| RenderQueue | 每个活动呈现设备一个串行worker | mailbox、原生导入、效果资源、候选选择、编码、提交、surface epoch | 事件唤醒与系统显示节拍；等待可退出、scope可取消 |
| EnhancementQueue | 开启帧生成时一个有界任务worker | 相邻帧历史、模型准备/推理、光流和合成输出 | GPU低优先机会任务；与原帧共享设备和总GPU预算 |
| Diagnostics | 低优先级任务；初版复用Rust后台执行域 | 同窗计数、环形样本、分位数、异常峰与监督快照 | 常规1Hz聚合、RTC事实250ms；独立物理线程由成本证据决定 |
| Trace/Export I/O | 现有writer与阻塞导出worker | JSON、文件、会话索引、ZIP和保存 | 单一writer；与实时输入/渲染分别排队 |

Windows 仅对符合条件的输入/音频/显示任务评估 MMCSS 等系统机制，macOS 使用相应 QoS；优先级具体设置由 M1/M2 的调度与功耗证据决定。线程亲和性沿 SDK 和平台要求，轮询频率与 timer 精度以实际间隔衡量。

### 4.1 跨域队列与预算

以下为首版规划初值，M0/M1 用真实执行成本固定；容量、年龄和丢弃原因进入 trace。

| 队列 | 容量/合并 | 期限和超限动作 |
| --- | --- | --- |
| 原生解码帧入口 | `1 latest + 1 inflight` | 替换latest时释放旧候选；inflight由GPU完成票据释放 |
| 普通呈现提交 | 60Hz 原画低延迟最多 1 张未完成提交；120Hz 高刷/帧生成模式允许有界 `inflight <= 2` | swapchain/drawable 平台队列独立计数；macOS 保持 `framebufferOnly = true`，避免高刷下 `nextDrawable()` 堵塞 |
| 原始输入 | 数字边沿 FIFO 最多 128 项，模拟轴 latest | 边沿待发年龄初值 64ms；超限进入 neutral barrier 并记录损失 |
| channel 发送 | 单一发送 owner、有界 pending | neutral/控制优先，按钮边沿优先于轴；Metadata 沿现有 byte 预算合批 |
| 会话命令 | 有界 actor 邮箱；配置合并最新 revision | stop/cancel 优先，异步 ack；错误按作用域终结 |
| UI 投影 | 状态变化即时，详细统计约 1Hz，活动导航按需约 60Hz 上限；手柄设置/锁定测试页提供按需低延迟 `physicalRaw`/`deviceSamples` 订阅 | 合并同 scope 状态；所有游戏发送在原生路径完成 |
| GPU 事实入口 | 固定环/原子计数，异步消费 | 回调仅写有界事实与资源完成票据；详细构造由 Diagnostics 完成 |
| 帧生成 | 两张相邻原帧历史、Ping-Pong 复用 4 级 Y 金字塔、最多 1 个推理/计算任务、1 个 ready 结果 | 结果附 pair 和 deadline；超期释放，当前原帧继续按策略交付 |

锁内只修改槽位、票据、scope fence和小型计数。SDK调用、GPU等待、模型推理、JSON、文件IO在所属域完成。提交完成时即可释放GPU需要的帧引用；present回调通过独立元数据票据追踪，避免显示计量延长decoder buffer寿命。

### 4.2 SDL与输入owner

`rust` 历史 SDL source 的后台线程与2ms睡眠/8ms采样提供参考。M0读取选定SDL版本的thread-affinity合同并验证两平台joystick/gamepad-only运行。Tauri持有窗口主循环，SDL首阶段承担设备子系统；主线程限制的采集操作经同一宿主事件泵完成，InputQueue持续承担映射和发送。

原生版中游戏状态的唯一owner是Rust NativeInputController。Vue现有InputController演进为命令/投影门面，保留DOM几何导航、配置编辑、占用scope和视觉状态。路由切换携带revision，经原生ack后生效；单活动设备、切换吸收已按住控件、断开neutral、菜单捕获沿现有行为。

UI 导航的数字边沿与意图使用有界、有序事件交付，序号用于检查覆盖；普通状态快照按最新值合并；手柄设置/锁定测试子页在活跃期间按需订阅原始设备状态。首版桌面键盘模拟优先通过聚焦窗口事件注入同一原生命令入口，**不强依赖 macOS“输入监控（Input Monitoring）”系统隐私权限**；采集与发送分别计时。首版震动完整承接 SDL3 四路马达（含扳机）及官方 `delay/duration/repeat` 调度。

数字短按保留有序down/up，模拟轴按最新值合并。原始采集时间贯穿编码和发送，所有线程使用同一绝对deadline。SDK `send` 接受后计本地交付成功；DataChannel真实排队和网络出口具有独立计量。SDK要求跨线程转发时使用单一有界发送入口。

## 5. 解码、调度、呈现与恢复合同

### 5.1 帧身份与资源

`NativeFrame` 至少携带：session/peer/video scope、本地 frameId、`serverDataKey`（RTP timestamp）及 `arrival/submitted/decoded` 单调时间戳、decoderImplementation、sink 交付时刻、像素格式与色彩、源尺寸、buffer 引用、device identity 和同步票据。

`FramePurpose` 使用 `original / generated / retained`。同一原帧的重绘只增加retained refresh；原帧与生成帧各自记录submit、GPU completion与实际present。

同进程时间统一为单调时钟，SDK内部clock经明确转换器映射；RTP回绕和来源改变重新资格化媒体时间线。远端时间用于Xbox协议/媒体顺序，本地单调时间用于队列年龄和deadline。

零CPU像素复制是默认硬解路径目标。纹理写入完成后交给渲染读取；跨设备共享记录fence/keyed mutex语义、adapter LUID/device identity、等待时间、复制次数与buffer池压力。当前GPU提交结束后归还decoder引用。格式/分辨率变化、device lost、窗口迁移按新resource epoch退役旧资源。

### 5.2 默认低延迟调度

1. 第一张有效原帧优先提交并建立首帧里程碑。冷启动阶段区分SDK就绪、shader预热、首个真实buffer导入、首次submit和首次实际present。
2. 解码/sink回调保存帧引用到最新槽，合并唤醒RenderQueue。显示容量可用时再选取最新候选，等待期间持续接纳新帧。
3. 普通模式采用latest-only，当前可用原帧按平台显示容量提交；新增等待与明确追赶资格共同判断陈旧。持续晚到但能推进的源帧仍提供恢复后的画面供给。
4. 60Hz 原画低延迟模式保持单 inflight，120Hz 高刷与帧生成模式允许有界 `inflight <= 2` 配合独立预处理/呈现同步事件，平台待显示队列采用经取证的最小稳定配置。swapchain/drawable 实际容量、wait 和 present cadence 单独观测。
5. 恢复微突发只产生当前显示容量允许的提交；旧候选归为明确local drop。所有掉帧区分SDK、解码输出、mailbox覆盖、年龄、效果超期和显示提交失败。
6. 缩放/窗口拖动/多屏变化触发异步 `quiesce → reconfigure → resume`。pipeline、采样器、常量与中间纹理按device/格式/尺寸/效果revision缓存，pending配置合并为最新值。

规划目标以无效果1080p60为基线：原生导入+CPU编码P95目标≤2ms；post-decode应用额外驻留P95目标≤一个源周期；显示与输入P95/P99同条件比较Browser。上述数值是工程预算，真实present、SDK调度和网络时间分开解释。

### 5.3 六维监督与分域恢复

| 故障域 | 事实 | 首选恢复范围 |
| --- | --- | --- |
| 网络/连接 | arrival gap、selected pair、RTT/loss、ICE/DTLS、音视频同窗到达 | SDK标准恢复；终态/预算到期经共享会话恢复 |
| 接收/解码 | packets→frames→decode/sink delta、decoder error、SDK freeze/buffer | SDK接收与codec适配；必要动作经单一SDK入口与业务监督仲裁 |
| 本地呈现 | decode/sink持续推进、submit/present停止、surface/device错误 | 本地surface/renderer重绑，接收会话继续沿其当前作用域运行 |
| 效果超期 | 原帧健康，效果耗时/内存/生成结果迟到 | 关闭或降档对应效果，原画路径持续交付 |
| 输入/设备 | device变化、FIFO年龄、channel水位、采样与发送delta | neutral barrier、设备重新绑定或channel租约更新 |
| 音频 | playout underrun、路由变化、capture/设备错误、AV skew | SDK音频设备层恢复，视频按同Peer同步事实调整 |

decode增长和retained重绘分别属于供给与重复显示。DisplayStable由持续新原帧实际呈现支持。SDK缺少内部参考链事实时，恢复报告明确可见范围；引入额外SDK观测hook需固定版本、窄化补丁并记录升级成本。

## 6. Vue与原生串流页融合

### 6.1 页面与运行时接口

复用 `RuntimePort` 的 launch/stop/reconnect、display state、audio、microphone、home 操作、stats 和 subscribe；新增 native implementation，装配由 edition 能力决定。同步完成三项跨运行时合同收口：

1. `RuntimeEvent.connectionStateChanged` 从浏览器 DOM `RTCPeerConnectionState` 解耦为语义枚举；`StreamStats` 与诊断投影从 `src/player` 浏览器耦合中抽离，`StreamBrowserDiagnosticsPanel` 解除对 `runtimeMode === 'webrtc-direct'` 的硬编码假设以支持原生诊断面板接入。
2. 现有 `captureRenderedFrame` 返回 `HTMLCanvasElement` 的合同演进为 `CapturedFrameArtifact`（文件/资源引用、尺寸、scope、capture 时刻、颜色与包含层说明），原生截图采用显式一次性 readback/后台编码并复用本地相册保存/分享链；同时明确 `sendText` 通道归属、右上快捷按钮（含 Xbox 600ms 长按）与 `exportSrComparison` 在原生版的兼容或裁剪策略。接口兼容迁移在 M2 单独覆盖。
3. 前端发送 `SurfaceLayoutSnapshot`、`DisplayConfigurationSnapshot`、`InputRouteCommand`、`CaptureCommand` 与 `OverlayVisibilitySnapshot`；原生返回能力、实际路径、播放里程碑、菜单归属 ack 和低频指标。布局与可见性仅在变更时提交，避免逐帧 DOM 测量。

### 6.2 融合策略

采用单个顶层 Tauri 窗口中的**两态动态融合**，兼顾全屏纯净低延迟（尤其 Windows Independent Flip / VRR）与 Vue 菜单/HUD 体验：

1. **纯净游玩态（无可见 Vue 菜单、快捷按钮、诊断面板、通知或加载层）**：首个实际原帧可见且无悬浮 UI 后，将上层透明 WebView 从合成覆盖态撤出（隐藏/零覆盖），由原生 DirectComposition / DXGI SwapChain 或 `CAMetalLayer` 直出，消除透明 WebView 常驻叠加对 Windows Independent Flip / MPO / 硬件 VRR 的阻断与额外合成成本。
2. **交互 / HUD 态（加载层、菜单、快捷按钮唤出、状态胶囊、Toast 或诊断面板可见）**：按 `OverlayVisibilitySnapshot` 按需激活上层透明 WebView（Windows WebView2 透明合成、macOS 透明 WKWebView），保持视觉无缝叠加、准确点击穿透、焦点与 DPI 对齐。

两态动态透明融合是 M0 强制原型门：实测核验 Tauri/Wry 当前公开能力、纯净态下 Windows Independent Flip / VRR 资格、两态切换无闪烁与首帧耗时、WebView alpha、z-order、点击穿透/焦点、DPI、全屏和多屏。适配限定在现有 Tauri bridge 与 native surface host。首批原型同时保留一个同窗口分区域布局降级（视频与 Vue 实色菜单各占矩形区域，所有焦点/输入继续由同一窗口管理）作为受限平台兼容档。

历史双顶层视频窗口提供生命周期资产；新产品以单顶层窗口两态动态融合为目标。M0 根据实测冻结平台宿主实现，历史窗口方案的几何与全屏耦合列入迁移审计。

### 6.3 前后台与关闭

窗口失焦、遮挡、最小化、锁屏、系统休眠、显示器热插拔分别有明确状态。输入按公共keep-active/follow-app/capture策略切换；失活与设备切换先执行neutral/rumble stop。可见性改变只影响呈现和相应资源，控制/音频按当前用户配置与系统能力管理。

结束顺序为：scope失效 → 输入neutral与有界drain → 取消增强/渲染新工作 → GPU票据退役 → Peer关闭 → Rust远端会话关闭 → surface恢复 → trace结束摘要。旧回调继续释放其持有资源，当前scope决定状态接纳；快速重启使用全新generation。

## 7. 基本能力规划

| 能力组 | 首版消费合同 | 验收重点 |
| --- | --- | --- |
| 认证与业务 | 现有登录/续期、云访问、主机发现/唤醒、区域/语言 | cloud/home共享flow，取消/凭据切换与错误投影 |
| 会话与协商 | create/queue/ready、SDP/ICE/TURN、keepalive、close | IPv6/IPv4、relay、codec profile/RTX apt、真实协商结果 |
| Xbox 通道 | 四条 DataChannel、握手、控制、Input、Metadata（含 `serverDataKey` 逐帧反馈）、震动、文本（明确 `sendText` 归属） | 复用公共 wire；发送接受、背压、重绑与服务端兼容 |
| 视频 | H.264 profile、硬解、动态尺寸、原画/比例/裁切/颜色/结构门限 USM/CAS 锐化/方向保护去色带（含固定抖动）/`RGBA16F` 精度 | decoder 真实实现、色彩/范围、纹理同步、基础画质无倒退、首帧与长尾 |
| 音频 | Opus 接收、音量/静音、设备热切换、AV 同步、麦克风 | SDK 设备模块唯一 playout；**关麦不启录音设备（防蓝牙 HFP 降质）**、下行免语音处理干预、采集权限与取消释放 |
| 手柄 | SDL3 标准态、多设备显式选择、映射/背键/组合键/死区/Y 反转、四路震动（含扳机）+ 官方 `delay/duration/repeat` 调度 | 单活动来源、短按边沿、热插拔、capture、FSE、锁定测试页 raw 采样投影、真实采样率 |
| 键盘/导航 | 聚焦窗口键盘模拟优先注入原生命令入口（不强依赖 macOS 输入监控权限）、快捷键、菜单/录入、几何导航 | 游戏发送由 Rust 完成，DOM 意图由 Vue 处理，切换 ack 与 neutral |
| 生命周期 | 失败/取消/重启、窗口全屏/多屏、后台/睡眠恢复 | 同scope、幂等stop、资源归零、surface恢复范围 |
| 系统与保存 | 保持唤醒、截图、整次诊断ZIP、配置/更新 | 截图层说明、异步保存、权限失败与包身份 |
| 设置与状态 | 复用现有schema；native能力投影 | 请求值/实际值/生效时间/回退原因逐项可见 |

`prevent_resolution_drops` 沿现有Metadata业务语义消费，实际网络目标与接收事实保持独立。网络恢复参数与原生效果质量分别调整。基础设置先建立消费者矩阵，再新增高级模式。

## 8. 高级特性规划

### 8.1 统一增强合同

`EnhancementPlan` 包含requested、supported、prepared、active、backend、输入/估计/处理/输出尺寸、预算、memory、quality与fallbackReason。每个效果只在同一媒体链的效果插入点执行。

原帧路径是基础交付。效果超期、device/memory压力、温度/电源策略和格式变化以有滞后的降档处理；恢复先满足稳定供给与预算驻留。首版只有一个活动超分实现、一个活动帧生成实现，候选库在选型阶段比较。

### 8.2 超分、锐化与去色带

| 特性 | Windows 方案 | macOS 方案 | 阶段 |
| --- | --- | --- | --- |
| 锐化/去色带/颜色/比例 | 复用 12-09 结构门限 USM/CAS、四点方向保护去色带与固定抖动、按需 `RGBA16F` 中间精度，HLSL 实现 | 复用 iOS `Streaming.metal` 同语义实现（去色带 + 锐化 + 色彩 + 最终量化前固定抖动） | 基础 M2/M3 |
| 空间超分 | FSR1 EASU/RCAS，固定开源 shader 与版本；支持双槽缓存与 `RGBA16F` | MetalFX Spatial 优先（双槽 `MTLFXSpatialScaler` 缓存，原帧与中间帧交替零重建）；FSR1 作为兼容档 | M4 |
| 时域/AI 超分 | 独立候选，需验证所需运动、深度、历史与算子 | MetalFX Temporal 等按输入合同另行评估 | 后续 |

超分处理保留实际源细节下限；实际源变化重新计算 output plan。处理目标采用标准输出档位，并与 viewport 最终缩放分别表达。效果链在预算允许时使用高精度中间纹理（`RGBA16F`），仅在最终输出前执行固定抖动与受控量化；颜色矩阵、transfer、primaries 与全/有限范围从解码元数据确定。

流式视频提供解码颜色与媒体时间。FSR2/3、DLSS、MetalFX Temporal/FrameInterpolator 等通常需要引擎运动向量、深度或额外辅助信息，这些输入须通过真实接口和视频估计成本证明；空间超分作为首批明确可交付能力。

### 8.3 帧生成

目标为可选纯 GPU Compute 轻量视频插值：**不依赖神经网络模型或外部 ML runtime**，采用**高分辨率原帧直通 + 可调低分辨率中间帧（`540p / 720p / 1080p`，自动 ≤ 源分辨率）解耦架构**，支持 `720p / 1080p / 1440p` 源输入并自动识别 `30→60` 与 `60→120`（需屏幕高刷支持）。

- **macOS（Apple Silicon）**：**直接复用后续 iOS 纯 Metal 轻量双向光流插帧成果**（见 [iOS 轻量光流插帧 RFC](2026-12-09-ios-metal-optical-flow-frame-generation.md)）：零拷贝消费 NV12 `CVPixelBuffer`（Plane 0 Y 构建 4 级亮度金字塔并 Ping-Pong 复用上一帧）、`threadgroup` 共享内存双向粗匹配 + 局部亚像素 LK 精化 + 中值平滑、静态 HUD 保护、粗层残差切镜回退、单 Pass NV12 双向 Warp/Blend 输出至有界私密纹理池，并复用双槽 `MTLFXSpatialScaler` 与 120Hz 联合预算守卫。
- **Windows（x64）**：以 **D3D11 HLSL Compute Shader** 实现与 iOS/macOS 同源的轻量双向光流与单 Pass NV12 Warp/Blend 管线，直接零拷贝消费硬解 D3D11 NV12 纹理，**零外部 ML runtime、零 D3D11↔D3D12 interop**。两平台共享 `FrameGenerationBackend`、调度时序、切镜判定与 120Hz 预算合同。RIFE/DirectML 退为后续可选研究对照项，不再作为 M5 默认路线。

运行原则：

1. 原画低延迟模式默认关闭帧生成。开启时使用明确的“平滑”显示策略与有限视频 hold，UI 显示实际新增显示延迟。
2. 二帧插值需要 B 到达后计算 I(A,B)。均匀按 A→I→B 显示通常需要相对原帧到达的缓冲；0.5 相位的理想新增预算约为 `Tsource/2 + 关键路径处理耗时 + jitter 余量`，已有 SDK 播放等待可覆盖部分预算。30→60 中半周期约 16.7ms，60→120 约 8.3ms；最终以端到端测量决定有效档。
3. 仅维护两张真正相邻原帧、Ping-Pong 复用的 4 级亮度金字塔、最多 1 个计算任务与有界中间帧纹理池（2–3 槽 lease）。历史 frame refs 与普通 latest/inflight 分别计数，全部中间纹理进入总 memory budget。
4. 插帧内核仅工作在原始解码色彩空间（NV12），不在插帧器内部提前做锐化/去色带/调色；原帧与中间帧统一在最终呈现阶段施加一致的色彩、锐化、去色带与按需超分，消除交替帧画质跳变。
5. 生成结果携带 pair A/B、相位、工作分辨率、source/video/resource epoch、display deadline 和 quality 事实。最新原帧超过 pair 有效范围、切场景（粗层残差超阈）、格式/尺寸/clock 变化或超期时安全回退释放。
6. 普通 latest-only 与平滑模式的 A/I/B 时序由同一个 PresentPolicy 协调；120Hz 帧生成模式允许有界 `inflight <= 2` 与独立预处理 GPU 事件，macOS 保持 `CAMetalLayer.framebufferOnly = true`。开启 60→120 同时叠加超分/锐化/去色带时，启用 120Hz 联合预算守卫：连续超预算时优先降级中间帧超分（原帧保留超分、中间帧走硬件线性缩放 + 锐化/去色带），保证总帧率不塌陷并在诊断中可见。
7. 音频保持 libwebrtc 播放与同步权威，视频 hold 与同 Peer AV 目标联合规划。显示流畅度、音画偏差和输入响应共同构成启用门。
8. `originalPresentedFPS`、`generatedPresentedFPS`、`retainedRefreshFPS`、source/decode FPS、中间帧工作尺寸与金字塔/光流/Warp 分阶段 GPU 耗时各自展示。Xbox 反馈、首帧、恢复成功与 DisplayStable 只消费合格原帧事实。

预算从显示 deadline 反推。合成所需关键路径超过剩余预算时当前结果被丢弃，原帧可用性保持基础优先级；独立 EnhancementQueue 隔离 CPU 编排等待，GPU 总排队仍由 RenderQueue 与设备预算共同约束。

### 8.4 VRR、高刷与显示模式

| 模式 | 行为与可见状态 |
| --- | --- |
| 原画低延迟 | 基础原帧、最小稳定queue、按可用显示容量提交；保持图像完整性门 |
| 固定刷新同步 | 系统节拍、v-sync与明确的源/显示cadence；适用于固定刷新或VRR能力有限配置 |
| VRR / 自适应刷新 | 请求系统支持的变刷新路径，记录supported/requested/observedActive与range |
| 平滑帧生成 | 有限video hold、A/I/B顺序与显示deadline；可与支持的VRR或固定高刷组合 |

Windows 优先验证 flip-model、frame-latency waitable object、最大帧延迟与最小稳定 buffer 配置。VRR 候选检查 DXGI tearing capability、OS/driver/display 状态和窗口模式，按 API 合同设置 swapchain flags 与 sync interval。允许撕裂、系统 VRR 支持和实际 VRR 运行分别提供证据；纯净态撤出 WebView 后恢复 Independent Flip/VRR 的资格，以及交互态透明覆盖对合成的影响，均在 M0 原型与 M4 验收中量化。

macOS优先使用CAMetalLayer与系统display link；按设备/API能力请求ProMotion或可变刷新节拍。内屏高刷偏好与外接Adaptive-Sync分别记账，实际物理刷新由系统和显示器状态确定。SDK版本差异在M0记录，M4用macOS目标的真实API和设备冻结实现。

刷新下限、低帧率补偿、源FPS变化、显示器切换、窗口化/全屏、外接屏幕与效果叠加都触发显示计划重算。源帧供给和显示刷新分别计量，retained重绘进入独立计数。

## 9. 模块与实现组织

以下是拟定实施路径；平台宿主按[现有Rust模块规范](../../dev-docs/rust-mod-organization.md)组织。

```text
crates/xbox-auth-flow/、xbox-webapi/、xbox-streaming/   公共认证/API/会话与策略
crates/xbox-streaming-protocol/                     Xbox DataChannel/Input/Metadata字节合同
crates/xbx-native-media/                            唯一原生媒体SDK接入与跨平台帧合同
  src/{lib,types,peer,decoder,frames,observations}.rs
  ffi/{include,src}/                               窄C ABI与C++/Objective-C++ SDK adapter
  artifacts/                                      版本manifest、许可与构建定义
crates/ohmygamepad/                                 吸收SDL3 source、core与单活动路由资产
src-tauri/src/mods/streaming/                       NativeStreamSession与公共flow装配
src-tauri/src/mods/native_media/                    SDK宿主service/state/RPC与生命周期
src-tauri/src/mods/native_video/                    surface、PresentPolicy、D3D11/Metal与效果
src-tauri/src/mods/gamepad/                         NativeInputController、SDK channel租约与投影
src/streaming/runtime/                             RuntimePort与native-runtime适配
src/shared/gamepad/                                原生命令/UI投影门面
src/pages/Stream.vue、components/stream/             复用融合菜单与状态
dev-docs/validation/                               原生与Browser对照证据
```

`xbx-native-media` 作为本产品唯一原生RTC/媒体接入，取代旧WIP引擎相应职责。协议/流程继续在公共crates，Tauri AppHandle/HWND/NSView协作位于mods。历史 `xbxengine` 的frame/scheduling/diagnostics资产按合同筛选；旧自建WebRTC接收与恢复调度在原生版最终依赖图中退出。

渲染首版直接使用D3D11与Metal。共享PresentPolicy、颜色/效果参数、帧合同、诊断和质量样例；平台保留纹理导入、同步与API差异。后续统一GPU抽象以实际原生导入和效果覆盖证明收益后调整。

## 10. 分阶段实施计划

| 里程碑 | 实施内容 | 完成门 | 依赖 |
| --- | --- | --- | --- |
| M0：合同、SDK 与宿主原型 | 固定两平台（Windows x64 / macOS arm64，不含 macOS Intel）libwebrtc/SDL3 artifact；自研薄 Windows MFT D3D11 `VideoDecoder` 与两平台 `VideoDecoderFactory` `serverDataKey` wrapper；输入 owner；纹理/线程合同；Tauri 两态动态融合原型；在 `rust` 分支冻结旧 `xbxengine` | 两平台最小链接、H.264 实际硬解/NV12 格式与 `serverDataKey` 采集、SDL3 线程验证、纯净态零覆盖（含 Windows Independent Flip/VRR 资格）+ 交互态透明叠加及分区域降级通过；版本/能力 manifest 落定 | 本规划 |
| M1：原生基本媒体 | 共享 flow 接入、xCloud/xHome、H.264/Opus、四通道握手与 `serverDataKey` 逐帧反馈、原生 buffer 与 present、ADM 关麦禁录音防 HFP、基础 trace | Windows 先完成纵向闭环，macOS arm64 完成同合同；首帧/声音/蓝牙音质/取消/退出与无效果 1080p60 取证 | M0 |
| M2：输入、基础画质与 Vue 融合 | SDL3 与 Rust 输入 owner、四路震动与官方时序、短按/轴/背键/组合键、聚焦窗口键盘注入、锁定测试页 raw 采样、几何导航投影、基础锐化/去色带/色彩、`RuntimePort` 解耦与设置消费者 | UI/stream/capture 切换 ack、device 切换 neutral、两平台菜单/两态融合/全屏/DPI/截图/`sendText`/原生诊断通过 | M1 |
| M3：基本能力与恢复收口 | 完整设置、音量/麦克风、ICE/TURN、动态尺寸、device/surface 恢复、后台/睡眠、整次日志与 4096B 预算核验 | cloud/home 基本能力矩阵、六维诊断、故障域恢复与资源归零通过；对照 12-09 最新 Browser 基线 | M2 |
| M4：空间超分与显示模式 | FSR1 / MetalFX Spatial（双槽 `RGBA16F` 缓存）、固定同步/VRR/高刷（含 `inflight <= 2` 高刷路径）、两态覆盖 VRR 实测、效果预算 | 两平台像素与性能对照，display 支持/请求/观测状态真实；原画兼容档稳定 | M3 |
| M5：可选轻量光流帧生成 | **macOS 直接复用 iOS 纯 Metal 轻量光流成果**、Windows 实现同源 HLSL Compute 轻量光流；720p/1080p/1440p 原帧与 540p/720p/1080p 中间帧解耦、30→60 & 60→120、双槽超分与 120Hz 预算守卫、有限 hold 与 AV 协同 | 连续 generated 实际 present、均匀间隔、HUD 保护/切镜回退、原帧延迟/输入响应/AV/功耗达门；按设备开放 | M4；按需实施 |
| M6：原生版交付 | 依赖图（旧 `xbxengine` 完全退出）、安装身份、**Windows x64 与 macOS arm64 目标（不含 Intel）**、签名/包/更新、平台回归与长测 | 完整安装产物与平台门禁；沿 2026-11-02 机制与 Browser 来源隔离；现有用户手动实机约定下验收 | M3 基础版或 M4 增强版；M5 独立开放 |

M5 与基础发行分别设交付门，基础原生版可在 M3/M4 后进入 M6。每个实施任务按 task-run 进入独立 RFC 并沿本规划边界执行；基础纵向闭环优先完成 Windows x64，再以同合同补 macOS arm64。

容量粗估：熟悉仓库与C++/Rust媒体集成的一名工程师，M0–M3约6–10工程周，M4与M6约3–5工程周，可选M5另约3–6工程周以上。SDK硬解、GPU互操作、融合合成与设备验收决定实际周期；成本按里程碑通过率更新。

## 11. 验证、证据与发行

### 11.1 比较指标

每份结论覆盖：网络健康、恢复链健康、media supply、steady supply、submit/present长尾、帧供给delta。源arrival/assembled/decode/sink/latest/submit/GPU complete/original present/generated present各自计数，附同窗delta、窗口边界与scope。

同机同游戏同请求档位，Browser（以包含 12-09 画质优化与渲染链成本重构后的最新构建为对照基线）和原生版分别记录 SDK/WebView 版本、系统/GPU/driver、网络与 display 模式、source 尺寸/FPS、active 效果和电源。比较首帧、freeze、source age、SDK 驻留、应用驻留、P95/P99、CPU/GPU/内存/功耗与输入采集→send 接受长尾。

DXGI/API present、GPU completion、drawable presented和物理scanout按来源解释。glass-to-glass/input-to-photon通过外部录制或等价测量取证，回调代理作为局部阶段证据。

### 11.2 最小验证矩阵

| 阶段 | 自动冒烟 | 用户实机验收 |
| --- | --- | --- |
| 基础媒体 | SDK链接/codec、公共wire、取消/代次、frame lifetime、同帧纹理和颜色 | 两平台cloud/home首帧/音频/输入/退出各一轮；Windows AMD、macOS Apple Silicon优先 |
| 调度/生命周期 | latest/inflight、重复PTS、回绕/动态尺寸、迟到/GPU失败、neutral/背压 | 一次稳定段与可重复短网络扰动；全屏/失焦/休眠/重启 |
| 空间效果/显示 | 源保真、尺寸/色彩、shader像素、预算与能力回退 | 同场景原画/超分；固定刷新/VRR；菜单覆盖与像素完整性 |
| 帧生成 | pair/相位/deadline、4 级金字塔复用一致性、切镜回退、HUD 保护、作用域退役、双槽超分/内存上限、原/生成计数 | 30→60 与 60→120 连续实际 present、HUD/字幕/遮挡/转镜头、120Hz 联合预算守卫、AV/输入与热状态 |
| 发行 | 依赖/架构（Windows x64 + macOS arm64，无 Intel 负担）、版本/身份、签名/资源、更新来源、日志完整性 | 安装后 cloud/home、热插拔、多屏；基础质量满足后执行既有 2h/8h 长测 |

每轮按预定变更范围执行一次必要冒烟；修复新增问题后补对应检查。最终摘要、必要截图、诊断与来源指纹进入证据目录，相关进程结束后清理本轮临时内容。

### 11.3 日志与成本

复用schema v3、1Hz连续健康与单Rust writer。高频路径仅推进原子计数/小环形样本，详细JSON和分位数在后台生成。内部GPU事实与UI投影分别使用预算；packet payload、账户/令牌/完整URL和原始输入内容沿既有脱敏规则。

首版沿当前行预算和归档：健康 4096B、细项 2048B 及既有专项限额，单会话 128MiB、最多 8 次/总 256MiB；所有损失、裁剪和写入结果显式记录。因现有 Browser 1Hz 健康行已逼近 3882B/4096B，明确字段分层纪律：**静态/低频原生事实（`decoderImplementation`、GPU adapter LUID、VRR capability、`EnhancementPlan`、设备列表等）仅在会话启动与状态变更事件上报，1Hz 健康行只允许承载紧凑数值计数与分位摘要**。RTC facts 约 250ms，业务同窗快照约 100ms，连续健康 1Hz。原生内部延迟关键路径由固定环采样，生产保留最强异常与有界前后上下文。

### 11.4 源码与发行组织

产品的媒体实现由 edition 固定，Browser 与原生安装/配置/日志/更新身份分别管理。沿用[发行隔离 RFC](2026-11-02-main-rust-release-isolation.md)的双线框架：

- `main` / `release/test` 保持 Browser stable/beta 交付边界；公共修复优先进入 `main` 并同步至 `rust`。
- `rust` / `release/native-wip` 承接本原生新架构演进：M0 基于最新 `main` 公共基线对齐 `rust` 分支并冻结旧 `xbxengine`，随后按 M0–M3 逐步切换至 `xbx-native-media`，最终在 M6 从依赖图中彻底移除 `xbxengine`；不引入第三套脱离发行门禁的分支。
- 每个原生构建最终只装配一条 RTC 媒体链与一条输入主线；目标产物固定为 **Windows x64 与 macOS Apple Silicon (`arm64`)，macOS Intel 不投入**。主线开发 GitHub Actions 保持用户现行暂停要求；本轮规划产物为文档。

## 12. 风险与需由M0冻结的决策

| 风险 | M0/M1 处理 |
| --- | --- |
| Windows MFT D3D11 硬解与 `serverDataKey` 包装 | M0 明确自持薄 MFT D3D11 `VideoDecoder` 与 `VideoDecoderFactory` 反馈 wrapper，实测 NV12 零拷贝、低延迟、驱动兼容与软解回退 |
| 两态动态融合与 Windows Independent Flip/VRR | M0 实测 Tauri/Wry 纯净态撤出 WebView 恢复 Independent Flip/VRR 的资格、交互态无闪烁切换与点击穿透，同时冻结分区域降级布局 |
| SDK sink 播放延迟与 AV 同步 | decode completion/sink/present 分段，使用 SDK 真实 API 配置，统一视频 hold 与 audio 目标 |
| 桌面 ADM 蓝牙 HFP 降质与设备热切换 | 强制关麦不打开录音设备、下行立体声免 AEC/AGC/NS 干预，M1 实测蓝牙耳机与输出热切换 |
| SDL3 主线程限制、键盘权限与采样抖动 | 固定 SDK 线程合同，聚焦窗口事件注入键盘（不强依赖 macOS 输入监控权限），测 Windows/FSE 与 macOS arm64 真实间隔 |
| HLSL/Metal 轻量光流跨平台一致性与 120Hz 预算 | macOS 直接复用 iOS `Streaming.metal` 成果，Windows 实现同源 HLSL Compute；两平台实测 720p/1080p/1440p 与 120Hz 联合预算守卫 |
| 参考链可见范围 | SDK 公开 stats/decoder hook 映射；窄观测补丁显式版本化，unknown 具有真实资格 |
| Windows 多 GPU / 外接显示器与驱动覆盖 | M0 固定 device identity/adapter LUID 合同，M3/M6 验收跨屏热插拔、驱动恢复与签名门（macOS 仅覆盖 Apple Silicon，不含 Intel） |

libwebrtc revision（Windows x64 + macOS arm64）、自研 Windows MFT D3D11 decoder adapter、两平台 `VideoDecoderFactory` `serverDataKey` wrapper、两态动态 surface 融合 API、Rust 输入权威迁移合同、GPU backend 与产物 manifest 为 M0 必定项。高级特性按设备能力开放，原画基础质量作为持续验收基线。

## 13. 依据索引与本轮交付

- [B1 Browser 逐解码帧供给](../reports/2026-11-09-browser-decoded-frame-supply.md)
- [B2 帧时钟与诊断资格](../reports/2026-11-10-browser-frame-freshness-clock-and-diagnostics.md)
- [B3 帧期限与恢复微突发](../reports/2026-12-07-browser-frame-deadlines.md)
- [B4 输入反馈重复合批](../reports/2026-12-07-livetime-feedback-main-cost.md)
- [B5 接收空洞与首帧冷启动](../reports/2026-12-07-pc-arrival-cold-start-investigation.md)
- [B6 Windows 花帧与资源同步调查](../reports/2026-12-08-pc-flicker-root-investigation.md)
- [B7 连续会话日志](2026-12-07-production-session-logging.md)
- [B8 iOS 纯 Metal 轻量光流插帧与高分辨率解耦 RFC](2026-12-09-ios-metal-optical-flow-frame-generation.md)（[历史 RIFE 实测对照](../reports/2026-12-08-ios-rife-720p-frame-generation.md)）
- [B9 PC 画质优化报告](../reports/2026-12-09-pc-picture-quality-optimization.md) 与 [PC 渲染链成本重构 RFC](2026-12-09-pc-render-chain-cost-refactor.md)
- [Xbox 逐帧反馈协议](../../crates/xbox-streaming-protocol/src/frame_feedback.rs) 与 [iOS 解码器反馈包装](../../iosapp/XBXRC/Platform/Streaming/StreamingFrameFeedback.swift)
- [官方震动时序调度](../../src/shared/gamepad/rumble-scheduler.ts) 与 [当前输入控制器](../../src/shared/gamepad/input-controller.ts)
- [iOS 输入/渲染执行域经验](2026-11-26-ios-streaming-latency-threading.md)
- [源画质下限与策略修订](../isu/2026-10-29-browser-policy-stability-and-native-quality.md)
- [iOS 帧生成候选与输入合同](../isu/2026-12-08-ios-frame-generation-options.md)
- [完整 WebRTC 接收链评估](2026-05-19-rust-webrtc-library-reassessment.md)
- [iOS 固定二进制供应链](2026-07-17-ios-webrtc-binary-supply-chain.md)
- [桌面发行隔离](2026-11-02-main-rust-release-isolation.md)
- [既有手柄导航与归属](../../dev-docs/gamepad-navigation.md)
- [当前 RuntimePort](../../src/streaming/runtime/runtime-contract.ts)
- [当前串流页](../../src/pages/Stream.vue)
- [前轮可行性评估](../isu/2026-12-08-pc-sdl-libwebrtc-native-rendering.md)

本轮交付修订后的顶层规划、[规划报告](../reports/2026-12-08-pc-native-streaming-top-level-plan.md)和[验收证据](../../dev-docs/validation/2026-12-08-pc-native-streaming-top-level-plan/README.md)。一次文档链接、结构、格式和来源快照冒烟；应用工程进入后续 M0 独立里程碑。本轮临时产物为零。
