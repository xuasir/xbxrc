# 最新 PC 云游戏日志复验

2026-12-02。后台启动延后播放、前台续播已取得实机成功证据；本轮 Cloud 1440p 实际接收约 30fps，接收、解码、呈现和 Worker 提交基本配平。前台两次冻结累计 0.411 秒，网络 RTT 和修复反馈量值得接续关注。

## 样本资格

- 来源：`/Users/guo.xu/Library/Logs/com.xuasir.xbxrc/runtime-logs/runtime-trace-1796179308193-1.jsonl`，北京时间 10:41:48.193–10:43:44.067，115.874 秒、1893 行、4,725,164 字节，schema v3 / dev；读取期间源文件稳定。
- 一次 Cloud 启动、一个 session、一个 peer/video/renderer 代次；H264 baseline `42e02a`、实际 2560×1440，WebGL2 quality USM / sharpness=3 / worker-direct；请求 FPS 与 renderer 目标为 60。
- 构建 `41a36123`、debug、dirty；trace 源码指纹 `c6e6eeb94c9f0d74fbfb76dcca7a2019dcb6707682a000c053ad4455b884857b`。当前工作区另有 Cloud 查询修复，trace 的构建身份按其自身元数据解释。
- runtime 运行 61.408 秒；明确前台且桶起点已晚于续播时刻的公共覆盖为 **54.036 秒、54 个桶**，五阶段 counterCoverage 相同。完整 60 秒前台稳定性验收资格继续保留为 INSUFFICIENT_EVIDENCE。
- [facts.json](facts.json)、[evidence-anchors.json](evidence-anchors.json)、[manifest.json](manifest.json) 提供数值、原始锚点、压缩日志和哈希。今天 09:54 的较早日志已有独立排查，本次选择 10:43 写完的最新样本。

## 启动与退出

| 北京时间 | seq | 观测 |
| --- | --- | --- |
| 10:42:11.891–10:42:29.322 | 66–117 | Cloud 上下文、创建会话、等待就绪和 runtime 启动成功；一轮尝试 |
| 10:42:32.083 | 165、167 | 收到远端视频；videoPlaybackDeferred，source=video.play、operation=attach、visibility=hidden；answer 已设置 |
| 10:42:32.940–10:42:33.413 | 183、198 | peer connected，首个 Browser presented 距连接约 474ms；后台仍有 autoplay/RVFC 观测 |
| 10:42:36.638 | 248、250 | 回前台；videoPlaybackResumed，paused=false，同一 peer/client/video/renderer 继续 |
| 10:43:31.412–10:43:32.008 | 1841、1844–1846、1859 | 菜单退出，Worker 15ms 确认、heldFrames=0、gpuObjects=0；producer drain 与 backend flush 成功，执行清理 completed |

本次 browserRuntimeError、executionFailed、samplingUnavailable 均为 0。已验证的修复路径为 **后台创建视频时延后显式 play → 回到前台在原元素上续播**。`videoPlaybackInterrupted` 为 0，实际 AbortError 拒绝后的重试分支由上一轮自动回归提供证据，实机资格继续保留。

首 inbound/decoded 的采样观测晚于 RVFC 首屏，报告中两个 1000ms 值是 getStats 采样锚点；首屏 474ms 使用呈现与 connected 的单调时钟。它们分别表达采样发现时刻和回调发现时刻。

## 六维结果

| 维度 | 本轮结论 | 核心证据 |
| --- | --- | --- |
| 网络健康 | 脚本启发式 PASS；Cloud 延迟与修复负担持续存在 | 前台 RTT 中位数约 117ms、P95约158ms、最大177ms；jitter 中位数约11ms、最大18ms。最终 packetsLost=94 / received=100676，当前累计比例约0.093%；RTX包3481，占接收包约3.46% |
| 恢复链健康 | Browser 公开统计 PASS，终端恢复 | 关键帧解码6、PLI3、NACK3157、FIR0；一次后台冻结0.311s、两次前台冻结0.211/0.200s；最后解码/呈现约30fps，控制通道和退出闭环正常 |
| media supply | 60fps目标下 FAIL；实际入站约30fps | 严格前台 received=29.943fps、decoded=29.924fps，接收→解码差约0.019fps；最后 inboundVideo.framesPerSecond=30 |
| steady supply | 60fps目标下 FAIL；当前30fps节拍持续 | Browser videoPresent=29.943fps、callback=28.555fps；前台末段回调长间隔217/200ms与短冻结对应 |
| submit/present 长尾 | CPU分项 PASS；物理上屏证据需要专用能力 | 留存窗口draw/upload最大P95=1ms、最大P99=3ms、单次max=6ms；严格前台submitAge采样P95=36ms、max118ms，videoPresentAge P95=43ms、max79ms |
| 帧供给 delta | 60fps目标下 FAIL；本地阶段接近配平 | 相同54036ms覆盖：received1618 → decoded1617 → videoPresent1618 → callbacks1543 → rendererSubmit1611，提交29.813fps |

