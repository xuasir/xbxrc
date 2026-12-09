# Windows 串流画面异常调查

2026-12-09 用户反馈 Z2 Extreme 掌机实测昨天的混帧修复应该已经解决，提供正常合成交接修复的实机体感支持。当前转动视角发糊接续到[画面增强分析](../isu/2026-12-09-pc-motion-clarity-review.md)，其中局域网主机串流 1440p、清晰锐化 + 去色带和停转后较清晰已确认；显示节拍、延迟及具体驱动因果继续由设备证据量化。

诊断页已撤下「主线程 WebGL」手动选项。Windows 画面异常优先查解码纹理导入与同步，然后查 Viz 到 DirectComposition 的画布合成。共享 WebGL 已请求 `desynchronized=false`，避开上游核查到的允许撕裂的低延迟缓冲选择。实机因果继续待设备证据。

首轮调整共享 WebGL 的 context 属性。接续诊断复用现有 WebGL / VideoFrame / Render Worker。实验页面、结果和源码证据已归档。[共享 WebGL 源码](../../src/player/infra/render/webgl-frame-processor.ts) · [验证目录](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/README.md)

## 调查结论

**现有证据最支持 Windows WebView2 的本地 WebGL 呈现链异常。** 范围从 WebGL 读取 NV12 共享纹理到 Canvas 送显。用户报告 video 兜底可使画面恢复。继续核对代码后，两项定向验证确认串流内切到 video 会复用现有播放器、WebRTC 协商结果、原 `<video>` 和 MediaStream，只替换渲染器。持续的传输或解码故障对这一路径差异的解释力较弱。实际恢复来自导出后的用户观察。[实时显示配置入口](../../src/streaming/runtime/browser-runtime.ts) · [渲染器切换入口](../../src/player/app/media/PlaybackService.ts)

复查 6 份 Windows 归档共 2478 行，444 个执行快照均为 `window-read-worker-render`，192 个已知格式的供帧样本均为 NV12，131 个健康窗的屏幕呈现状态均为 `unavailable`。原包 797.6 ms 读取空洞是已确认的供帧停顿，像素异常与该时刻的对应关系缺证。解码纹理导入、Canvas 合成以及具体浏览器或驱动分支的责任仍需异常发生时的同帧像素。现有资料可收敛到两支共同的图形故障范围。[结论验证记录](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/conclusion-checks.json)

固定 Chromium 源码证明 D3D 解码表面经 SharedImage 写访问发布，归还回调等待释放同步令牌后才解除客户端占用。应用调用 `VideoFrame.close()` 参与释放引用，解码池复用还有浏览器自身的同步门。当前缺少指向应用提前归还解码表面的证据。[D3D 解码表面的归还](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/chromium-resource-evidence.md)

公开 WebView2 问题 #5723 的标题描述组合宿主、HDR 与 MSE 分辨率切换后交替出现两张旧帧。本仓库锁定的 Wry 0.54.2 使用 HWND 的普通 `CreateCoreWebView2Controller`，当前记录为 WebRTC 和稳定的 1440p。该公开问题保留为相似观感的记录。当前稳定路径是 video 兜底。已落地的 `desynchronized=false` 覆盖已确认的撕裂风险，实际设备上的修复效果仍待验证。[公开问题](https://github.com/MicrosoftEdge/WebView2Feedback/issues/5723) · [Wry Windows 控制器](https://docs.rs/crate/wry/0.54.2/source/src/webview2/mod.rs)

## 如何区分纹理导入与 Windows 送显

