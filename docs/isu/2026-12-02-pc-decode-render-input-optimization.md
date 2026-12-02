# PC 解码、渲染与输入优化分析

- 日期：2026-12-02，Asia/Shanghai。
- 范围：当前 `main` Browser 桌面版，Tauri + Vue 3 + TypeScript + Rust。
- 基线：`5e887ac3` 与本轮工作区源码；历史日志保留各自构建身份与场景资格。
- 交付：源码审查、既有实机证据复核、22 项定向冒烟和一次真实 InputWorkerRuntime 模块复现。业务代码保持本轮开始时的内容。
- [验收证据](../../dev-docs/validation/2026-12-02-pc-decode-render-input-optimization/README.md)。

## 问题界定

仍有优化空间，优先级是输入新鲜度、源帧率诊断、扰动后的音频缓冲回落，其后为截图成本和受压时的帧年龄预算。现有稳态渲染已经较轻，体验收益需要聚焦长尾与异常持续时间。

当前核心链路如下，Worker 路径由实际宿主能力探测装配，兼容宿主沿 Main 适配器执行同一核心：

```mermaid
flowchart LR
  R[远端游戏与编码] --> W[Browser WebRTC 接收/修复/缓冲/解码]
  W --> T[MediaStreamTrack]
  T --> D[Reader latest 槽与在途 token]
  D --> G[Render Worker / Main WebGL]
  G --> C[WebView 合成与屏幕]
  T --> V[video / rVFC 呈现观察]
  V --> F[帧反馈]
  P[Main Gamepad / 键盘 / 虚拟输入] --> I[InputController 归属与映射]
  I --> Q[Input Worker / Main InputCore]
  F --> Q
  Q --> S[RTCDataChannel send]
  S --> R
  W --> A[Browser 音频缓冲与播放]
```

WebRTC 解码由 WebView 媒体栈执行；Reader Worker 负责读取已经解码的 VideoFrame。当前 Main 保留设备采集、几何导航、peer、DOM 与音频控制。Render Worker 和 Input Worker 分别拥有绘制与实际发送，已转移 DataChannel 的关闭继续由原 Worker 完成。

## 当前约束与历史结论

1. 11 月 26 日已交付 Reader→Render 直接帧链及 Input Worker；帧归属、latest-only、真实 send 接受出队、4ms 状态间隔、短按/扳机/归零保序继续复用。
2. 新帧使用 `texImage2D(VideoFrame)`，同帧截图复用纹理。此前同尺寸 `texSubImage2D` 尝试已由后续恢复任务调整，当前优化以实际 WebView 成本为依据。
3. 原画、锐化、颜色、SR 共用 WebGL 核心。源尺寸锐化与升采样呈现已经存在；图像质量与宿主能力继续决定装配和回退。
4. 11 月 30 日至 12 月 1 日已修复采样时序误报、Worker 退出订阅过早释放，并补齐音频 actual/target/minimum 与补偿差分。
5. 12 月 2 日最新 Cloud 日志验证了后台延后播放、前台同代次续播，以及 Worker 退出资源清零。原生 ReferenceChain/cleanAnchorCommitted/DisplayStable 的证据资格属于 `rust` Native WIP；本轮 Browser 恢复依据公开接收、解码、关键帧、冻结与呈现事实。
6. 公共恢复与网络仲裁继续由 Rust 承担；音频同步和缓冲保持现有 WebRTC 媒体栈归属；几何导航与唯一输入路由继续复用。

仍待验的关联任务：`2026-11-26-pc-streaming-execution-domains`、`2026-11-26-pc-streaming-latency-recovery-audio`。当前首帧等待、退出上下文和再次游玩任务聚焦页面流程，本轮聚焦媒体与输入执行。

主要历史依据：

- [执行域交付与首轮实机结果](../reports/2026-11-26-pc-streaming-execution-domains.md)
- [网络、局部恢复、反馈与音频交付](../reports/2026-11-26-pc-streaming-latency-recovery-audio.md)
- [默认逐帧引擎交付](../reports/2026-11-10-default-passthrough-render-engine.md)
- [音频长尾分段分析](../../dev-docs/validation/2026-11-30-pc-log-review-1795701183517/followup.md)
- [采样与退出观察修复](../../dev-docs/validation/2026-11-30-pc-trace-sampling-worker-stop-fix/README.md)
- [最新 Cloud 六维复验](../../dev-docs/validation/2026-12-02-pc-log-review-1796179308193/README.md)

