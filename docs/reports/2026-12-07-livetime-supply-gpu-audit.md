# 长玩供给空洞、GPU与回调看门狗深查

已定位并修复外部Render Worker模式的原生视频回调看门狗续期缺口。进一步复核确认：**Reader读等待同时包含浏览器供帧等待与Main续体派发等待；现有逐帧元组没有覆盖最强停顿，长任务与同帧GPU时序也存在能力缺口。** 设备上的200ms级空洞继续集中调查Browser媒体交付、Main调度及共享图形/解码调度。

日期2026-12-07，原日志发生于12月6日，时间为Asia/Shanghai。本轮沿用户既有修复授权和task-run局部路径，单窗口完成。工程通过，实机效果Validation Pending。[证据目录](../../dev-docs/validation/2026-12-07-livetime-supply-gpu-audit/README.md)保留一次定向提取与实际源码模型。

## 已修复：外部Worker的原生回调看门狗

[VideoFrameSource.schedule](../../src/player/infra/render/video-frame-source.ts:272)以`direct`统一覆盖内置Decoded Reader与外部Render Worker，并用250ms看门狗判断原生回调停顿。原回调更新时间条件仅包含内置Reader，外部Worker连续收到原生回调时，最近回调时刻仍停留在旧基线；后续看门狗因此周期性误入备用rAF轮询。

实际源码测试在960ms内持续交付60份原生回调：修复前出现3次多余轮询请求，修复后为0。修复按`direct`更新最近真实到达时间，继续保留原250ms检查节拍。最后一次回调200ms、下一次检查500ms的停顿模型仍触发备用轮询；原生恢复后取消轮询，帧计数抵扣保持正确。

第一版修复向普通呈现路径增加了时钟读取，既有热路径预算测试检出该变化；最终实现将计时限定在`direct`，普通呈现预算通过。该修改治理额外调度和观察路径切换，200ms级设备冻结的改善幅度继续由自然游玩取证。

本次设备manifest记录`window-read-worker-render`，与缺陷适用模式一致。五份manifest均为Browser release、commit `491e9375`、`workspaceDirty=true`；完整dirty源码映射仍受构建指纹资格限定。测试证明当前源码缺陷与修复结果，运行时逐次多余轮询缺少原始事件投影。

## Reader读等待具有两种来源

[DecodedVideoFrameWorkerSource](../../src/player/infra/render/decoded-video-frame-worker-source.ts:86)在`await reader.read()`之前记开始，续体执行后记完成。Window Reader把两类时间一起放入`readWait`：媒体帧等待、Main任务与Promise续体派发等待。`pendingWait`和transfer从续体拿到帧之后开始，观察到1ms交付时，前面的Main等待可以已经发生。

实际源码两组受控模型得到相同可见指标：

| 模型中的真实供帧条件 | readWait | pendingWait | transfer | consume |
| --- | ---: | ---: | ---: | ---: |
| 帧10ms已就绪，Main续体200ms才执行 | 200ms | 0ms | 1ms | 0.5ms |
| Browser200ms才提供帧，续体即时执行 | 200ms | 0ms | 1ms | 0.5ms |

两组均执行实际Reader与DecodedFrameObserver代码；线程暂停由Promise续体延迟模型表达，属于机制证明。现有读等待和短transfer把故障限定在应用拿到帧之前，Main调度与Browser晚供帧仍需要独立时钟区分。

## 最强停顿缺少对应逐帧元组

原gzip1316行中保留35份frameSupply元组：1份启动、34份播放期。按Reader/Render时钟偏移修正阶段差值，播放期元组返回后到Render处理完成最大约1.95ms；实际留存元组的读等待最大74.5ms。最近256帧的滚动统计同时保留更长供给间隔：

| 窗 | 播放期已留存元组readWait最大 | 滚动供给间隔最大 |
| --- | ---: | ---: |
| A | 39.5ms | 208.9ms |
| B | 45.6ms | 112.3ms |
| C | 74.5ms | 171.0ms |
| D | 72.2ms | 254.0ms |
| E | 71.9ms | 131.1ms |

C另有2244ms首帧读等待，沿`startup=true`独立解释。表中逐帧读等待、滚动帧间隔属于各自边界和覆盖范围。

[FrameSupplyDiagnostics](../../src/player/infra/render/frame-supply-diagnostics.ts:31)每秒保留首个异常，后续同窗异常只累计count/suppressed；内部最多4份，production投影读取最后一份。实际源码模型中，35ms异常先入选，同秒200ms异常被压制，最终保存35ms元组。该机制解释了最强峰值与逐帧元组的覆盖差异，逐次“39ms读等待后1ms提交”可以与同窗200ms空洞同时成立。

同sampleId的两组证据也存在采样年龄：A媒体seq37 / `1:7430`，23:14:32.317；frameSupply seq40保存的异常读完成时间早396.1ms。E媒体seq44 / `3:3524`，23:51:26.232；frameSupply seq46保存的异常读完成时间早327.8ms。相同sampleId标记封装时的关联快照，各内部事实保留独立时钟。

