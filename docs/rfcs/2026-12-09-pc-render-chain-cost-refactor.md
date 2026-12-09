# PC 解码、处理与上屏成本改造 RFC

## Status

- Completion: 第一批（M0 + 精简 M1 + 同步 M2）及审查修正完成；第二批优先 M3 导入优化 + M4 排队治理，显示网格缩小沿后续专项
- Current State: validation_pending；第一批代码与自动验证闭合，第二批方案细化完成、工程 planned；候选默认启用资格由 Windows/Z2E 同机对照确定
- Owner: 主窗口直接执行，单窗口
- Last Updated: 2026-12-09
- Source: `release/test` / `005cbfb2`（包含前轮 12/09 PC 画质优化，设备成本基线待同轮定标）

## Background

用户要求优先处理三组成本：VideoFrame交接、GPU导入及Canvas合成的转换/复制/同步；锐化、去色带、超分、中间纹理与提交排队；实际硬解、receiver缓冲和解码后交付驻留。常用场景为局域网主机1440p请求、1080p屏幕，清晰锐化与去色带，完整保留功能。Windows混帧修复已有用户实测支持。

[性能审计](../isu/2026-12-09-pc-render-performance-audit.md)已经完成源码、计划与调度模型。当前1440p源、1080p屏幕、SR关闭时，应用按1440p执行一次增强绘制，随后合成缩小，私有FP16中间目标为0。首批优化以当前尺寸和效果合同为基线；显示网格缩小和Native纵向闭环沿各自后续计划处理。

当前有效基线：VideoFrame跨线程引用转移、单一Reader/Render所有权、latest/token有界、同帧上传复用、`texImage2D(VideoFrame)`、按需FBO与uniform缓存、EASU+一次最终锐化、异步截图、GPU低频查询、视频receiver的0ms额外缓冲请求，以及 `desynchronized=false`。

Chromium固定源码已经显示独立成本分支：decoder绑定/复制输出纹理；SharedImage直接拷入GL或经单平面RGB中间图像；跨device fence/keyed mutex同步；Canvas资源交给Viz及其返回同步。实际WebView2版本、adapter和驱动决定部署路径。[上游资源证据](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/chromium-resource-evidence.md:410)

## Goal

1. 降低同源档、同效果下的同步CPU成本、GPU执行与中间往返，压低read→submit和submit→GPU完成/实际present长尾。
2. 完整保留1440p输入、独立源帧率、USM/CAS、去色带平滑/方向保护/抖动、真实放大时EASU、风格、截图、反馈、恢复和局部兜底能力。
3. 每项成果明确代码变化、实际执行计划、资源/算法边界和设备证据；GPU复制次数按观测资格记录。

## Scope

本轮工程范围保持现有Browser WebRTC、共享WebGL核心与Reader/Render执行域；网络、反馈目标绑定、恢复判断和系统资源继续沿原所有者。

| 责任 | 代码落点 |
| --- | --- |
| 解码/receiver与同窗事实 | [WebRtcTransport](../../src/player/infra/webrtc/WebRtcTransport.ts)、[StatsService](../../src/player/app/stats/StatsService.ts)、[browser-stats](../../src/player/app/stats/browser-stats.ts) |
| 执行计划、program与GL状态 | [WebGLFrameProcessor](../../src/player/infra/render/webgl-frame-processor.ts)；拟新增 `render-execution-plan.ts`、`webgl-program-cache.ts` |
| EASU与中间目标 | [Fsr1ReconstructionPass](../../src/player/infra/render/fsr1-reconstruction-pass.ts)、[颜色目标](../../src/player/infra/render/webgl-color-target.ts) |
| 帧交接与元数据成本 | [Render帧源](../../src/player/infra/render/render-worker-frame-source.ts)、[Reader核心](../../src/player/infra/render/decoded-video-frame-worker-source.ts)、[host](../../src/player/infra/render/render-worker-host.ts)、[runtime](../../src/player/infra/render/render-worker-runtime.ts) |
| 调度与GPU阶段观察 | [FramePacer](../../src/player/infra/render/frame-pacer.ts)、[GPU timer](../../src/player/infra/render/gpu-frame-timer.ts)、[完成探针](../../src/player/infra/render/gpu-completion-probe.ts) |
| 事实投影与成本约束 | [render-observation](../../src/player/infra/render/render-observation.ts)、[media合同](../../src/player/domain/media.ts)、[playback-health](../../src/streaming/runtime/playback-health.ts)、[既有局部压力判断](../../src/streaming/runtime/browser-render-health.ts) |

