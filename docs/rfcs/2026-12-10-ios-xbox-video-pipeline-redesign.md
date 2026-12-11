# 面向 Xbox 自适应串流的 iOS 解码、增强与上屏链路重设计

> 2026-12-10 设计更新。帧生成开启时的固定播放延迟、原帧与中间帧时隙、退出及横条指标以[固定播放延迟 RFC](2026-12-10-ios-frame-generation-fixed-playout.md)为后续实施依据。本文第 5 节及复审记录保留原有工程决策的历史。

## 状态

- 日期：2026-12-10；Owner：主窗口，单窗口执行。
- Design：方案完成；Implementation：M1–M4 engineering-complete / device-validation-pending，M5 planned。用户2026-12-10明确授权先执行M1–M4，并要求性能敏感路径全面收紧开销。
- 本轮交付：源码与历史审查、推荐架构、时间/资源合同、超分与帧生成协同、60 帧传输承载 30 帧内容的专项方案、验收标准。
- 工程边界：沿现有 libwebrtc / 默认硬解 / Swift / Metal / Rust 媒体监督演进。PC 端和传输主线沿现有合同。
- [方案报告](../reports/2026-12-10-ios-xbox-video-pipeline-redesign.md) · [方案冒烟证据](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-redesign/README.md)。

## 1. 问题与事实依据

Xbox 串流需要同时处理三类变化：编码视频的帧率/分辨率、游戏画面的实际更新频率、客户端可用的显示/GPU 预算。当前链路已经支持动态源尺寸、纯 Metal 光流和统一呈现票据；下一步需要把增强能力纳入解码后整个生命周期，并把新增显示等待作为明确的预算决策。

### 1.1 用户给定的 Xbox 特性

| 场景 | 传输视频节奏 | 游戏画面节奏 | 设计依据 |
| --- | --- | --- | --- |
| 云游戏 30 FPS 游戏 | 常见 30 FPS | 常见 30 次更新/秒 | 从实际 RTP、解码与像素变化确认当前模式 |
| 云游戏 60 FPS 游戏 | 常见 60 FPS | 常见 60 次更新/秒 | 游戏、菜单与运行状态变化进入模式重学 |
| 主机串流 60 FPS 游戏 | 持续输出约 60 FPS | 常见 60 次更新/秒 | 60→120 在屏幕与预算满足时运行 |
| 主机串流 30 FPS 游戏 | 持续输出约 60 FPS | 常见约 30 次更新/秒，包含重复或近重复画面 | 单独识别内容节奏，使用 30→60 内容重建方案 |
| 两类串流的网络自适应 | 分辨率、码率随网络变化 | 画面节奏可能同时变化 | 请求档位、实际解码格式、增强工作尺寸、显示尺寸各自记录 |

主机 30 FPS 场景按“60 个视频帧/秒承载约 30 次游戏画面更新/秒”理解。游戏场景、HUD、主机界面可能各有更新节奏；识别结果表达当前画面观察与置信度。传输侧也可能出现暂时掉帧、批量交付和非整齐重复，运行时以观察事实推进。

### 1.2 当前实现与仍有效的成果

| 位置 | 当前行为 | 本方案承接方向 |
| --- | --- | --- |
| [StreamingFrameFeedback.swift](../../iosapp/XBXRC/Platform/Streaming/StreamingFrameFeedback.swift) | 包装 `RTCDefaultVideoDecoderFactory`，观测 decode start/complete；Xbox 原帧反馈通过 GPU completion 记录 | 保持硬解与反馈匹配，补充轻量源时间事实和独立物理呈现事实 |
| [StreamingMetalVideoSurfaceView.swift](../../iosapp/XBXRC/Platform/Streaming/StreamingMetalVideoSurfaceView.swift) | MainActor 配置 surface；DisplayLink 空 tick 提交高刷偏好；图层 3 drawable | 发布轻量实际刷新时钟快照，由 render queue 单独决策 |
| [StreamingRenderWorker.swift](../../iosapp/XBXRC/Platform/Streaming/StreamingRenderWorker.swift) | 入口合并、latest mailbox、drawable 获取后选新帧；候选等待与原帧提交窗口联动；SR 双槽缓存 | 拆清接入、增强和呈现阶段，使昂贵任务在取得 drawable 前获得预算 |
| [StreamingFrameInterpolator.swift](../../iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift) | 8 样本 RTP 30/60 模式；单个 previous/source；同工作尺寸复用；一份 pending/working | 抽出独立源描述与图像历史，候选只携带结果与成本 |
| [StreamingPresentationScheduler.swift](../../iosapp/XBXRC/Platform/Streaming/StreamingPresentationScheduler.swift) | A→G→B、共同相位、固定票据、GPU/drawable 各自归还；1.5T 请求前瞻 | 保留唯一所有者，加入显式延迟额度、实际刷新时钟和完整关键路径成本 |
| [StreamingOpticalFlowFrameProcessor.swift](../../iosapp/XBXRC/Platform/Streaming/StreamingOpticalFlowFrameProcessor.swift) 与 [Streaming.metal](../../iosapp/XBXRC/Shaders/Streaming.metal) | NV12 金字塔、双向光流、warp、切镜与局部静态保护；3 个 command buffer 同队列有序执行 | 复用算法与 lease，阶段性提交和预算协调优先；算法变化单独验收 |

