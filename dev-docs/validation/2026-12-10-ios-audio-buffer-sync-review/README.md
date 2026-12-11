# iOS 音频缓冲与音画同步诊断

2026-12-10。结论：前段音视频断供和集中到包之后，SDK 音频缓冲产生秒级驻留，网络与视频供给恢复后继续缓慢追赶；末端为最近约 1 秒窗口的平均驻留 201.346ms，超过同期有效目标/最低值 80ms 共 121.346ms。当前源码沿用固定 WebRTC M137 的普通追赶配置，快速追赶开关是优先验证的优化点。真实音画偏差需要共同播放时间线或物理测量证据。

## 范围与门禁

输入路径：`/Users/guo.xu/Downloads/runtime-trace-ios-1796882156630-2.jsonl`。本轮读取完成时为1 个 dev 会话、698 行、seq73–770，上海时间 13:55:56.631–13:57:41.433，1,024,820 字节。72 个 RTC 健康窗口中有 66 个有效音频驻留窗口。读取时的原件 SHA-256 和源码指纹见 [analysis.json](analysis.json)。收尾核验时此下载路径已失效，Downloads同编号文件集合为空；本轮对原输入执行读取，数值证据已在此前完成归档。

通用分析器本轮执行一次：schema、序列、隐私和文件预算 PASS；全流程 gate FAIL，缺 appLaunchStarted、authRestoreStarted、authRestore 结束和 libraryPageAppeared 四个锚点，seq85/87/152 三个 imageCandidateStarted 缺结束配对。完整结果与本轮一致，复用 [trace-gate.json](../2026-12-10-ios-xbox-video-pipeline-m1-m4/trace-1796882156630-2/trace-gate.json)。文件为 32MiB 预算以内；提供文件集合的数量为 1、限额 6，Downloads 整体留存状况由完整目录集合另行核验。压力通知为 0，敏感字段/原始 URL 违规为 0。

## 最小事实链

所列事件 domain 均为 ios-streaming。音频接收窗口见 [audio-windows.csv](audio-windows.csv)；原始行按白名单保留 seq、tsMs、domain、event 与数值 payload，见 [selected-facts.json](selected-facts.json)。会话和操作标识保持在用户原件中。

| seq / tsMs | 上海时间 | 事实 | 含义 |
| --- | --- | --- | --- |
| 198 / 1796882186447 | 13:56:26.447 | audioSessionActivationSucceeded；speaker，48kHz，I/O20ms | 初始音频设备已激活。 |
| 223 / 1796882188309 | 13:56:28.309 | audioOutputObserved；输出延迟8.542ms，I/O20ms | 本轮系统输出参数观测。 |
| 242 / 1796882192410 | 13:56:32.410 | rtcHealthSnapshot；RTT1258ms，媒体输出0 | 媒体起播前已有网络压力。 |
| 310 / 1796882194459 | 13:56:34.459 | 音频58.065ms / target69.677ms | 起播初始缓冲处于较低水平。 |
| 344→349 / 1796882199623→1796882200660 | 13:56:39.623→40.660 | 两个窗口音频bytes增量0，视频decode增量0；后一窗音频emitted增量0 | 音视频接收/输出同时出现断供证据。 |
| 354 / 1796882201711 | 13:56:41.711 | 音频bytes增量53586，target960ms，视频lost增量445 | 音频集中到包与视频网络异常同窗出现。 |
| 374 / 1796882204745 | 13:56:44.745 | 音频2456.296ms / target960ms | 音频驻留峰值。 |
| 388 / 1796882206756 | 13:56:46.756 | 最后一次freeze增长至12；音频2187.255ms | 此后选择完整稳态窗口。 |
| 402 / 1796882208767 | 13:56:48.767 | RTT96ms、视频31帧，音频2109.8ms / target860ms | 网络和视频恢复，音频高驻留继续存在。 |
| 603 / 1796882239970 | 13:57:19.970 | 音频1657.255ms / target80ms | 有效目标首次回落80ms，实际缓冲保持秒级。 |
| 668 / 1796882250063 | 13:57:30.063 | 音频619.429ms / target84.286ms | 后段追赶明显加快。 |
| 767 / 1796882261121 | 13:57:41.121 | 音频201.346ms / target=min80ms | 峰值后56.376秒，缓冲仍高于目标。 |

target 首次回落 80ms 到末端相隔 21.151 秒；音频超过同期 target100ms 的有效窗口共 58.384 秒。期间 target 随网络历史在 80–100ms 之间变化，应按实际值评估收敛。

## 数值口径与原因

[StreamingMediaTiming.swift](../../../iosapp/XBXRC/Platform/Streaming/StreamingMediaTiming.swift:66) 对每个 RTP 流使用相邻累计量差分：`1000 × ΔjitterBufferDelay / ΔjitterBufferEmittedCount`。seq753→767 的累计延迟增量为 10051.2 秒、样本增量 49920、观察窗 1002.775ms，计算得到 201.346ms。累计延迟按每个输出样本的驻留时间求和，因此累计量可以大于会话时长。66 个有效窗口的 actual/target/minimum 三项独立重算均一致。

固定 M137 的 StatisticsCalculator 按 `waiting_time_ms × num_samples` 累计实际驻留，target 为约束后的目标，minimum 来自未约束的自适应目标。末端 target 与 minimum 同为80ms，当前数据支持 SDK 自适应目标已回落；80ms 的来源是 SDK 统计，应用侧创建 PeerConnection 的代码沿用默认音频配置。