持续边界：当前源/输出尺寸合同、用户选定效果与强度、FP16质量路径、正常合成交接、CPU ACK语义和参考链解码完整性。显示尺寸缩小、Native媒体、其他GPU后端及发行分别使用已存在或后续专项合同。主线开发构建继续按当前暂停要求管理。

## Plan

### M0：轻量化全链路事实与资源/阶段观测

已有 decode/buffer/上传/提交/帧交接/GPU 完成事实先统一窗口、身份与计量边界；新增观测聚焦缺失的**执行计划、实际中间目标资源与同窗解码/处理延迟**，避免引入高开销或统计失真字段。

| 范围 | 事实与实现 | 资格与边界 |
| --- | --- | --- |
| 硬解 | 复用 `decoderImplementation`、`powerEfficientDecoder`、实际帧格式与 source 尺寸；设备旁证补 GPU Video Decode 占用 | NV12 格式与硬解实现分别核验 |
| 缓冲/解码 | 复用 receiver 请求/应用状态、target/minimum/实际 buffer、decode 与 processing 同窗累计差分（`decodeDurationMs` / `processingDelayMs`） | 0ms 提示是额外缓冲请求；实际驻留以 stats/trace 确认 |
| CPU 交接 | 沿现有 read/transfer/ACK/submit 时钟和代次；热路径保持数字累计 | 跨域时钟附校准资格，累计 stats 保持原范围 |
| GPU 阶段 | 沿同一 `GpuFrameTimer` 单 query、异步、总频率至多 1Hz；默认保持 `full` 主样本（按需仅在单/多 pass 明确激活时切 `full`/`drawOnly`），样本显式标注 `stage` 与 `scope` | **禁止 4 阶段硬轮换（避免 0.25Hz 稀释与跨帧不可加）**；`texImage2D` 延迟冲刷及跨 device copy 由 Windows GPU trace 补证 |
| 执行计划与资源 | config/source/output/context 变化时编译缓存 `FrameExecutionPlan`，低频暴露 `programKey`、`passes`、实际中间目标 `precision`（`float16`/`unorm8`/`none`）、尺寸、`allocatedBytes`、缓存 program 数及上传策略 | 单 pass 报告中间目标为 `none` / `0B`，实际精度读取真实分配结果 |
| 复制 | 应用 CPU 像素复制和帧引用转移记录已知事实；decoder/import/compositor GPU copy 记录 `unknown` 或带来源测量值 | WebGL 上传计数和内部 GPU 复制次数分别计量 |
| 上屏 | 复用 GPU 完成代理；一次 Windows ETW/PresentMon 旁证补 submit/compositor/present | CPU 提交、GPU 完成、API present、物理 scanout 分别标注 |

稳态全部观测沿现有 100ms 快照 / 1Hz 聚合与有界窗口；新增执行计划与中间目标字段保持紧凑，严格守住生产健康行 4096B、细项 2048B 预算及 GPU 探针单 fence / 1Hz / `timeout=0` 约束。

### M1：稳定执行计划与低风险热路径精简

1. 新增 `render-execution-plan.ts`：根据配置、真实 source/output 尺寸与 SR 状态，编译缓存 `FrameExecutionPlan`（含 `programKey`、pass 数、`usesReconstruction`、`usesSharpenTarget`、1:1 采样判定、色彩开关与等价颜色系数、上传策略），仅在输入变化或 context 重建时更新。
2. 稳态帧按 `FrameExecutionPlan` 执行上传 / 按需重建 / 最终绘制；**显式不引入全量 GL 状态缓存**（当前单 pass 仅约 5 次 GL 调用，省下的微秒级开销远小于 canvas resize、多纹理单元切换、EASU/FBO 创建与 PBO 异步读回穿插引发的状态失步风险）。
3. 定向消除 `RenderWorkerFrameSource` 稳态单订阅者场景下每帧 `[...this.pending.entries()]` 的 Map 展开与临时数组分配；保留单 slot 快路径与多订阅者兜底，完整维持 `requestRender`/`cancel`、回调中重入、唯一在途帧、旧代拒收、`frame.close` 与同步 ACK 语义。
4. `RenderWorkerHost` 收端深层快照沿本地 V8 对照更快的 `JSON.stringify(message).length * 2` 计量；帧/ACK 与控制发端继续使用精确 `renderMetadataBytes`。字节账本保持单调精确，快路径准入遵循净收益门。[审查](../reports/2026-12-09-pc-render-chain-cost-review.md)

