# Home 跨公网串流的本地耗时与断供追查

2026-12-03。本轮结合用户补充的网络拓扑继续分析Home `8964626D`：Xbox通过有线接入，电脑通过Wi-Fi接入，两端位于不同局域网。视频接收处理与Render有持续吞吐余量，三段短供给扰动及其引发的音频缓冲抬升，是本次体验长尾的主要证据。接续用户确认电脑无法改有线，优先在现有接入条件下完成[音频专项分析](../2026-12-03-home-audio-deep-review-1796265975622/README.md)，完善应用侧缓冲恢复。

## 范围与取证口径

复用[前轮冻结日志](../2026-12-03-pc-log-review-1796265975622/trace.jsonl.gz)和[原分析](../2026-12-03-pc-log-review-1796265975622/README.md)，原件SHA256为`b12e2b806d4fd56a5ec02423f9f27fa74e51252650c7515a2e27ebf1b892c9cb`。本轮原样读取232个Home原始RTC样本、62个Render执行快照、59个Reader供给快照与同窗Main/Input记录，分析事实见[home-deep-facts.json](home-deep-facts.json)。前轮构建指纹匹配与四脚本结果继续复用，业务源码保持当前实现。

原始媒体计数覆盖58.215秒，连续前台生产配置段58.499秒；完整持续验收仍需补齐60秒以上证据。分位数明确区分：RTC数据为约250ms窗口均值的分布；Renderer/Reader字段为重叠的256帧留存窗口；各窗口P95的最大值仅表达观测上界。冻结前后1秒比较使用22个有解码样本窗口，两次相邻freeze窗口合并覆盖，排除重复统计。

## 本地视频耗时

| 阶段 | 全会话累计均值 | 250ms窗口均值P95 | 冻结附近变化 |
| --- | --- | --- | --- |
| 多包帧组装 | 5.79ms | 10.09ms | 第四次freeze所在窗39.20ms |
| Browser jitter buffer实际驻留 | 8.19ms | 16.23ms | 后两段恢复窗约42.06/43.40ms；邻窗均值14.28ms，其他窗7.35ms |
| 解码 | 4.59ms | 4.93ms | freeze邻窗均值4.50ms，其他窗4.60ms；窗口均值最大5.23ms |
| Browser接收处理总计 | 12.80ms | 21.56ms | 第四次freeze所在窗51.29ms |
| Render收到帧→提交 | 末256帧P95/P99=1/1ms | 收帧后历史max7ms | 保持快速提交 |
| Reader读到帧→Render提交 | 末256帧P95/P99=2.5/3.5ms | 历史max48ms | 早期Worker交接有短尾，稳定段主要等待上游供给 |

接收处理总计与jitter驻留、解码存在覆盖关系；多包组装从包到达阶段取证，与后续阶段分别解释。上述数值保持各自计数分母，端到端延迟需要源采集/传输/解码/提交/屏幕上屏的统一时钟。

received−decoded在232个样本中P50=0、P95=2、max5帧，freeze附近max3帧，最终received/decoded均3459。解码耗时维持约4–5ms，等待增量主要体现在组装和jitter buffer；帧可用后Render处理保持约1ms。GPU fence完成上界末窗P95/P99=11/11ms、timeout0；精确GPU timer、物理scanout按Browser能力限定。

## 四次freeze对应三段扰动

| 扰动段 | 原件锚点 | 视频与音频事实 | 定位 |
| --- | --- | --- | --- |
| A：184+355ms，共539ms | seq3458→3471→3479→3484 | 视频入包66→3→0→706，完整帧/解码15/16→2/2→0/0→14/13；RTT12ms，NACK及丢包增量0。音频持续约12–13包/窗，同时补偿增加6629样本，随后缓冲50→158→211ms | 视频供给断续伴随音频播放期限受损。视频源发送、跨网/无线到达抖动具有候选资格；具体落点由设备及网络对照细分 |
| B：251ms | seq4274→4285→4289 | 视频89包、1/2帧，音频2包并补偿4986样本；下一窗视频1401包、28/28帧，音频24包。视频jitter驻留42.06ms；再下一窗音频缓冲227.69ms | 音视频共同稀疏后追平，支持共享链路上的短暂停顿/批量到达 |
| C：186ms | seq4536→4545→4553 | 视频驻留42.50→43.40ms，组装39.20ms、处理总计51.29ms，完整帧9/decode6；音频8包并补偿3720样本。下一窗23/24帧追平，ICE响应记录435ms | 到达抖动与Browser缓冲/组装等待共同形成长尾 |

