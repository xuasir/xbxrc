# 2026-11-30 最新可用桌面日志复核

[继续追查结果](followup.md)：采样告警已定向复现；源码指纹匹配；音频长尾分为约10秒目标维持与约21秒追赶；Worker最终观察订阅顺序已定位。

稳态视频提交接近60FPS，当前主要体验问题是短时视频接收供给停顿及其后的音频缓冲回落长尾。整段健康验收为FAIL，失败集中在submit/present年龄。原始帧计数、网络统计及Reader时序共同支持供给停顿的判断；远端发送停顿与传输路径扰动的具体贡献仍需发送端证据。

## 范围与证据

- 经用户确认，分析2026-11-26 21:53:03.517–21:55:27.459（Asia/Shanghai）的最新可读取桌面归档；实际串流109.090秒，整份日志143.942秒、3175行、8,430,352字节。
- Browser debug，git `37e4fb43`，dirty tree；dev profile。Home串流2560×1440/60FPS，USM锐化3、SR关闭，输出2994×1684；视频`worker-direct`、输入`input-worker`。
- 原应用日志目录已消失，原始证据使用[完整gzip归档](../2026-11-26-pc-latest-log-1795701183517/runtime-trace-1795701183517-1.jsonl.gz)。解压SHA256为`b798d2c33ee73acf83cbe50abc49d97407ad63e6cf22bc810226e2d88a956497`。
- [facts.json](facts.json)为本轮从原始数据重算的指标；[evidence-anchors.json](evidence-anchors.json)保留精简原始锚点。[trace-summary.json](trace-summary.json)、[production-health.json](production-health.json)、[browser-behavior.json](browser-behavior.json)为本轮一次运行的分析输出。[manifest.json](manifest.json)及[checks.json](checks.json)记录临时路径、冒烟与清理。

## 六维健康

判断采用配置完整的`observationEpoch=1`连续production健康桶：104行、104.060秒，publication覆盖99.04%、media valid覆盖98.84%；其余dev采样窗口按各自资格保留。

| 维度 | 判断 | 主要证据 |
| --- | --- | --- |
| 网络健康 | PASS，保留瞬时扰动 | 稳态RTT中位数5ms、jitter6ms；整段视频丢包440包、0.1483%；末次扰动1秒桶丢包15.86% |
| 恢复链健康 | Browser公开统计PASS | 累计PLI2、FIR0、NACK1、关键帧解码8；两次供给事件后继续播放。Native ReferenceChain为UNSUPPORTED |
| media supply | PASS，保留断供窗口 | 整段健康桶received/decoded均58.517FPS；稳态两者均59.896FPS，累计6078/6078帧 |
| steady supply | PASS | 稳态videoPresent59.912FPS、rendererSubmit59.881FPS；rVFC55.743Hz，263次多帧推进伴随正常呈现推进 |
| submit/present长尾 | FAIL | seq730窗口maxSubmitAge844ms、maxVideoPresentAge925ms；稳态窗口最大值25/33ms，上传与绘制所报P95/P99均1ms |
| 帧供给delta | PASS | 累计received→decoded→read→delivered→submit为6078→6078→6074→6072→6072，Reader overwrite2；framesDropped、stale、rateLimit、submit failure均0 |

稳态窗口为21:54:10.838–21:55:14.882，64.044秒，health seq1183–2817。按非重叠counter覆盖累加，3836帧接收/解码、3835帧提交，submitted/decoded为99.974%。read→submit保留窗口所报P95/P99的中位数为2/3ms，所报最大值3/5ms；receive→submit为1/1ms。各保留窗口存在重叠，这些分位数表示窗口统计的中位数。异步采样端点解释少量帧计数差。

## 最小时间线与异常归因