> 收益边界说明：当前 1440p→1080p、SR 关闭、USM+去色带已经是 1 pass、0 私有中间目标；M1 主要提供结构收敛与低风险 CPU 热路径减负，不预期在该场景下带来大幅 GPU 耗时下降，真正大头收益由设备定标后的显示网格缩小或 M3/M4 决定。[既有诊断成本门](../reports/2026-12-07-livetime-feedback-main-cost.md)

### M2：精简同步 Shader 专用化、有界 Program 缓存与资源计量

**同步 Shader 专用化。** 新增 `webgl-program-cache.ts`，按当前有效组合生成专用 fragment shader（裁剪未启用的 USM/CAS 分支、去色带开关、非 1:1 采样分支与中性色彩路径；`presentProgram` 同步按去色带与色彩开关专用化）。保留全部锐化结构门限、噪声/色度/过冲保护与完整去色带/固定抖动公式。

**非中性色彩数学等价预计算。** 原公式（`mix(luma, color, sat) -> contrast*(c-0.5)+0.5 -> brightness*c`）无中间 clamp，严格等价于单次仿射变换 `color = colorMatrix * color + colorOffset`（`mat3 + vec3`，像素误差 ≤1 LSB），在计划编译阶段预计算；保留统一标量路径回退以兼容受限 mock/上下文。

**同步 Program 生命周期（无控制面裂变）。** 每个 WebGL context 使用 LRU 缓存至多 6 个已编译 program（满容淘汰并 `deleteProgram`，context lost / destroy 全量释放并计入 `gpuObjects`）。**当前生效配置一律同步编译并立即可用**，不引入 `KHR_parallel_shader_compile` 驱动的 `requested/committed` 双配置状态机，避免破坏 `RenderWorkerHost` 的 `configurationInFlight`/`configured` ACK 合同、`probe()` 同步首帧像素验证及编译失败/抢占取消归属。

**EASU 兼容路径 12 点有效读取。** 保留桌面 WebGL2 默认原生 `textureGather` 主路径不变；仅将回退兼容路径 `EASU_FRAGMENT_COMPAT` 从 16 次 `texelFetch` 精简为 12 个有效 texel 读取（共享 `textureSize`、整数坐标与边界钳制），保持通道顺序、常数权重与像素输出完全一致。

**中间目标与真实精度计量。** 单 pass 继续保持 0 中间目标；真实 SR 与缩放锐化继续使用已验证的 `RGBA16F` 能力/FBO 准入与 `RGBA8` 回退。稳态复用，效果关闭或源尺寸达到输出尺寸后立即释放闲置纹理/FBO；尺寸变化跳过 EASU 时保留已编译程序，源尺寸回落后直接复用。在 `Fsr1ReconstructionPass` 与 `WebGLFrameProcessor` 暴露实际 `precision`、`width`、`height` 与 `allocatedBytes`。

### M3：GPU 导入和同步按设备证据优化（证据准入）

默认沿历史实机已验证的 `texImage2D(VideoFrame)`，保留帧身份复用、context/尺寸失效、首导入故障事实与安全资源归还。`VideoFrame.close` 和应用 ACK 分别按句柄及 CPU 处理进度执行，浏览器自身释放同步继续负责解码表面复用。

设备调查将导入成本分为：decoder 绑定/复制输出、NV12→RGB 及可能的 RGB 中间图像、GL 目标复制、同/跨 adapter 等待、Canvas 输出同步。实际分支通过部署版本/媒体日志或 GPU trace 确认，应用公开 API 能力范围写入结果。

第二批先实现可回退的单变量候选与像素合同，目标设备证据决定候选的默认启用资格：

- 解码与 WebGL 跨 adapter 成为主要成本时，沿现有 context 生成/首帧交接测试 `powerPreference`；记录实际 adapter 和导入成本。
- 图像翻转/导入选项影响快路径时，测试 `UNPACK_FLIP_Y_WEBGL=false` 与等价源 UV 映射；**强制坐标约定**：所有中间 FBO（EASU / 源尺寸 sharpen）统一保持标准 WebGL bottom-up 坐标系，仅在直接采样 `videoTexture` 的入口处（含单 pass、EASU 采样与 `presentProgram.sourceVideo`）统一翻转 Y，禁止多 pass 混用坐标系，覆盖全部效果与截图方向。
- 导入 API 或分配策略出现实际回退时，在同 VideoFrame 入口验证候选，保留历史完整导入基线和失败/回退原因。

