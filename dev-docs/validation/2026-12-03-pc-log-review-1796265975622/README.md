# PC 最新日志与近期优化效果分析

2026-12-03。空设备采样减负、统一批量日志运输、输入发送及资源清理取得实机证据。主机串流接近 60fps，云串流稳定源供给约 30fps且出现长冻结；帧年龄预算继续为 50ms，音频有阶段改善，提交间隔长尾继续待优化。

## 样本与构建资格

- 原件：[runtime-trace-1796265975622-1.jsonl](../../../runtime-logs/runtime-trace-1796265975622-1.jsonl)。北京时间 10:46:15.622–10:53:20.173，424.551 秒、4860 行、11,271,513 字节，全部 schema v3/dev；562 条原始 WebRTC 样本、159 条生产合同健康桶。
- 原件 SHA256：`b12e2b806d4fd56a5ec02423f9f27fa74e51252650c7515a2e27ebf1b892c9cb`；冻结副本见 [trace.jsonl.gz](trace.jsonl.gz)。
- Browser debug，Git `98d563a7`，workspaceDirty=true。按 `src-tauri/build.rs` 的路径、缺失文件与字节算法重算754个源码/配置路径，指纹与运行构建完全一致：`a03ef3601804bbb7b5a85ac5d1c05a232836cc0f8edc2605f0f00f0468ac681a`。[构建资格](build-qualification.json)支持近期工作区优化已进入本次运行。
- 两次会话分别为 Cloud `A4FF9E29`、Home `8964626D`。请求及实际尺寸均为1440p，60fps请求，WebGL2、USM quality、锐度3，Reader/Render/Input沿现有Worker装配。Cloud使用KoreaCentral，实际源节拍大部分约30fps；Home源节拍约60fps。
- Cloud观察生命周期93.966秒，原始计数窗口88.278秒；Home生命周期64.540秒，原始计数窗口58.215秒。Cloud前段含后台采样，Home连续前台生产配置段58.499秒，发布覆盖99.18%、媒体有效覆盖99.51%。
- `activeDeviceId`全程null，输入模式请求为PhysicalGamepad。已观察输入包括中性心跳、界面交互和虚拟状态；实体手柄短按/释放及物理响应继续待验。

## 与近期优化对照

| 优化项 | 本次证据 | 判断 |
| --- | --- | --- |
| 空设备扫描100ms | Cloud留存pollingHz最高10，Home最高9.99；前轮空载约185Hz | 空设备扫描减负已生效，约下降95%；全生命周期末段后台1Hz与前台10Hz分别解释 |
| 统一批量日志运输 | seq4792累计enqueued=4218、batches=2584，调用批次数较逐条基数下降38.74%；峰23条/44,417B；browser/input/execution/runtimeHost全部排空 | 实机支持有界合批与已观察日志保真；跨场景CPU净收益继续按执行域成本取证 |
| 日志丢失与回执 | producer丢弃、关键丢弃、超时、失败、未知、缺失回执及backend丢弃/IO失败均0；budget notice=0；qualityDegraded=false | 两次会话终态日志运输健康；该样本覆盖正常及媒体异常下的实际运输 |
| Main/Render热路径收敛 | Home Render收帧→提交末窗P95/P99=1/1ms；collect累计60ms/613次，平均约0.098ms、最大1ms | Worker交付与观测保持有界。collect计时覆盖范围与逐帧统计、structured clone、GC及Main回调成本分别保留 |
| 两帧年龄预算与duration补证 | Cloud89条、Home59条decodedFrameSupplyObserved的deliveryBudgetMs全部50 | 60fps约33.33ms预算的持续生效证据仍待补；当前日志提供实际预算，duration、来源切换和稳定区间资格缺少逐项投影 |
| 音频40ms提示及效果监督 | 两会话各reduce一次，约6.024秒后记录improved；随后concealment升高，以degraded恢复原值 | 动作→效果→恢复闭环成立；15秒延长观察分支在本样本中缺少专门覆盖 |

日志batch/来源计数是截至会话结束的共享service累计账本，含启动入口；对应实机减少38.74%，工程467条回放的46.68%另有固定夹具边界。

## 两条链路健康

