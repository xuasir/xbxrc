# Home 串流：1440p 源、超分与 60→120 帧生成

**成功串流约 153 秒后由关机操作正常结束。稳定段实际为 73.53 FPS，其中原帧 58.47、生成帧 15.06 FPS；生成候选的处理预算与呈现相位是主要优化方向。**

## 范围与门禁

- 输入：[runtime-trace-ios-1796808217249-4.jsonl](/Users/guo.xu/Downloads/runtime-trace-ios-1796808217249-4.jsonl)，SHA256 `096965276b7e6c23c8dd6912adc5584d9959040927d129509104f8d21bd42c13`。
- 单 App 会话，包含两次 Home 连接尝试；schema v3、dev profile，1817 行，连续 `seq=1087..2903`。北京时间 2026-12-09 **17:23:37.251—17:35:36.980**，文件跨度 719.729 秒。设备 `iPhone18,2`，OS 27.3。
- 成功尝试 operationId 为 `01BDB289-8DD0-4DB2-A084-7439A1D566D2`，generation=7、peerEpoch=3、videoGeneration=3、renderEpoch=1。RTC/display 各 156 份快照，监督快照 152 份。
- 官方 `--strict --require-flow all`：**FAIL，exit 2**，共 8 项启动/认证恢复/库页/缓存/目录/呈现覆盖锚点缺失。首行 `fileOpened(reason=filesCleared)` 说明从 App 会话中段开始记录。
- 完整行解析、schema、序号、隐私、文件预算违规各为 0；尾行截断 0。官方 App/library 配对规则 evaluatedStarts=0；串流两次尝试另按 operationId 和终态检查。

[完整统计与逐窗 delta](analysis.json) · [官方门禁](gate-summary.json) · [字段解释的源码指纹](source-semantics.json) · [最小验证与清理](verification.json)

## 最小时间链

| seq / tsMs | 北京时间 / 首视频相对时间 | 事件与事实 |
| --- | --- | --- |
| 1087 / 1796808217251 | 17:23:37.251 | trace/fileOpened，清理旧日志后开始记录 |
| 1088 / 1796808221883 | 17:23:41.883 | settings/streamingSettingChanged，xhome_resolution=1081 |
| 1095 / 1796808228060 | 17:23:48.060 | 首次 streamLaunchStarted，generation=5 |
| 1121—1124 / 1796808289870—1796808289872 | 17:24:49.870 附近 | hostRegistrationRetryExhausted，waitingSessionReady / Provisioning，hasPeerRuntime=false |
| 1143 / 1796808761477 | 17:32:41.477 | 第二次 streamLaunchStarted，generation=7 |
| 1173 / 1796808770468 | −6.875s | peerRuntimeConfigured，请求 1920×1080，preventResolutionDrops=true，码率上限 80Mbps |
| 1267、1268 / 1796808777343 | 0s | firstVideoFrame；实际源 2560×1440，光流工作尺寸 1920×1080 |
| 1271—1273 / 1796808777346 | +0.003s 附近 | 光流 ready；surfaceRevision 7→8 后重新准备 |
| 1284 / 1796808778199 | +0.856s | steadyMediaObserved，presentationActive=true |
| 1303、1312 / 1796808780246、1796808781252 | +2.902、+3.906s 采样 | 收到/解码累计保持 70，frameSupplyDelta=0；视频接收包继续增加 |
| 1323、1336 / 1796808782252、1796808783248 | +4.907、+5.905s 采样 | 收到/解码新增 16、60；drawable 原帧计数随后恢复增长 |
| 1457 / 1796808792692 | +15.350s | 源切为 1280×720，光流工作尺寸 720p |
| 1500 / 1796808796144 | +18.802s | 源恢复 2560×1440，光流工作尺寸 1080p |
| 2858 / 1796808927837 | +150.494s | streamControlInvoked，action=powerOff |
| 2879、2880 / 1796808929746 | +152.403s 采样 | 最后一组 RTC/display 快照 |
| 2885—2889 / 1796808930282—1796808930310 | +152.939—152.967s | consolePowerOffAccepted → succeeded → terminalSelected(reason=user.stop) |

快照相对时间使用 `sampledAtMonotonicMs`，其他事件使用墙钟时间或事件 `sourceMonotonicMs`。RTC/display 通过 `sampleId` 对齐，避免把日志输出时刻视为视频发生时刻。

首次连接从启动到失败约 **61.81 秒**，错误为主机注册重试耗尽，失败阶段在 WebRTC 创建之前。成功连接从启动到首视频约 **15.87 秒**；首次失败的底层注册请求细节需要相应控制服务日志。

## 实际分辨率与超分

日志设置为 **1080p HQ（1081）**，peer 请求为 **1920×1080**；收到的视频主要为 **2560×1440**。60 FPS 由 RTP 间隔约 16—17ms、cadence 的 60 FPS 投票和解码计数支持。1440p 对应实际视频源，1080p 对应请求参数及高分辨率段的光流工作纹理。