每个候选在同 source/effect/output 下比较 CPU 导入、GPU 阶段、帧龄和图像完整性，达门后再选择。公开 WebGL 范围内无法改变的浏览器内部复制与表面池行为继续记录，进入既有 Native M0/M1 专项。[原生顶层规划](2026-12-08-pc-native-streaming-top-level-plan.md)

### M4：上屏容量准入与排队治理（证据准入）

保留 `desynchronized=false`、CPU 提交/丢弃后 ACK、latest-only 与原帧反馈。容量准入只作用于 decode 后的候选，恢复参考链与 transport 继续沿原路径。

1. **执行域与控制回路归属**：`FramePacer` 位于 Render Worker，而 `BrowserRenderHealth` 位于 Main 线程（消费 100ms/1Hz 聚合）。为避免跨线程滞后，实时准入信号优先在 Render Worker 本地基于新鲜的 `GpuCompletionProbe` / 帧交付压力事实闭环，不直接用 Main 侧滞后统计反向驱动 60Hz 热路径。
2. **滞回与防震荡**：1Hz 粗粒度 GPU 完成下界驱动 60Hz 准入时，必须定义明确的进入阈值、最小保持窗口与退出冷却窗口，防止限流与突发交替震荡。
3. **源节奏与 ACK 合同**：首轮采用**同步源节奏过滤**：收到帧后当场判定提交或释放过近/过期候选，当前执行时刻可取得的最新帧优先，维持立即 CPU ACK。准入节奏来自有资格的媒体时间差分，实际显示时序由呈现旁证独立核验。需要等待下一次显示机会的方案单列 ACK/持帧合同及新增等待预算。
4. 压力消退后按既有配置/代次复位准入，日志记录模式、原因、主动丢弃与同窗 delta。完整效果继续执行，独立源帧持续呈现率与长尾共同验收。

当前 H.264 SDP patch 声明 max60；120/144FPS 候选模型只用于证明准入语义和压力范围。M4 优先解决实际 GPU/合成排队，每帧 GPU fence/同步等待继续受成本门约束。零效果 video 只作同局基础呈现诊断对照。

### 第二批具体设计：M3 导入优化 + M4 排队治理

2026-12-09 用户明确两个方向优先。下一批先形成共享核心内的可验证候选，设备定标负责默认策略选择；当前 1440p 源尺寸、处理网格、全部增强效果与 `desynchronized=false` 作为固定对照条件。

#### A. 上传前统一准入

- 落点：现有 `BaseCanvasVideoProcessor.drawFrame` / `FramePacer` 与 `WebGLFrameProcessor`，按需要增加一个纯逻辑本地准入模块，Main/Worker 复用。
- 输入：唯一帧身份、当前媒体时间戳/时长、校准后的 read→candidate 年龄下界、本地同步上传/提交成本与 GPU 压力资格。复用既有 observer 的时钟、相对媒体年龄和预算，低频派发/完整 snapshot 继续归各自观测路径。
- 判定顺序：作用域与身份→既有新鲜度合同→本地压力/源节奏→`texImage2D`→完整效果→CPU ACK。被释放候选省去本帧导入、fragment 和合成提交。
- 正常模式沿现有 latest-first；压力模式收紧微突发额度，并按有资格的源周期回补提交额度。长停顿后的首个合格帧即时恢复画面；持续晚到的正常新供给沿既有媒体年龄合同保持推进。
- Reader 保持连续读、pending latest + 单帧端口在途。同步过滤即时 ACK，未来候选由 Reader 最新槽交付；当前决策以已经取得的帧为依据。

#### B. GPU 压力资格与有界模式控制