相关近期决策：[轻量光流](2026-12-09-ios-metal-optical-flow-frame-generation.md)、[自适应节奏](2026-12-09-ios-xbox-adaptive-cadence.md)、[统一呈现调度](2026-12-09-ios-unified-presentation-scheduler.md)、[恢复连续性](2026-12-09-ios-frame-generation-recovery-continuity-fix.md)。上述工程仍有真机待验项；本方案以当前工作区版本为出发点，保留这些待验状态。

### 1.3 已有实测给出的约束

[Home 日志 1796808217249-4 的归档分析](../../dev-docs/validation/2026-12-09-ios-home-1440-sr-frame-generation/trace-1796808217249-4/README.md)中，请求 1080p HQ，实际主要为 1440p，曾降到 720p 后恢复；稳定段解码 59.55 FPS，原帧/生成帧/总上屏 58.47/15.06/73.53 FPS。1080p 光流末窗 GPU P95 6.563ms，原帧提交→实际 drawable 上屏 P95 32.182ms，生成帧准入中预算不足占 eligible 的 62.11%。

同段网络 RTT P95 26ms、丢包约 0.027%，121 个稳态窗口完整帧供给均为正。GPU 成本、呈现等待和接收供给需要分别归因。该日志对应既往实现，当前统一调度工程已经承接部分修正；新方案的效果由新构建实测确认。

## 2. 目标、选项与推荐

目标为：按真实源格式解码；原帧及时推进；增强在可见收益、延迟额度和 GPU/资源预算内运行；模式切换有界；所有帧与丢弃原因可从 trace 对齐。

| 方案 | 收益与成本 | 决策 |
| --- | --- | --- |
| 延续逐项修正：保留插帧类驱动原帧计划，逐次补充门禁 | 改动小；延迟、工作尺寸、内容节奏与原帧计划继续共享隐式条件 | 用于现有待验工程的局部修正 |
| 固定显示缓冲：按最高目标帧率持续预排原帧和生成帧 | 排程简单；网络波动与 GPU 过载时需要更大的驻留和等待 | 作为实验对照 |
| 一个时间轴与预算调度器，增强任务按截止参与 | 所有成本与延迟额度显式化；便于动态源与专项内容策略；需要分阶段整理状态合同 | **采用** |

推荐由 `StreamingPresentationScheduler` 拥有唯一输出时间轴与提交权，解码后保留 latest 优先的真实帧通路，空间增强和时间增强作为同一链路上的可选任务。默认体验采用“平衡”；用户可以选择更紧的延迟额度或更大的流畅度额度。

## 3. 推荐架构与职责

```mermaid
flowchart LR
    A[标准 WebRTC 接收与抖动缓冲] --> B[默认硬解\n逐帧格式与时间事实]
    B --> C[有界接入\n最新原帧与图像历史]
    B -.轻量元数据.-> D[源描述\n传输节奏与内容置信度]
    C --> E[预算与唯一呈现调度器]
    D --> E
    F[实际刷新时钟\n用户偏好与热状态] --> E
    E --> G[原帧空间增强\n可选 SR]
    E --> H[可选光流与 Warp\n可选生成帧 SR]
    G --> I[短呈现阶段\n获取 drawable 与最终绘制]
    H --> I
    I --> J[GPU 完成与实际呈现\n独立票据和资源归还]
    J --> E
    J -.原帧事实.-> K[现有 Xbox 反馈与媒体恢复监督]
```

### 3.1 四个可独立观测的阶段

1. **解码接入**：libwebrtc 拥有接收、抖动缓冲、解码顺序与参考帧；默认 decoder 工厂保持现有所有权。callback 记录轻量元数据，renderer 入口交接图像 lease。回调返回与增强完成之间使用异步、有界交接。
2. **源事实与历史**：源描述器独立学习 RTP 节奏，记录解码交付抖动；图像历史持有可配对源帧和格式代际。普通呈现 mailbox 持有最新原帧，图像历史按固定容量保留配对输入。
3. **预算与增强**：调度器确定显示时隙、原帧期限、可选生成目标和 GPU 额度；空间增强/光流消费输入与固定计划，返回 prepared output lease、实际成本、质量标志。
4. **短呈现阶段**：取得 prepared output 或当前最新原帧后，获取 drawable，核对 scope/deadline/顺序，完成最终绘制并提交固定票据。GPU completion 和 drawable presented 分别归还其资源。

拆分沿现有类内部职责进行。建议增加 `StreamingSourceDescriptor` / `StreamingVideoTiming` / `StreamingEnhancementBudget` / `StreamingFrameHistory` 等纯类型或局部组件；worker 继续协调现有 Metal 引擎，scheduler 继续唯一提交。GPU 工作队列共享同一设备和统一预算，执行结果通过现有 render queue 回收。

### 3.2 帧身份与代际合同

`DecodedFrame` 在现有 frame ref 上增加以下事实，原始图像保持 CVPixelBuffer/IOSurface lease：

- 身份：`sourceFrameID`、RTP timestamp、`serverDataKey`、peer/video/render/surface scope。
- 时间：decode submitted、decode completed、renderer delivered、ingress accepted；可得时保留原始 SDK 时间及 clock provenance。
- 格式：实际宽高、有效内容区域/裁剪、像素格式、色域/范围/transfer、旋转、`formatEpoch`。
- 内容观察：`contentObservationID`、`contentCadence`、confidence、duplicate/changed/mixed/unknown；专项阶段启用。

生成候选持有 `parentA` / `parentB`、两个源时间、插值相位、`formatEpoch` / `effectEpoch` / `displayClockEpoch`、不可变截止与目标。身份跨代际时直接退役当前候选；旧 GPU 票据继续完成资源归还。

