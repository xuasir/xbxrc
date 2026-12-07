# 长玩反馈时序与 Main 诊断成本接续审查

已修复视频处理反馈到达 Input Worker 后重新开始8ms合批的额外等待。现有日志将反馈节拍异常和画面长停顿进一步分开；Main诊断路径继续按已有成本门评估。工程验证完成，设备体验效果保持 Validation Pending。

本轮按[task-run](../../.agents/skills/task-run/SKILL.md)的局部修复路径，沿[既有反馈RFC M2](../rfcs/2026-11-26-pc-streaming-latency-recovery-audio.md)“首条反馈入队后8ms合批”合同执行，保持原协议与执行域。复用原gzip1316行、176份Input和177份Render快照，原件指纹与前轮一致；单窗口完成。

## 反馈超期与停顿的时间关系

媒体发生时间使用manifest的Main `timeOriginMs + sampledAtMs`；Input原始Worker `observedAtEpochMs`加Main-minus-Worker偏移。根`tsMs`属于落盘时刻。逐份反馈发送时间及完整冻结起点依赖独立证据，1Hz累计差分给出约一秒区间定位。

| 窗口 | 媒体观察锚点 | 反馈差分范围与结果 |
| --- | --- | --- |
| A | seq37 / `1:7430`，12月6日23:14:32.317；回调217.6ms、submit age190.3ms，RTT6ms、loss0 | 首份Input seq44在23:14:32.789，晚约472ms。seq44→151新增16/530超期；严重停顿观察位于该差分范围之前 |
| B | seq344 / `1:3374`，23:34:18.497；回调135.7ms | Input seq321→355新增0/48超期 |
| C | seq27 / `3:27`，23:36:51.981；回调175.3ms、submit age149.2ms | Input seq23→35新增0/46超期；该媒体样本loss4.89% |
| E | seq44 / `3:3524`，23:51:26.232；回调108.5ms | Input seq43→54新增0/54超期 |

A的16次新增超期集中在后续多个窗口。最高为Input seq90→101：23:14:36.954–23:14:38.014，新增5/50，留存媒体回调间隔最大58.2ms、submit age最大14.4ms。seq131→139另有3/54，媒体回调间隔最大38.4ms。末两区间新增2+1次，媒体异常采样已停止留存，按媒体覆盖缺口限定结论。

这些事实支持将反馈节拍作为独立局部问题处理。A严重停顿之前的相邻Input基线缺失，单次冻结与反馈超期的先后因果仍缺证。B/C/E同时保留严重回调和反馈超期增量0，反馈超期也拥有独立发生范围。

反馈由[PlaybackService的videoFrameCallback](../../src/player/app/media/PlaybackService.ts:480)产生，随后进入InputService/Main host。回调暂停时，反馈产出前的等待位于`sendAge`计量起点之前。因此历史反馈最大21.85ms、通道open和队列很小，可以与217.6ms媒体停顿同时成立。

A的Input时钟偏移为约-0.20至-0.05ms，校准容差约2ms。16/530属于现有点估计的预算超限计数；P95接近16ms时，严格跨线程物理期限判断还需要年龄上下界或同域逐次时钟。Windows计时器粒度、调度优先级及系统负载属于后续候选解释，旧日志的15–17ms分布提供了节拍线索。

## 已修复的重复合批等待

[InputWorkerHost](../../src/player/app/input/input-worker-host.ts:240)保存Main原始入队epoch，经现有frames消息及单批ACK交接到[Input Worker](../../src/player/app/input/input-worker-runtime.ts:118)。Core此前按`min(8,16-oldestAge)`重新安排定时器：跨线程已耗7ms时，再等待8ms，发送点接近15ms；叠加2ms派发迟到即成为17ms超限。

[InputCore](../../src/player/app/input/InputCore.ts:429)现按`max(0,8-oldestAge)`计算剩余合批额度。已消耗8ms的反馈在入队当前turn直接尝试发送，控制输入仍取得原先字节与节拍优先级；受阻反馈由可写事件和50ms重试接续。16ms超限计数、100ms保留、29条/包、58条队列及stop/generation处理保持既有合同。

实际源码五组离线回放：

| 到达Core前的年龄 | 定时器额外迟到 | 修复前发送年龄 | 修复后发送年龄 |
| ---: | ---: | ---: | ---: |
| 0ms | 0ms | 8ms | 8ms |
| 7ms | 0ms | 15ms | 8ms |
| 7ms | 2ms | 17ms | 10ms |
| 15ms | 2ms | 18ms | 15ms，当前turn发送 |
| 18ms | 0ms | 18ms | 18ms，当前turn发送并保留超限计数 |

模型证明该修复释放了跨线程已消费的合批额度。实际A段每次交付和派发年龄缺失，设备上的16次超限改善数量继续待验。正常静止反馈依然8ms合批；交付晚到时可更早发送，包频率会随反馈交付节拍变化，通道预算继续限制实际发送。

