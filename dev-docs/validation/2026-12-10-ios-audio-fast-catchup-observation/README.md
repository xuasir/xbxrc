# iOS 快速追赶与音频播放观测

2026-12-10。工程完成，真机效果待新包短测。用户明确授权开启快速追赶、保持20ms I/O，并补齐补偿、加速和音画播放时钟观测；本轮沿既有M137、默认ADM和1Hz统计入口实施。背景见[音频缓冲诊断](../2026-12-10-ios-audio-buffer-sync-review/README.md)。

## 行为与代码

- [StreamingAudioOutput.swift](../../../iosapp/XBXRC/Platform/Streaming/StreamingAudioOutput.swift:5) 对新建PeerConnection设置 `audioJitterBufferFastAccelerate=true`。[LibWebRtcRuntime.swift](../../../iosapp/XBXRC/Platform/Streaming/LibWebRtcRuntime.swift:749) 在创建前应用；peerRuntimeConfigured 从实际PeerConnection配置读回快速追赶和maxPackets。默认ADM继续使用16-bit mono / 48kHz / 20ms首选I/O，设备生命周期与健康路由处理沿原实现。
- [StreamingAudioPlayoutStatistics.swift](../../../iosapp/XBXRC/Platform/Streaming/StreamingAudioPlayoutStatistics.swift) 使用固定字段白名单保存各音频RTP流的累计计数，在同一身份、有效时间、最长1500ms的窗口中计算差分；多流按样本总量加权，缺失字段保持null，普通累计计数回退使对应差分未知，packetsLost支持负增量回补，求和/差分均保护溢出。
- [StreamSessionActor.swift](../../../iosapp/XBXRC/Platform/Streaming/StreamSessionActor.swift:789) 将补偿、伸缩及SDK播放时钟随原rtcHealthSnapshot发布；采样保持1Hz，当前RTP/SDK采集循环与既有actual/target/minimum继续复用。

## 新增字段

| 位置 | 字段 | 口径 |
| --- | --- | --- |
| peerRuntimeConfigured | audioJitterBufferFastAccelerate、audioJitterBufferMaxPackets | PeerConnection配置读回。 |
| rtcHealthSnapshot | audioPacketsReceived、audioPacketsLost、audioPacketsDiscarded | 音频独立累计包计数；同时提供各自Delta。 |
| rtcHealthSnapshot | audioTotalSamplesReceived、audioConcealedSamples、audioSilentConcealedSamples、audioConcealmentEvents | 累计样本/补偿事件及Delta。 |
| rtcHealthSnapshot | audioRemovedSamplesForAcceleration、audioInsertedSamplesForDeceleration、audioJitterBufferFlushes | SDK实际加速删除/减速插入及缓冲flush累计值和Delta。 |
| rtcHealthSnapshot | audioConcealedRatio、audioAccelerationRatio、audioDecelerationRatio | 同窗相应Delta / totalSamplesReceivedDelta；分母0或字段缺失时null。 |
| rtcHealthSnapshot | audioStatisticsStreamCount、audioStatisticsWindowMs、audioJitterMs | 流数量、有效差分窗、已观测音频流最大网络jitter毫秒。 |
| rtcHealthSnapshot | audioEstimatedPlayoutTimestampMs、videoEstimatedPlayoutTimestampMs | 固定M137导出的SDK估计媒体播放NTP毫秒，原样保留单位。 |
| rtcHealthSnapshot | sdkPlayoutClockReference、sdkPlayoutClockState | 明示时钟来源；bothObserved / audioOnly / videoOnly / unavailable / ambiguousStreams。 |
| rtcHealthSnapshot | sdkAudioMinusVideoPlayoutMs | 单音频、单视频且双方时钟有效时的audio−video估计差；负值表示音频估计媒体播放位置落后。 |

所有字段均为固定标量或状态字符串，RTP流标识只参与本地窗口配对。配置记录为起播低频事件，秒窗观测沿现有快照发布。

SDK源码表明estimatedPlayoutTimestamp只在音画同步条件满足时提供，并直接导出estimated_playout_ntp_timestamp_ms；相关time origin TODO由固定SDK保留。本轮显式标为SDK估计NTP毫秒，Metal实际上屏继续使用displayHealthSnapshot的drawablePresentedTime与同组sampleId。SDK估计差用于诊断，实际扬声器/屏幕的物理同步由真机短测确认。[固定版本字段依据](sdk-statistics-contract.json)附commit、源文件哈希和行号。

## 最小验证

5项正式测试方法在Apple XCTest主机运行通过，生产观测源码、trace value定义和测试方法体原样使用；主机runner适配@objc发现、XCTestSuite及Xcode框架/运行时路径。覆盖完整窗加权、负丢包回补、多流、身份替换、断档、计数回退、缺字段、停供、溢出，以及NTP毫秒、符号、无效/多流时钟状态。见[测试摘要](host-test-summary.json)、[结果](host-smoke.txt)与[执行清单](execution-manifest.json)。

一次generic iOS build-for-testing通过，约33.95秒；新增真实Peer配置读回与默认20ms/mono/48kHz回归进入正式测试包。该原生用例本轮完成编译，设备执行接续真机验收。工程15条源码警告位于已有其他模块，本次改动文件警告为0，见[编译摘要](ios-build-summary.json)与[警告摘要](build-warning-summary.json)。

Swift格式、project.pbxproj、源接入/观测边界、文档链接和diff冒烟见[validation.json](validation.json)。主机环境首次缺少XCTest搜索路径、Apple runner入口和SwiftSupport运行时库的诊断已保留；适配后5项测试0失败，工程编译完成一次。

## 清理与接续

本轮临时根目录、DerivedData、xcresult、编译日志、主机runner/可执行文件和module cache按清单清理；SDK字段依据、必要编译/测试摘要和失败诊断保留。过程和空间核验见[cleanup.json](cleanup.json)。

新包使用同设备、同游戏、同网络和视频设置连续约90秒，包含一次短暂扰动；核对实际缓冲actual−target与回落时间、补偿率、加速样本增长、声音连续性和原帧实际呈现长尾。sdkPlayoutClockState先确认字段可用，再联合SDK估计差与实际声画动作判定同步效果。