解码元数据以固定环记录，RTP 学习先于图像 mailbox 合并。图像观察遇到 ingress 合并或源间隙时标记采样缺口；内容模式学习仅使用连续、完整的有效观察。decode count、delivered count、accepted count 各自统计。

## 4. 三种节奏与实际格式

### 4.1 三种节奏各有事实来源

| 名称 | 权威来源 | 用途 |
| --- | --- | --- |
| `transportCadence` | 展开后的 RTP 时间差与解码计数，含缺帧标志 | 上游视频节奏、源供给、新鲜度和 decoder 健康 |
| `contentCadence` | 连续图像变化及置信度，结合传输模式 | 真实内容帧对、重复画面预算、生成目标 |
| `displayCadence` | 当前 scene 的 DisplayLink timestamp/targetTimestamp 与 presentedTime | 显示时隙、目标刷新率、真正可用的高刷能力 |

`maximumFramesPerSecond` 表达屏幕能力上限；`preferredFrameRateRange` 表达请求偏好；实际节拍由最新刷新快照与 drawable 呈现记录共同确认。MainActor 仅发布固定小快照，render queue 消费最新值和时钟 freshness。

刷新率降低、后台/前台、scene/surface 改变时增加 `displayClockEpoch`，取消尚未提交的高刷计划。显示时钟过期时使用原帧直通并重新学习。普通场景优先取可整齐匹配的 30/60/120 节奏；系统给出其他刷新率时使用时间累计器和实际时隙表，生成候选按可用时隙挑选。

RTP 时间保留 32 位回绕处理；重复、逆序、SSRC/peer 变化和大时间跳变单独判定。解码到达间隔仅影响 freshness/jitter 预算，源 cadence 学习消费媒体时间。短时缺帧标记 sourceGap，持续模式变化才改变 cadence。

### 4.2 请求、输入、工作与输出尺寸

固定区分 `requestedVideoSize`、`decodedVideoSize`、`generationWorkSize`、`enhancedOutputSize`、`drawableSize`。720p/1080p/1440p 用于档位说明；处理合同支持合法实际尺寸、宽高比、裁剪与像素格式。

| 输入变化 | 保持的状态 | 退役/更新的状态 |
| --- | --- | --- |
| 仅码率变化，格式与 RTP 连续 | 源节奏、图像历史、呈现时钟、可复用 SR 资源 | 更新网络与成本观察 |
| 720p↔1080p↔1440p，RTP 连续 | 传输 cadence、peer/video scope、物理显示时钟 | 增加 formatEpoch；旧帧对/内容检测窗口退役，按新尺寸重建图像历史与预算桶 |
| 像素范围/色域/旋转/裁剪变化 | 可连续验证的传输 cadence | 图像配对、空间增强键与内容模型重新确认 |
| RTP/peer 重基线 | 用户偏好、可复用设备能力资源 | 媒体时间轴、图像历史和未提交计划重建 |

动态格式直接按当前帧描述导入。默认解码器负责合法格式切换；只有 decoder fault 与现有恢复监督共同确认时才执行既有恢复动作。首张新格式原帧使用基础路径推进，历史及 SR 资源准备在后续有预算时进行。

支持 NV12 full/video range 与当前 BGRA；其他格式通过 capability 明确报告和现有兼容路径处理。色彩和 HDR 能力按真实 attachment 与输出表面能力协商，扩展格式作为独立后续工作。

## 5. 时间合同与低延迟策略

### 5.1 双帧插值的因果下界

真实内容帧 A、B 相隔 `Tcontent`，生成帧 G(A,B) 需要 B 的解码图像。设原帧物理呈现间隔保持 `Tcontent`，G 位于两张原帧之间，`Ccritical` 为 B 到达后到 G 可物理呈现的完整关键路径，包含处理排队、金字塔/光流/warp、生成帧空间增强、最终绘制和可观测的显示提交成本：

```text
D_G = (D_A + D_B) / 2
D_B = D_A + Tcontent
D_G >= arrival_B + Ccritical + Jguard
因此：D_B - arrival_B >= Tcontent / 2 + Ccritical + Jguard
```

30→60 的半内容周期为 16.67ms；60→120 为 8.33ms。该值与处理/显示成本相加形成插值可行性的下界。现有接收驻留、基础呈现等待可以贡献这部分前瞻；客户端新增等待量以同场景基础路径作比较。RTP 到本地时间映射需要 clock provenance，跨设备采集时钟缺失时，以 B 的本地 delivery/decode 时间建立保守界限。

这个下界还需要稳定源预测、足够实际刷新时隙和资源容量；网络突发到达时，已呈现 A 的目标保持固定，当前帧对单独计算可行性。B 已到达后，A 的过去呈现时刻保持事实；收益由尚可提交的时隙决定。

### 5.2 固定时间票据与 API 语义

一张计划固定区分：

| 字段 | 含义 |
| --- | --- |
| `targetDisplayAt` | 希望 drawable 实际显示的物理时隙 |
| `presentNotBeforeAt` | `present(atTime:)` 使用的最早呈现时间参数 |
| `commitBy` / `enhancementStartBy` | 当前 GPU/呈现成本下最晚提交/增强启动时间 |
| `submittedAt` / `gpuStartAt` / `gpuCompletedAt` / `presentedAt` | 实际提交、执行和显示事实 |

`present(atTime:)` 的时间参数与函数调用时刻分别记录。显示映射以当前设备、刷新节奏、layer 配置下的有效样本定标；GPU 已就绪且队列健康的样本用于估计呈现偏差，阻塞样本进入长尾诊断。既有 20ms 相位上限作为当前实验基线，后续按真实刷新间隔与分布定标。