## 证据与解释边界

| 维度 | 已有实机证据 | 当前解释 |
| --- | --- | --- |
| 网络健康 | 11/26 Home 稳态 RTT 约 4ms；12/02 Cloud 前台 RTT 中位 117ms、P95 158ms，累计丢包约 0.093%，RTX 约 3.46% | Home、Cloud 各使用自己的路径基线；RTT 表示回路时延，视频单向时延需要独立时钟依据 |
| 恢复链健康 | Cloud 前台两次冻结累计 0.411s，邻近丢包/NACK 与视频缓冲 91–93ms；随后解码/呈现继续推进 | 优先追查接收修复等待；逐请求 NACK/PLI 效果和 Native 恢复链保留相应能力资格 |
| media supply | Cloud 同窗 received 1618、decoded 1617，实际入站约 30fps | 客户端解码吞吐接近入站；远端 30fps 的游戏/编码/服务适应责任需要发送侧或已知 60fps 场景核对 |
| steady supply | Home 同档前台 59.881fps；Cloud 呈现约 29.943fps、提交约 29.813fps | 当前稳定节拍分别接近 60Hz 与 30Hz，冻结与目标差值分别表达 |
| submit/present 长尾 | Home 上传/绘制 P95/P99 约 1ms，read→submit P95/P99 窗口中位约 2/3ms；Cloud 冻结窗 read→submit P95 约 2ms | CPU 提交、GPU 完成代理、video 回调与物理屏幕呈现分别取证；实际 scanout 当前缺证 |
| 帧供给 delta | Cloud 同一 54036ms 前台覆盖 received 1618 → decoded 1617 → videoPresent 1618 → callbacks 1543 → rendererSubmit 1611 | rVFC 存在合批，独立 canvas 帧源持续交付；跨采样锚点的小差值按覆盖与阶段语义解释 |

Cloud 前台严格覆盖约 54 秒，完整 60 秒稳定性门禁保留 `INSUFFICIENT_EVIDENCE`。上表引用既有报告，本轮完成源码复核与局部自动验证。

## 选项

| 方向 | 收益与成本 | 建议 |
| --- | --- | --- |
| A：补齐新鲜度和健康语义 | 解决明确输入风险，提升 30/60fps 场景归因；实现范围较小 | 优先进入具体任务 |
| B：压缩扰动与受压长尾 | 音频缓冲、截图、交付年龄可能带来明显收益；需要能力与受控实机证据 | 分项推进，复用现有媒体栈与执行域 |
| C：扩大解码器或渲染运行时改造 | 成本与平台适配范围较大，现有稳态吞吐已经较好 | 保留为独立性能目标，当前优先完成 A 与 B |

## 推荐方向

### P1 · 保留输入采集域的新鲜度

**已确认源码与复现：** `input-worker-runtime.ts:154` 在心跳读取 `latestFrame` 时将 `observedAtMs` 更新为 Worker 当前时间；`InputCore.ts:272` 的 250ms 输入年龄保护消费这个字段。`sampledAtMs` 保留旧时间并进入时延诊断，发送准入仍使用更新后的观察时间。

本轮直接加载真实 InputWorkerRuntime/InputCore/编码器：Main 在 0ms 发布按下 A 和摇杆 x=0.65，之后停止发布 1200ms；Worker 在 4ms 首次发送，并在 150–1150ms 持续发送同一按键与轴值。350–1150ms 的发送已经超过现有 250ms 输入年龄上限。1200ms 收到 owner barrier 后正确发送 neutral，关闭后定时器归零。

**建议：** 心跳保留最后一次 Main 发布的源观察时间，按采集域活性决定旧状态是否继续有效。租约超时沿现有 reset/barrier 归零；真实新样本到达后按新 epoch 和释放屏障接续。正常保持按键由真实 100ms 源心跳续期，前后台策略、键盘与虚拟输入各校准自己的活性资格。

