# PC 最新日志与近期优化验收分析

2026-12-02。**本地 Worker 渲染、输入交接与新帧率诊断已取得实机证据；主要体验缺口集中在视频入站/接收组帧恢复，以及音频缓冲回落。整轮稳定性为 FAIL，恢复后的短窗口供给重新配平。**

## 样本与计算资格

- 原始日志：`runtime-logs/runtime-trace-1796197920201-1.jsonl`，15:52:00.201–15:54:06.989，共126.788秒、2526行，schema v3/dev。
- macOS Browser **Home** 主机串流；请求2560×1440/60fps，WebGL2 quality USM、锐度3，Render Worker direct和Input Worker启用。输出始终1440p，实际源经历1440p→720p→1440p。
- 构建15:51:44.246，`5e887ac3`/debug/dirty。749个当前源文件按`src-tauri/build.rs`规则复算，源码指纹与运行记录完全一致，覆盖本轮近期优化。
- 运行时会话88.536秒；89条1Hz健康记录，83条前台有效记录、**82.398秒计数覆盖**，全部可见。当前样本覆盖主机连接、串流、菜单和退出；截图、前后台切换、源失活和应用重启记忆保留待验资格。
- `production-health.json`原报告同时合并dev原始采样与1Hz健康桶，报告的`steadyDurationMs=164382`超过原trace时长。正文统一使用健康桶单通道的覆盖和增量，避免重复计数。原报告按配置切分的最长窗口42.074秒，单档连续60秒稳定资格仍为`INSUFFICIENT_EVIDENCE`。

数值与公式见[facts.json](facts.json)，原始事件最小字段见[evidence-anchors.json](evidence-anchors.json)。完整原日志gzip保留在仓库忽略的`runtime-logs/analysis-archive/1796197920201/`；路径、SHA-256和构建身份见[manifest.json](manifest.json)。

## 六维结果

| 维度 | 本轮实测 | 结论 |
| --- | --- | --- |
| 网络健康 | 322条有效RTT样本：中位20ms、P95 109ms、最大125ms；累计残留丢包586/98682≈0.594%，RTX1899包。74秒附近音视频包到达显著下降，随后缺包集中显现；1Hz窗口loss最大44.48% | 尖峰、到包停顿和接收恢复共同构成主要异常证据；整轮网络健康FAIL |
| 恢复链健康 | Browser累计8次freeze、6.878秒，PLI3、NACK64、关键帧解码13；一次显式keyframe动作，后续效果`improved/freshVideoRecovered`，peer/video/render代次均保持1 | Browser公开事实证明恢复并继续供帧；Native ReferenceChain、cleanAnchorCommitted、DisplayStable及恢复有效率为UNSUPPORTED |
| media supply | 同一82.398秒：received4725、decoded4725，均57.344fps；故障窗口两者同步归零 | 解码吞吐整体与实际入站配平；主要停顿发生在完整视频帧形成之前 |
| steady supply | 同窗口videoPresent4732/57.429fps、callbacks3554/43.132Hz、rendererSubmit4707/57.125fps；恢复后1440p短窗提交59.533fps | 独立解码帧交付继续覆盖回调合批；整轮冻结使持续供给验收FAIL |
| submit/present长尾 | 末尾留存256帧upload/draw P95/P99=1ms，receive→submit P95/P99=1ms，read→submit P95=1/P99=2ms；全程历史draw/upload最大9ms。最长submitAge4221ms、提交间隔4252ms与断供重合 | 健康阶段本地处理成本较低，等待新帧主导长尾。GPU fence上界P95=10/P99=14ms；实际GPU timer和物理上屏缺证 |
| 帧供给delta | received4725→decoded4725→videoPresent4732→callbacks3554→submit4707；Reader覆盖17、stale drop0、submit failure0、重复绘制0、限帧drop0 | 接收/解码差0，解码/提交差18帧约0.38%；video计数领先7帧属于采样边界与独立计数资格，callback数表达通知节拍 |