校准值只参与 API 映射，原帧内容年龄、客户端前瞻和 submit→actual-present 单独受硬上限约束。生成任务获得票据后所有 target/deadline/phase 固定；模式/相位变化产生新计划。原帧、生成帧按严格有序的 API 请求与物理目标提交。

### 5.3 用户偏好与运行时额度

以下为首版提议值，真机数据用于定标。`Hbase` 为同场景基础路径的 decode/delivery→实际呈现基线，`ΔH` 为增强额外增加的计划等待。总年龄上限同时约束，资源异常进入立即接管。

| 策略 | 新增计划等待额度 | 增强行为 |
| --- | --- | --- |
| 低延迟 | `ΔH = 0` | 原帧使用最早可用时隙；SR 与生成仅消费已存在的时间余量 |
| 平衡，默认 | `ΔH <= min(Tcontent/2, 16.67ms)` | 计算完整关键路径的可行性，满足额度后使用双帧插值；紧预算优先收缩生成工作尺寸 |
| 流畅优先 | `ΔH <= min(Tcontent, 33.33ms)` | 允许更多有界前瞻；观察输入延迟、音画偏差及热状态后维持目标 |

平衡模式的每帧可行性条件为 `Hbase + ΔHbudget >= Tcontent/2 + Ccritical + Jguard`，再经过刷新量化、原帧 deadline 与容量门禁。模式切换使用 source/display epoch，在边界处收敛时间轴。降低等待额度时退役旧未提交候选，最新原帧按新额度接管；已提交 drawable 完成自身生命周期。

`Hbase` 使用源模式与显示条件相同、增强关闭时的冻结基线，刷新/源模式切换后重新确认；启动采样不足时先推进基础路径。首版原帧客户端年龄硬上限建议为 `HbaseP95 + ΔHbudget + Tdisplay`，其中一个实际刷新周期用于量化容差；超限事件计入失败并立即降低增强负载。GPU拥堵与增强等待单独记录，基线仅由明确的基础路径采样更新。

额外等待明确显示在诊断中。用户“开启帧生成”表示允许增强能力，实际执行状态可以是 active / warming / budget-limited / source-uncertain / display-limited。设置保留用户偏好，诊断表达实时工作结果。

### 5.4 原帧优先和新鲜度

- 原帧获得独立 `originalPresentBy`，由源时间、新鲜度上限和当前显示时钟产生；可选任务按这个已确定的期限准入。
- 生成候选需要满足完整关键路径、配对身份、顺序和原帧保护；超期时该时隙由最新原帧或已有画面持有。
- 每次入口、GPU 完成、drawable presented、显示时钟/配置变化唤醒同一调度器。timer 只承担固定 deadline 唤醒。
- latest 原帧通路按截止替换旧未提交图像；生成历史固定保留其有效输入。每次替换、取消、source gap 与丢弃均配平计数。
- 内容时间单调推进。已呈现 B 之后，G(A,B) 的候选退役。物理目标顺序和媒体时间顺序共同验证。

首版每个真实内容帧对最多生成一张中点图像。更密的多相位生成、外推和预测属于独立提案；当前引擎使用真实双帧光流。

## 6. 超分、帧生成与画质处理协同

### 6.1 推荐处理次序

```text
真实原帧：原始 NV12/BGRA → 可选高精度预处理 → 可选空间 SR
          → 输出锐化/色彩一致处理 → 输出量化与固定抖动 → drawable

生成帧：原始帧对 → 亮度金字塔/双向光流 → 独立工作尺寸 Warp
        → 可选高精度预处理/空间 SR → 同语义输出处理 → drawable
```

光流始终消费原始解码图像的亮度，人工锐化/去色带与空间放大位于显示增强分支。原帧和生成帧共享 YUV/色域/范围转换、输出色彩和锐化语义；最终量化/抖动只在输出端执行一次。现有 shader 支持的效果先保持像素参考一致，处理顺序调整进入 M3 的独立参考验证。

生成工作分辨率继续由用户档位与实际源尺寸封顶；光流网格、warp 纹理、SR 输出与 drawable 尺寸各有预算。原帧保留实际源信息；源分辨率高于显示需求时走常规缩放，低于需求且空间预算允许时执行 SR。

### 6.2 一个空间目标与两种质量预算

- 原帧和生成帧共享当前视频显示区域与输出色彩目标。生成图像允许较低工作/增强尺寸，再按相同几何投影到视频区域。
- SR 缓存区分原帧和生成帧角色，键包含实际 input/output 尺寸、像素格式/精度、色彩配置与 effectEpoch；固定容量控制活动代际与过渡资源。
- 支持格式变化时退役相关图像 lease；新资源准备期间原帧走基础路径。可复用的同工作尺寸光流资源沿现有逻辑保留。
- 平衡档推荐以 720p 生成工作尺寸起步，540p 为紧预算档，1080p 为足够成本余量下的质量档；实际设备以完整成本桶定标。

### 6.3 调度判定与稳定降级

预算采用两类样本：完整候选的 source→ready→actual-present 关键路径、各阶段 GPU/获取/提交成本。端到端样本用于截止，阶段成本用于定位和吞吐额度。分别采样的 P95 仅作为保守预算组件，联合路径由同一候选时间链验证。

