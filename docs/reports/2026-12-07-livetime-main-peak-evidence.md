# 长玩Main派发与异常峰值自动留证

已补齐Main派发时序、Main长任务与一秒窗口最强异常帧，修复峰值被轻异常遮盖、接纳失败失去重试资格、恰好在健康发布时刻结束时漏掉当前峰值三个采集问题。工程验证完成，设备上的停顿、粘滞与闪烁效果为Validation Pending。

日期2026-12-07。单窗口沿用户“继续”与既有修复授权，复用[task-run](../../.agents/skills/task-run/SKILL.md)和现有Browser Reader/Render主线。[RFC](../rfcs/2026-12-07-livetime-main-peak-evidence.md) · [证据](../../dev-docs/validation/2026-12-07-livetime-main-peak-evidence/README.md)。原日志和前轮修复保持。

## 实现与判读

[MainThreadSupplyDiagnostics](../../src/player/infra/render/main-thread-supply-diagnostics.ts)复用Render既有100ms快照，最多64条交接、16条长任务。Host在消息入口记录epoch，先释放ACK，后执行JSON字节统计。按已有Worker时钟校准得到源快照到Main入口年龄及扣除不确定度的下界；该区间覆盖Worker collect、复制与Main派发。

Main独立PerformanceObserver提供observing/unavailable/failed/stopped能力状态。低频Host资源消费把Window Reader的read开始/完成epoch与交接、迟到长任务关联；dispatchSamples/span表达覆盖，最大年龄与下界表达尾部，任务数量/交叠时长和最多两条详情表达同窗任务。worker-direct的Reader属于Worker执行域，readerScope=worker，Main读等待关联计数保持0。scope/renderEpoch切换清空旧记录；destroy断开观察，停止后的回调保持隔离。

[FrameSupplyDiagnostics](../../src/player/infra/render/frame-supply-diagnostics.ts)首异常4条与窗口峰值4条并存。同窗更强异常替换峰值，首异常保持；count统计全部异常，suppressed保持首事件限频原义。severity使用本帧read/receive/pending/transfer/consume与合格相对媒体年龄；前序号ACK独立记账，ACK更新覆盖首/峰两组。窗口起止与closed以Render本地时钟表达。

[生产发布](../../src/streaming/runtime/browser-playback-trace.ts)按1Hz交付最早的未发布闭合峰值，结束时最多补发四个留存窗，当前未闭合峰保留closed=false。peer/renderer/reader/renderEpoch隔离发布水位，接纳成功后推进。失败保留重试资格，最终写盘结果沿既有运输账本解释。旧夹具与旧数据继续使用firstAnomaly，新的selection=windowPeak明确取样规则。

生产Main详情放在decodedSupply.diagnostics.mainThread，与lastAnomaly同层，TS和Rust共享投影可保留任务数值至既有深度门。2048B行预算、128KiB/分钟异常额度保持；详情偏大时精简任务条目和已有独立GPU健康旁证，保留峰值、计数、时钟与Main资格，并置detailsCompacted=true。GPU旁证仍按其独立观察时刻解释。

## 受控模型与成本

| 模型 | read等待 | 快照源到Main入口 | 派发下界 |
| --- | ---: | ---: | ---: |
| Main延后派发 | 200ms | 180ms | 178ms |
| 等待媒体期间Main持续响应 | 200ms | 1ms | 0ms |

两组表达机制区分能力，具体设备归因需要自然游玩自动采集。35ms首异常、同窗200ms峰值及下一窗36ms轻异常的模型保存首35ms、优先发布峰200ms，结束补发36ms；同序号ACK、迟到任务、代次/停止与失败重试均有定向覆盖。

实际源码Node/V8固定缓存模型：10000次Main消息入口P95约0.0105ms，低频资源关联P95约0.0146ms，按10Hz消息、4Hz消费及1Hz诊断快照估算同步成本约0.085ms/秒。消息形状与端点属于离线模型；设备复制、IPC、GC及系统调度开销继续由实机证据限定。独立Diagnostics Worker M3继续保持原成本门。

## 六维结论接续

| 维度 | 当前证据与本轮作用 |
| --- | --- |
| 网络 | A/B/E低RTT低丢包仍有空洞；C丢包4.89%、D RTT162ms沿原窗分别解释 |
| 恢复链 | Browser标准接收与关键帧/音频恢复沿前轮证据；Native ReferenceChain/cleanAnchor/DisplayStable能力为unsupported |
| media supply | 原112–254ms空洞确认；新增Main读等待关联帮助区分Browser供给与Main派发 |
| steady supply | 约60fps平均值与短断供/追赶共存；窗口峰值覆盖最强同帧元组 |
| submit/present长尾 | 原149–190ms提交年龄、约30msGPU完成下界保留；派发与图形观察各自带时间资格，物理present仍缺证 |
| 帧供给delta | 原Reader/Render/Browser计数原义保持；D的13份Browser丢弃沿原窗解释 |

原导出35份异常全部长任务unavailable，留存播放期元组readWait最大74.5ms，滚动供给空洞最大254ms；这些旧字段支持候选链定位。新的采集代码为下一次正常游玩提供区分证据。闪烁像素来源、当前冻结帧的GPU完成与设备图形调度继续受原导出能力限定，详见[上一轮报告](2026-12-07-livetime-supply-gpu-audit.md)。建议用包含本轮修复的新构建自然游玩并沿现有方式导出日志。

## 最小验收与清理

7个定向文件34项、Rust共享投影1项通过；lint:fix、typecheck及diff冒烟通过。60份实际生产峰值JSONL满足2048B/行及128KiB/分钟；包含完整ACK、长任务和GPU旁证的压力记录成功精简并通过producer准入。初轮测试夹具的数组期望、停止资源与缺失GPU duration、数值精度问题已归档，后续仅复验受影响文件；跨VM模型断言改为结构序列化比较。

本轮重复输出合并为一份验证摘要，基线完整哈希清单压缩到最终保护结果并清理。系统临时目录、DerivedData、xcresult及一次性导出创建0；原ZIP/gzip、前轮证据、反馈与看门狗修复、UI并发修改及共享构建缓存保留。最终指纹、清理清单与磁盘检查见[checks.json](../../dev-docs/validation/2026-12-07-livetime-main-peak-evidence/checks.json)。
