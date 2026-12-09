# PC 渲染性能深度审计

日期：2026-12-09；分支 `release/test`，提交 `005cbfb2`，包含上一轮尚待实机验收的画质优化。沿 `deep-brainstorm` 与 `decision-trace` 单窗口分析，本轮交付源码审计、实际计划/调度模型与候选任务。

## 1. 问题与目标

**短期优先减少私有整帧渲染，再优化 shader 与提交节奏；长期沿既有原生规划取得纹理和显示调度控制。** 当前源码足以确定工作量和设计边界，Z2E 上各阶段的实际成本需要设备证据。

用户当前为局域网主机串流 1440p，开启清晰锐化与去色带，网络很好；转动时较糊，停止后更清晰，昨天的 Windows 混帧修复已有实测支持。用户已明确要求覆盖解码、中间处理、上屏整条链路，完整保留功能。当前源 FPS、屏幕分辨率/刷新率、WebView2/GPU/驱动与新日志待补。

功能边界为完整保留源分辨率/帧率、锐化、去色带、真实放大时的超分、风格、截图、反馈与恢复能力。优化从重复工作、数据往返、资源准备与排队中取得收益；同源档、同效果和画质验收共同决定方案准入。

性能目标同时关注同步 CPU 成本、GPU 执行、帧年龄、实际呈现间隔、P95/P99 与持续功耗。掌机 APU 的 CPU/GPU 共用电源与内存资源，一段冷机平均帧率只能提供局部资格。单帧质量、动态清晰度和稳定供给分别评价。

## 2. 当前约束与决策链

| 决策 | 当前有效结论 | 依据 |
| --- | --- | --- |
| 11/10 共用逐帧 WebGL | 零效果跳过增强计算；默认仍有帧导入与 Canvas 呈现。SR 为可选 EASU，最终一次 USM/CAS | [统一引擎](../reports/2026-11-10-default-passthrough-render-engine.md) |
| 11/26 执行域隔离 | 能力探测后选择 Worker Reader 或 Window Reader，复用同一个 Render Worker 和所有权核心 | [执行域报告](../reports/2026-11-26-pc-streaming-execution-domains.md) |
| 11/26 导入回退 | 当前新帧使用 `texImage2D(VideoFrame)`；同帧重绘复用上传纹理 | [历史导入对照](../../dev-docs/validation/2026-11-26-pc-upload-historical-comparison/README.md) |
| 当前视频低缓冲与协商 | 新video receiver已请求 `jitterBufferTarget=0`；H.264 SDP patch按当前档位约束尺寸、maxFrameRate=60 | [Transport](../../src/player/infra/webrtc/WebRtcTransport.ts:75)、[Session](../../src/player/app/session/SessionService.ts:233) |
| 12/07 期限与诊断 | latest-first、微突发保护、过期帧治理已存在；诊断有界，GPU 查询异步低频 | [帧期限](../reports/2026-12-07-browser-frame-deadlines.md)、[诊断成本](../reports/2026-12-07-livetime-feedback-main-cost.md) |
| 12/08 Windows 图像完整性 | 继续请求 `desynchronized=false`；用户实测支持正常合成交接 | [混帧调查](../reports/2026-12-08-pc-flicker-root-investigation.md) |
| 12/09 画质增强 | 去色带方向保护、锐化结构门限、RGBA16F 中间量已经实施，设备性能待验 | [画质报告](../reports/2026-12-09-pc-picture-quality-optimization.md) |
| 原生长期路线 | 复用已落定的 libwebrtc、D3D11/DXGI、Metal 规划及现有 Browser/Native 发行边界 | [原生规划](../rfcs/2026-12-08-pc-native-streaming-top-level-plan.md) |

Tauri + Vue 3 + TypeScript + Rust、单一帧/配置所有者、反馈与恢复合同继续有效。原画/增强、源尺寸下限和最终缩放策略变化需要明确计划合同；复杂候选由后续 `task-run` 进入 RFC。当前主线构建暂停与手动实机验收约定继续沿用。

当前 Browser 像素路径：

```mermaid
flowchart LR
  D[WebRTC / 硬解帧] --> R[Reader / latest 槽]
  R --> W[VideoFrame 转移 / Render Worker]
  W --> I[texImage2D / 浏览器 GPU 导入]
  I --> E[按需 EASU 或源尺寸锐化]
  E --> F[最终增强 / Canvas]
  F --> C[Viz / DirectComposition / 显示]
```