准入同时满足：`CcriticalP95 < remainingToDisplay`、原帧期限、GPU 在途额度、纹理/drawable 容量以及长期吞吐。总成本按每秒任务频率核算，例如 60→120 每秒约 60 次帧对生成、60 次原帧呈现和60次生成帧呈现；屏幕刷新周期与每次生成任务周期分别记账。

**平衡模式默认降级顺序：**

1. 收缩生成帧 SR 输出/简化其空间增强，保持原帧空间质量。
2. 生成工作尺寸逐档 1080→720→540，观察降档后的画质与关键路径。
3. 跳过当前生成候选，原帧按其既定期限推进；持续压力时进入 source-only。
4. 原帧自身也达到硬 deadline 时使用基础缩放/融合效果路径，记录空间增强降级原因。

高成本档以多窗压力确认降档，恢复档位需要更长的健康窗口和有界采样探测。首版建议 3 个完整 1s 窗口决定持续降档、5 个健康窗口后恢复一步；每帧硬 deadline 立即生效。成本样本按尺寸/效果/刷新/热状态分桶并带 freshness；重新探测使用仍有原帧保护余量的帧对。现有 1s 成本过期恢复原则作为冷却重新采样基线。

紧预算生成帧降低锐化强度可以压低原帧/生成帧交替的锐度闪烁；首版维持两类帧的相同默认语义，画质实验决定后续调整。所有效果降级保持输出色彩一致。

## 7. GPU、drawable 与有界资源

### 7.1 短呈现阶段

高成本的金字塔/光流/warp、可复用 SR 准备在私密有界纹理上运行，完成后才参与可用显示时隙。普通基础原帧仍可在取得 drawable 后一次融合绘制。prepared output 通过 GPU event/completion 与资源 lease 描述就绪状态。

呈现资源申请前确认当前是否有可提交输出；取得 drawable 后重新核对最新帧和票据。`nextDrawable()` 可能阻塞，预算预留只是容量估计；每次获取都记录阻塞时长和 scope。可选计算由独立现有处理队列推进，解码 callback 继续有界交接。需要缩小获取阻塞影响时，在当前 worker 内拆出受限的呈现执行阶段，所有提交决策仍回到唯一 scheduler。

drawable 容量按 layer 实际配置 2/3 张记账。原帧保护依据真实在途票据和保守释放时间，生成帧只在原帧期限仍有容量时获得票据。首版额外限制可选未来提交占用，避免以提前占满 drawable 换取帧数。

### 7.2 首版资源上限

| 资源 | 上限/生命周期 |
| --- | --- |
| 解码入口 | 1 个最新待交接图像；轻量时间元数据固定环 |
| 配对历史 | 2 张有效源图像；处理中的 A/B 由同一 lease 共享引用 |
| 生成任务 | 1 个计算中的帧对、1 个未提交 ready 输出；新输入按 deadline/配对资格退役旧候选 |
| 生成纹理池 | 沿现有 2–3 张 lease，按实际在途状态归还 |
| SR 工作资源 | 原帧/生成帧两角色活动槽；过渡代际有明确数量/字节上限 |
| drawable | layer 的 2/3 张上限；可选票据准入保护原帧期限 |
| 时间/成本样本 | 固定窗口和样本最大年龄，按必要预算桶限制总数 |

在途票据持有资源，所以某个角色的槽数与帧引用数需结合 GPU 完成/presented 独立计算。1080p→1440p 升档的内存峰值按字节预算验证；memory warning 立即退役未提交增强和冷缓存。

GPU command buffer 已提交的工作按完成回调释放。生成任务在 pyramid/flow/warp 的提交边界核对代际/截止，减少已过期候选继续占用 GPU 的机会；跨队列使用明确 event dependency。实际抢占能力依设备与 Metal 调度，原帧保护在提交之前执行。

`gpuCompleted` 表达 GPU 工作完成，`presented` 表达 drawable 已实际显示；两类计数与资源回执各自配平。回调乱序、失效 surface、失败和结束中的票据均有终结路径。

## 8. 专项方案：60 FPS 视频流承载 30 FPS 游戏内容

本节先交付方案。M1–M4 形成通用时间与预算合同后，M5 独立落地观测和实验性策略。

### 8.1 对目标的定义

```text
60 FPS 传输，约 30 FPS 内容：A  A'  B  B'  C  C'
60 Hz 内容重建目标：         A  G(A,B)  B  G(B,C)  C
120 Hz 首版显示：            每个上述内容时隙由屏幕持有两个刷新周期
```

A' 与 A 可能存在编码噪声、HUD 或视频后处理差异；保留各自 sourceFrameID 与 RTP。源 transport 仍报告 60 FPS，游戏主体 content 报告“约 30 FPS，置信度”。推荐首版只增加 30→60 的内容更新；120Hz 屏幕提供可量化的显示时隙，首版每帧对一张生成图像。

30→120 需要每个真实内容间隔内三张不同相位图像，具有更大的因果等待、算力和伪影成本，单独列入后续研究。真实 60 FPS 内容沿通用 60→120 路径。

### 8.2 检测方法：周期结构与内容变化联合确认

复用低成本亮度金字塔/缩略采样，GPU 归约局部亮度差、梯度差和变化覆盖率；CPU 每次仅消费小型归约结果。首版以约 160×90 或等价低成本分析网格为候选，最终由设备成本定标。

使用分块统计覆盖全画面，主体与 HUD/字幕区域分别观察。帧间变化分为 `duplicate-like` / `changed` / `mixed` / `unknown`；运动置信度、切镜标志、编码噪声基线和持续周期结构共同决定内容模式。像素 hash 只作为辅助索引，静止画面产生 `static/unknown` 状态。

