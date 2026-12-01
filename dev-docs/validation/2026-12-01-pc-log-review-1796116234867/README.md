# 最新 PC 端日志分析

2026-12-01。结论：前两次启动在转入后台时发生 `AbortError`；第三次成功串流约 107 秒，出现两次冻结、累计 2.313 秒，随后恢复约 60fps。主要播放异常集中在接收帧供给中断；启动可见性切换错误应优先追查。

## 样本与分析资格

- 来源：`/Users/guo.xu/Library/Logs/com.xuasir.xbxrc/runtime-logs/runtime-trace-1796116234867-1.jsonl`。
- 北京时间 17:10:34.867–17:16:06.682，3597 行，8,161,509 字节，JSONL 全部可解析，复制期间源文件稳定。
- schema v3、`dev` profile、macOS Browser home 串流；WebGL2 / quality USM / sharpness=3 / worker-direct。请求与实际视频均为 2560×1440，目标 60fps，码率上限 100Mbps；正常期间记录到的码率中位数约 25.30Mbps。
- 构建 `a7cda524`，debug、dirty workspace；源码指纹 `213455a2d0d17f545118fa493a526b45a455358db634a52cf831ea79b6ac6c7f`。该身份来自 trace，当前工作区可能继续发生修改。
- 成功播放以 `peerGeneration=5 / videoGeneration=3 / rendererGeneration=1 / observationEpoch=1` 的生产健康桶为六维分析权威。105 个桶覆盖 104.204 秒；发布覆盖 99.19%，有效媒体覆盖 98.91%，健康序列完整。
- [facts.json](facts.json) 提供计算值；[evidence-anchors.json](evidence-anchors.json) 保留选定原始字段和 seq/tsMs；压缩原始快照与 SHA-256 见 [manifest.json](manifest.json)。

## 启动时间线

| 北京时间 | 证据 | 解释 |
| --- | --- | --- |
| 17:11:51–17:12:01 | seq278、334、390、393、394、405 | 首次会话已就绪、H264 answer 已设置；ICE 为 checking，窗口 hidden 与 `AbortError` 同拍，runtime 在 9.441 秒后失败 |
| 17:12:28–17:12:31 | seq503、555、558、561、562、574 | 第二次在交换 ICE 阶段再次遇到 hidden 与 `AbortError`，runtime 在 2.231 秒后失败 |
| 17:14:12–17:14:16 | seq739、789、809、814、827、831 | 第三次成功连接，answer 为 H264 `42e02a`；浏览器实际解码为 payload 98、baseline 1440p。首屏距 peer connected 约 508ms |
| 17:14:42–17:14:47 | seq1457、1519、1520、1619 | 首次供给异常，读帧等待约 1205ms；Browser freeze 增加 1.21 秒，异常状态在 4.532 秒后结束 |
| 17:15:06–17:15:11 | seq2120、2149、2175、2240 | 第二次读帧等待约 1108ms；freeze 再增加约 1.10 秒，异常状态在 4.533 秒后结束 |
| 17:16:00 | seq3555、3558–3560、3573–3574 | 用户 powerOff 退出；Worker stop 确认、资源清零、producer drain、backend flush 和执行清理闭环完成 |

前两次的 `executionFailed` 先出现；其后的 `operationCancelled:stage=pollIce/submitIce` 属于清理取消结果。首轮远端 ICE 轮询多次返回空候选；第二轮在本地 ICE 提交阶段结束。两个共同异常锚点是可见性转入后台与同拍 `AbortError`。

`PlaybackService.ts:139` 将当前视频元素的 `video.play()` 拒绝直接发送为全局 error；`browser-runtime.ts:688` 将全局 error 上报给执行层。优先怀疑 WebKit 的待完成 play 操作在后台切换时拒绝并触发全局启动失败。当前错误事件记录 name/message，操作来源与该浏览器异常的 stack 仍有证据缺口，因此这一具体调用归因保留为假设。

## 六维播放结论

| 维度 | 成功生产段 gate | 核心证据 |
| --- | --- | --- |
| 网络健康 | PASS | RTT 中位数 14ms、采样 P95 36ms、最大 88ms；jitter 中位数 5ms、最大 14ms。累计丢包 405 / (244208+405)，约 0.166%；首个异常桶丢包率升至 19.84% |
| 恢复链健康 | PASS，Browser 公开统计资格 | 两次冻结后恢复；最终关键帧解码 9、PLI 5、NACK 120、FIR 0，received=decoded=6047，控制通道保持 open |
| media supply | FAIL | 全段接收 58.094fps、解码 58.095fps；第二次异常连续 3.025 秒低于 60fps×90% 门槛 |
| steady supply | FAIL | 全段 Browser 呈现 58.181fps；第二次异常呈现同步跌落，回调最大间隔 1216ms；结束前 15 秒呈现约 59.86fps |
| submit/present 长尾 | CPU gate PASS；帧龄有瞬时长尾 | 留存窗口 draw/upload 最大 P95 均 1ms，最大 P99/单次最大值 28ms。健康样本 submitAge P95 23ms、videoPresentAge P95 32ms；桶内最大帧龄分别 996/1078ms |
| 帧供给 delta | FAIL | 五阶段速率为 received 58.094 → decoded 58.095 → videoPresent 58.181 → callbacks 49.737 → rendererSubmit 58.484fps；供给中断带动呈现与提交下降 |

表中采样 P95 使用记录的健康样本、`floor((n-1)*q)` 分位数；桶内 max 保留桶间采样漏过的峰值。CPU 分位数属于最多 256 个 retained samples 窗口，表格报告各窗口分位数的最大值。Browser videoPresent 属于播放/RVFC 证据；物理 scanout 与 GPU duration 仍为 unavailable。GPU completion 探针到结束累计完成 100 次、timeout=0，最后上界 8ms。