`VideoFrame` transfer 转移帧引用，应用层没有逐帧 CPU 像素数组。浏览器 GPU 导入还可能涉及 NV12→RGB、SharedImage 复制和设备同步，其实际次数与耗时需要 trace。图中的 CPU 提交、GPU 完成、合成与屏幕呈现分别计量。

## 3. 优化选择与成本

### A. 保留增强效果，削减现有 Browser 工作量

#### A1. 按源网格和真实显示需求编译渲染尺寸

[计划编译](../../src/streaming/runtime/browser-render-policy.ts:182)在 SR 关闭时仍采用 `max(source, viewport)`。[执行器](../../src/player/infra/render/webgl-frame-processor.ts:958)在输出大于源、锐化启用时，为保持锐化核的源像素对齐，执行源尺寸锐化 FBO，再执行输出尺寸呈现。

推荐候选为：**SR 关闭时，增强在源尺寸的一次 pass 完成，Canvas 合成负责最后的放大。** 原图网格保留，私有放大 pass 与锐化中间目标一起省去。去色带/抖动从最终大网格迁到源网格、合成滤波与截图 backing 尺寸变化需要验收。最终合成仍有工作量。

本轮模型执行当前真实计划函数，清晰 USM + 去色带、SR 关闭：

| 源 → 显示需求 | 当前私有输出 | 当前 pass | 源网格候选减少的私有 raster 写入 |
| --- | --- | --- | --- |
| 2560×1440 → 1920×1080 | 2560×1440 | 1 | 0；当前已在源尺寸处理 |
| 2560×1440 → 2994×1684 | 2994×1684 | 2 | 57.76%，8,728,296 → 3,686,400 像素/帧 |
| 2560×1440 → 3840×2160 | 3840×2160 | 2 | 69.23%，11,980,800 → 3,686,400 像素/帧 |

这些百分比描述应用 shader 的整帧输出工作量。纹理导入、硬解、最终合成、缓存与实际 GPU 时间各有独立范围。Z2E 配 1080p 屏幕时，这项候选在当前场景的收益为 0；实际屏幕尺寸决定它的适用性。

**1440p 源显示到 1080p 还有第二项独立候选：以显示尺寸输出并设计正确的缩小滤波。** 最终私有输出像素可从 3,686,400 降至 2,073,600，下降 43.75%；1440p 帧的导入成本仍保留。当前执行器和计划均强制源尺寸下限，直接缩小会改变锐化核、邻域边界、细字/斜线及量化结果。应在执行计划中显式定义过滤质量，先落合同，再检验动态纹理与 HUD。

#### A2. 中间精度按需求选择

[颜色目标](../../src/player/infra/render/webgl-color-target.ts)目前在能力和 FBO 准入成功时统一采用 RGBA16F。它保留亚码值细节；[上一轮软件 GPU 对照](../reports/2026-12-09-pc-picture-quality-optimization.md)显示 EASU 中间误差约降低 12.2 倍。存储精度和 shader ALU 精度分别设置，当前 shader 仍为 `highp`。

| 1440p 中间目标 | RGBA8 | RGBA16F |
| --- | --- | --- |
| 每像素存储 | 4 B | 8 B |
| 单张纹理容量 | 14.0625 MiB | 28.125 MiB |
| 60FPS，一遍完整写入 + 一遍完整读取逻辑量 | 1.769 GB/s | 3.539 GB/s |

上表是逻辑字节量。硬件缓存、压缩、过滤采样、重复读取与驱动布局会影响真实显存流量。单 pass、SR 关闭且输出等于源时，当前已省去这张中间目标；1440p →1080p 的当前配置因此也拥有这个边界。

推荐通过减少中间目标和遍数释放带宽，真实多 pass 保留已验证的 FP16 质量路径。按组合选择 RGBA8 需要以暗部渐变、结构门限与重建质量达门证明等效性；能力回退继续保留。精度选型、实际分配精度与尺寸应进入低频事实。效果开启、源/目标尺寸或 context 变化才重新决策，稳态避免格式抖动和重新分配。

#### A3. 编译功能完整、成本更低的执行计划

