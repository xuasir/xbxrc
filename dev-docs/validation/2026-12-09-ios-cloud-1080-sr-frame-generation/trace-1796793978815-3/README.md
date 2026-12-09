# iOS 云游戏：1080p 请求、超分与 1080p 中间帧日志分析

插帧吞吐受节奏门禁影响最明显：3954 次已归类入口中，3787 次被 `cadence` 跳过，占 95.78%；163 次生成尝试有 158 张实际上屏，成功率 96.93%。1080p 中间帧生成 GPU P95 为 4.33ms；全程准时上屏计数为 0，原帧与中间帧目标偏差 P95 均约 +16ms。网络前段拥塞、后段供给恢复，而插帧仍长时间跳过。

## 范围与门禁

- 原始文件：[runtime-trace-ios-1796793978815-3.jsonl](/Users/guo.xu/Downloads/runtime-trace-ios-1796793978815-3.jsonl)。1 个会话，1094 行，schema v3，dev profile，1,531,126 字节。
- 北京时间：2026-12-09 13:26:18.816—13:29:22.963；文件跨度 184.147 秒。首次视频在 13:27:04.023，视频观测约 139 秒。
- SHA-256：`4d3fb9405108f81843c17f24b86297eefe3c10143f50fa6dbf583b945988ad82`。
- 严格全流程 gate 为 **FAIL：5 项覆盖缺口**，分别为启动、认证恢复开始/结果、库页出现、库页呈现。首行 `seq=54` 的 `fileOpened.reason=filesCleared` 说明采样从清理日志后的会话中段开始。
- schema、序列、隐私、预算、7 个已评估边界配对均通过；seq 54—1147 连续，完整行解析错误 0，尾行截断 0。云访问、串流启动与首帧均有成功锚点，停止终态位于采样范围之外。
- 文件预算 32MiB、保留上限 6；本文件在预算内，pressure notice 0，首行记录的队列/存储/重要级别丢行累计值均为 0。保留门禁仅覆盖提供文件，原设备滚动目录尚待核验。
- 隐私扫描违规 0。原始文件由用户保留，仓库归档摘要、数值和必要事件锚点。

机器可读证据及全部同周期帧率窗口：[analysis.json](analysis.json)。

## 最小时间链

| 北京时间 | seq | domain / event | 证据与含义 |
| --- | ---: | --- | --- |
| 13:26:39.631 | 90 | ios-streaming / streamLaunchStarted | target=cloud |
| 13:26:54.158 | 128 | ios-streaming / peerRuntimeConfigured | 请求 1920×1080，preventResolutionDrops=true |
| 13:27:04.306 | 230 | ios-streaming / frameInterpolationPreparation | 实际源 2560×1440，工作尺寸 1920×1080，ready |
| 13:27:05.005 | 241 | ios-streaming / steadyMediaObserved | presentationActive=true |
| 13:27:26.493 | 365 | ios-streaming / displayHealthSnapshot | 原帧增强输出开始观测为 2346×1320 |
| 13:27:27.152 | 368 | ios-streaming / runtimeSupervisionSnapshot | displayStalled，显示年龄 1121ms，恢复准入 |
| 13:27:27.156—.165 | 369/370/372 | ios-streaming / displayRecoverySelected → presentationResetAcknowledged → displayRecoveryActionCompleted | actionId=1，renderEpoch 1→2，结果 acknowledged |
| 13:27:30.205 | 395 | ios-streaming / runtimeSupervisionSnapshot | displayRecovered，恢复关闭 |
| 13:27:56.565 | 564 | ios-streaming / frameInterpolationPreparation | 实际源与工作尺寸均为 1280×720，ready |
| 13:28:27.207 | 763 | ios-streaming / displayHealthSnapshot | 周期2合成上屏累计 115，后续保持此值 |
| 13:29:22.855 | 1144/1145 | ios-streaming / rtcHealthSnapshot + displayHealthSnapshot | 解码累计4087，中间帧累计115，cadence跳过累计3351 |

串流相关 operationId 一致，完整值保留在 `analysis.json` 的锚点中；恢复事件通过 actionId=1 进一步配对。

## 尺寸与超分生效范围

请求设置为 1080p；初始化锚点观测到的源尺寸为 **1440p 与 720p**。第一周期生成的中间帧为 1080p，第二周期生成的中间帧为 720p。设置中的 1080p 是工作高度上限，`workSize` 受源尺寸封顶，因此 720p 源产生 720p 中间帧。

源尺寸在插帧初始化时记录。两次准备之间的连续源尺寸、降档时刻和是否经过 1080p，均需要新增解码尺寸变化锚点确认；把第二次初始化时刻直接当作源降档时刻会超出证据。

原帧快照从 seq365 起观测到 MetalFX 增强输出 2346×1320，恢复后 seq384 再次出现并持续。原始 1440p 高于约1320p显示内容高度，当前 `encodeSuperResolution` 的放大比例门禁会直接走标准呈现；低于显示尺寸的输入才进入空间超分。中间帧超分的实际启用与输出尺寸缺少独立快照，`generatedSuperResolutionDegraded=false` 只能证明守卫状态。去色带 active 全程 false，锐化/调色开关缺少本文件证据。

## 插帧成本与显示收益