采样分位数采用 `floor((n-1)*q)`，精确值见 facts；draw/upload分位数属于最多256个retained samples窗口，各窗口最大分位数单列。GPU duration 为 unavailable；completion探针最终完成55次、timeout=0、最后上界7ms。Browser呈现为RVFC/播放事实，物理scanout属于UNSUPPORTED。

当前配置与SDP表达60fps上限：offer包含max-fr=60，answer的imageattr为fps=[0:60]。实际入站与后续各阶段持续约30fps，证明当前串流到客户端的视频帧供给节拍约30Hz。游戏本身的帧率、远端编码器输出限制和服务端适应策略需要发送侧或已知60fps游戏对照确认；本轮数据支持优先从云端供给核对。

## 冻结窗口与告警含义

- **后台一次0.311秒**：seq238，10:42:35.971采样发现，前台续播前。received累计80、decoded72，关键帧解码增加1、PLI增加2；后台期间的播放、回调和解码现象独立记录。
- **前台一次0.211秒**：seq1710，10:43:28.155采样发现。seq1709桶新增丢包19、NACK64，video jitterBuffer升到93.19ms；音频concealedRatio为9.83%，同步出现数据修复压力。解码供给readWaitMax≈210ms，receiveIntervalMax≈212ms。
- **前台一次0.200秒**：seq1741，10:43:29.161采样发现。seq1740桶新增丢包50、NACK119，video jitterBuffer约91.21ms，decode26.81fps、videoPresent25.82fps、rendererSubmit23.83fps。下一桶解码32.58fps/呈现33.56fps追赶，缓冲降到6.26ms。

两次前台冻结与网络丢包/接收修复压力相邻；同一时段read→submit的retained P95约2ms、max5–7ms，receive→submit max2ms，pendingWaitMax=0。证据支持优先定位到接收/解码供给前的修复等待；精确丢包点与每个NACK的有效性需要更多网络事实。

异常episode2从10:42:37.644持续到菜单退出，共53.768秒，原因累加callbackGap/supplyDeficit/freeze/submitDelayed。其中持续supplyDeficit以expectedFps=60对照实际约30fps触发；实际三次freeze累计0.722秒，前台累计0.411秒。持续告警长度按配置目标差值和局部卡顿解释。

`trackingSource=videoFrameCallback`，55条render telemetry：renderStable50、frameDeliveryLimited5；全段callbackGap15、presentedJump81。sourceFpsEstimate均因mediaTimeDeltaTooSmall而unavailable；实际源节拍通过RTP帧计数、framesPerSecond、decoded及呈现推进交叉核对。dropped-like计数属于回调/呈现异常观测，Browser最终framesDropped=2，二者各按自身口径解释。

## 音频与反馈

- 前台初期实际/target/minimum音频缓冲约200ms，随后回落；最后actual=85.83ms，target/minimum=100ms，audio state=ready、recoveryAttempts=0。
- 最终concealedSamples=9093，insertedSamples=3788，removedSamples=8048；seq1709的concealment与视频修复压力同窗。缓冲及补偿delta沿最新约250ms样本覆盖记录，设备实际playout仍为unavailable。
- NACK3157与RTX3481说明修复负担；NACK抑制/合并、usable response、逐请求recovered/late/skipped/expired和effective rate缺少公开对应事件，当前累计数值各按自身口径解释。
- Native ReferenceChain、cleanAnchorCommitted、DisplayStable、chain build success rate、repairability persistence、recovery effectiveness评分均为UNSUPPORTED。Browser恢复结论由关键帧解码、连续解码/呈现、短冻结结束与正常退出支撑。

## 门禁口径与收尾

summary、production health、Browser behavior各执行一次：summary返回0，两个稳定性门禁返回2。media/steady/frame-supply按60fps目标为FAIL；生产有效前台大段约55.443秒、严格完整前台桶54.036秒，完整60秒准入资格为INSUFFICIENT_EVIDENCE。顶层steadyDurationMs=110222包含dev与production重复覆盖，正文使用同一前台公共覆盖；跨后台边界桶按其实际起止拆解。

trace预算notice=0，producer/backend丢弃与IPC超时均为0；Worker退出资源清零与最终flush顺序正确。原始快照、选定锚点及JSON报告完成一次最小解析/哈希/退出顺序核验；临时目录按manifest清单清理，结果见 [checks.json](checks.json)。本轮范围为日志复验，现有业务源码和其他任务修改保留。

建议使用已知支持60fps的云游戏作同档对照，确认远端实际输出节拍；对当前30fps场景核对有效源目标与健康告警口径。继续关注10:43:28–10:43:29的NACK/抖动缓冲窗口，并以连续前台至少60秒的新日志完成稳定性资格。
