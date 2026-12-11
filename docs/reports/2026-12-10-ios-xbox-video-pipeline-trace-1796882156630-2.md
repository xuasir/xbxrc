# Cloud30 新日志：呈现配平与帧生成准入瓶颈

2026-12-10。上一轮时钟/票据修复在本次真机日志中得到验证：基线保持8样本，稳态原帧提交、GPU完成与实际drawable呈现配平。生成帧提交8/呈现8，收益仍只有约0.15 FPS；剩余重点为成本过期后的准入跳变、质量3↔4循环和显示时钟新鲜度的取时口径。

[M1–M4报告](2026-12-10-ios-xbox-video-pipeline-m1-m4.md) · [上一轮日志](2026-12-10-ios-xbox-video-pipeline-trace-1796879370107-2.md) · [本轮证据](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/trace-1796882156630-2/README.md)

## 1. 范围与门禁

`runtime-trace-ios-1796882156630-2.jsonl`，1个dev会话、698行、seq73–770，上海时间13:55:56.631–13:57:41.433，1,024,820字节。设备iPhone18,2 / iOS27.3；云游戏30→60，平衡档。请求1920×1080，实际解码源持续2560×1440；1080→720→540变化发生在生成工作尺寸，前两次source事件还伴随surfaceRevision5→6。SR准备与分配仍为0，记录与仅FG路径一致。

Schema v3、序列、隐私、文件预算PASS，pressure notice为0。通用全流程FAIL：缺启动3锚点与libraryPageAppeared，seq85/87/152三个imageCandidateStarted缺结束配对。串流核心FAIL7项与上轮一致：旧版显示首帧/renderer-ready/sized锚点缺失导致完整peer/playing prerequisites失败，另缺terminal和4个cleanup锚点；本文件末仍在串流。已有displayPipelineReady、playing、steadyMediaObserved和实际呈现统计，覆盖缺口与实际播放事实分别记录。

## 2. 最小时间链

| seq | 事实 | 含义 |
| --- | --- | --- |
| 293/298 | 实际2560×1440、工作1080；surface5→6 | 源尺寸保持，呈现surface完成初始交接。 |
| 306/312 | playing / steadyMediaObserved | 播放门禁与媒体供给已推进。 |
| 319 | baselineSampleCount8，冻结25.885ms | 上一轮反复warming的基线已建立。 |
| 344–359 | 连续0/低解码窗口、丢包与freeze增长 | 前段网络/媒体断供；本轮没有displayRecoverySelected。 |
| 367/390 | 工作尺寸720 / 540，源仍1440 | 质量治理降低生成工作量。 |
| 388 | 最后一次freezeCount增加到12 | 稳态窗口从该采样终点之后选择。 |
| 416→456→474 | quality4→3→4，GPU/显示预算epoch保持16 | 质量循环与基线重建分开。后段该循环重复出现。 |
| 599/617 | actualRefresh0，clockSampleAge−0.819/−0.082ms | 轻微未来DisplayLink样本被拒绝，8样本基线与budgetEpoch16保持。 |
| 768 | 原帧1793实际呈现；生成8提交/8呈现 | 上屏计数恢复保真，生成收益仍低。 |

选定原始行保留seq、tsMs、domain与payload，去掉会话/操作标识；完整关联可按seq回到用户原始文件。

## 3. 六维结果与前后对照

稳定供给段使用“最后一次解码低于25 FPS或freeze增长之后的完整对齐窗口”：seq396–768，54个窗口，共54.368秒。上一轮使用58.573秒恢复后窗口；两次网络状态和实际源尺寸不同，比较重点为观测合同是否配平。

| 指标 | 上一轮 | 新日志 |
| --- | ---: | ---: |
| 稳态解码FPS | 29.946 | 29.962 |
| 稳态原帧GPU完成FPS | 29.690 | 29.944 |
| 稳态记录原帧drawable FPS | 22.690（存在漏记） | 29.944 |
| drawable/GPU计数比 | 76.423% | 100% |
| 生成尝试 / ready / 提交 / 呈现 | 6 / 5 / 3 / 1 | 19 / 12 / 8 / 8 |
| 生成missingPresentationTime | 2 | 0 |
| latencyBudget拒绝 | 1600 | 1588 |
| 末段原帧submit→drawable P95 / P99 | 24.368 / 24.894ms | 24.983 / 25.543ms |