[Browser 计划](../../src/streaming/runtime/browser-render-policy.ts:156)固定 `processingMode='quality'`。执行器的 `performance` 仅参与预设和强度映射，fragment shader 共用同一套 USM/CAS/去色带公式。降低非零锐度主要改变增益，采样数量保持同档预算；关闭锐化才省去邻域读取。

| 1:1 最终 pass | 源码纹理指令/像素 | 当前主要计算 |
| --- | --- | --- |
| 原画 | 1 | 中心采样 |
| USM | 5 | 中心 + 四次半像素双线性采样、结构门限与过冲保护 |
| 去色带 | 5 | 中心 + ±2 像素四点、方向保护、固定抖动 |
| USM + 去色带 | 9 | 共享中心，两个邻域各四点 |
| CAS + 去色带 | 9 | CAS 自适应增益包含 sqrt/除法，另有去色带 |

USM 的半像素双线性采样和去色带的 ±2 像素邻域各有空间语义，合并邻域需要重新证明质量。当前保持这9次指令的功能基线，优化编译器活跃变量、地址、分支和整帧遍数。

优先尝试有限的常用 shader variants：原画、USM、USM+去色带、CAS、CAS+去色带，配合现有缩放呈现 program；按 configuration/context 缓存，常用路径在首帧前预备。1:1 分支、关闭效果和中性色彩的编译期裁剪有机会减少寄存器活跃范围及地址/分支成本。uniform 分支本来具有整批一致性，驱动也可能优化，因此 variant 收益由 ANGLE/目标 GPU 验证。

清晰锐化继续采用用户当前USM路径，CAS作为完整能力保留；结构判断、噪声、色度和过冲保护保持质量基线。去色带保留平滑、方向保护与固定抖动。中性色彩可编译期裁剪，非中性风格可预计算等价颜色变换系数。新增结构门限ALU用编译后指令与同画质对照决定进一步化简范围。统一引擎根据用户已选择的效果编译计划，性能优化直接作用于每种组合。

#### A4. 超分的真实优化空间

[EASU](../../src/player/infra/render/fsr1-reconstruction-pass.ts:250)只在真实目标大于源时重建，随后执行共享最终增强。现有 12 个有效空间 tap 和兼容 RGB 合并读取已完成；常见真实放大是 2 pass，最终增强不再重复锐化。

兼容 gather 源码展开为 16 次 `texelFetch`，首末两组各有两个未使用元素。可评估专用 12 点兼容读取、共享尺寸/整数地址与边界处理。编译器可能已经裁剪未使用读取，实际变化需要编译证据。若 16 次读取都实际保留，则重建读取的源码上限下降 25%；与最终 9 次读取合计为 25→21，下降 16%。这些是指令计数范围。

保留 EASU + 最终增强两 pass 有明确的邻域与精度语义。把两者直接融合时，最终锐化所需的邻近重建像素可能要求重复 EASU，或改变滤波。优先评估真实目标尺寸、精度和读取裁剪。`mediump` 与 RGBA16F 存储各有含义，桌面 ANGLE 是否生成原生半精度运算需实际编译结果。

### B. 对 GPU 容量与显示机会进行准入

[Reader](../../src/player/infra/render/decoded-video-frame-worker-source.ts:76)为 processor buffer=1、pending latest + 单个在途 token；[Render 帧源](../../src/player/infra/render/render-worker-frame-source.ts:91)在 CPU 提交/丢弃后 ACK。应用帧峰值合同为 3，端口队列为 1。ACK 表达 CPU 消费完成；浏览器 GPU 在途命令和合成缓冲拥有独立范围。

[FramePacer](../../src/player/infra/render/frame-pacer.ts)的 target≥60 分支优先接纳新候选，间隔≥预算的四分之一即恢复额度。本轮实际函数的一秒均匀候选模型中，target60 对 60/90/120/144/165FPS 分别准入 60/90/120/144/165 帧。这证明该分支的 latest-first 语义，当前 Z2E 实际候选率与可独立显示帧数仍需设备事实。

当前H.264 SDP patch声明maxFrameRate=60，高候选率模型提供调度语义的压力范围；当前会话的独立源帧率按实际协商和接收统计确认。