推荐进入条件：

- transport 稳定为约 60 FPS，当前视频/格式/源时间连续；缺帧、合并与重复 RTP 均有明确资格标记。
- 在有实际主体变化的连续窗口中，观察到高置信度交替“近重复→变化”的周期，变化间隔集中于约 33.33ms，重复相位可锁定。
- 候选 1s 窗口中至少 12 个有效变化周期、交替符合率初值 ≥90%；持续约 2s 确认。阈值均为实验初值，源质量不同使用噪声感知门槛。

HUD 60 FPS、主体 30 FPS 产生 mixed 状态，保留完整原帧；局部生成遮罩需要证明可恢复独立 HUD 更新后再启用。字幕滚动、光标、胶片颗粒和高压缩视频均加入失败夹具。

### 8.3 状态与退出

| 状态 | 进入/动作 | 退出 |
| --- | --- | --- |
| `unknown` | 使用通用传输节奏，记录内容采样与缺口 | 周期证据充分后进入 observing |
| `observing30` | 连续观测并锁重复相位；原帧继续通用路径 | 确认窗成立进入 confirmed30；证据间断回 unknown |
| `confirmed30` | 内容帧对使用 A、B 的首次有效更新；重复图像参与反馈与源健康 | 切镜、格式/时间重基线、采样缺口、mixed 或多次连续60更新立即停止当前重建；重新学习 |
| `static` / `mixed` | 原帧/基础路径保持新鲜更新；静态减少可选计算 | 主体变化恢复后重新积累周期证据 |

风险优先使用快速退出、较慢进入。初值采用 3 个连续真实变化间隔约 16.67ms 即退出 confirmed30；模式混合时当前候选立即取消。质量变动改变噪声基线时降低置信度。M5 先 shadow 观测，再按独立实验开关启用重建，范围覆盖 Home；Cloud 可复用观察合同，启用范围由证据推进。

### 8.4 在解码之后节省工作

所有编码帧按当前 decoder/参考链合同处理。confirmed30 的优化发生在解码后：近重复帧可复用已准备的原帧增强资源，并减少重复金字塔/SR/warp；同像素范围、色彩、格式和效果代际才有资格复用。

每个传输帧仍记录 decode/delivery 事实、source identity 和终结 disposition。视频标准接收反馈与 Xbox 原帧反馈保持既有语义，生成帧使用独立本地身份。需要复用同一图像履行新的原帧呈现时，新增 source ticket 关联该复用图像并按真实提交/完成事实记账；仅持有历史画面的时隙记录 `held/reused-image`。

跳过重复空间增强不会自动降低 decoder 压力。解码健康与内容更新健康分别统计，receive/decode recovery 继续消费 transport 与原帧链路事实。

### 8.5 30 内容重建的调度代价

用 A 首次更新与 B 首次更新配对，沿 `Tcontent ≈33.33ms` 做一张中点生成。A' 的重复 RTP 时间用于识别重复相位，A 的内容锚点保持首次有效更新时间。

实际输入 A/A'/B/B' 到达后，G(A,B) 的可行性仍满足第 5 节因果下界。已提交的重复帧和已经过去的时隙按事实保留；尚可用的显示时隙才参与重建。稳定进入 confirmed30 时以新的 content epoch 建立有界前瞻，切换期间可短暂持有当前画面以收敛；等待量由体验档和年龄上限控制。

首版推荐：**confirmed30＋平衡/流畅预算足够时，将重复显示位置用于 30→60 内容重建；预算不足或证据变化时，保持最新真实画面与 60 FPS 传输健康。** 两次独立画面之间的 source frame span 可以跨过重复帧；恢复链/格式/切镜门禁继续保证有效输入。

## 9. 反馈、恢复与观测

### 9.1 反馈合同

标准 TWCC/NACK/PLI/FIR、ICE/TURN 与 SDK 参考帧处理保持当前权威。Xbox `serverDataKey` 只关联对应真实源帧，generated 使用本地 candidate ID 和 parent IDs。

当前 `recordRendered` 在原帧 GPU completion 发送 timing；本方案明确记录 `gpuCompleted` 与 `drawablePresented` 两套事实，保留当前 wire contract。专项重复复用需要独立验证新的 source ticket 配平与服务端反馈语义，任何 wire 时机变化单独确认与回归。

生成帧呈现有自己的计数。原帧供给中断、恢复代际、ReferenceChain/RecoveryLedger/cleanAnchorCommitted/DisplayStable 等已有监督合同保持各自的事实来源。SDK 暴露能力内记录可得的恢复事实；缺少 receive 参考链锚点时，报告保留证据范围。held-image 和 generated 的显示活动分别计数，原帧恢复需要真实源推进。

### 9.2 1Hz 健康快照与采样帧时间链

建议在当前 iOS schema v3 预算内补充以下有界字段：

- 源：请求/实际/工作/输出尺寸，transport/content/display cadence，content confidence，采样 gap 与各类 epoch。
- 时间：decode→delivery、delivery→accepted、original content age、计划额外等待、GPU queue/execution、drawable acquire、submit→actual-present P50/P95/P99。
- 成本：original prepare/render、generated critical path、SR 分角色成本、每秒 GPU 任务额度、纹理字节与在途票据。
- 结果：decoded/delivered/accepted、original submit/GPU/present、generated attempted/ready/submit/present、held/reused、deadline/quality/capacity/epoch 丢弃。
- 体验：原帧、独立内容、生成帧、总 drawable FPS；实际显示间隔、目标偏差、source frame delta；profile 与实时 enhancement state。