视频源在首视频后 15.350 秒降到 720p，约 **3.452 秒**后恢复 1440p。`preventResolutionDrops=true` 是客户端配置事实；源尺寸事件仍记录这次上游尺寸变化。变化前 RTT 385ms、实际 jitter buffer 113.22ms、freeze 累计上升，支持自适应变化与网络压力同步；具体编码端选择原因需要发送端证据。

超分输出 **2346×1320** 只出现在 720p 段的 3 份快照。1440p 源的快照中增强输出尺寸为空；与字段匹配的源码按显示区域实际放大比例 `scale > 1.01` 启用空间超分。当前屏幕视频区域高度约 1320px，1440p 原帧按标准呈现路径处理；720p 原帧执行空间放大。

`generatedSuperResolutionDegraded=true` 出现 9 份快照，首次记录于 +17.959 秒、恢复 false 于 +26.980 秒。该标志仅描述生成帧的超分准入，原帧超分保持独立口径。生成帧在 1440p 源段以 **1920×1080** 纹理输出；720p 源段以 720p 工作纹理生成，生成帧空间超分的逐帧输出尺寸和独立耗时缺少单独采样。去色带全程关闭。

## 真实上屏收益

| 统计口径 | 原帧 FPS | 生成帧 FPS | 合计 FPS | 解码 FPS |
| --- | ---: | ---: | ---: | ---: |
| 首视频至最后采样，152.403s | **56.30** | **15.23** | **71.53** | — |
| 首视频 30 秒后，121 个完整窗口 / 121.416s | **58.47** | **15.06** | **73.53** | **59.55** |
| 前 15 秒完整窗口，14.105s | 41.05 | 11.63 | 52.68 | 46.58 |

第一行以最后实际上屏累计计数除以首视频至最后采样时长。稳定段只纳入 startSec≥30 的完整同周期窗口；源尺寸在这段保持 1440p。机器统计的 `allVideo` 为 152 个共同采样窗口，包含首视频前 193.8ms，因此其合计为 71.44 FPS；表格使用明确的首视频时长口径。

稳定段一秒合计 FPS **P50=70.32、P95=96.47、max=116.69**，121 窗中 17 窗达到 90 FPS、1 窗达到 110 FPS、3 窗低于 50 FPS。60→120 模式持续工作，真实上屏平均收益约增加 15 张生成帧/秒；持续 120 FPS 需要更高候选供给与更稳定的调度。

最终原帧提交 / GPU 完成 / drawable 实际上屏为 **8588 / 8588 / 8581**；生成帧尝试 / ready / 提交 / 实际上屏为 **2661 / 2540 / 2325 / 2321**。原帧上屏 / 解码为 **96.79%**；生成尝试→实际上屏为 **87.22%**。mailbox 覆盖 228，入口 ingressCoalesced 44；两者属于不同处理阶段。

## 插帧损失与呈现相位

**主要损失发生在候选处理启动前。** cadence observation=8816，eligible=8720，rejected=96；全观察计数完整对齐：

`8816 = 2661 尝试 + 5416 预算不足 + 427 前原帧目标顺序 + 203 前原帧身份 + 92 cadence + 11 deadline + 6 warmingUp`

预算不足 5416 次，占 eligible 的 **62.11%**；前原帧目标顺序与身份拒绝合计 630 次，占 **7.22%**。warmingUp 同时参与学习与可用候选准备，按全 observation 对齐可保留真实阶段口径。

尝试后的提交前丢弃 **336 次＝deadline 326＋newerOriginal 10**，正好等于 attempted−submitted。生成 GPU failure=0、生成 drawable unavailable=0；missing presentedTime=2，提交与实际呈现之间最后剩余差 4 张也包含结束采样时仍在途的候选。

稳定段每份快照的最近候选，剩余时间 P50/P95 为 **6.562/6.828ms**，要求预算为 **6.250/10.394ms**，最大要求 **14.430ms**；122 份快照中 73 份记录 remaining≤required。此处是每秒最近候选采样，完整跳过比例以累计 5416 次为准。+56.074s 的 seq1823 中，解码约 60 FPS、RTT 12ms、丢包 delta=0，同时剩余 **5.050ms**、要求 **11.269ms**，生成帧 delta=0、原帧仅 33 FPS，显示侧最近原帧距采样约 474ms。网络稳定阶段也存在本地节奏长间隔。

**呈现目标存在持续正偏差。** 最后生成帧实际请求→上屏 **18.530ms**，目标提前量 **8.333ms**，实际晚于目标 **10.197ms**；最后原帧实际晚 **10.031ms**。字段匹配源码将高帧率相位提前量封顶在 8.333ms，并将 timeline advance 封顶在半个源间隔，与当前残余偏差一致。

最后有界样本中，原帧 / 生成帧目标偏差 P95 为 **+8.565 / +12.928ms**，生成帧准时上屏仅 **1/2321＝0.043%**（±1ms 门槛）。稳定段每秒最近呈现样本的原帧/生成帧偏差中位数为 +5.523/+8.848ms；最近样本可重复，逐帧误差以累计计数和有界 timing 窗口为主要依据。建议联动调整相位补偿、目标重锚与候选处理余量，保留前原帧→生成帧→当前原帧的顺序合同。