## 两次冻结的归因

**第一次：接收中断伴随网络丢包和音频缺口，证据充分。** seq1519 中解码供给原始时刻从 17:14:42.327 跳到 17:14:43.532，`readWait/receiveGap` 约 1.205 秒；帧随后经过接收、传递、消费和提交约 2ms。seq1520 健康桶新增丢包 332、NACK 98、PLI 3、关键帧解码 1、freeze 1，音频出现 100% concealment 的采样后再恢复。画面冻结与音频缺口共同指向上游数据供给受扰；具体丢包发生点需要网络侧补充证据。

**第二次：接收帧供给中断，网络路径延迟或远端发送间歇需要进一步区分。** seq2175 记录 17:15:06.455→17:15:07.563 的约 1.108 秒 readWait/receiveGap，随后约 2ms 完成传递与提交。异常桶接收/解码/呈现约 19/18/19fps，RTT 从 17ms 升到 88ms，丢包增量、NACK、PLI 与关键帧增量均为 0；音频继续推进。恢复期间解码率、呈现率和提交率一起回到约 60fps。

两次异常状态各持续约 4.53 秒，包含不足帧供给与恢复观察。Browser 实际冻结时长为 1.21+1.10≈2.31 秒。收到帧后的短传递/提交耗时与单槽执行数据支持优先追查接收前的帧供给。

## 回调节拍与恢复证据边界

- `trackingSource=videoFrameCallback`；全段 5178 次 callback、842 次 presented jump、4 次 callback gap，最大回调间隔 1216ms。正常 callback 约 50Hz，同时呈现与 Worker 提交接近 60Hz，属于浏览器回调合批推进观测。
- 103 条 render telemetry 每条均有 dropped-like 计数，Browser `framesDropped=0`；101 条分类为 renderStable、2 条为 frameDeliveryLimited。frame drop、backpressure changed、cause classified 独立事件各为 0，当前证据由 renderTelemetry 与生产健康桶提供。`droppedLikeStreak` 独立字段覆盖缺失。
- 103 条 `sourceFpsEstimate` 均为 unavailable，原因是 `mediaTimeDeltaTooSmall`；当前有效 fps 结论来自接收/解码/呈现计数与配置目标。
- 关键帧请求的 suppressed/coalesced、逐请求 usable response、NACK recovered/late/skipped/expired 与 effective rate 缺少 Browser 公开对应事件。新增关键帧解码与恢复呈现提供结果证据，逐请求效果仍为 unavailable。
- `pictureRecoveryTransition`、`pictureRecoveryBlockerObserved`、`videoIngressTermination`、`firstFrameLatencyObserved` 各为 0；当前 Browser 运行时的 Native ReferenceChain、cleanAnchorCommitted、DisplayStable、chain build success rate、repairability persistence、recovery effectiveness score 均属 UNSUPPORTED。通用汇总脚本的零分与 recovery ledger silence 提示按此能力资格解释。

## 最近修复的实机结果与音频

- `samplingUnavailable=0`；媒体采样最大间隔约 271ms，生产观察为 fresh，日志预算丢弃与 IPC 超时计数均为 0。
- 三次 `renderExecutionStopped` 位于 seq410/578/3558，stop 确认耗时 55/5/8ms；均有 acknowledged=true、heldFrames=0、gpuObjects=0，并位于各次最终 flush 之前。
- 新增音频实际/target/minimum 缓冲和 inserted/removed delta 均已进入健康记录。首次缺口后实际缓冲峰值 296.67ms，target/minimum 仍为 60ms；17:14:45–17:14:51 减采样补偿出现，每个最新 250ms 样本 removed delta 多为 360–480，实际缓冲回落到 109.29ms。补偿 delta 按最新采样资格解释。
- 第二次异常后 target/minimum 自适应抬升至 120–140ms，实际缓冲约 130–144ms 持续一段时间，结束时为 actual 100.77 / target 60 / minimum 60ms。最终 concealedSamples=55624，removedSamples=12714，insertedSamples=1080。当前音频观测支持缓冲追赶分析，设备实际 playout 延迟仍为 unavailable。

## 脚本口径、最小验证与建议

[trace-summary.json](trace-summary.json)、[production-health.json](production-health.json)、[browser-behavior.json](browser-behavior.json) 各执行一次。summary 返回 0；两个健康 gate 返回 2，实际失败来自持续供给/呈现不足。数据读取与归档成功。

生产脚本同时处理 devCollectionInterval 与 productionBucket，顶层 steadyDurationMs=205526 包含同一次播放的重叠时间，部分短 dev 段导致顶层 recovery/tail 为 INSUFFICIENT_EVIDENCE。正文以成功生产段的 104.204 秒及六维结论为准。第二次失败与第三次成功复用同一 sessionId，按 peer/video generation 分段；Browser behavior 首个 answer 指向首轮，第三轮以 seq789 为准。首解码 elapsed 字段采用 stats 首采样锚点；首屏延迟使用 observedAtMs 与 peer connected 计算。

本轮最小验收包含 JSON 解析、序号连续性、关键锚点、压缩快照 SHA-256、Worker stop/flush 顺序与两次冻结结果一致性；结果和临时目录清理见 [checks.json](checks.json)。本轮修改范围为分析证据，源码验收沿用当前仓库工作状态。

建议优先为 `video.play()` 异常增加操作来源与可见性上下文，核对启动期间转后台的取消和恢复语义；随后分别追查 17:14:42 的网络丢包窗口和 17:15:06 的上游视频供给窗口。对第二类异常增加远端发送/路径观测，继续沿现有 WebRTC、恢复与单槽渲染链定位。