GPU/合成受压时，可增加容量与显示机会准入：保留最新帧、合并被覆盖候选，按实际源帧率、显示机会和可用提交预算安排绘制；丢弃也及时 ACK。独立源帧的持续呈现率与帧龄共同达门。等待下一次显示机会会增加 0～一个周期的帧龄，应让准入释放的排队时间和新增等待一起验收。目标为可显示的新鲜帧与均匀间隔。

GPU 完成反馈的低成本可用性属于 Browser 的限制。当前 [timer](../../src/player/infra/render/gpu-frame-timer.ts)1Hz、单 query，[fence](../../src/player/infra/render/gpu-completion-probe.ts)1Hz、单 fence、timeout=0。这些观察适合判断压力趋势，容量策略还需要明确单帧准入事实。保持 CPU ACK 语义，避免把资源所有权交接与 GPU 等待绑在一起；每帧新增 fence/flush 的成本单独准入。

### C. 解码、导入、执行域和诊断

#### C1. 硬解与解码驻留

当前Browser的解码器由WebView内的WebRTC管理。应用可控制既有协商、receiver提示、decode后帧交接和效果计划，具体硬解device、解码表面池、GPU命令与内部播放调度由浏览器负责。将解码后渲染移到Worker仍保留这些边界。

视频receiver已经[请求额外缓冲目标0](../../src/player/infra/webrtc/WebRtcTransport.ts:75)，并[记录请求/应用状态](../../src/player/infra/webrtc/WebRtcTransport.ts:245)。浏览器的实际自适应最小缓冲、重排/恢复与音画调度仍由真实统计确认。当前优先验证提示是否生效以及实际驻留，沿标准接口和现有恢复闭环继续优化。

[StatsService](../../src/player/app/stats/StatsService.ts:586)已采集 `totalDecodeTime`、`totalProcessingDelay`、jitter buffer累计量、frames与decoder信息；[Browser投影](../../src/player/app/stats/browser-stats.ts:199)已有同窗平均decode时长。建议在同一receiver/SSRC、代次和窗口内核对：

| 事实 | 用途与限制 |
| --- | --- |
| decoderImplementation、powerEfficientDecoder、实际帧格式与GPU Video Decode占用 | 核验实际硬解路径；字段能力有限时记录unknown，设备引擎事实补证 |
| ΔtotalDecodeTime / ΔframesDecoded | 同窗平均解码执行成本；尖峰和内部等待另取trace |
| ΔjitterBufferDelay / ΔjitterBufferEmittedCount，配对target/minimum | 区分已请求目标、浏览器实际缓冲与网络/恢复需要 |
| processingDelay、read wait、交付年龄与decode/read帧delta | 定位解码前后驻留；不同stats累计范围具有重叠，精确分段使用浏览器trace |

硬解能力核验包括当前H.264 profile/level、真实1440p输入、WebView版本、adapter与CPU负载；保留现有codec选择与质量能力。参考链解码完整性保持，latest-only和过期候选治理集中在decode后。使用单一现有解码器，CPU读回限于诊断/截图；串流稳态以GPU帧引用交接。

解码优化的第一门为实际硬解、缓冲提示和驻留已经量化；后续按证据治理宿主版本/能力与同设备交接。浏览器对内部decoder表面与调度的控制范围有限，既有Native规划提供进一步控制入口。

#### C2. 纹理导入与执行域

**纹理导入保留 `texImage2D(VideoFrame)` 基线。** 历史 macOS 样本曾出现子上传均值 8.34ms，恢复完整导入后的独立样本约 0.439ms，较早样本约 0.30～0.34ms。构建与系统条件不同，Windows 单变量因果待实测。预分配/子上传的一般经验需服从真实 VideoFrame 快路径；CPU `copyTo` 更适合有界像素诊断。

桌面多 GPU 还应核对 decode 与 WebGL 所用 adapter/device。当前 `powerPreference='high-performance'` 是浏览器请求；跨 adapter 复制与同步可能增加成本。Z2E 的具体设备路径由实际 WebView/驱动事实确认。必要时沿已有入口做同设备与高性能请求的有界实验。

Windows 历史会话全部为 `window-read-worker-render`，渲染已在 Worker，读取依然受 Window 调度影响。Worker Reader 的真实 track transfer/processor 能力已有探测；宿主支持时沿既有 `worker-direct` 路径隔离读取，宿主能力有限时控制 Window 上的长任务、串流菜单与诊断工作。直接增加 Worker 数量的收益受这些边界约束。