健康桶末尾多字段为留存窗口分位数；全程最大值和历史最大报告P95分开存放。首批少量帧的draw/upload报告P95达9ms、read→submit达52ms，随后窗口回落。GPU fence给出异步完成代理上界，视频呈现计数记录video元素推进；canvas合成、物理scanout与按键到屏幕响应保留独立资格。

## 两次主要停顿与恢复顺序

时间使用前端单调钟`sampledAtMs/observedAtMs`；seq用于定位原日志，跨前后端耗时另按明确口径计算。

1. **53.6–54.8秒，视频入站停顿。** seq680仅剩1个视频包，seq688–710连续四次250ms窗口视频包、received与decoded为0，音频仍每窗约7–19包，loss增量为0。seq720记录freeze1.273秒，视频随后恢复，decoder与submit同步追上。这组证据指向视频发送/路径供给；发送端、无线选择性丢弃和服务侧暂停的责任分配缺少对应事实。
2. **74.4–78.5秒，音视频到包下降后视频恢复等待。** seq1290视频缺包16、音频concealment增长；seq1299–1313视频与音频包到达稀疏。seq1324开始视频包与音频恢复，完整视频帧和decode持续为0；新增缺包126，seq1378再记379。持续包输入配合完整帧缺失，支持接收组帧/参考恢复等待这一定位，逐包边界和Browser内部丢弃原因缺证。
3. seq1343以decode age2242ms、coverage2016ms确认stall；seq1345/1346规划并执行一次`keyframeRequest`。seq1362/1367分别观察PLI增量1；Browser自身反馈和应用动作的逐包绑定缺证。
4. seq1393记录freeze4.241秒、两个新关键帧成功解码，实际源变为1280×720。seq1420供给出现105–120fps的追赶窗口；seq1423清除stall，seq1452在动作后4016ms记录`freshVideoRecovered/improved`。720p源持续约31秒，seq2210恢复1440p；输出持续2560×1440，实际源降档保留在诊断中。

短窗口复算：

| 窗口 | 有效覆盖 | 接收 / 解码 / video推进 / callback / submit |
| --- | --- | --- |
| 首段稳定1440p，38.452–50.547秒 | 12.095秒 | 59.859 / 60.025 / 60.025 / 52.253 / 59.777 |
| 首次视频停顿，52.563–55.588秒 | 3.025秒 | 31.074 / 31.074 / 31.405 / 22.479 / 31.074 |
| 网络恶化与恢复，71.463–78.519秒 | 7.056秒 | 25.510 / 23.810 / 24.235 / 13.039 / 23.384 |
| 720p观察段，82.556–108.511秒 | 25.955秒 | 63.687 / 63.687 / 63.687 / 48.546 / 63.495 |
| 恢复1440p稳定短窗，112.544–118.843秒 | 6.299秒 | 60.010 / 60.010 / 59.851 / 55.247 / 59.533 |

720p段的超过60增量表达实际计数推进和追赶节拍；内容唯一帧率、发送端编码节拍与最终屏幕响应需要各自证据。8次freeze其余为0.314、0.279、0.178、0.231、0.188、0.174秒。13个异常episode累计25.944秒还包含callback稀疏、供给差值和恢复观察期，freeze累计时间单独采用Browser的6.878秒。

## 近期优化逐项判断

