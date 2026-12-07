# Browser 帧期限修复与修复后深入复核

已完成可由现有日志和源码确认的帧调度、健康判定与证据预算修复。**本轮修复抑制停顿后的无节制集中提交，释放已确认追赶的过期媒体帧，并把短空洞与 GPU 完成长尾纳入独立判定。** 浏览器媒体供给停顿的系统触发点、真实屏幕闪烁和实际手感仍保持实机待验；用户当前无法重新复现，本轮沿原导出完成工程验证。

- 日期：2026-12-07；日志发生于12月6日，引用时间为北京时间。
- 状态：工程完成，离线复核通过，实机 Validation Pending。
- 授权：[RFC](../rfcs/2026-12-07-browser-frame-deadlines.md)；用户要求“先把这些问题修复了，再深入分析一轮”。
- 原件与前轮事实：[初诊](2026-12-07-livetime-diagnosis.md)、[深入诊断](2026-12-07-livetime-deep-diagnosis.md)。
- 本轮方法、回放与验收：[证据目录](../../dev-docs/validation/2026-12-07-browser-frame-deadlines/README.md)。

## 修复落实

| 问题 | 已落实行为 | 边界 |
| --- | --- | --- |
| 60fps恢复微突发逐帧全部提交 | 连续间隔小于目标周期1/4时使用两帧额度，额度按目标周期回补；独立记录burstDrops | 常规53/60/90/144/165Hz候选继续即时承接；该策略治理微突发，准入率由候选节拍共同决定 |
| Browser内部等待过的帧快速交付后仍通过新鲜度检查 | 同代timestamp建立相对近期最佳交付的新增等待下界；连续6份资格、确认追赶且超预算后关闭旧帧 | 第一张停顿后帧即时承接；常规持续晚到帧继续推进；时钟恒定、回退、跳变与长中断会重新资格化 |
| 平均吞吐掩盖短空洞 | 新鲜提交年龄达到max(100ms,3个目标周期)独立分类；有待提交候选为renderStarvation，无候选为frameDeliveryLimited | Worker快照、提交年龄观察点须与统计对齐；提示维持启动/恢复覆盖资格和15秒限频 |
| GPU执行时间较短、完成排队较长时仍显示稳定 | 消费新鲜完成下界，达到max(25ms,1.5个目标周期)判gpuCompletionLimited | fence插入延迟≤4ms；最新完成观察≤1秒；探针继续1Hz、单fence、timeout=0异步查询 |
| 成熟health/supply超行预算 | 超限前压缩重复详情，health保留网络/恢复/供给/渲染/音频/覆盖核心事实及损失计数 | 4096/2048字节行合同保持；时间精度0.01ms，丢包/音频补偿比例保持原精度 |
| 新输入时钟又触发行预算和分钟额度 | 保留poll留存窗起止、首尾序号、P95/最大gap和操作结果；在本层分钟准入前压缩 | 原1024字节行合同与分钟额度保持；完整投影保留速率、方向分布等明细 |
| producer key损失被分析器遗漏 | producer超限、IPC/回执/队列/写入故障进入traceLoss不足证据门 | 旧窗缺失计数时，计算PASS继续受计数证据能力限定 |

关键实现分别位于[帧准入](../../src/player/infra/render/frame-pacer.ts)、[相对媒体年龄](../../src/player/infra/render/frame-media-age.ts)、[帧接收与关闭](../../src/player/infra/render/decoded-frame-observer.ts)、[期限判定](../../src/streaming/runtime/browser-render-deadline.ts)、[生产预算](../../src/shared/diagnostics/production-health-budget.ts)。共享JSON合同补齐异常、供给、GPU建议和输入时间资格，Rust定向合同验证通过。

## 修复后回放结果

[回放结果](../../dev-docs/validation/2026-12-07-browser-frame-deadlines/replay.json)直接加载当前TS实现，原gzip只读复用。逐帧候选与新增时钟值均标为机制模型，设备历史事实保持在原件。

| 回放 | 结果 |
| --- | --- |
| 12帧在11ms内到达 | 准入12→2；后续正常候选即时准入 |
| 正常节拍10秒 | 53/60/90/144/165Hz分别承接530/600/900/1440/1650份候选 |
| 稳态后200ms空洞并追赶 | 第一张返回帧承接；26份总供给中，10份旧帧按媒体年龄释放、1份按微突发额度释放、15份提交；随后60份持续晚到的正常节拍帧全部承接 |
| 3秒均值60fps、当前提交年龄200ms、无新候选 | renderStable→frameDeliveryLimited，生成rendererDeadlineExceeded；恢复后清除提示，过旧Worker快照保持无期限资格 |
| 34个历史GPU完成样本配新鲜模型时钟 | 2个下界超过期限，分别对应C/E约30ms下界；约62.5ms轮询上界独立保留 |
| 90份历史供给记录加完整新增字段过真实producer | 90/90写入；51份采用compact；最大最终JSONL行1968B，合同2048B |
| 历史健康字段加成熟分布/代次/计数模型 | 完整payload5665B；压缩后最终JSONL行3871B，合同4096B，六段核心事实与trace损失计数保留 |

历史287份媒体样本的精确submit年龄观察点均缺失，因此本轮对历史期限事件保留`INSUFFICIENT_EVIDENCE`资格。新判定的效果由有明确时钟资格的机制模型证明，历史设备告警次数保持独立。

## 深入复核后的原因判断

优异的日常RTT和较低丢包提供了良好传输基础，流畅度仍取决于每张帧按时可用、按时提交和按时完成。现有证据支持的过程是：**浏览器媒体/Window读取出现供给空洞 → 短窗产量在追赶时回升 → 应用集中提交 → 图形队列拥有独立完成时序**。前两轮已确认空洞，本轮确认旧准入与年龄机制会放大追赶成本，平均吞吐门会遗漏短停顿；本轮工程回放证明这些机制已改变。