| 指标 | 周期1：1440p源→1080p中间帧 | 周期2：720p源→720p中间帧 |
| --- | ---: | ---: |
| 尝试 / ready / 提交 / 实际上屏 | 46 / 46 / 43 / 43 | 117 / 116 / 115 / 115 |
| cadence 跳过 | 436 | 3351 |
| 生成 GPU P95 / P99 | 4.327 / 4.442ms | 3.092 / 4.244ms |
| 金字塔 / 光流 / Warp GPU P95 | 1.776 / 1.475 / 1.250ms | 1.577 / 2.061 / 0.654ms |
| 源到 ready P95 / P99 | 6.048 / 7.855ms | 4.595 / 7.483ms |
| 中间帧提交到实际上屏 P95 / P99 | 39.998 / 44.289ms | 40.470 / 42.934ms |
| 中间帧目标偏差 P95 / P99 | +16.046 / +16.177ms | +16.005 / +16.177ms |
| 原帧目标偏差 P95 / P99 | +16.009 / +16.177ms | +16.009 / +16.009ms |
| 准时上屏 | 0 | 0 |

阶段分位数来自各自样本，三项 P95 的和具有独立统计含义。生成 GPU 时长覆盖金字塔/光流/Warp；超分及最终中间帧呈现成本需要独立采集。

处理器 busy 跳过合计 2；预热跳过 2；提交前退役为 previousOriginalUnavailable=4、newerOriginal=1；生成 GPU 失败、drawable 不可用、缺失 presentedTime 均为 0。候选按已尝试集合统计成功率约97%，优先排查范围落在候选准入与时钟相位。

已记录的运行模式均为 30→60。按同一 renderEpoch 的原帧与中间帧实际上屏计数 delta 合并计算，1秒窗口总帧率中位数 **29.744FPS**、峰值 **58.774FPS**；插帧收益集中在短窗口。最后一个中间帧实际时间约13:28:26.847，尾段约56秒仅原帧继续上屏，cadence跳过从1752增长到3351。

准时定义为目标偏差绝对值≤1ms；+16ms偏移同时出现在原帧与中间帧，支持共同呈现相位偏移。完整A→中间帧→B的实际顺序与间隔仍需逐帧身份和时间锚点确认。

## 网络、恢复与帧供给

- **网络健康**：全程RTT P50/P95为102/272ms，最大364ms；jitter P50/P95为31/40ms。最终视频包丢失277、接收11632，累计丢包占比2.326%；NACK=253、PLI=2、FIR=0。视频接收码率中位数约0.543Mbps。
- **前段压力**：13:27:04—13:27:30，RTT中位数258ms，实际jitter buffer P95约595ms、最大854ms；13:27:20一秒仅解码1帧，下一窗口出现59帧补供给。冻结累计最终37次、19.843秒，其中前约26秒已累计约16.287秒。
- **恢复链**：一次显示恢复，1.121秒显示停滞后renderEpoch重置，约3秒进入displayRecovered。peerEpoch与videoGeneration保持1，连接重建和解码恢复保持关闭。ReferenceChain、RecoveryLedger、cleanAnchorCommitted、DisplayStable锚点缺少记录，恢复结论限于当前iOS显示合同。
- **media supply 与 steady supply**：首次稳定媒体锚点seq241；累计收到/解码4087/4087，RTC framesDropped=3。137个有视频的采样窗口frameSupplyDelta均为正，中位数30、范围1—67；持续供给包含批量补供给与短暂停顿。监督网络状态 stable=113、congested=16、warning=2、unknown=6。
- **尾段供给**：13:28:27—13:29:23，RTT P50/P95为98/114ms，jitter P95=32ms，解码时间P95=3.089ms，接收与解码帧率中位数29.363FPS；原帧presentFps中位数29.464FPS。该段网络恢复到稳定区间，插帧计数保持115。
- **原帧呈现长尾**：最后窗口提交→GPU完成P50/P95/P99为5.069/7.502/8.638ms；提交→实际drawable上屏为22.184/30.417/33.045ms。中间帧包含目标调度等待，提交→上屏P95约40ms。最终最近120个全部显示间隔P95/P99为66.673/133.346ms，显示均匀度仍有长尾。
- **帧供给delta**：原帧提交累计3851、GPU完成3849；尾部2帧差包含采样时在途帧。可观测原帧实际上屏下限3840，中间帧158，合计下限3998；入口coalesced累计101、mailbox overwrite累计106，两项包含重叠路径。frameFeedback丢弃解码计数105属于独立关联口径，和RTC framesDropped=3分别解释。

## 原因边界与建议

最高置信结论是 **cadence准入率低、运行期源尺寸发生变化、显示目标存在共同正偏移**。Xbox码率与源质量随网络条件自适应变化，客户端应持续适配当前源尺寸。前段网络拥塞解释了批量到帧、冻结与部分cadence拒绝；尾段稳定供给期间的持续拒绝需要更细的门禁证据。

当前 `StreamingFrameInterpolationCadence.observe` 同时检查90kHz RTP delta（30FPS 2400—3600 ticks）、到达间隔误差≤18ms、连续3次匹配及刷新率；格式、旋转、颜色配置连续性失败也计入cadence。日志提供的聚合计数尚不足以选定具体子原因。

推荐下一轮先补充有界的cadence子原因计数及RTP delta、到达delta、matching/jitter streak、实际刷新率，并记录源尺寸变化；随后校准原帧/中间帧target与presentedTime的共同相位。1080p中间帧GPU预算已有可用证据，下一次对照以真实1920×1080源、同场景开关插帧各一段完成最小验证。

## 验收与清理

本轮为只读日志分析。最小验收核对原文件指纹、JSON完整性、两周期累计与时间锚点，生成机器可读摘要；业务源码保持当前工作区状态。临时目录仅含一次严格gate输出，验收后清理，保留本目录两份最终证据和用户原始日志。

最小验收 **PASS**；本轮临时目录已删除，清理 7,879 字节，剩余临时路径0；结束时可用磁盘约 37.50GiB。

接续诊断已复现生产cadence在稳定RTP、批量交付条件下持续拒绝，并明确Xbox自适应码率/尺寸的处理边界：[深入诊断](../../2026-12-09-ios-xbox-adaptive-cadence-analysis/README.md)。