| 维度 | Cloud | Home |
| --- | --- | --- |
| 网络健康 | 原始RTT均值140.60ms、P95=183ms、峰250ms；累计视频丢包0.496%，RTX包占8.654%，NACK8709/PLI5/FIR0 | RTT均值31.05ms、P95=31ms、峰435ms；累计视频丢包0.296%，RTX占0.433%，NACK32/PLI1/FIR0 |
| 恢复链健康 | 10次冻结累计5.866s；一次控制通道关键帧请求，随后关键帧解码与freshVideoRecovered/improved | 4次冻结累计0.976s，关键帧累计6个；已观察持续接收、解码、提交与结束清理 |
| media supply | received2613、decoded2605，平均解码5.025ms；最大冻结前2269ms完整帧/解码均0 | received/decoded均3459，平均解码4.589ms；持续计数接近60fps，短窗伴随入包不足及接收→解码积压 |
| steady supply | 最后15秒received/decode29.91fps、submit29.81fps、videoPresent29.95fps、callback28.01Hz；源节拍约30fps | 最后15秒received59.87、decode59.91、submit59.88、videoPresent59.87fps，callback45.57Hz；60fps呈现推进与rVFC合批并存 |
| submit/present长尾 | 末窗提交间隔P95/P99=56/122ms，历史最大2509ms；收帧→提交P95/P99=1/2ms | 末窗提交间隔P95/P99=29/38ms，历史最大358ms；收帧→提交P95/P99=1/1ms，read→submit末窗2.5/3.5ms |
| 帧供给delta | received→decode差8；decode→submit差11，Reader overwrite9、stale drop1、submit failure0 | 全会话decode→submit差3；Reader overwrite0、stale drop0、submit failure0。最后Reader快照与session summary分别对应各自终点，停机交接差额按终点范围解释 |

丢包比例按末累计lost/(received+lost)计算；RTX比例按RTX/received计算。RTT为有效原始样本均值和样本分位数。提交间隔及read/receive→submit为末次256帧留存窗口，历史最大值单列；末Reader快照seq4786的read→submit P95/P99为2.5/6.5ms，与seq4763稍早渲染窗口分别归档。

GPU fence完成上界Cloud P95/P99=10/16ms、Home=11/11ms，timeout均0。精确GPU timer与物理scanout为unavailable，Browser ReferenceChain为unsupported；现有数据支持应用提交和浏览器呈现代理，端到端/屏幕上屏效果需要对应能力证据。

## 最大冻结与恢复时间线

Cloud seq1819–1871：连续2269ms接收2214个视频包，其中707个RTX包，完整帧和解码均0。包类型包含新包与重传，videoProgress连续`video-packets-without-complete-frames`；RTT升到250ms。此前seq1803–1806有505ms视频包为0，seq1812新增201个丢包并记录737ms冻结。

seq1874以decode域confirmedLocalStall记录2313ms无进度；seq1877→1878计划并执行一次控制通道keyframeRequest。seq1882的下一251ms采样窗完整帧15、decode7、关键帧1，登记2508ms冻结；seq1888 decode23追平，seq1904清除stall，seq1990按3000ms覆盖评估freshVideoRecovered/improved。这里支持“视频到包后组装/接收缓冲阶段缺少完整帧供给，关键帧后恢复”的高置信度定位；应用恢复动作与关键帧到达存在时间关联，远端关键帧因果仍受Browser公共统计能力限定。

`SessionService.requestVideoKeyframe()`沿ControlChannel发送；该请求与RTCP PLI累计分别记账。Native `pictureRecoveryTransition`、blocker、ingress termination、firstFrameLatency、cleanAnchorCommitted和DisplayStable事件为0；receive脚本输出空证据PASS，相关response/decoded/anchor/display、建链成功率、NACK有效率、repairability持久化与综合恢复评分均为null或缺证。Browser能力合同以关键帧解码、供给恢复和冻结事实验收。

Home seq3471→3479→3484：视频包由3降为0，下一窗恢复706；frames/decode由2降为0再恢复14/13，冻结184ms与355ms。seq4274的入包89、完整帧1、decode2，音频入包2并增加4986个补偿样本，下一窗1401包和28帧追平，冻结251ms。seq4545入站完整帧9、decode6，下一窗23/24追平并出现435ms RTT峰，冻结186ms。应用Render收帧后仍保持约1ms；断供落在入包或Browser接收→已解码供给，远端发送、本地网络栈、Browser缓冲/解码内部划分接续系统取证。