关键状态切换独立事件，持续时间链按既有采样规则保存。parent IDs 与 disposition 支持计数恒等式，每张 attempted candidate 最终归入 canceled/failed/submitted；submitted 再按 GPU/presented/结束时仍在途配平。

比较效果同时覆盖网络健康、恢复链健康、media supply、steady supply、submit/present 长尾和帧供给 delta。glass-to-glass、输入到画面、音画同步使用额外真机锚点；decode→present 表达客户端局部成本。

## 10. 分阶段实施与最小验收

| 阶段 | 范围 | 最小工程验收与实机目标 |
| --- | --- | --- |
| M1 源事实与时钟 | frame ref 时间/格式事实、独立 RTP descriptor、实际 DisplayLink 快照、epoch | 30/60 RTP、批量交付、缺帧/回绕、动态尺寸与刷新切换的定向测试；一次 iOS build-for-testing |
| M2 唯一预算调度 | profile 等待额度、完整关键路径、原帧固定期限、候选固定票据与原帧保护 | 因果界限、无可用时隙、成本冷却、回调乱序、容量与失败回执；基线/平衡同场景对照 |
| M3 空间增强与资源 | SR 私密有界准备、角色缓存、效果次序/lease、生成工作档位与降级 | 原帧/生成参考画面、formatEpoch 与联合效果短 GPU 冒烟；测 P95/P99 与资源峰值 |
| M4 自适应联动 | 质量阶梯、thermal/memory/source pressure、音画偏差和诊断整合 | 720↔1080↔1440 与30↔60、120↔60切换；短测各模式无持续本地积压 |
| M5 60/30专项 | shadow 检测、周期/静态/mixed夹具、实验性内容重建、重复复用票据 | 合成夹具＋一段真机30游戏/60游戏切换；先验误判与新鲜度，再验真实内容更新收益 |

M1–M4 属于通用链路实施。M5 为单独的后续复杂任务，当前保持方案与实验门禁。每阶段复用已有生产逻辑与正式定向测试，在新增风险点做一次有效冒烟及必要工程编译；通过后进入下一阶段。

### 10.1 工程验收合同

- 固定身份、目标/request/media顺序、epoch失效、GPU/drawable乱序回执与容量上限通过定向用例。
- 动态分辨率首原帧持续推进，跨格式候选退役；SR输入/输出匹配实际帧描述。
- 因果等待与用户额度同时满足，候选失败后原帧deadline仍成立；成本探测具有恢复入口。
- 原帧反馈、generated 本地计数、decoder 元数据与丢弃 disposition 配平。
- 文档/trace字段遵循预算和隐私要求，必要证据归档，本轮临时构建和一次性产物按清单清理。

### 10.2 真机短测与建议判定门槛

使用同机同游戏同网络、约 60s 的“基础路径 / SR / FG / SR＋FG”对照，Cloud30、Cloud60、Home60各取对应模式；动态源变化从实测变化或可控网络场景采集。Home30专项在M5独立增加。首次以关键模式完成最小覆盖，出现失败再扩大对应场景。

建议首轮门槛：稳定网络与有效源供给窗口内，真实源推进率保持基础路径的95%以上；平衡档新增计划等待与实测客户端年龄增量满足各自额度及至少一刷新周期的采样容差。原帧占总FPS比例和Home30唯一内容推进率各自比较；intentional重复复用以单独disposition解释。

生成帧收益必须同时表现为独立内容更新增加、显示间隔改善和可解释的成本变化。目标刷新时隙的按时率、P95/P99偏差需要改善；持续60/120FPS是需要真机证明的结果。source-only阶段保留原帧截止和新鲜度，模式切换/热压力之后可重新进入增强。

音画同步保持现有音频路径，记录策略新增的视频等待与A/V偏差；超出已确认体验界限时缩小视频等待额度。输入到画面的真实延迟、伪影、交替锐度、功耗和热状态由用户真机验收。

## 11. 风险、待定参数与后续任务

| 风险 | 约束与取证 |
| --- | --- |
| 双帧生成提高视频年龄 | profile 明确额度，完整关键路径准入，输入/音画实测；基础路径优先推进 |
| 60/30误判、HUD混合与编码噪声 | shadow-first、静态/mixed状态、慢进入快退出、连续源资格与独立内容指标 |
| GPU/纹理带宽竞争和drawable长等待 | 提交前保护原帧、阶段性预算、有限私密池、实际在途/获取时长与P99 |
| 动态尺寸/刷新率/效果跨代际 | 每帧描述、独立epoch、未提交候选退役、旧票据资源终结与首原帧基础路径 |

实施前需要定标的参数集中在三处：体验档等待额度与可接受A/V偏差、设备对应成本桶/画质阶梯、60/30内容阈值及混合画面策略。首版使用本文初值进行实验，最终默认值写回相应实施RFC和真机报告。

M1–M4已完成通用链路工程实施；后续先完成真机短测，60/30专项以M5独立排期并获取内容周期证据。

## 12. 本轮设计进度

- [x] 核对工作区默认硬解、接入合并、帧历史、SR/光流、统一调度与原帧反馈。
- [x] 梳理近期RFC和既有Home实测，固定架构、反馈与恢复边界。
- [x] 形成时间/格式/资源合同、因果下界、默认平衡策略与分阶段计划。
- [x] 完成60 FPS传输承载30 FPS内容的检测、重建、退出和验证方案。
- [x] 文档引用、12项因果数值模型、任务状态与既有改动保护最小冒烟通过；43份串流源码及161份既有改动指纹保持，证据归档与临时清理收口。
- [x] M1–M4工程实施与最小工程/GPU冒烟完成；[实施报告](../reports/2026-12-10-ios-xbox-video-pipeline-m1-m4.md)。
- [ ] M1–M4真机短测、功耗/输入延迟/A/V验收；M5专项保持planned。