**边界：** `GamepadDriver.ts:57` 的 `sampledAtMs` 来自物理设备快照；键盘/虚拟输入的新鲜度需要自己的来源事实。原发送时间和物理采样时间分别表达，正常持续按键、短按/释放和归零保序继续保持。

**最小验收：** 真实新心跳下持续按键；Main 停止发布后有界归零；恢复发布；一次 owner 切换；前后台输入策略一次核对。实机卡顿频率与远端保持行为继续取证。

### P1 · 补齐源帧率缺证时的诊断语义

**已确认：** `PlaybackService.ts:529` 通过 rVFC `mediaTime` 与 `presentedFrames` 差分估算源节拍；`browser-runtime.ts:1875` 仅将这条估算收成 ceiling。缺少有效 ceiling 时，`browser-runtime-profile.ts:123` 采用配置目标。最新 Cloud 样本 sourceFps 持续 `mediaTimeDeltaTooSmall`，请求 60fps 与实际约 30fps 同时成立，trace 供给不足 episode 持续约 53.768 秒。

**建议：** 独立表达请求上限、源节拍资格、入站/解码吞吐、本地提交效率与冻结事件。有效媒体时间/RTP 时间戳可参与多源 cadence 交叉核验；时间字段缺证时展示 `sourceUnknown` 与已观测入站节拍。稳定 30fps 交付与 60fps 请求差值保持可见，同时让本地健康指标表达 30fps 的实际交付质量。

**边界：** 拥塞可能降低接收吞吐，吞吐下降与源内容节拍分别保留。源目标变更需要稳定窗口、网络资格、置信度及恢复观察；现有显式 renderer 帧率预算继续沿用户意图。

**最小验收：** 正常 30fps、正常 60fps、60fps 网络限速到 30fps、媒体时间持续零、源 30→60 切换。健康诊断改进和自动策略变更分阶段交付。

### P1 · 把音频缓冲回落纳入恢复体验

**已有实机长尾：** 11/26 样本视频恢复后，音频高目标维持约 10.078 秒，再追赶约 21.168 秒，实际缓冲回到 80ms 内总计约 31.246 秒。最新 Cloud 初期缓冲约 200ms，最后实际 85.83ms、target/minimum 100ms。

`AudioEffectsService.ts:265` 的恢复围绕 play/context/轨道状态；`ready` 表示播放路径就绪。音频 actual/target/minimum 和 inserted/removed 差分已在 `audio-stats.ts` 中取证。

**建议：** 在既有监督中区分播放就绪、缓冲目标维持和追赶阶段，形成“网络恢复→目标回落→实际延迟收敛”的可诊断过程。支持标准 receiver 缓冲提示的宿主可做有界实验，比较 actual/target/minimum、concealment 和可用 A/V 估计，以实际效果决定继续或回退。

**边界：** receiver 提示受浏览器最小缓冲和自适应策略约束，效果需要读回与实机验证。音频同步、伸缩和缓冲继续由现有 WebRTC 栈负责；设备 playout 与 A/V 时间戳缺证时保留未知资格。

**最小验收：** 一次短网络扰动后观察视频恢复到音频缓冲稳定的时间、补偿量、听感与重复恢复次数。

### P2 · 将全尺寸截图读回改为有界异步路径

**源码确认：** `webgl-frame-capture.ts:13` 同步 `readPixels`，随后分配第二份像素数组翻转；Worker 再执行 `putImageData` 与 ImageBitmap 转移。同批截图合并已经存在。历史输出 2994×1684 时，每份 RGBA 约 19.23MiB，两份 JS 像素数组约 38.47MiB。

**建议：** 沿既有 Render Worker 采用单个 PBO/fence 的能力门控读回，绘制 turn 提交读回，后续有界查询完成并导出；继续绑定 frame sequence、渲染代次、取消和截图批次。结果目标是缩短截图触发窗的 consume/ACK 与下一帧提交长尾。