| 已交付优化 | 新日志证据 | 验收判断 |
| --- | --- | --- |
| 输入源时间保真与租约 | Input Worker交接历史max2ms；物理样本年龄max205ms，观察→发送max197ms、队列max28ms；末窗观察→发送P95/P99=5ms。source-lease-expired事件0 | 正常交付取得证据；前台250ms失活归零与后台2000ms租约需对应触发样本 |
| RTP cadence与unknown诊断 | 82条renderTelemetry全部`sourceFpsClock=rtpTimestamp`，原mediaTime仍为0；健康1440p源估计约58.8–62.5fps。77条renderStable、4条frameDeliveryLimited、1条decodeBackpressure | RTP后备已生效；本轮故障供给和回调合批保留独立事实，unknown超时分支需断开源证据样本 |
| 40ms音频receiver提示与恢复 | seq638 reduce/applied，target40ms；5秒观察后seq827 restore/applied，effect=neutral。读回实际/target仍约178/180ms，观察末约179/160ms，随后约169/160ms | 动作、观察和原值恢复闭环通过；40ms提示在本机受Browser自适应minimum约束，实际回落收益缺证 |
| 单PBO/fence异步截图 | captureFrames0、captureRequests0 | 当前样本保留工程验证资格；截图性能与清理待触发 |
| 20–50ms帧年龄预算 | 84条decoded供给记录全部deliveryBudget50ms，stale drop0；健康receive→submit约1ms | 本样本使用50ms后备预算；可靠VideoFrame时间下约33ms分支及受压收益待验。RTP诊断时钟与VideoFrame预算时钟分别判定 |
| 首帧等待与退出上下文 | 主机启动到首帧事件到达约24.790秒，context2.749秒、创建session2.300秒、远端就绪等待13.027秒；Browser绑定→answer2.016秒、connected→首帧953ms。退出执行清理384ms，来源返回xhome6ms，资源归零并flush | Home出首帧和退出返回取得运行证据；等待层视觉、取消、关机确认和重启后的再次游玩保留设备验收 |

音频实际缓冲健康桶最大471.54ms，minimum/target曾升至1000ms；末尾实际213.08ms、minimum/target200ms。主故障后音频已恢复采样，缓冲长尾继续存在；播放状态为ready、recoveryAttempts0、末窗concealment0。现有监督每个接收器身份只试一次，首次效果neutral后本轮后续高缓冲沿观测运行。物理听感、实际设备playout与A/V偏移保留未知资格。

Input通道还在64.282–64.590秒出现4次`browser-buffer-aged`，已接受缓冲196字节、年龄最高388ms；本地Worker交接继续处于约1–2ms。反馈过期12、deadline miss3，全程staged/trace overflow0。菜单期间62条reset帧主要对应owner切换和neutral发布，source租约失活事件0。

## 能力边界与诊断缺口

- Native结构化恢复事件`pictureRecoveryTransition`、`pictureRecoveryBlockerObserved`、`videoIngressTermination`、`firstFrameLatencyObserved`均为0。Browser依赖连接时间线、首帧阶段、公开关键帧解码和freeze结束。关键帧合并/抑制、逐请求response/usable-IDR绑定、cleanAnchorCommitted、DisplayStable、建链率、NACK有效/late/skipped/expired、repairability连续性与综合恢复评分全部按UNSUPPORTED解释。
- receive脚本返回PASS且整链计数0，含义是已观测违规0；Browser Native恢复资格保持UNSUPPORTED。midsegment和Native严格组合gate按上述能力边界收口。
- `trackingSource=videoFrameCallback`；全会话callbacks3555、callbackGap24、presentedJump1082，最大callback间隔4249ms。回调通知合批、dropped-like与Browser实际framesDropped0分别保留；末尾仍有约53–55Hz callback与约60fps提交共存。
- 86条健康记录的`lifecyclePhase=connecting`与`connectionState=connected/firstFrameStage=firstPresented`并存，运行阶段字段保留陈旧启动投影。退出已完成清理和返回，seq2511却将UI结果记为cancelled。两处影响诊断语义，建议纳入后续投影修正。
- 当前sourceFingerprint与优化源码相同；10:43旧样本为Cloud约30fps，本轮为Home约60fps。两样本分别提供行为资格，性能因果比较需要同路径、同档位和同内容对照。

## 下一步与最小验收

优先沿现有Browser主线补齐**视频发送/到包/完整帧恢复**边界：分别复现视频单独断供和音视频共同到包停顿，核对NACK/PLI结果、完整帧恢复和远端分辨率变化。音频接续核对宿主minimum约束、单次neutral后的观测策略及实际听感，再校准已有提示策略。

本轮summary、Browser behavior、production health和receive report各执行一次；稳定性FAIL与故障窗口相符，Native能力按UNSUPPORTED解释。最终只做一次JSON解析、原trace/gzip哈希、seq锚点、源码指纹及文档差异冒烟，结果见[checks.json](checks.json)。临时路径创建0、剩余0；保留完整日志归档、分析和必要证据，磁盘空间见manifest。