这三段约发生在首个媒体样本后的13秒、43秒与52秒。四次freeze累计976ms；A段占55.2%。瞬时丢包0与音频播放期限受损、随后追赶突发可同时出现；累计lost反映包缺失，jitter/组装/补偿事实反映到达时序及期限。

A段留存rVFC事实`atMs=349674`：callback间隔367ms，native呈现仅推进2帧，RTP时间戳推进47430 tick，即527ms。Reader读取等待355ms、接收间隔357ms与该断供簇相符；原始RTP/包时间线和Xbox发送侧证据可以进一步区分源停顿与到达延后。C段rVFC间隔183ms，RTP推进1530 tick约17ms，支持局部呈现通知/交付存在延后；其同窗组装及jitter驻留已明显升高。

Home本次应用层关键帧、playback rebuild、reconnect动作均0，浏览器RTCP累计NACK32/PLI1/FIR0、关键帧6个。短扰动之后接收/解码/提交自动恢复；ReferenceChain、cleanAnchorCommitted、DisplayStable、NACK终态有效率与repairability评分仍受Browser公共统计能力限定。应用级重连恢复策略继续按当前Rust监督事实执行。

## RTT与传输身份

232个样本始终同一transport candidatePair身份，229份详情均为UDP直连`prflx→srflx`，3份详情缺失；connectionState全为connected。用户确认两端跨局域网，直连表示经NAT建立对等UDP路径，物理接入拓扑按有线Xbox、Wi-Fi电脑及公网路径解释。

原始采样RTT P50=14ms，P95=31ms、峰435ms。seq4553的responsesReceived=25、totalRoundTripTime由0.400→0.835秒，记录一次435ms的ICE测量；随后8个样本沿用同一个responsesReceived=25、相同RTT值，seq4629新响应后回到12ms。数值从首个峰采样到下一响应保持2021ms，8个样本之间跨度1770ms；该段属于一次测量及其保持。累计27次响应均值31.85ms，其余26次响应均值约16.35ms。

视频在seq4553后很快追平并回到60fps，RTT峰字段继续保持到新ICE响应。网络压力窗口与RTT测量代次可联合复盘，避免把沿用数值当成连续独立测量。seq4687后网络窗口以delayAccumulation进入warning、seq4724回stable，保持了已有健康链路的连续播放。

## 音频缓冲的后续影响

| 阶段 | 约250ms样本均值 | 事实 |
| --- | --- | --- |
| 首次断供前 | 51.21ms | 约12秒持续接收，缓冲39.17–58.46ms |
| 首次断供后、40ms提示前 | 208.11ms | 视频恢复后音频保持高缓冲 |
| 40ms提示后前6秒 | 175.88ms | seq3587应用，seq3764评估improved |
| 随后12秒 | 151.50ms | 缓冲逐步下降 |
| B段断供后约4秒 | 206.51ms | 缓冲再次升高，峰233.85ms |

全会话音频均值134.87ms包含首段低缓冲与后段高缓冲。关键体验问题是短断供后，视频迅速恢复、音频继续积累或维持100–230ms缓冲。标准40ms receiver提示取得阶段改善，seq4223–4224补偿比例7.22%的窗口触发degraded恢复；随后网络扰动继续抬升缓冲。真实耳机/扬声器输出和音画同步仍需playout或端到端测量。

## Main、Worker与帧预算