## 网络、恢复、帧供给与长尾

**网络健康：** 最终收到/解码 **8866/8866**，RTC framesDropped=0；视频接收包 **314821**、丢失 **773**，累计丢包约 **0.245%**；NACK=140、PLI=3、FIR=0。UDP、IPv4、local prflx / remote srflx，观察到直连候选组合。稳定段 RTT P50/P95 **19/26ms**、jitter **5/8ms**、实际 jitter buffer **6.228/10.126ms**，丢包约 **0.027%**、码率中位数 **26.17Mbps**。target jitter buffer P95 为 **93.02ms**，该字段与实际驻留时间独立解释。

**启动压力与完整帧供给：** 前 15 秒完整窗口丢包约 **6.29%**，RTT 最高 **392ms**，实际 jitter buffer 最高 **322.95ms**。seq1303、1312 连续两个约一秒窗口收到/解码 delta 均为 0、累计保持 70，包接收继续增长；seq1323 恢复 16 张完整帧，随后 seq1336 增加 60 张。该链支持接收/完整帧供给停滞参与启动冻结，具体重组和参考帧可用性需要 receive 侧证据。

**steady supply：** seq1284 记录稳定媒体；首视频 30 秒后的 121 个完整窗口 frameSupplyDelta 均为正，平均解码 59.55 FPS，局部窗口仍出现较低供给。最终 RTC freeze **11 次 / 6.643 秒**，其中 **6.176 秒**已在首视频约 16.96 秒时累计；后续 +79.159s 增加 0.467 秒。RTC freeze 为解码视频源口径，drawable 实际上屏间隔使用独立统计。

**恢复链健康：** 152 份监督快照中 displayRecoveryReason 均为 displayHealthy，displayRecoveryActive、connectionRecoveryActive、decodeRecoveryEligible 均为 false；peerEpoch=3、videoGeneration=3、renderEpoch=1 保持。启动阶段 displayAge 最大 2618ms，启动 stallThreshold=8000ms；后续正常状态阈值为 1500ms。成功尝试终态明确为关机操作后的 user.stop。ReferenceChain、RecoveryLedger、cleanAnchorCommitted、DisplayStable 缺少本文件事件锚点，恢复结论限定于当前 iOS 监督合同。

**submit/present 长尾：** 最后原帧提交→GPU 完成 P50/P95/P99 为 **1.793/4.514/5.453ms**；提交→实际 drawable 上屏为 **27.752/32.182/32.666ms**。生成帧提交→实际上屏 P95/P99 **24.914/25.501ms**；全部原帧＋生成帧显示间隔 P95/P99 **25.002/33.336ms**。120Hz 目标每 8.333ms 一帧，当前尾部仍存在跨越多个刷新周期的显示间隔。glass-to-glass 与输入到画面的真实延迟缺少对应时间锚点。

**生成成本：** 1080p 光流末窗 totalGPU P95/P99 **6.563/7.317ms**，sourceToReady **6.484/6.856ms**；processingQueue P95 **0.087ms**。总 GPU 耗时已经接近 120Hz 的 8.333ms 刷新间隔，候选剩余预算还受排队、获取 drawable、目标相位与原帧调度共同限制。各阶段分位数来自独立样本，按各自口径解释。

音频额外记录 2 次 audioPlayoutGlitchDetected；该计数与视频冻结独立。

## 预算、隐私、证据边界与建议

原始文件 **2289788 bytes / 2.184 MiB**，dev 单文件上限 32MiB、保留配置 6 份；pressure notice=0，首行队列/存储/重要级别丢失计数均为 0。writer queue delay P95/max **6.807/17.230ms**。Downloads 中这一份输入验证文件大小；设备原始滚动目录 retention 需要原目录证据。隐私扫描违规 0。

字段解释使用匹配当前 trace 合同的 Git index 源码，并保存 blob/SHA256；日志缺少构建指纹，源码只支持解释机制。超分/插帧图像伪影、持续原生 1440p 生成纹理，以及热状态、功耗和真实操作延迟，需要对应图像或设备测量。

推荐优先**联动修正呈现相位与候选时间预算**，再评估 1080p 光流工作成本。后续采用同机同场景 60 秒对照，比较原帧保留、生成帧/秒、准时上屏比例和真实上屏 P95；同时用 720p 光流工作尺寸作成本对照。1440p 源设置与实际源、原帧超分与生成帧超分分别记录。

## 最小验收与清理

本轮仅分析日志并归档数值证据。最小验收核对原始指纹、1817 行及连续序列、两次连接终态、cadence/丢弃计数恒等式、121 个稳定窗口和最终呈现计数口径。

本轮临时目录为 `/private/tmp/xbxrc-ios-home-trace-1796808217249-4-1rxktuok`，存放官方门禁中间输出及用于解释字段的源码快照。完成验证后清理该目录，保留用户原始日志和本目录最终证据；清理结果见 verification.json。
