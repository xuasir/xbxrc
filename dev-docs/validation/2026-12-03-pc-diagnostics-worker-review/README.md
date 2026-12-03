# PC Diagnostics Worker 实机必要性复核

2026-12-03，Asia/Shanghai。建议保留现有有界批量 trace，继续暂缓独立 Diagnostics Worker。现有日志支持 Render 诊断成本较小、运输正常；完整 Main/WebView 成本门继续待证。

## 样本与口径

本轮最新文件 `runtime-trace-1796276467967-1.jsonl` 的冻结范围为13:41:07.967–13:42:42.848、225行，记录界面导航、认证、HTTP与手柄采样。13:30、13:13、11:36开始的其他新文件也属于界面记录。最近完整串流仍为[10:46日志](../../../runtime-logs/runtime-trace-1796265975622-1.jsonl)，覆盖Cloud与Home两次会话、4860行、全schema v3/dev。

复用[前轮压缩原件](../2026-12-03-pc-log-review-1796265975622/trace.jsonl.gz)、[构建资格](../2026-12-03-pc-log-review-1796265975622/build-qualification.json)、[六维健康分析](../2026-12-03-pc-log-review-1796265975622/README.md)与[Home冻结专项](../2026-12-03-home-stream-deep-review-1796265975622/README.md)。原件SHA256仍为`b12e2b806d4fd56a5ec02423f9f27fa74e51252650c7515a2e27ebf1b892c9cb`。运行构建已包含M1/M2；当前工作区后续UI/音频改动与这次运行的构建资格分别记录。

## 成本与质量证据

| 指标 | Cloud | Home |
| --- | --- | --- |
| Render终态collect | seq2893：95ms/900次，平均0.106ms；90次聚合 | seq4791：60ms/614次，平均0.098ms；62次聚合 |
| collect历史单次最大值 | 2ms | 1ms |
| collect累计计时/观测秒数 | 约1.04ms/秒 | 约0.97ms/秒 |
| 相邻约1Hz投影的窗口平均最大值 | 0.3ms/次，约2.96ms/秒 | 0.3ms/次，约2.94ms/秒 |
| Render快照实际接纳年龄最大值 | 3ms | 4.5ms |
| Main getStats elapsed均值/最大值 | 0.827/4ms | 0.849/4ms |
| Main健康发布sampleAge最大值 | 2ms | 2ms |

collect依据[现有计时范围](../../../src/player/infra/render/render-worker-runtime.ts:225)读取`performance.now()`差值，覆盖资源/数值快照与1Hz聚合。这是同步经过时间，逐帧诊断计数、postMessage/structured clone、Main payload/JSON/RPC调用及GC仍需分别测量。相邻累计值差分仅表达窗口平均，单次P95/P99继续缺证；getStats elapsed与发布年龄属于交接代理。

seq4792共享service累计4218条、2584批，较每条一次RPC减少38.74%。峰值23条/44,417B，占256条/512KiB容量约9%；browser/input/execution/runtimeHost全部排空。两次终态qualityDegraded=false，producer丢弃、关键丢弃、失败、超时、未知、缺回执及backend丢弃/IO失败均0；traceBudgetNotice=0。该累计账本包含启动、界面与两次会话；固定回放的46.68%属于另一组工程口径。

## 与体验长尾的对应关系

Home seq3471→3479→3484视频入包3→0→706，完整帧/解码2→0→14/13，出现184ms与355ms冻结。同簇Reader readWait最大355ms、收帧间隔357ms，而pendingWait≤4ms、transfer≤5ms、ACK往返≤5ms。末256帧Render收到帧→提交P95/P99=1/1ms，读到帧→提交=2.5/3.5ms；提交间隔仍为29/38ms。停机前更晚Reader窗口的read→submit P99为6.5ms，终点范围分别保留。

Cloud seq1805首次投影collect历史峰值从1升到2ms，与seq1803/1806共505ms视频零入包窗口相邻。该1.033秒投影区间含10次collect、累计3ms；后续seq1819–1871在2269ms内收到2214视频包、707个RTX包，完整帧/解码均0。seq1877→1878执行控制通道关键帧请求，seq1882出现关键帧解码及完整帧恢复。1Hz累计投影支持同窗定位，单次成本与冻结因果仍待取证。

这两类长尾的直接证据集中于网络到达、Browser接收/组装及已解码帧供给；应用Render收帧后的诊断计时与交付保持数毫秒量级。迁移纯诊断聚合预期能释放部分计算，当前已测部分约1ms/秒；迁移后的额外复制、消息、内存和停止排空也需要进入净收益比较。

## 六维健康与决策边界

| 维度 | 本次判断与保留资格 |
| --- | --- |
| 网络 | Cloud丢包0.496%、RTT P95 183ms；Home丢包0.296%、RTT P95 31ms，有短到包稀疏窗口。远端/系统级因果细分继续缺证。 |
| 恢复链 | Cloud关键帧解码后供给恢复；Home四次冻结后恢复。Browser Native ReferenceChain/cleanAnchorCommitted/DisplayStable为unsupported，相关空报告按能力限定。 |
| media supply | Cloud完整帧/解码存在长断供；Home累计received/decode均3459，解码均值4.59ms。 |
| steady supply | 末15秒Cloud约30fps；Home接收/解码/提交/浏览器呈现约60fps，rVFC合批分别解释。 |
| submit/present长尾 | Cloud提交间隔P95/P99 56/122ms，Home29/38ms；GPU精确timer与物理scanout继续缺证。 |
| 帧供给delta | Cloud summary decode→submit差11，Reader overwrite9/stale1；Home summary差3，终态Worker收帧/ACK3460/3460。停机heldFrames/GPU均0，各终点分别配平。 |

独立Worker继续按[RFC M3成本门](../../../docs/rfcs/2026-12-03-pc-trace-pressure-quality.md)接续：补齐完整Main/Render同步诊断成本与分配/GC的实机分布，再以同环境对照判断净收益。现有0.5ms门使用完整成本分布口径；单次collect峰值、窗口平均及Node P95各自保留。Home连续前台配置段58.499秒，完整60秒持续资格继续待验。

下一步优先记录完整诊断入口的源事实捕获、编码、调用同步段，以及复制/GC和输入、帧交付长尾；保留原事件字段、采样节拍与全部原保留窗口样本。完整成本超过既定门，或受控对照确认对交付长尾有实质影响时，再进入Diagnostics Worker。

## 最小验证与清理

定向统计见[facts.json](facts.json)，复用原件与诊断口径见[manifest.json](manifest.json)。本轮summarize只针对冻结UI范围及串流范围运行，完整六维脚本结果复用；[checks.json](checks.json)验证哈希、锚点、计数、链接和源码/索引保护。[cleanup.json](cleanup.json)记录本轮临时快照与摘要清理，保留必要证据及前轮压缩原件。