**边界：** 默认 framebuffer 的内容有效期要求读回提交与绘制绑定。异步完成、后续帧绘制和配置变化共享明确归属；PBO 读回的宿主成本先测，再决定装配。

**最小验收：** 一次大尺寸截图、一批截图取消、暂停截图与退出；记录截图触发前后帧间隔及内存峰值。

### P2 · 按可靠 cadence 校准受压时的交付年龄预算

**源码确认：** `decoded-frame-observer.ts:7` 固定 50ms 解码后交付预算，超龄判断已扣除时钟不确定度；Reader 的 latest/token 与 Render 的逐帧 ACK 保持有界。

**建议：** 在受控 Worker 繁忙场景中比较 50ms 与可靠源节拍下的 1–2 帧预算，寻找旧候选等待与提交覆盖率的合适阈值。保留启动、时钟缺证、切代次和供给稀疏的资格，优先将当前候选直接提交与过龄候选释放收成同一规则。

**证据资格：** 已有健康交付约 2ms；本项收益集中在繁忙、截图或驱动受压窗口。帧年龄变化需要源节拍改进和实际受压证据支持。

### P2 · 用实际屏幕响应验证渲染与输入收益

**当前能力：** GPU timer、单 fence 完成上下界、read/transfer/consume/ACK 和 rVFC 已存在。fence 异步插入与零等待轮询成本进入代理上界，WebView 合成与物理 scanout 另有阶段。

**建议：** 在 Windows WebView2、ROG FSE 与 macOS 各沿现有版本取一次高帧率拍摄或系统呈现测量，绑定按键事件、canvas 提交与屏幕变化，确认 input-to-photon 及帧间隔。CPU 绘制、GPU 完成、video 呈现和 canvas 屏幕呈现保留各自字段，代理指标用于定位等待阶段。

**最小验收：** 一次稳定移动与短按、一次菜单切换和截图、一次前后台；同配置采样避免多轮反复比较。

### 解码本体：先按设备证据选择档位

最新 Cloud 接收 1618、解码 1617，本地解码吞吐已与入站配平。当前已经采集 `decoderImplementation`、`powerEfficientDecoder` 和 `totalDecodeTime` 差分；codec/profile 协商也已有入口。

后续低性能 Windows 设备可根据实际 decoder、解码时间相对帧间隔和连续积压，校准现有分辨率/profile 默认档位。浏览器 codec capabilities、硬解统计、真实播放质量分别提供资格；目标设备的持续 decode pressure 才构成该优化的优先证据。

## 待补证据

- 输入源租约在继续后台输入策略、键盘和虚拟输入下的正常更新间隔。
- 各宿主 VideoFrame/rVFC/RTP 时间字段的有效性，以及已知 60fps Cloud 游戏对照。
- receiver 缓冲提示的实际支持、读回行为与 minimum 约束。
- 大尺寸截图触发窗的 GPU/ACK 成本和实际内存峰值。
- ROG/Windows 与 macOS 的物理屏幕响应、繁忙状态收益和 SR 功能资格。

## 后续候选任务

| 候选 | 类型 | 执行边界 |
| --- | --- | --- |
| 输入 Worker 源时间保真与超龄归零 | simple 起步；新增跨源租约合同进入 complex | 先复用现有字段与 reset/barrier，核对前后台和各输入来源 |
| 帧率诊断区分请求目标、未知源与实际交付 | simple 诊断；源识别/监督目标策略为 complex | 独立保留网络限速与内容节拍资格 |
| 音频高缓冲回落监督与 receiver 提示试验 | complex | Rust 监督、Browser 执行、标准能力及效果回退 |
| Render Worker 单 PBO 异步截图 | complex | 同一渲染核心、默认 framebuffer 合同、代次与有界资源 |
| 解码后帧年龄预算校准 | complex | 可靠 cadence、时钟不确定度、供给和受压成本门 |
| 输入到屏幕响应测量 | 验证任务 | 一轮既有设备手动短测，保留平台资格 |

本轮完成分析交付。推荐先落输入新鲜度与帧率诊断，再以一次受控短测校准音频长尾；后续策略和跨层实现按 `task-run` 进入对应任务。
