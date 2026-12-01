# 最新日志深入追查

2026-12-01修复收口：采样告警及Worker退出观察问题已修复，音频target/min与补偿delta生产观测已补齐；[实现与验证证据](../2026-11-30-pc-trace-sampling-worker-stop-fix/README.md)。

本轮明确定位采样告警的时序问题与Render Worker退出订阅丢失，音频长尾拆成目标缓冲维持和样本加速追赶两段。视频断供的直接证据定位在接收/帧供给阶段；远端发送与传输路径的细分责任继续需要包序列或发送端证据。

## 源码资格

按`src-tauri/build.rs::source_fingerprint`的路径集合、排序、长度前缀和SHA256算法重算726个源码/配置文件，结果为`39b5f808166db4b2bc55004e107f270d1c0a16f8e352f1fb5d1bd2bb80597e46`，与日志完全一致。日志git为37e4fb43且workspaceDirty=true，当前HEAD为41dfc65f；源码指纹确认本轮代码检查和定向复现对应实机所测源码。[身份取证](followup-source-identity.json)。

## 1. samplingUnavailable：已定向复现

`browser-playback-trace.ts:304`使用`collecting && at >= nextHealthAtMs + 250`触发告警。`StatsService.sampleNow()`在开始getStats前同步发布pending；`collectionState():346`收到pending便立即tick。条件使用健康发布逾期时长，采样自身耗时单独由collectingAtMs记录。

日志seq1032：上次样本年龄251ms、collection.ageMs=0、observationState=fresh、counter matched、coverage ratio=1，接收/解码59.52FPS。seq1033随后约1ms可见新结果，collectionDurationMs=2、接收/解码15帧。这组事实直接符合“刚开始新采样便告警”的分支。

本轮调用实际模块及既有fixture作一次顺序对照：健康deadline1000ms，最后样本999ms，新采样1250ms开始、1251ms完成。pending先到时立即告警，collection age0、sample age251、fresh、约60FPS、覆盖100%；新样本先到时告警消失。断言全部通过，[定向复现](followup-reproduction.json)。

建议以样本新鲜度与当前采样实际耗时分别判定告警。健康桶逾期继续保留publication诊断，以具体collection deadline资格进入采样不可用告警。

## 2. 音频长尾：高目标维持约10秒，再追赶约21秒

从同一音频身份的累计值差分计算：`delta(jitterBufferDelay/TargetDelay/MinimumDelay) × 1000 / delta(jitterBufferEmittedCount)`，按250ms原始样本记录实际、目标及最小缓冲。

| 时刻/原始seq | 事实 |
| --- | --- |
| 21:53:53.706 / 636 | 音频实际49.23ms、target/min40ms；RTT4ms |
| 21:53:53.957 / 647 | RTT已升31ms，早于主要video freeze |
| 21:53:54.214–54.712 / 679–691 | 音频到包14→6→20，jitter升12–17ms；concealed delta1680、1990、6392，target/min升67→100→207ms |
| 21:53:54.967 / 704 | 音频实际220ms、target/min260ms |
| 21:53:55.974 / 731 | 视频重新接收/解码10帧，音频实际269.17ms、target/min260ms |
| 21:53:57.232 / 769 | RTT已回5ms，音频实际及target/min均280ms |
| 21:54:06.052 / 1033 | target/min降至100ms，实际仍260ms |
| 21:54:07.565 / 1072 | 首次恢复后removedSamplesForAcceleration增加120，进入可见加速追赶 |
| 21:54:25.205 / 1543 | target/min降至40ms，实际100.71ms |
| 21:54:27.220 / 1599 | 原始样本实际72.5ms，首次回到80ms以内 |

视频seq731恢复到target/min100ms共10.078秒，期间removed/inserted delta均0、音频丢包0、jitter中位数4ms。随后到实际≤80ms共21.168秒，removed累计9453样本，按48kHz对应约196.94ms的时间尺度；插入0、音频丢包0、jitter中位数4ms。高目标维持与低速追赶共同形成长尾。[全样本](followup-samples.json) · [阶段统计](followup-audio-phases.json) · [原始累计值锚点](followup-anchors.json)。

本轮细化前轮口径：250ms原始样本首次≤80ms距视频恢复31.246秒；1秒健康桶首次≤80ms仍为seq1615、32.002秒。两者按各自采样窗口解释。

`AudioEffectsService`本次走direct-browser；现有业务恢复消费play/context/轨道生命周期，state=ready时通常直接结束恢复检查。音频jitter buffer调节由WebRTC媒体栈负责，target/min在代码中作为统计读取。本轮target和minimum共同抬升，支持接收侧缓冲目标变化；A/V playout时间戳缺证，内部估计器的具体分支继续保留推测资格。既有RFC明确规定浏览器同步及缓冲归现有WebRTC/媒体栈，下一步优先把target/min及inserted/removed差分补入健康桶并观察受控复现。

## 3. Render Worker停机记录：订阅释放顺序已定位

`browser-runtime.ts:1001`执行clearClientSubscriptions，`:1013`随后currentClient.close；close经SessionService和MediaService销毁播放资源。`render-worker-host.ts:383–394`异步等待Reader停止，发stop后等Worker回执或250ms deadline，`retireWorker():407`最终发rendererExecutionStopped。

该事件经PlaybackService的rendererExecutionNotifier进入media.resourcesObserved，而runtime对应订阅已经移除。因此日志保留Main资源归零和输入neutral接受，Worker最终stop ACK、held frame、GPU object观察缺失。修复入口是将当前退出代次的最终资源观察保留到异步stop完成，并以独立终端结果收口。

## 4. 视频断供：接收阶段证据与受控入口

第一次异常前RTT4→31ms；audio到包节拍波动及concealment与视频供给下降同窗。seq711/715/720视频包/字节/帧delta0、lastPacketReceivedTimestamp保持不变，audio各接收12/14/12包，candidate-pair继续推进约1801/2162/1730字节。getStats周期仍约250ms、单次采集0–2ms，输入及Worker观察继续发布；Reader等帧1033ms后转移1ms、消费2ms。证据把主要等待定位到视频接收供给之前。

首次断供没有可见视频丢包计数增长；后一事件有440丢包及440重传接收，两者分别保留来源资格。业务local-stall恢复要求持续入流及足够帧龄；成熟阶段最短stall threshold为1500ms，本次主要单段freeze1033ms且存在零供给，符合现行门限边界。日志没有localStallObserved/recoveryAction执行事件。

第二次事件存在明确操作关联：seq2956在21:55:18.824完成pressNexus，seq2973于21:55:19.169开始freeze，间隔345ms；随后seq3005视频丢包440、重传接收440，音频丢包4。当前证据支持把远端Xbox菜单切换作为复现入口，具体因果需要“稳定播放”和“按Xbox键”同配置采样对照、RTP序列/到达时间及发送端信息。

六维健康资格继续采用前轮epoch1连续桶：网络、Browser公开统计恢复、media supply、steady supply、frame delta五项PASS，submit/present长尾FAIL。新取证细化异常时序与音频恢复阶段。

## 验收与下一步

本轮执行一次采样告警定向复现，以及一次原始差分/锚点/本地链接证据冒烟；结果见[followup-checks.json](followup-checks.json)。本轮gzip直接在内存读取，最终取证文件归档；前轮专属解压目录已清理。

建议先修采样告警条件和退出最终订阅两处明确代码问题，再补齐音频target/min与加速差分健康证据；音频回落与按Xbox键后的断供沿现有WebRTC/媒体栈做受控复现。