高置信度因果链为：音视频断供及集中到包 → 自适应目标升至960ms → 音频样本驻留峰值2456ms → 视频/网络恢复后音频缓慢追赶。具体网络晚到包、音频补偿、加速成功率与设备回调停顿的分摊需要新增观测。

[LibWebRtcRuntime.swift](../../../iosapp/XBXRC/Platform/Streaming/LibWebRtcRuntime.swift:749) 创建默认 RTCConfiguration；固定 SDK 的 `audio_jitter_buffer_fast_accelerate` 默认 false。NetEq 即使选择 kFastAccelerate，实际快速伸缩也同时要求 `enable_fast_accelerate_`；普通伸缩受到相关性、可用音频长度和间隔等条件影响。源码支持普通追赶配置参与长拖尾的解释；本日志的配置读回与加速计数留待补证。公开 API 已提供 `RTCConfiguration.audioJitterBufferFastAccelerate`，可作为下一轮同场景对照的首个变量。

系统扬声器最近一次参数为 I/O20ms、输出延迟8.542ms；路由变化共2次且集中在起播期。音频生命周期中断/恢复事件为0。本轮保留 [11-26默认ADM合同](../2026-11-26-ios-audio-playout-regression/README.md)：本地16-bit mono / 48kHz / 默认20ms，播放期健康路由只更新观测。

固定版本依据见 [upstream-contract.json](upstream-contract.json)：RTCConfiguration 的 Swift/ObjC 到 native 配置映射、默认开关、NetEq 决策/伸缩和统计累计方式均附 commit、文件哈希与行号。

## 音画同步判断

同窗末端视频接收驻留20.463ms、视频target/minimum为0；音频接收驻留与视频之差为180.883ms。这两个指标描述各流样本在接收缓冲中的窗口平均驻留。实际音画偏差还取决于发送端采集时钟、独立RTP时基、SDK同步分组、音频设备播放与GPU实际呈现时间。

M137 同步器需要音频流配对、双方有效的 RTP↔NTP 测量、新的接收时间和音频 playout RTP 时间戳，再计算 relative delay 与目标延迟；依据见 [sync-contract.json](sync-contract.json)。当前 trace 对这些事实的覆盖为空，音频stats也仅投影bytes与jitter-buffer累计量。

当前 Metal 交接保存视频 RTP 时间戳及 decode/delivery/accept 本地时钟，后续上屏沿本地调度；[StreamingRenderWorker.swift](../../../iosapp/XBXRC/Platform/Streaming/StreamingRenderWorker.swift:445) 与 [StreamingVideoPipeline.swift](../../../iosapp/XBXRC/Platform/Streaming/StreamingVideoPipeline.swift:4) 体现了此合同。共同远端媒体时钟与音频实际播放位置是同步诊断需要增加的证据。SDK内部同步效果和Metal后段实际呈现应分别观察。

## 六维健康

稳态选取最后一次freeze增长后54个完整RTC窗口，与display按完全相同的sampledAtMonotonicMs配对，共54.368秒。

| 维度 | 结果 |
| --- | --- |
| 网络健康 | 全段RTT峰1258ms、末103ms；累计视频received127121/lost716，约0.56%。稳态lost正增1、回补−1、净增0，NACK仍增加5403；音频独立lost/jitter/late计数待补证。 |
| 恢复链健康 | freeze12次共10.125秒，最后增长seq388；稳态PLI增量0，音频生命周期恢复0。receive ReferenceChain、cleanAnchor与逐重传事实属于现有观测缺口。 |
| Media supply | 稳态视频解码1629帧；末decoder为VideoToolbox，pending0/discardedDecode1。音频每窗bytes持续增加，实际驻留从秒级下降。 |
| Steady supply | 解码29.962FPS，原帧实际呈现29.944FPS；音频54.368秒完整窗口内最低201.346ms，持续高于同期目标。 |
| Submit/present长尾 | 视频GPU完成P95/P99为2.318/3.624ms；实际drawable呈现P95/P99为24.983/25.543ms。音频设备实际回调/播放长尾待补证。 |
| 帧供给delta | 稳态原帧submit/GPU complete/drawable均1628；生成帧全段8提交/8呈现。视频计数配平，音频原始供给/伸缩/播放样本闭环待补证。 |

## 建议与验收

1. 优先以 `audioJitterBufferFastAccelerate=true` 做单变量对照，记录实际配置读回；保持默认ADM、20ms I/O及现有播放权威。追赶收益与音乐/环境音的听感需要同一轮验证。
2. 在当前1Hz采集入口增加音频 packetsReceived/lost/discarded、jitter、totalSamplesReceived、concealedSamples/events、removedSamplesForAcceleration、insertedSamplesForDeceleration，字段支持情况逐项显式记录。这样可以区分网络残余、补偿和SDK实际追赶。
3. 增加共同播放时间线观测：SDK同步分组/有效sender report、可用的estimatedPlayoutTimestamp及其时钟含义、原帧媒体时间到实际drawable呈现；最终偏差用同一声画动作的物理短测确认。

下一次同设备、同游戏、同网络与视频设置做一轮约90秒短测，包含起播和一次短扰动。重点比较扰动后的实际缓冲回落时间与actual−target、补偿率、声音连续性和原帧呈现长尾；追赶开关的收益由实测数据判定。

本轮交付为诊断与证据归档，运行时代码保持当前版本。最小数据、源码指纹、文档链接和diff冒烟见 [validation.json](validation.json)。临时文件及构建产物创建数为0，数值、门禁、源码与诊断证据保留；输入路径现状及清理核验见 [cleanup.json](cleanup.json)。