1. **启动成功。** seq224收到并设置远端answer，距peer绑定约3.943秒，选择H264 constrained-baseline。seq245连接完成；seq255/256在连接后约724ms记录首次解码及浏览器首次呈现。getStats在seq267/268较晚确认解码3帧、关键帧2帧。回调与采样各用其观察锚点；浏览器呈现里程碑具有媒体层资格。
2. **21:53:54附近开始视频供给扰动。** seq655诊断已观察103ms的Reader等待；seq657（21:53:54.208）打开callbackGap episode，随后升级为supplyDeficit、submitDelayed、freeze。seq711/715/720的包、字节、接收帧、解码帧delta全部为0，音频包仍推进。seq738保存frameSequence889的原始时序：Reader等帧1033ms，转移1ms、消费2ms，时钟uncertainty2.5ms；这将主要延迟定位在帧供给等待。seq731恢复接收/解码10帧，单次freeze计入1.033秒；前三次freeze合计1.728秒。seq837结束episode，5.290秒包含稳定确认过程。
3. **21:54:06.051采样可用性告警。** seq1031触发samplingUnavailable；seq1032上次样本年龄251ms，邻近桶received/decoded59.52FPS、videoPresent60.85FPS、freeze delta0，submit/present年龄10/4ms。seq1033约1ms后完成新样本，253ms内接收/解码15帧。高置信判断为采样完成与告警发布的时序竞争。1.007秒episode单独作为观察可用性窗口。
4. **21:55:19.169短时供给与网络扰动。** seq2997的255ms窗口仅接收/解码3帧，freeze增加213ms。seq3005随后的250ms窗口packetsLost增加440、NACK增加1、retransmittedPacketsReceived增加440，接收19帧、解码18帧；seq3010再次接收/解码15帧。seq3036保存frameSequence5864的103ms Reader等待，转移/消费各1ms。重传与解码推进支持修复起效；逐帧修复时效继续缺证。
5. **21:55:22.889主动退出。** seq3137终端summary确认4次freeze、总计1.941秒；三个episode合计7.302秒包含恢复确认和采样告警。seq3138主线程renderer/Reader/retained frame/video/audio/context/node归零，seq3139输入neutralAccepted=true、pendingInputs/pendingFeedback0。seq3153退出清理409ms且flushed，seq3166页面清理28ms，ending PASS。

首次视频长停顿伴随音频concealment；音频jitter buffer峰值280ms，seq1615（21:54:27.976）首次回到80ms以内，为70ms，距视频seq731恢复约32.002秒。退出末窗56.67ms；累计concealment5次、concealed ratio0.2946%，audio state ready、recoveryAttempts0。该统计提供WebRTC音频缓冲证据，实际播放延迟及听感需要实机观察。

## 能力、缺证与报告口径

`trackingSource=videoFrameCallback`；source FPS直接估计因mediaTime增量资格缺证，源节拍采用received/decoded事实。累计callbackGaps5、presentedJumps454，最大回调间隔1033ms。稳态callback gap delta0、jump263、实际framesDropped0；批量呈现推进与稀疏回调并存。renderFrameDropped、renderBackpressureChanged、renderCauseClassified独立事件均0；本轮采用production健康桶和实际供给counter归因。

pictureRecoveryTransition、pictureRecoveryBlockerObserved、videoIngressTermination、firstFrameLatencyObserved、receiveFeedbackDecision及keyframeRequestOutcome均0，符合Browser路径能力范围。PLI是否合并/抑制、usable IDR逐请求配对、cleanAnchorCommitted/DisplayStable、建链成功率、NACK有效率、repairability连续性和综合恢复评分按UNSUPPORTED或INSUFFICIENT_EVIDENCE记录。总结器在零原生事件时给出的0评分按缺证处理。

GPU timer query为unavailable，fence提供完成观察upper bound，物理scanout为UNSUPPORTED。Render Worker独立停机事件`renderExecutionStopped`为0；当前`browser-runtime.ts`的destroyClient在close前clearClientSubscriptions，而`render-worker-host.ts`的retireWorker异步发布停机观察，代码顺序支持订阅过早释放的解释。主线程清理及输入关闭有证据，Worker最终GPU/frame计数继续缺证。input报告还将退出operationId7记录为incomplete，具体退出完成由executionCleanupObserved确认。

自动报告同时消费135个dev interval和109个production桶，部分时间覆盖重叠，顶层steadyDurationMs205154为报告内部累计；实际串流109090ms，六维结论采用epoch1的104060ms连续段。日志解析、序号与writer/producer loss资格由本轮冒烟核验。

## 建议与验收

优先补齐短时视频断供的发送端/RTP包节拍证据，并检查音频缓冲升高后的加速追赶与回落策略。随后修正samplingUnavailable时序竞争，并将Render Worker最终停机观察保留到异步退出完成。现有视频直连及完整纹理导入在稳态具有近60FPS与低CPU提交成本的证据。

本轮范围为日志分析和证据归档。三份分析报告各运行一次；健康报告及Browser稳定性报告因已记录长尾返回2，分析本身正常完成。完成一次gzip/SHA256、3175行唯一序号、关键原始锚点、六维判断、counter指标和本地证据链接冒烟，清理结果见checks.json。

本轮专属临时目录已清理，删除1个解压文件、释放8.040MiB；目录存在性及可用磁盘空间已核验。原始gzip及最终分析证据保留。