受控对照沿用同一 Render Worker、WebGL 处理和输出配置。先读回解码器原始 `VideoFrame` 的渲染结果，再把同一帧的可见区域用 `copyTo()` 复制为内存 NV12，用产生的 Y/UV 偏移和行跨度、原色彩空间与媒体时间戳构造参考帧。参考帧使用新的提交序号，便于让两次完整上传分别取证。Chromium 对显式非 RGB 指定返回错误，读原始 NV12 时省略 `format`。普通 `Uint8Array` 的纹理读回还可能在 Promise 返回前同步等待，适合有界对照。[Chromium copyTo 实现](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webcodecs/video_frame.cc#L483-L549) · [后台读回与同步分支](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webcodecs/video_frame.cc#L1506-L1540)

本机 Chromium 的 1440p H264 合成实验解出 64 张 NV12 帧。原始末帧的交付序号是 64，内存参考是 65，同一媒体时间戳下 48 个位置的 RGB 完全一致。原始末帧的实时交付被限帧，取样来自截图重绘，属于受控纹理对照。参考复制保留一份源引用，读回也可能改变资源寿命与时序。自然故障需要在实时绘制提交当次立即入队 PBO 读回，按 reader 代次、提交序号、媒体时间戳和 renderEpoch 配对。[可重复实验](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/hardware-probe.html) · [实验记录](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/nv12-reference-result.json) · [现有截图重绘](../../src/player/infra/render/webgl-frame-processor.ts)

原始导入结果异常且内存参考正常时，优先查原始 SharedImage 的导入及同步时序。两路都异常时，先核对读回的源平面与已知内容，再查两路共用的绘制。对应的 WebGL 读回正确且屏幕像素异常时，继续检查 Viz 和 DirectComposition。

Windows 追踪从当前 `ICoreWebView2Environment::get_BrowserVersionString` 记录实际实例，再由宿主的 DevTools 协议接口采集 GPU/Viz 事件。PresentMon 用 PID 和 `SwapChainAddress` 配对，`PresentMode` 记录呈现方式，`DisplayedTime` 是停留时长。启用 `--qpc_time_ms` 时，可按 `CPUStartQPCTime + DisplayLatency` 计算显示时点，再与浏览器事件校准时钟。时序用于关联提交、选层、送显，同帧像素用于判断画面。WebView2 的 `CapturePreview` 提供 WebView 预览图，物理扫描输出需要同一时刻的屏幕证据。[实例版本](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/win32/icorewebview2environment#get_browserversionstring) · [WebView2 CDP](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/win32/icorewebview2#calldevtoolsprotocolmethod) · [PresentMon 列定义](https://github.com/GameTechDev/PresentMon/blob/main/README-ConsoleApplication.md#csv-columns) · [WebView2 预览接口](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/win32/icorewebview2#capturepreview)

## 帧像素与缓冲的本地对照

“短暂闪回”是用户对画面异常的观感。当前优先排查破损或旧像素进入画面的位置，依次覆盖解码帧表面、WebGL 导入与绘制、画布合成。时间戳继续用于对齐同一帧的证据。用户当前无法做 Windows 对照，本轮用本地可控帧验证判读方法。

在本机 Chromium 上，以 6 个时间戳单调递增的 RGBA `VideoFrame` 测试实际主线程 WebGL 核心，使用 `copyTo` 和默认帧缓冲读回按帧配对，每帧两侧各 48 个采样点。第 3 帧在源端混入上一帧的上半幅，导入前后都检出 24 个旧点。第 5 帧源端 48 点全部正确，故意令 `texImage2D` 产生 `INVALID_VALUE` 后，输出 48 点全部来自第 4 帧，实时绘制和纹理上传计数仍由 4 增至 5，提交失败计数保持 0。第 6 帧恢复正常。实验自行读出了注入的 GL 错误，实际运行的稳态错误查询最多每秒一次。实验确认计数的像素诊断范围，Windows 硬解纹理和实际送显仍待设备证据。[可重复探针](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/probe.html) · [本地结果](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/buffer-probe-result.json)

设备可用时按同一帧对齐三个采样位置。源读回已经破损时沿解码帧表面继续查，源正确且 WebGL 读回破损时查纹理导入和绘制，两侧读回正确且同一时刻出现屏幕异常时优先查画布合成。读回会改变 GPU 同步时序，偶发的共享纹理问题仍需要自然运行证据。原归档的 267 个执行快照维持同一模式，包内没有 `gpuRuntimeError` 字样。

## Windows WebView2 的解码纹理与合成

原 Windows 日志有 103 个供帧快照报告 NV12，267 个执行快照均为 `window-read-worker-render`，126 个健康窗的 `screenPresentState` 均为 `unavailable`。归档缺少 WebView2 Runtime、解码器实现和 GPU 驱动版本。用户确认 AMD Z2 Extreme APU 使用 AMD 最新驱动，并报告导出后开启 video 兜底使画面恢复。

- **解码表面与纹理导入。** Chromium 的 D3D 纹理选择器可直接绑定解码表面，也可复制到独立表面。两个分支均可输出 NV12。Blink 的 `texImage2D(VideoFrame)` 又可从源 SharedImage 直接拷入 GL，或先复制到中间 RGB SharedImage。直接路径用 acquire token 同步读取，再更新源帧 release token。D3D backing 另按跨设备栅栏或 keyed mutex 协调资源访问。应先核对实际选中的两段分支，再定位旧像素是否在源表面、中间纹理或绘制结果出现。[Chromium 纹理与同步证据](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/chromium-resource-evidence.md)
- **Canvas 合成。** Worker 截图的采样对象是导出前的 WebGL framebuffer。OffscreenCanvas 将同一导出资源分别送往 DOM 占位 Canvas 和 Viz，Viz 路径校验同步令牌，并持有资源直到合成器归还。dispatcher 可能因待处理帧数或错过截止时间跳过一轮提交，这可以形成整帧停留。Windows 之后还有选层与 DirectComposition 提交。普通 Canvas 与原生 video 的 overlay 资格不同，底层 video、普通画布和显示端所采用的具体路径由设备 trace 确认。[Chromium 合成证据](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/chromium-resource-evidence.md)
- **驱动分流。** Chromium 的旧 AMD 驱动规避规则列为历史背景。按设备 ID 匹配的 overlay 规则通过实际适配器 ID 核查。当前优先检查 WebView2 在现用驱动下选择的 SharedImage 导入和 DirectComposition 路径。[Chromium 驱动规则](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/chromium-resource-evidence.md)

设备证据优先确认实际 WebView2 Runtime 及其纹理路径。GPU 适配器和驱动的精确版本随设备证据记录，用于复现。源像素正常、WebGL 已损坏时优先查 SharedImage 导入和绘制。WebGL 读回正常、屏幕异常时优先查 `OffscreenCanvas::PushFrame`、`CanvasResourceDispatcher::DispatchFrame`、Windows overlay 选层和 `DCompPresenter::Present`。DOM 占位 Canvas 的读回来自同一资源的另一条交付，适合作合成前旁证。Chromium GPU/Viz trace 与 Windows Present/显示时序用于对齐行为，像素形态由同一时刻的读回或屏幕记录确认。

逐帧时间戳按 reader 代次累计，提供同帧对齐与时序旁证。健康日志的压缩回归覆盖原 seq385 和合法 GPU 故障字段。原导出的 145 个缺失健康窗仍属于历史证据缺口。[帧观察源码](../../src/player/infra/render/decoded-frame-observer.ts) · [生产者回归](../../src/streaming/runtime/livetime-production-budget.test.ts)

## 2026-12-08 接续复查

`desynchronized=true` 最早进入当前 main 历史于 **2026-05-15 14:53:53（UTC+8）**，提交 `411f2eb98d35dd706c883b45e0c7a5ed07f1dd91`，当时普通WebGL实现为 `src/player/infra/render/Renderers.ts:217`。父提交创建属性中缺少该请求；同次变更还关闭alpha/抗锯齿、调整GPU偏好和纹理上传。低延迟/成本优化是变更上下文，独立设计记录对这一属性的逐项取舍证据有限。

超分实现于 **2026-05-19 15:45:12**、提交 `7f85225f` 的 `SuperResolutionWebGL2Renderer.ts:670` 加入同一请求。**2026-11-26 22:16:32**、提交 `d6cf6f6a` 提取共享 `WebGLFrameProcessor` 并装配Worker时继续沿用。11月10日属于已有设置的中间历史锚点。三个提交均为当前HEAD祖先，详见[首次加入与迁移记录](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/round2-history.json)。

复查覆盖帧身份/旧代拒收、所有权与ACK、上传缓存、单/双pass纹理/FBO绑定、截图取消/PBO、GPU完成探针及帧准入策略。现有定向测试和归档行实际准入探针共41项通过；本轮业务源码新增改动0，上一轮context请求false继续保留。

另外确认的诊断问题和资格：

- **健康日志预算的修复前基线。** 原日志145个缺失健康窗与producer超限配对。归档seq385送入实际 `createBrowserRuntimeTrace.record()` 时，正常行写入1次。加入合同允许的 `completion.failureReason=gpuCompletionDeadlineExceeded` 后写入0次，`producerRowOversized` 增加1。[实际入口结果](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/round2-producer-audit.json)
- **GPU完成与坏像素各有证据范围。** fence在独立任务插入，覆盖插入点之前的GPU命令；时间包含派发和可能介入的后续工作。deadline判断已经限制插入延迟≤4ms及样本新鲜度。原记录33.2ms下界按完成代理解释，逐帧GPU耗时与用户花帧因果继续独立取证。
- **60fps及以上帧准入保持当前策略语义。** 4.17ms以上间隔归为正常相位，现有测试明确允许90/144/165Hz每个候选，密集1ms微突发受两帧额度约束。这是既有latest-first策略，评估实际GPU排队需要供给与完成证据配对。

复查进一步收紧主结论：已证实Windows低延迟资源选择及允许撕裂的呈现策略；OffscreenCanvas普通导出仍交换back buffer并使用同步token，这条链保留帧资源交接。实际屏幕出现跨帧混合、全局随机坏像素及频率增加的因果均待Windows对照。保留false作为单变量修复候选，分别验收图像完整性和提交/呈现长尾。

## 已确认的机制

本轮获取 Chromium 公开源码，并固定到提交 `255110285a105ec6d1bef5def3b08fe15a53be89`，提交时间 2026-12-08。9 份初读文件与固定提交内容逐字节一致，WebGL factory 补读同一固定提交。完整文件哈希、固定引用及必要代码片段见[引擎证据](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/chromium-resource-evidence.md)。这些是公开上游机制证据；原诊断包对用户部署的 WebView2 具体版本缺少相应字段。

1. OffscreenCanvas 创建入口将请求属性传给 WebGL factory，context 基类保存这些属性；`CreateDrawingBuffer()` 将请求的 `desynchronized` 传给 DrawingBuffer。
2. DrawingBuffer 根据该请求与 `LowLatencyUsageSupportedForWebGL()` 决定底层低延迟用途。Windows 判断 `shared_image_swap_chain` 能力；Mac 当前返回 false。
3. 低延迟用途给 SharedImage 加入 `SCANOUT | CONCURRENT_READ_WRITE`。Windows D3D factory 根据 `CONCURRENT_READ_WRITE` 创建 swap chain backing。
4. D3D backing 写访问结束会调用 `PresentSwapChain()`，内部为 `Present1(interval=0, DXGI_PRESENT_ALLOW_TEARING)`，随后拷贝前缓冲内容以维持后续读取。普通 OffscreenCanvas 导出仍经过帧资源交接；底层 backing 的资源类型和结束访问行为已经改变。
5. `getContextAttributes().desynchronized` 的返回值来自 `Host()->LowLatencyEnabled()`。OffscreenCanvas 继承的宿主实现返回 false。该 API 返回值对 OffscreenCanvas 底层资源选择的证明范围因此有限，单看 false 无法推导底层一定采用普通 D3D 纹理。

另外，Chromium 显式低延迟导出函数 `ExportLowLatencyCanvasResource()` 的注释允许显示读取后续帧的部分内容。这解释低延迟模式的完整性边界；该函数本身的调用范围与本包使用的 OffscreenCanvas 普通导出路径分别保留。

原调查将允许撕裂的资源用途列为候选。用户把画面短暂跳动描述为观感，video 兜底有效提供路径线索。实际像素是否损坏、是否经由该资源路径仍待同帧证据。

## 修复行为与风险

共享 `WebGLFrameProcessor.setup()` 显式请求 `desynchronized=false`。按已核对 Chromium 源码，该设置避开 desynchronized 触发的可并发读写 swap chain。Windows 的页面最终合成仍可经 DirectComposition。

合成器同步可能改变提交到显示的等待。Mac 当前浏览器对两种请求的实际属性均返回 false，本轮 Mac 实验只证明共享渲染链的功能与资源生命周期；Windows 上的图像完整性、体感时延和长尾需一起验收。

## 实际像素检查

| 检查 | 内容 | 结果与资格 |
| --- | --- | --- |
| RGBA 基线 | 实际 WebGLFrameProcessor / RenderWorkerRuntime；main / Worker × 锐化0 / 3，每组32帧 | 128帧采样全部正确，最大误差0；串行截图会等待GPU，覆盖Mac RGBA路径 |
| NV12 基线 | H264 2560×1440解码64帧，直接转移实际Render Worker，快速输入与latest覆盖，异步PBO截图 | NV12格式64帧；54交付 / 10覆盖 / 54 ACK；7次截图 / 336点，最大误差4、容差16，提交失败0，停止后资源归零 |
| NV12 修复版冒烟 | 同一页加载 `desynchronized=false` 的实际代码 | 53交付 / 11覆盖 / 53 ACK；7次截图 / 336点全部通过，停止后资源归零；Mac本地功能冒烟 |

编解码配置为 `prefer-hardware`；NV12 格式与该偏好各自提供格式和请求证据，实际硬件选择需要额外实现级证据。截图采样覆盖有限位置，PBO读取与物理扫描输出各有独立资格。

验证页第一次 NV12 检查停在批量截图结果等待：页面只处理 `requestId`，实际 Worker 结果带 `requestIds`；已修正诊断页并在最终截图前等待帧 ACK 排空。生产 Worker 已正确批量回应。第二轮浏览器旧标签重连超时，按照连接器恢复流程创建新临时标签完成冒烟，新标签已关闭，旧未标记标签由本轮自动清理。

## 日志六段健康资格

原 Windows 日志的网络、恢复、media supply、steady supply、submit/present 长尾与帧供给 delta 继续采用[原分析报告](2026-12-08-pc-flicker-review-1796653237477.md)：241秒累计差分 receive/decode59.597fps、rendererSubmit58.344fps、videoPresent55.597fps；seq690有797.6ms视频读取空洞、同窗音频和入站持续；GPU完成下界峰33.2ms，上界66.4ms，提交失败0。Browser ReferenceChain与物理Canvas scanout保留能力资格。

首轮合成图案实验提供本地像素与生命周期证据。原包缺失145个健康窗口，部署包的源码指纹与当前基线有差异。后续设备证据需记录构建来源和采集窗口的日志连续性。

## 最小验收与接续

首轮 `pnpm lint:fix`、123 项现有渲染测试和实际 GPU 冒烟通过。[首轮验收](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/checks.json)

第三轮 147 项前端定向测试和 1 项 Rust 共享契约测试通过，覆盖诊断设置、普通及超分 WebGL、帧观察和生产日志预算。`pnpm lint:fix` 和 `pnpm typecheck` 通过。[第三轮验收与清理](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/round3-checks.json)

接续集成验证通过：Vite 构建 476 个模块，Reader / Input / Render 三个 Worker 均打包成功；237 处导航交互无违规；隔离运行的 30 分钟生产日志预算及成本测试 2 项通过。本次未新增业务源码改动。构建包含非阻断的 500 kB 分块提示，未扩展到拆包优化。[接续验收与清理](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/round4-checks.json)

本地合成帧故障注入与像素读回通过，`pnpm lint:fix` 通过。本机验证标签页已关闭，回环 Vite 服务已停止。[缓冲实验结果](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/buffer-probe-result.json)

撤下手动对照后，诊断设置、播放回退、渲染调度和 Worker 的 167 项定向测试通过，`pnpm lint:fix` 与 `pnpm typecheck` 通过。[Windows 源码核查与验收](../../dev-docs/validation/2026-12-08-pc-flicker-root-investigation/windows-webview2-checks.json)