- 落点：`GpuCompletionProbe` / `GpuFrameTimer` 提供轻量数字事实，准入控制器在 Render 执行域内消费；Main `BrowserRenderHealth` 保持归因与建议用途。
- 现有 fence 在提交后独立任务插入。补充探针代次、插入时实际覆盖到的提交序号、提交→插入派发延迟、轮询计划/实际时刻和样本新鲜度，明确其 GL 命令范围。插入较晚时，样本归属插入时覆盖范围并标注派发误差。
- 1Hz、单 query/单 fence、零等待查询继续作为首轮观测成本上限。该反馈用于切换压力模式；GPU 命令队列深度保持估计资格。精确在途计数及更高频 fence 另行验证查询/flush 净成本。
- 建议初始滞回：连续 2 份新鲜、有界派发误差的样本，完成等待下界超过约 2 个有资格源周期时进入压力模式；最小保持约 1s；连续 3 份健康样本恢复。源周期未知时沿当前配置保守估算，GPU 样本过期/失效时沿正常准入。阈值由 Z2E 对照校准。
- 每帧数字累计/简单状态判断，模式与理由沿 100ms/1Hz 现有链路上报。暂停、context、reader/link 代次及实际源格式变化明确退役旧资格。现有硬故障/恢复路径保持独立。

#### C. 导入候选与坐标约定

- 保留 `texImage2D(VideoFrame)`、单 source texture、帧身份复用和 context/尺寸失效，作为 A/B 基线。
- 第一候选：`UNPACK_FLIP_Y_WEBGL=false`，在直接读取视频纹理时做等价采样映射。中间 FBO 始终 bottom-up；最终输出和截图维持原方向与色彩。
- 覆盖 main 的 USM 整数读取、CAS/去色带邻域、EASU 的 12 点兼容和 native gather，以及 present 的 `sourceVideo`（视频入口）与 `data`（FBO 入口）各自采样。native gather 四分量顺序随 Y 映射校正，边缘钳制和方向保护一起作像素对照。
- 第二候选：在实际跨 adapter 证据成立时，比较 context 创建时 `high-performance` / `default`；保存实际 adapter 来源资格，单会话稳定使用已选择策略。APU 同 adapter 场景按实测选择，浏览器 hint 与实际 GPU 选择分别记录。
- 每个导入候选使用内部可序列化配置和执行计划事实，按 context 创建/配置提交同步生效。失败走既有运行时回退与首帧像素探测；用户画质选项保持现有交互。
- CPU 同步导入、整帧 GPU 命令范围与呈现等待分别比较；CPU 调用返回较快的结果单独记录，整链净收益结合 GPU/呈现旁证。

#### D. 收益边界与验收

源码和固定上游证据支持 SharedImage 直接拷入 GL、RGB 中间图像及跨 device 同步的分支差异，实际路径由部署 WebView/ANGLE/驱动决定。当前 Browser 公开 API 对解码 NV12 plane、解码 device 与合成缓冲计数提供有限控制；这些事实保持可追溯的 unknown/来源资格，既有 Native 专项继续承担原生资源闭环。

工程顺序固定为：本地压力样本资格与上传前准入→无翻转导入候选及全效果坐标合同→Windows/Z2E 同机默认策略准入。两类候选分别对照：基线、仅导入、仅排队、两者组合，分清单项收益与交互成本。

最小逻辑/像素冒烟覆盖：均匀 30/60FPS、60FPS 抖动、恢复微突发、源时间戳未知/跳变、暂停/代次、GPU 样本失效、全部相关效果和截图方向。正常稳定供给提交覆盖参考 ≥98%；压力窗口实际新鲜源帧呈现率至少持平基线，帧龄与 submit/present 长尾改善。原始健康行 4096B 与观测成本门持续有效。

Z2E 保持同局游戏、1440p 源档、FPS、电源/刷新率、USM+去色带和输出网格。验收同步覆盖网络、恢复链、media supply、steady supply、submit/present 长尾及帧供给 delta；日志给出导入次数、准入/释放原因与 CPU/GPU 阶段，ETW/PresentMon 给出合成/呈现旁证。当前方案核对与源码保护证据见[第二批方案验证](../../dev-docs/validation/2026-12-09-pc-import-queue-plan/README.md)。

### 交付顺序与无收益止损门

| 批次 | 工作 | 依赖 | 交付门 |
| --- | --- | --- | --- |
| 第一批 | 轻量化 M0 + 精简 M1 + 同步 M2 | 当前源码与已验证画质合同 | 计划/资源事实、CPU 热路径、同步 shader 专用化与 LRU 缓存工程闭合；定向单测、像素等价、生产 4096B 预算、lint/typecheck 通过 |
| 第二批工程 | M3 导入候选 + M4 本地压力/同步准入 | 第一批及审查修正、当前源码与历史约束 | 上传前决策、探针样本资格、无翻转像素合同、ACK/生命周期及最小自动验证闭合 |
| 第二批设备准入 | Z2E/Windows 同机单变量与组合对照 + PresentMon/ETW | 第二批候选构建（同步定标前轮画质成本） | CPU/GPU/呈现净收益、帧龄/独立呈现率和六维健康达门；选择默认策略 |
| 后续专项 | 1440→1080 显示网格缩小、Native 纵向闭环 | 分别冻结过滤/截图或原生 SDK/纹理合同 | 沿专项 RFC 验收 |