## Main长任务与GPU完成的资格

35份元组全部`taskState=unavailable`、longTasks为空。[FrameSupplyDiagnostics](../../src/player/infra/render/frame-supply-diagnostics.ts:14)的PerformanceObserver装配在DecodedFrameObserver所属执行域；外部Render Worker的观察描述Render执行域。Main长任务、任务归属和派发时序继续缺证。B两份手柄摘要的留存窗起点与序号也缺失，前轮资格修正保持。

[GpuCompletionProbe](../../src/player/infra/render/gpu-completion-probe.ts:48)插入fence后执行flush，随后timeout=0查询，并采用有界退避。因此C/E约30ms下界继续证明对应GL命令前缀在该观察点尚未完成。异步fence在提交与ACK之后插入，覆盖插入前的全部GL命令；模型中触发帧A之后、插入前提交帧B，fence同时覆盖A/B。shader单帧耗时、命令排队、驱动完成和物理present分别取证。

此前两份强下界的插入延迟分别约0.2/0.1ms，完成下界约30.3/29.9ms；短插入延迟与较长图形完成同时成立。该事实支持图形完成链拥有独立长尾，单帧准确归属继续受现有探针字段限定。

严重冻结的同sampleId补充GPU数据也有年龄：A seq40的最近已完成fence观察早于媒体样本约546.8ms，E seq46早约222.7ms。此前0–4.2ms的完成下界描述这些早先探针；当前冻结帧的完成情况继续需要同期观察。B/C/D的最近补充记录还存在约250–1247ms封装偏移，facts.json保留正负时差及资格。

## 闪烁候选进一步收敛

1440p60、锐度0、SR关闭、亮度/对比度/饱和度100的档位，当前shader进入单次纹理采样分支；锐化核和色调分支具有显式条件。NV12→RGBA的VideoFrame导入、OffscreenCanvas绘制、WebView合成与驱动路径继续工作，GPU timer的小值按低频留存执行样本解释。

新帧沿texImage2D更新纹理，视频代次/本地序号控制同帧复用；context/尺寸改变清空身份，Render持有当前VideoFrame，下一帧替换后关闭前一帧。截图PBO/fence读回同draw turn提交，pixel-pack绑定与资源在完成/取消时还原。前轮相关实现和验证指纹保持。

E的截图读回在首份Render检查点seq47 / 23:51:26.320之前已完成；之后至seq201的completed始终1、pending始终0。E强GPU fence提交在约17.80秒之后。截图CPU峰22.7ms、等待51.3ms仍是独立成本事实；实际截图起点及23:51:26附近波动的同帧关系继续待证。

六份原ZIP均只包含trace、manifest、配置、summary四文件。坏帧图像、源/输出同帧像素、GPU型号、WebView版本和系统图形调度轨迹在本次导出中缺失，纹理导入与合成、解码参考内容的像素归因保持待验。

## 六维判断与下一步

| 维度 | 本轮判断 |
| --- | --- |
| 网络 | A/B/E低RTT和低丢包仍出现供给空洞；C滚动丢包4.89%、D RTT162ms扰动分别解释 |
| 恢复链 | Browser标准接收/关键帧与音频恢复复用前轮证据；Native ReferenceChain/cleanAnchor/DisplayStable按unsupported限定 |
| media supply | 112–254ms空洞已确认，Reader边界包含Main续体调度与Browser供帧；两组源码模型证明当前指标可相同 |
| steady supply | 平均约60fps与短空洞/追赶同时存在，原生回调看门狗误轮询已治理 |
| submit/present长尾 | 149–190ms提交年龄、约30ms完成下界分别保留；同期GPU事实与物理present仍缺证 |
| 帧供给delta | 应用帧归属/ACK有界，D的13份Browser丢弃保持原义；本轮改动仅触及原生回调看门狗 |

下一阶段取证优先保留每秒最强异常的同帧元组，并补Main任务/续体派发时钟、同期GPU前缀身份。通过现有pipeline和生产预算落地自动留证，可在下一次正常游玩中区分Main调度、Browser晚供帧和图形完成；像素来源继续依赖同帧源/输出证据。

## 最小验证与清理

定向VideoFrameSource37项、RenderWorkerHost4项全部通过，新增两项先在原实现失败，验证3次多余轮询与过早进入fallback，再验证最终实现。初次全量定向复核发现普通路径时钟读取预算变化，仅复验受影响的视频帧源。lint:fix、typecheck、源码机制模型和原件/锚点/链接/diff冒烟通过。

重复验证输出合并到单一摘要，5份临时输出清理；系统临时目录、DerivedData和xcresult创建0，原ZIP、既有帧期限/反馈修复与其他页面改动保留。方法脚本与汇总为保留的复算证据。[checks.json](../../dev-docs/validation/2026-12-07-livetime-supply-gpu-audit/checks.json)记录最终检查、修正与清理。