现有优化包括按需 FBO、尺寸缓存、uniform 缓存、同帧上传复用、全屏三角形、异步截图、数字热路径、固定统计窗口、聚合排序缓存与低频 GL 错误查询。稳态 GL 状态缓存、少量每帧对象分配与配置版本判断可作为局部清理，截图/SR/context 变化要使状态缓存失效。

[Main host](../../src/player/infra/render/render-worker-host.ts:183)每 100ms 完整 `JSON.stringify(message).length*2` 计内部字节，Render 每 100ms 快照、1Hz 详细聚合。可降低内部字节计量频率或复用稳定结构估算，保留核心计数、异常事实和代次。历史设备 collect约1.6～2.0ms/s；Node 源码模型的 Main/trace 同步段约0.138ms/s，复制代理另约0.103ms/s。完整 Windows IPC/派发/GC 拥有独立测量范围，诊断迁移排在整帧削减之后。

Canvas 后仍有原 `<video>` 的播放/rVFC 消费者和 Reader track clone，浏览器可能共享解码器；视频层的遮挡裁剪由 compositor 证据确认。rVFC 当前承担视频处理反馈、计时和健康事实，调整其可见性/生命周期需要保存这些语义。

### D. 原画诊断基准与长期控制空间

原画状态下，当前默认 WebGL 仍有导入、绘制和 Canvas 合成。[NativeVideoRenderer](../../src/player/infra/render/Renderers.ts:22)实际为浏览器 `<video>` 呈现器，复用现有 WebRTC/MediaStream。原画直接 video 是现成的低应用成本诊断基准，实际浏览器合成成本与硬件覆盖资格需要同机对照。它用于分离Browser解码/基础播放与应用增强链的差值；本轮交付目标为完整增强功能的性能提升。

保留增强效果时，长期控制空间来自既有原生规划：Windows 使用解码 NV12 texture planes → D3D11 shader → DXGI/DirectComposition，并统一 decoder/render device、租约与显示准入。decoder texture 的 bind/view 能力、共享句柄和同步可能要求 GPU copy，M0/M1 应记录实际 copy count/bytes 与阶段耗时。先完成原画基础纵向闭环，再移植一次锐化/去色带和按需超分；高级帧生成按独立预算推进。

上屏阶段重点治理submit→GPU完成→compositor→present驻留、实际刷新/VRR资格、窗口缩放与覆盖层成本。Browser保持正常合成交接，Worker提交时钟与实际显示机会配对；Native沿既有flip-model/DirectComposition方案核验缓冲数量、frame-latency控制与present完成事实。同步模式由设备支持/请求/观测状态共同决定，图像完整性、独立帧率和长尾同时达门。

## 4. 推荐方向与验证预算

| 优先级 | 推荐工作 | 适用范围 / 主要收益 |
| --- | --- | --- |
| P0 | 完整链路事实 + 源/显示尺寸合同；SR关闭时源网格单 pass；显示尺寸缩小单独定义过滤 | 先量化硬解/缓冲/驻留；大视口削减整帧工作，1080p掌机评估1440p缩小候选 |
| P1 | 中间目标/精度预算 + 常用 shader variants；EASU有效读取复核 | 保留画质收益，减少中间往返；每种效果组合优化无关计算 |
| P2 | 功能完整的执行计划与显示/GPU容量准入 | 独立源帧率与帧龄共同达门，削减过期/被覆盖提交 |
| P3 | 稳态状态/诊断计量精简；Reader与导入实机准入 | 降低 CPU 扰动与切换首帧成本，保持已验证导入入口 |
| 长期 | 既有 Native M0/M1→M4 | 取得原生纹理导入、同步与实际显示调度控制 |

初始工程预算可按 1440p60 设为：稳态同步导入/提交 CPU 约≤1ms/帧、增强 GPU 约≤2～3ms/帧、read→submit P95≤3ms/P99≤5ms，并检查呈现周期漏过与功耗。它们是候选目标，目标设备首次对照后修订；120FPS 的周期减半，预算相应收紧。各分段的计量边界不同，CPU/GPU/呈现分别分析。