**无收益回退门**：任何 M1/M2 微优化或 M3/M4 候选若在同机对照中无统计学可见净收益或引入抖动，直接回退，不在热路径保留无收益复杂度。

## Validation

- [x] 1440p→1080p、SR 关闭、USM+去色带仍为一次 1440p 绘制、0 私有中间目标；`FrameExecutionPlan` 如实报告 `passes=1`、`intermediateTarget.precision='none'`、`allocatedBytes=0`。
- [x] 计划与同步 LRU(≤6) program 缓存覆盖 config/source/output/context 变化、LRU 淘汰释放、回调重入、多订阅者与取消、首帧/切换/退出/故障恢复；CPU ACK 与 VideoFrame 归属闭合。
- [x] 数学/GLSL 等价与调度验证覆盖 USM/CAS、去色带、非中性色彩 `mat3+vec3`（误差 `<1e-5` 远低于 1 LSB）、缩放锐化（源尺寸 FBO + present）、EASU 原生/12-tap 兼容路径、RGBA8 回退与 program 切换（真实 GPU/Windows 画面像素对照并入实机轮）。
- [x] `GpuFrameTimer` 保持单 query、异步读取、总频率至多 1Hz，按需阶段采样带 `stage`/`scope` 标注。
- [x] 收端字节计量复用 `renderMetadataBytes` 保持精确单调；30 分钟生产日志预算（健康行 max 3882B ≤ 4096B、编码 P95 0.287ms ≤ 0.5ms、0 丢弃/0 超限）通过验收。
- [x] 工程完成后执行定向测试（58 文件 618 项）、`pnpm lint:fix` 和类型检查（`vue-tsc --noEmit`）全部通过；本轮无 Rust 源码变更。
- [ ] Windows/Z2E 统一一次 3～5 分钟同机对照（同步覆盖前轮 12/09 画质优化成本定标）：当前完整增强/候选完整增强、短原画 video 基准、真实 SR 与一次截图/配置切换。记录 WebView/driver/decoder/adapter、CPU/GPU 阶段、帧龄/间隔、功耗及六段健康。

**候选量化预算参考（1440p60，首次设备对照后校准）**：稳态同步导入/提交 CPU ≤1ms/帧、增强 GPU ≤2～3ms/帧、read→submit P95≤3ms / P99≤5ms；同步 CPU 与 GPU 工作下降、长尾改善且独立源帧率与画质保持，资源/观测成本受控。短窗口 1Hz GPU 样本只提供阶段趋势，P99 按连续呈现或具备足够样本的专项事实评价。

| 六段健康 | 对照要求 |
| --- | --- |
| 网络健康 | 同窗 RTT/jitter/loss/实际码率与网络条件 |
| 恢复链健康 | 原反馈/恢复事件与能力资格；Native ReferenceChain 等按 Browser 实际覆盖记录 |
| Media supply | receive/decode/read FPS、解码与 processing 驻留、读取空洞 |
| Steady supply | 独立帧提交/呈现、持续窗口与间隔 |
| Submit/present 长尾 | CPU 分段、GPU 阶段/完成、compositor/present 及来源资格 |
| 帧供给 delta | 同身份/窗口 decode→read→submit→present 与覆盖/主动丢弃/后台差分 |

## Risks