## M1–M4实施记录

- 2026-12-10：开始源事实、实际显示时钟、统一预算、私有SR准备与自适应联动；主窗口直接执行。热路径采用固定容量、缓存分位数、零逐tick任务派发，现有decoder/反馈/恢复合同持续保留。

- 2026-12-10：M1–M4工程完成。31项正式定向用例、两种连续节奏、generic iOS build-for-testing、真实GPU像素/lease/SR固色及会话/词条/diff检查通过。固定容量成本窗口、实际刷新准入、明确等待档、两角色私有SR、单command buffer光流、跨格式drawable交接与统一窗口治理已接入。真机指标待验，M5 planned；[工程证据](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/README.md)。
- 2026-12-10：Cloud30仅FG实测生成收益极低，复现相同物理displayEpoch的时钟失鲜重置预算与呈现漏记。失鲜改为暂停新生成准入，预算epoch与呈现生命周期分开，旧预算实际回调保真且隔离学习；显示秒窗使用真实displayedCount delta，补充固定标量诊断。34项定向冒烟与iOS build-for-testing通过，真机收益待新包同设置复测；[分析及修复](../reports/2026-12-10-ios-xbox-video-pipeline-trace-1796879370107-2.md)。M5继续planned。
- 2026-12-10：新日志确认基线保留与稳态上屏配平，原帧29.944FPS，生成8提交/8呈现，收益0.147FPS。成本1秒过期回到初值与quality3↔4循环、轻微未来物理时钟导致失鲜已完成诊断/生产类型机制复现。下一轮优先成本证据/有界探测、候选非GPU开销、回调接收新鲜度及准入原因拆项；具体修复尚待实施，真机整体验收继续pending。[新日志分析](../reports/2026-12-10-ios-xbox-video-pipeline-trace-1796882156630-2.md)。

### 2026-12-10 成本与探测修复合同（用户已确认实施）

- DisplayLink物理timestamp继续作为相位事实，CPU回调接收时间承担250ms新鲜度；固定小快照、短锁、零逐tick任务派发。
- 已确认候选成本按冷/复用金字塔样本分桶，失鲜保留数值与来源；正常准入使用新鲜实测成本，主动探测单独标记。探测最多3对/125ms，完整窗口后至少2s冷却；热/内存、GPU吞吐、原帧固定期限与实际年龄上限继续约束。
- source-only省略的工作保持无恢复信用；质量恢复采用真实候选完成与期限/预算证据。探测结果合格且复用成本连续确认后才能重新进入正常生成；实际呈现提交继续校验实测预算，原帧期限和profile额度保持原值。
- CPU优化沿唯一处理器：一个串行compute encoder覆盖金字塔/光流/warp，明确资源依赖；缓存最多一张解码源的CVMetalTexture导入，连续对复用前帧映射；三槽输出lease改为固定占用位。GPU算法/像素与lease终结通过最小真实GPU对照。
- 候选成本携带budgetEpoch/workHeight/sourceID票据；编码、GPU排队、完成回派分开观测，固定快照拆分预算/时钟/吞吐/governor/thermal拒绝原因。必要观测按一次候选完成批量锁更新。
- 本轮保持现有视频链路、Xbox反馈与SDK音频路径，M5继续方案阶段。完成定向生产类型冒烟、generic iOS编译及GPU像素/资源最小对照后收口。

2026-12-10实施完成：41项正式定向冒烟与两种连续调度通过，generic iOS编译25.584秒/succeeded/errorCount=0，BGRA静态/运动与NV12运动输出逐像素一致，切场与三槽lease通过；最低档持续压力保留降档时间，复用超时成本采样完整，候选呈现保持热/内存门禁。Mac局部候选完成中位1.417→0.841ms，实际Cloud30生成收益待真机复测；[实施报告](../reports/2026-12-10-ios-video-cost-probe-refinement.md)。

### 2026-12-10 整链路复审修正合同

用户要求整体复查。新增失败用例复现：时钟失效保留原帧等待、冷候选误用暖成本、SR确认成本过期回退、呈现先到时漏学共同相位、恢复信用跨失败/冷却窗口累积。修正沿现有链路执行，正常退出立即释放原帧等待，成本按下一帧真实复用条件选择，超时成功SR任务仍计费，GPU/呈现回调任意顺序完整学习，恢复证据限制在同一成功短窗。

有共同相位补偿时，快速原帧进入插值节奏需要一次有界重锚。该准备阶段独立记录，最多每2秒一次，受既定原帧期限、profile额度和热/内存准入约束，保持零候选/健康信用；后续配对失败、忙、无输出或超期立即回到原帧。验证覆盖生产Interpolator与Scheduler组合，以及退出后的连续重新准入。

复审修复完成：新增5组在修改前产生9个失败断言，修复后50项通过；生产组件组合第二次配对失败的原帧等待36.892→0ms，重锚保持独立有界状态。SR超时成本、内存冷却、格式代际与GPU物理完成时间来源完成收尾；全量和最终增量iOS编译succeeded/errorCount=0。完整真机稳定性继续Validation Pending，[复审报告](../reports/2026-12-10-ios-video-pipeline-whole-chain-review.md)。