一次 3～5 分钟同会话对照即可为第一批优化提供方向证据：固定游戏、1440p源档位、源FPS、电源/刷新模式，预热后记录当前完整增强和候选完整增强各一个稳态窗口；原画video短窗口提供解码/基础呈现基准。同一转动动作观察弱纹理、暗部、HUD。真实放大才增加一段 SR，显示尺寸缩小方案才增加细字/斜线。记录 WebView/GPU/driver、decoder/receiver缓冲、实际 source/output/viewport、pass 与精度、CPU分段、GPU趋势、帧龄/呈现间隔和功耗。

沿现有低频 GPU 查询比较趋势；一次 ETW/PresentMon 连续旁证补呈现分布。短窗口的1Hz GPU样本用于阶段趋势，GPU P99需要具备足够样本和成本准入的专项观察。GPU完成代理、API呈现与物理scanout分别标注；体感/画质通过同场景配对。持续性能最终沿用户手动长测约定确认。

| 六段健康范围 | 本轮资格 / 后续对照要求 |
| --- | --- |
| 网络健康 | 用户确认局域网很好；同窗 RTT/jitter/loss/实际码率待新日志，保持源与网络条件一致 |
| 恢复链健康 | 新恢复事件待证；Browser对Native ReferenceChain等能力按原unsupported/unknown口径记录 |
| Media supply | 用户确认1440p；实际receive/decode/read FPS、读取空洞与候选率待证 |
| Steady supply | 模型确认准入语义；真实独立新帧提交、呈现间隔与稳定窗口待证 |
| Submit/present长尾 | 正常合成交接保留；CPU/GPU分段、完成排队、合成与实际上屏待设备证据 |
| 帧供给delta | 应用帧/端口有界；同窗decode→read→submit→present差分按主动覆盖、丢弃、后台和迟到解释 |

## 5. 待确认项

实际源 FPS、Z2E 屏幕像素/刷新率、DPR与电源预算、SR实际重建状态，以及decoder/adapter和receiver实际驻留。Windows 的解码、导入、GPU执行与合成长尾占比决定后续实施的实际顺序；当前源码模型提供结构性候选。用户要求完整保留功能已作为固定边界。

前轮强制源尺寸下限继续作为质量基线，显示尺寸缩小路径需要新合同；FP16继续作为质量精度路径，中间往返削减与等效化简优先；常用帧率latest-first继续作为低延迟基线，容量准入由实际显示与排队收益证明。历史子上传回退和单窗口诊断成本证据仍有效。

## 6. 候选后续任务

| 任务 | 类型 | 验收边界 |
| --- | --- | --- |
| 解码/receiver/导入/呈现同窗分段与硬解准入 | simple观测，宿主/协商策略变化complex | 实际硬解、buffer提示/实际驻留、decoder/read/submit差分与阶段成本；完整源档与恢复合同 |
| SR关闭的源网格单pass与最终合成合同 | complex | 实际计划/pass下降，原图信息量、抖动/缩放与截图尺寸明确，像素与同机性能对照 |
| 显示尺寸缩小执行计划 | complex | 明确源下限例外与过滤/锐化网格；1440→1080细字、斜线、纹理/运动验收 |
| 中间目标/精度预算与实际精度事实 | simple或complex，按是否改变处理合同划分 | 减少中间往返，RGBA8/16F能力和资源归属、同画质及GPU成本达门 |
| 常用shader variants与EASU12点兼容读取 | simple，保持算法与配置合同 | 常用实际像素、边界/尺寸与生命周期冒烟；编译后成本、目标GPU收益 |
| 功能完整执行计划与GPU/显示准入 | complex | latest/ACK/期限合同、排队与新增等待、独立源帧率、反馈/均匀性及功耗 |
| Main元数据计量及稳态状态精简 | simple | 一次定向计量/资源冒烟，异常事实与代次保留，完整成本门 |
| 原画video诊断基准 | simple | 同局媒体复用、切换/反馈/截图合同，明确解码/基础呈现与增强差值 |
| Native原画与空间效果 | complex，沿既有M0–M4 | 固定SDK/adapter、真实texture/copy与显示事实、Browser同机比较 |

本轮业务源码变更 0；计划/调度模型、解码合同、来源指纹、文档冒烟与工作区差分记录见[证据目录](../../dev-docs/validation/2026-12-09-pc-render-performance-audit/README.md)。本轮临时文件创建 0，既有画质与iOS产物继续保留。优先将全链路分段、尺寸合同和功能完整的执行计划转入下一轮具体开发任务。