## Main诊断生命周期与成本

Render `collect`只计快照构造和1Hz详细聚合，随后`postMessage`复制与Main派发分别执行。Main [onMessage](../../src/player/infra/render/render-worker-host.ts:183)先发送快照ACK，再进行一次完整`JSON.stringify(message).length*2`字节统计，随后按scope/renderEpoch合并资源。快照槽有界；已接纳资源通过[snapshotResources](../../src/player/infra/render/render-worker-host.ts:272)做浅拷贝、时钟转换及少数嵌套投影。StatsService按已有250ms采样取得资源，当前事实和统计沿原快照流传递。

1Hz execution trace继续进入[recordStreamTrace](../../src/services/runtime-trace.ts:27)：production字段投影→一次JSON编码/UTF-8长度→运输入口JSON.parse捕获不可变值→现有RPC。桥接端继续拥有独立序列化/复制成本。Main每100ms的JSON字节统计与1Hz trace编码分别处理内部消息和持久化投影，诊断原义和容量账本各自存在。

本轮实际源码离线模型使用10份Render消息，9份常规、1份详细，来自当前RenderObservation和显式构造的供给/资源字段。模型元数据74.23KB/s，原设备观察50–55KB/s；该差异标记消息重建范围。测量环境为本机Node/V8，RPC端点为内存回执。

| 测量段 | P95 | P99 | 资格 |
| --- | ---: | ---: | --- |
| structuredClone | 0.0151ms | 0.0183ms | Node同步复制代理 |
| Main onMessage | 0.0127ms | 0.0180ms | 含ACK调用、完整JSON计数和资源合并；Worker端点为内存模型 |
| snapshotResources | 0.0018ms | 0.0038ms | 实际浅拷贝与时钟投影源码 |
| recordStreamTrace同步段 | 0.0478ms | 0.0849ms | 含实际production投影、不可变JSON捕获、运输与RPC调用；RPC端点为内存模型 |

按10Hz接收、4Hz资源消费、1Hz execution trace估算，已测同步段平均约0.138ms/s；Node复制代理另约0.103ms/s。设备Render collect此前差分约1.6–2.0ms/s，属于另一执行域和测量环境。完整Browser健康编码复用前轮独立P95=0.2855ms结果，本轮保持定向验证范围。

这些数据支持继续保留现有有界诊断方案。独立Diagnostics Worker依照[既有M3成本门](../rfcs/2026-12-03-pc-trace-pressure-quality.md)暂缓。WebView/JSC或WindowsWebView中的postMessage同步段、接收派发等待、完整Tauri IPC、GC和设备分配分布继续缺证，完整0.5ms成本门及某次200ms冻结的成本因果均保持待验。

## 六维结论与调查优先级

| 维度 | 接续结论 |
| --- | --- |
| 网络健康 | A/E低RTT、loss0仍有回调停顿；C有4.89%滚动丢包，D有RTT162ms扰动。各窗口分别归因 |
| 恢复链 | Browser Native ReferenceChain/cleanAnchorCommitted/DisplayStable按unsupported限定；已观察本地恢复与音频调整沿前轮证据解释 |
| media supply | 帧可用前112–254ms空洞仍是主要故障证据；反馈在回调之后产出，sendAge覆盖后续交付 |
| steady supply | 3秒均值与间歇长空洞同时存在；1Hz反馈差分和留存媒体样本按覆盖范围使用 |
| submit/present长尾 | A/C已有149–190ms提交年龄、GPU两份约30ms完成下界；反馈改进作用于独立发送段，物理present仍缺证 |
| 帧供给delta | 应用队列、ACK和GPU对象有界；前轮微突发/过期帧修复治理追赶，当前反馈计量从rVFC产出开始 |

## 验证与清理

定向Input Worker runtime/host/InputService共3文件45项通过，覆盖新增剩余额度、立即发送和通道背压；lint:fix、typecheck通过。实际源码五组反馈回放和Main成本模型一次完成，原gzip指纹、累计差分及seq锚点验证通过。[证据与方法](../../dev-docs/validation/2026-12-07-livetime-feedback-main-cost/README.md)保留完整结果。

时间提取初次遇到B的inputEpoch推进；源码确认source barrier会推进epoch并持续反馈累计。已改为核验channel及计数单调，同时保留每段epoch边界，修正记录写入回放结果。

临时typecheck输出已合并到单一验证摘要并清理；本轮系统临时目录、DerivedData、xcresult创建0，其他任务改动与原件保留。下一次正常游玩使用帧期限与本轮反馈修复版本，让现有新增时钟自动留证；调查优先级继续集中在Browser帧供给停顿触发点、GPU/合成与像素坏帧来源。