| 风险 | 约束与处理 |
| --- | --- |
| 首批在 1440p→1080p 单 pass 场景 GPU 收益有限 | 明确第一批定位为“事实定标 + 结构/CPU/Shader 清理”，以设备定标结果驱动显示网格缩小或 M3/M4；执行无收益回退门 |
| 专用 program 切换或色彩预计算导致像素漂移 | 同步编译消除竞态，LRU ≤6 控内存，像素/数学等价测试覆盖 ≤1 LSB 与全效果组合 |
| Browser 内部复制与 `texImage2D` 延迟冲刷导致阶段归因偏差 | 禁止 4 阶段硬轮换，记录 `unknown`/`scope`，以 Windows GPU trace/PresentMon 补证 |
| `UNPACK_FLIP_Y_WEBGL` 实验引发多 pass 混合坐标系错误 | M3 强制中间 FBO 保持 bottom-up，仅在源纹理采样入口统一翻转 Y |
| 上屏准入因 1Hz 信号震荡或等待破坏 ACK 语义 | M4 本地闭环 + 滞回窗口 + 默认同步相位滤波（不引入等待） |
| 前轮 12/09 画质优化未实机验收与本轮叠加 | 设备定标轮同时分离画质基线与本轮改造对照，确保可归因 |
## Progress

- [x] 用户范围明确：优先成本改造，1440p请求/1080p屏幕，完整功能保留。
- [x] 源码和既有决策复用，完成代码落点、里程碑、依赖与验收整理。
- [x] M0：轻量化全链路事实与资源/阶段观测工程完成。
- [x] M1：稳定执行计划与低风险热路径工程完成。
- [x] M2：同步专用化 shader、≤6 LRU program 缓存、EASU 12-tap 兼容读取与真实目标字节计量工程完成。
- [x] M3 工程：无翻转导入候选、全效果采样坐标与来源资格完成。
- [x] M4 工程：本地压力资格、上传前同步准入与生产模式/释放 delta 完成。
- [ ] M3/M4 设备准入：Windows/Z2E 同机结果决定阈值、默认策略与净收益。

## Execution Notes

- Date: 2026-12-09 | Status: planned
- Update: 完成初版改造 RFC 与任务登记。
- Date: 2026-12-09 | Status: validation_pending
- Update: 完成 RFC 评审修订（收敛 M0 阶段采样、移除高风险全量 GL 状态缓存与异步双配置状态机、补全 M3 坐标系约定与 M4 本地闭环/同步滤波合同）并直接实施第一批 M0 + 精简 M1 + 同步 M2。
- Decision: 首批已保持当前 1440p 尺寸与全部画质/恢复合同闭合；待 Windows/Z2E 一次 3～5 分钟同机对照（同步定标前轮 12/09 画质优化成本）后再准入 M3、M4 或显示网格缩小专项。
- Evidence: [实施报告](../reports/2026-12-09-pc-render-chain-cost-refactor.md) · [验收目录](../../dev-docs/validation/2026-12-09-pc-render-chain-cost-refactor/README.md)；前端 58 文件 618 项单测、30 分钟生产预算成本门、`pnpm lint:fix`、`vue-tsc --noEmit` 与 `git diff --check` 全部通过；临时指标文件已即时清理。
- Date: 2026-12-09 | Status: planned（第二批工程）
- Update: 按用户优先级细化 M3+M4：上传前同步准入、GPU 样本范围/派发误差资格、采样端等价 Y 映射导入候选与全效果坐标合同。首批审查两项发现已完成修正。
- Decision: 第二批固定先做导入优化与排队治理；显示网格缩小沿后续专项。目标设备定标决定候选默认启用及阈值，工程实施沿本节细化方案。
- Evidence: [第二批方案核对](../../dev-docs/validation/2026-12-09-pc-import-queue-plan/README.md)。

- Date: 2026-12-09 | Status: validation_pending（第二批工程完成）
- Authorization: 用户在关联对话明确“实施123”，本轮接续该授权直接执行。
- Update: GPU fence 实际提交范围/代次/派发误差资格、Reader 周期/校准年龄复用、上传前同步压力准入，以及采样端 Y 映射候选完成；Main/Worker 保持单核心、即时 CPU ACK 和完整增强。
- Decision: 内部序列化配置 `renderVideoImportY=upload/sample`、`renderAdmission=baseline/gpu-pressure` 形成四组对照；当前默认沿 upload + baseline。完成等待下界从插入时刻计算，超时仅提供下界；两份压力样本进入、至少1秒保持、三份健康退出、失效恢复正常。
- Evidence: [第二批实施报告](../reports/2026-12-09-pc-import-queue-implementation.md) · [第二批验收](../../dev-docs/validation/2026-12-09-pc-import-queue-implementation/README.md)；14文件233项、12组真实GL像素差0、健康行3947B/编码P95 0.361ms/0丢弃、lint/typecheck通过。Windows/Z2E同机默认策略、呈现净收益及运动观感继续待验。