- 稳定后半段Main空设备扫描9.25–9.99Hz，256样本窗口gap P99最高117ms、max118ms，符合100ms空载探测及rAF调度节拍。早期公共环内留有上一会话后台记录；后半段和freeze同窗分别分析。RTC采集均值0.85ms/max4ms，生产事实发布年龄max2ms；支持已观察Main/RPC交接有界，系统媒体进程及任务调度仍需系统级证据。
- A段Reader读供给等待355ms、接收间隔357ms，pendingWait最大4ms、transfer最大5ms、ACK round-trip最大5ms。B/C段Reader pendingWait最大0、transfer最大3ms；Render快照接纳年龄全程max4.5ms。Worker交接历史29ms、pending18ms、ACK P95=19ms集中在绑定后的7–10秒冷启动窗口，稳定冻结的边界落在上游供给和浏览器接收处理。
- seq4535→4537复用sampleSequence3133、observedAt388088ms，后者观察年龄210ms、queueWait0；按键与摇杆均中性。同期Main扫描gap窗口仍约117ms。Input Worker心跳可继续读取已有源状态；该210ms峰反映复用源状态年龄，实体手柄物理输入延迟仍待验。反馈期限miss/expired/overflow均0，Browser排空历史max1ms。
- 50ms是过龄帧释放阈值。帧交接通常约2.5ms，收紧到60fps两帧的约33.33ms主要覆盖少量旧帧长尾。Home59条快照均为50ms；113份留存rVFC事实mediaTime全0，源fps由RTP取证。VideoFrame自身timestamp/duration与稳定区间资格缺少投影，因此该阈值的实际资格接续低频诊断。
- 最后原始RTC采样与session summary、Render停机分别取不同终点。summary decoded3459/submit3456，随后Render stop记录3460帧/3460ACK、heldFrames0、stale/overwrite/rejected0、GPU0。绝对计数差额按采样和停机终点解释，应用丢帧沿明确drop计数判定。

## 当前配置与优先级

当前为1440p60、USM锐度3，固定REMB50Mbps、视频上限100Mbps，adaptiveRembEnabled=false、preventResolutionDrops=true。视频接收均值约25.75Mbps，250ms窗口P95约32.22Mbps，峰48.78Mbps出现在B段追平窗seq4285，包含积压到包后的接收突发。平均带宽、瞬时到达和游戏体验期限分别验证；跨公网/Wi-Fi路径对持续及突发供给的承载是优先对照项。

前端[`classifyFrontEndBaseline`](../../../src/streaming/runtime/browser-runtime-profile.ts)与Rust共享[`RemoteProfileKind`](../../../crates/xbox-streaming-protocol/src/remote_profile.rs)将Home+直连归为homeLan，基线通过relay类型细分。用户的物理跨网背景说明该名称需要结合真实拓扑解释；当前前端基线直接选2200ms warmup，Home高RTT子画像阈值140ms。warmup结束早于三段冻结，当前证据支持名称/画像口径接续审计，冻结根因继续按入包、组装、缓冲和期限事实归因。Browser接收、NACK、jitter buffer由WebRTC内部执行，启动合同videoPipeline参数与Browser实测驻留分别解释。

建议按以下顺序完成验证：

1. 按用户补充的条件保留电脑Wi-Fi、相同公网路径及1440p60/USM/REMB配置，优先完成音频完整窗口、撤回门槛与扰动后重试分析。接续取90秒前台样本，比较补偿、实际target/minimum、音频50→200ms抬升与回落。
2. 接续做固定REMB30Mbps的独立对照，再单独评估preventResolutionDrops开关。每轮只改变一个设置，比较码率、尺寸、丢包/RTX、补偿、缓冲、帧供给和提交长尾；自动网络策略的工程调整保持文档与授权边界。
3. 工程诊断优先补RTT响应代次/年龄、VideoFrame预算来源及稳定样本资格；主线程/系统媒体归因使用设备级网络与调度证据。保留当前有界日志、标准WebRTC和单一Rust监督。

## 最小验收与清理

前轮四脚本结果复用；本轮定向事实计算覆盖RTC单位/分母、三个扰动簇、音频阶段、RTP跨度、ICE响应代次与Worker终态。完成JSON/原归档哈希、关键计数、证据链接及diff最小冒烟，见[checks.json](checks.json)。验收期间工作区新增提交78c181d7，其父提交为98d563a7，原暂存内容进入提交后索引为空；首轮索引相等断言记录该外部状态变化，Git写操作次数0，现有提交继续保留。原件及压缩证据继续复用，分析脚本和解压快照所在临时根归档后清理，见[manifest.json](manifest.json)、[cleanup.json](cleanup.json)。