### 供给空洞继续拥有最高调查优先级

A seq37，23:14:32.317：RTT6ms、loss0、接收/解码65.7fps，Renderer9.47fps，rVFC间隔217.6ms；邻近Reader间隔208.9ms，read→submit留存P95约1.15ms。同段音频出现补偿，说明共同媒体期限或系统调度值得优先调查。应用拿到帧后的交接成本在已留存记录中较短，浏览器内部媒体驻留、解码交付和Window Reader派发仍有各自的取证边界。

本轮治理发生在帧交付之后，因此200ms空洞的开始时刻仍由Browser/系统供给决定。恢复集中交付成本与健康记录缺口已修复；空洞触发点继续需要浏览器内部、Main任务或系统调度证据。新的pollWindow和帧时钟字段会让下一次自然游玩导出具备更完整的时间配对资格。

### 网络与媒体恢复按窗保留

A/B/E承担低丢包条件下的交付失稳证据。C最大lossRatio=0.0489，即4.89%，属于启动期网络/媒体恢复窗口；D seq33接收63.5fps、解码11.9fps、RTT162ms，随后浏览器累计丢13帧且音频1秒补偿21.5%。这些事件支持网络/浏览器播放期限在部分时段共同参与，运行策略继续沿标准WebRTC恢复主线。

历史90份供给预算均为50ms，timestamp/duration及资格来源缺失。当前代码在稳定60fps时可资格化约33.33ms预算；本次设备时钟能否连续满足资格，继续由新增日志确定。相对媒体年龄表达新增等待，基础端到端延迟由独立时钟或输入到像素测量确定。

### GPU完成长尾与闪烁的因果资格

C/E各有一次fence在提交后约30ms仍未完成，首次已完成观察约62.5ms；两次完成样本分别晚于最强冻结约3秒和主要E波动约18秒。GPU执行留存值约0.55–0.81ms与排队完成长尾可同时成立。新健康门识别完成长尾，微突发额度降低模型中的集中提交量；实际GPU/驱动延迟改善继续由设备观察确认。

静态资源审计覆盖帧代次/序号校验、旧帧关闭、纹理身份复用、texImage2D新帧上传、context重建与GPU探针：

- [RenderWorkerFrameSource](../../src/player/infra/render/render-worker-frame-source.ts)按作用域与递增序号拒收旧帧；交付替换当前帧后关闭前帧；过期帧沿observer关闭并回ACK。
- [WebGLFrameProcessor](../../src/player/infra/render/webgl-frame-processor.ts)以视频代次/本地序号复用纹理，新身份沿texImage2D上传；context/尺寸变化清空上传身份。
- [GPU完成探针](../../src/player/infra/render/gpu-completion-probe.ts)与前轮指纹一致；等待查询保持timeout=0，持有资源有界，源码同步等待新增0处。

这些路径具备明确资源归属，渲染调度与生命周期回归通过。闪烁仍可能来自解码内容、VideoFrame导入、OffscreenCanvas/WebView合成或驱动；当前原件对坏帧像素与同帧源/输出的证明能力有限。下一轮自然游玩优先沿现有WebGL2/兼容video路径取证，以同帧源与输出配对收口像素来源。

## 六维验收结论

| 维度 | 本轮结论 |
| --- | --- |
| 网络健康 | A/B/E低丢包仍出现期限失稳；C启动损失与D扰动分别保留 |
| 恢复链健康 | Browser累计恢复和freeze事实沿前轮保留；ReferenceChain、cleanAnchorCommitted、DisplayStable继续由Browser能力限定 |
| Media supply | 112–254ms应用可用帧之前空洞已确认；交付后的过期追赶释放已实现 |
| Steady supply | B约120.5秒提交59.66fps说明平均产量可达；正常候选回放全部承接，微突发独立受控 |
| Submit/present长尾 | 新鲜提交期限/GPU下界独立判定；CPU交接较短，物理屏幕present继续缺证 |
| 帧供给delta | 新增burstDrops，与mediaAgeDrops/staleDrops分层记录；按renderer/reader代次差分，D历史13帧Browser丢弃保留 |

## 验证与收口

18个定向Vitest文件259项通过，Python分析器16项通过，Rust共享合同1项通过，lint:fix/typecheck通过。30分钟模型写出1801条健康、900条供给、600条音频、1800条输入摘要，producer超限/丢失/IPC/缺回执均0；最大健康行3690B、最大输入摘要825B。正常媒体日志约298020B/分钟，异常峰128169B/分钟，各自满足现有额度。

并发功能测试期间编码P95约0.567ms，单独成本runner复核为0.2855ms，满足≤0.5ms门；该数值属于本机编码模型，设备Main成本由真实运行证据确定。标准分析器前轮20项结果直接复用，本轮仅重算损失门：A/B/C/E明确报不足证据，D缺少损失计数，其计算PASS保持能力限定。

本轮保留最终证据、方法和回归fixture，清理重复验证日志；Downloads原件与并发Stream页面文件按指纹保留，过程见[checks](../../dev-docs/validation/2026-12-07-browser-frame-deadlines/checks.json)与[cleanup](../../dev-docs/validation/2026-12-07-browser-frame-deadlines/cleanup.json)。工程改动位于工作区，实机长期体验与像素结果接续自然游玩验收。

后续验收优先检查健康发布覆盖率、Reader/submit间隔长尾、burstDrops与媒体年龄资格，再用现有兼容video对照同段闪烁像素；当前工程验证已具备进入实机验收的条件。