Cloud的稳定30fps由RTP节拍、完整帧和解码共同支持。请求60fps与实际源30fps分别保留；源编码、游戏场景和远端帧率限制需要远端证据。恢复追平中有一次1.008秒段被源估计为60fps，该短窗与稳定源30fps分段处理。

## 输入、音频与上一轮Home比较

- 输入末留存观察→send P95/P99两会话均5/6ms；Browser队列排空历史max为Cloud3ms、Home1ms，Worker交接历史max均1.5ms。反馈Cloud有1次16ms期限miss、历史sendAge最大33ms；Home期限miss0、最大12ms。两侧反馈expired/overflow均0，pending/staged/trace overflow持续健康。
- Cloud观察→send峰987ms对应seq548、queueWait1ms，处于后台keep-active窗口；Home峰210ms对应seq4537、queueWait0。这些峰体现源状态年龄，实际排队上界分别6/10ms。实体手柄接入资格、数字边沿首发和真实按键到屏幕响应仍待验。
- Cloud音频缓冲样本均值154.67ms、P95=363.71ms、峰413.08ms，末actual/target/minimum约186.92/160/160ms；累计补偿1.602%，17次事件、丢包40。seq1989应用40ms，seq2176 improved，seq2327–2328补偿比例80.86%的窗口触发restore/degraded。
- Home音频均值134.87ms、P95=213.85ms、峰233.85ms，末actual/target/minimum约140.77/120/120ms；累计补偿0.918%，13次事件、丢包9。seq3587应用40ms，seq3764 improved，seq4223–4224补偿比例7.22%的窗口触发restore/degraded。实际声音响应与playout estimate继续缺少直接测量。
- 与[上一轮Home](../2026-12-02-pc-log-review-1796204585244/README.md)同请求配置相比，音频均值173.76→134.87ms约下降22.4%，P95 252.31→213.85ms；提交间隔P95/P99从26/33→29/38ms。冻结0.745s/46.872s→0.976s/58.215s，覆盖归一化占比约1.59%→1.68%。本轮RTT及丢包更高，样本长度和操作窗口也有差异，音频改善与视频长尾分别观察，优化因果由受控对照补齐。

菜单、Nexus调用及异步配对覆盖完成；seq2908/4806运行清理completed并flush，输入与GPU/Worker资源归零。两个退出UI operation结果为cancelled（seq2916/4815），运行清理已完成；命令完成与页面卸载取消的trace口径需要局部核对，退出成功资格按实际清理事实保留。健康桶lifecyclePhase仍为connecting等信令阶段，稳态分析以连续前台配置段及帧供给为准。

## 门禁、建议与收尾

production/browser严格命令exit2，整文件gate=FAIL。Cloud在有效覆盖中出现持续网络、源供给和提交年龄异常；Home六健康分项均PASS，完整资格为INSUFFICIENT_EVIDENCE，原因是连续生产配置段58.499秒低于60秒。报告含production/dev重叠窗口，steadyDurationMs=279274仅属脚本累计量；本分析持续资格使用[normalized-segments.json](normalized-segments.json)，会话与配置段分别计数。

优先接续：

1. 追查Cloud完整帧断供：围绕seq1803–1888联查远端发送、到包、组装/jitter buffer、RTX与关键帧供给；同时确认稳定30fps的远端源条件。保持现有标准WebRTC与Rust监督归属。
2. 补齐FrameDeliveryBudget来源、VideoFrame.duration、有效间隔/min/max及稳定样本资格的低频诊断，明确Home持续50ms的原因，再验收两帧预算效果。
3. 同档位取至少90秒连续前台Home样本，覆盖实体手柄短按释放与正常菜单退出；联合复盘音频concealment/提示恢复、提交间隔长尾、帧delta及日志终态。音频40ms提示已取得短期改善证据，接续目标是持续低缓冲和补偿健康。

四个分析脚本各执行一次。最小冒烟验证JSONL/JSON解析、seq连续性、原件与压缩哈希、构建指纹、关键供给计数、证据链接、Git索引保护和本轮清理，见[checks.json](checks.json)、[manifest.json](manifest.json)。原件、压缩证据和必要摘要保留；一次性快照及分析临时目录在归档后清理，见[cleanup.json](cleanup.json)。