- **网络健康**：累计收到127121包、lost716，累计约0.56%；RTT峰值1258ms，末103ms；freeze12次共10.125秒。稳态lost正增1、回补−1、净增0，PLI新增0；NACK计数仍增长5403，净丢包与反馈活动分别解释。详细重传/晚到包配对缺证，当前数据只能确认源供给持续。
- **恢复链健康**：本轮displayRecoverySelected为0，基线后的budget/display/format epochs持续16/9/1。receive ReferenceChain、cleanAnchor、重传因果仍缺细节，当前恢复结论来自SDK、上屏和动作观测。
- **Media supply**：VideoToolbox create1/release0，末pending0、discardedDecode1、反馈发送1807。最后SDK解码1888帧，本地时间点和统计作用域各自独立。
- **Steady supply**：稳定段解码1629帧，原帧提交/GPU完成/实际呈现均1628帧；生成8帧均位于这段，约0.147 FPS，合计观察到30.091 FPS。末端RTP源间隔P95为34ms，交付间隔P95/P99为50.789/61.110ms，全部显示间隔P95/P99为50.005/75.007ms，平均供给与逐帧节奏分别评估。60 FPS目标尚待工程调整与真机证明。
- **Submit/present长尾**：末原帧GPU完成P95 2.318ms、P99 3.624ms；实际呈现P95 24.983ms、P99 25.543ms。生成GPU P95 2.434ms（18样本），生成submit→present P95 31.954ms（8样本），5帧在±1ms容差内。GPU单段成本与完整候选/上屏成本保持分开。
- **帧供给delta**：稳态四项delta全部1628，displayedFrameDelta与drawable源一致。全会话GPU1803、drawable1793相差10，日志记录9次无效呈现时间及末1个未终结drawable预留，差额与这些事实相容。逐票据完整终结链仍需补证。

67份有源快照：warming1、budget-limited66；baseline建立后66份均保持8样本/25.885ms。quality4占36份、quality3占18份，末工作540。快照state经常被后续源帧覆盖，8次实际生成呈现仍按独立计数记录。

音频jitter-buffer峰值2456ms、末201.35ms/target80ms；视频末20.46ms/target0ms。前段网络停顿后的音频缓冲仍偏高，实际音画偏差需要物理测量。输入acceptedEdges0、event-to-send样本0，输入延迟与功耗/热状态保持待验。

## 4. 剩余机制

**成本新鲜度与降档形成循环。** `StreamingPipelineCostWindow.estimate`在1秒后回到540p初值2ms；显示中的candidateMs仍保存已观测P95约9.830ms。末端同组预算：准入cap=25.885+16.5=42.385ms；必要年龄=16.5+criticalPath22.977+1=40.477ms，余量+1.909ms，GPU191.36ms/s低于800限额。该快照却是quality4/budget-limited，说明质量governor准入也参与了拒绝；具体cooldown/thermal原因缺单独字段。

模型将2ms初值替换成9.830ms已观测候选成本，余量变为−5.921ms。生产成本窗口的1秒跳变、governor在压力→健康→压力窗口中的4→3→4均由纯类型探针复现。日志重复的3↔4变化符合该机制，模型给出支持证据；逐帧总拒绝量1588的完整归因还需要准入拆项。

**稀疏探测持续重建金字塔。** 金字塔rebuild19、reuse0。缓存复用要求前帧identifier等于上一候选缓存的current identifier；低频探测跨过多个源帧后持续重建。候选完整成本9.83ms与GPU单段2.43ms属于不同口径，后续应拆出CPU编码、GPU排队、完成回派与缓存复用，减少实际关键路径开销。

**交付抖动持续压缩可用期限。** 末端candidateBudget记录remaining−11.209ms，deadline提前拒绝47次、预算不足拒绝3次，实际提交前还有deadline6次、request顺序4次、新原帧1次取消。旧lastPairing/lastCandidateBudget可以保留自此前候选，逐次事实与当前快照的时间归属保持区分；网络/解码交付抖动与本地成本共同影响可用时隙。

**轻微未来样本仍被判为失鲜。** 两个真实锚点的DisplayLink物理timestamp领先CPU单调时间不足1ms，`refreshHz`仍返回0。基线保留修复生效；新鲜度更适合使用DisplayLink回调的CPU接收时刻，物理timestamp继续服务相位，固定快照与逐tick零任务派发保持。

**诊断拒绝原因仍聚合。** `latencyBudget`与`budget-limited`覆盖基线、真实预算、GPU吞吐、质量探测和热状态；actualRefresh0时，cadence会提前返回，state可能保留上一帧的budget-limited。应增加固定标量的准入拆项与governor原因，使状态和同组预算可复盘。

## 5. 验证与建议

本轮交付为日志复核与机制证据。生产纯类型探针一次执行通过，覆盖轻微未来样本、成本过期、预算门槛跨越和governor循环；6份生产/测试文件指纹与上一轮修复一致，沿用已通过的iOS工程编译，完成最小数据/文档链接/diff冒烟。原日志保留，临时探针/模块缓存与中间数据按清单清理，见[cleanup](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/trace-1796882156630-2/cleanup.json)。

建议下一轮优先修正成本证据与质量探测：保持平衡档额外等待额度，区分已确认冷/热成本和主动探测，恢复依据采用实际探测结果；同步收敛候选CPU/完成回派开销，避免稀疏探测持续重建。显示新鲜度采用回调接收时间，并补齐单次准入、governor及thermal标量原因。完成后继续同Cloud30仅FG短测，先验证原帧29.94 FPS保持与生成实际收益，再处理音频缓冲和M5专项。

## 后续工程修复

用户确认实施后，成本证据与有界探测、候选编码/导入开销、DisplayLink回调新鲜度三项修复已完成。41项定向冒烟、generic iOS编译及BGRA/NV12真实GPU对照通过；原日志指标作为修复前基线，实际生成收益继续真机验收。[实施报告](2026-12-10-ios-video-cost-probe-refinement.md)记录本轮结果。
