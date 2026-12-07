# 12月6日 Windows 实机长玩诊断

这批日志确认了短时冻结、解码供给下降、浏览器回调和提交长尾。操作粘滞具有明确的视频反馈延后证据；闪烁和像素坏帧的具体原因需要像素或录像证据。用户当前无法重新复现，接续[离线深入诊断](2026-12-07-livetime-deep-diagnosis.md)已核对供给期限、即时提交与GPU完成、健康判定机制，并修正分窗丢包值、样本身份及采样年龄资格；工程处理顺序以接续报告为准。

分析日期为2026-12-07，全部时刻使用北京时间。原始导出、哈希、结构化事实与工具结果见[证据目录](../../dev-docs/validation/2026-12-07-livetime-diagnosis/README.md)。本轮范围为诊断和文档归档，运行时代码沿当前实现。

## 范围与统计口径

来源为 `/Users/guo.xu/Downloads/livetime/` 的6个ZIP。`1796571350547` 与 `1796571320277` 的 trace SHA256相同，内容去重后共5窗、1316行、2个应用运行和3段媒体播放代次。构建为Windows x86_64、Browser、release，版本字段0.1.0，提交指纹`491e9375`，`workspaceDirty=true`；提交号与本轮工作区HEAD一致，导出中的dirty构建仍需以源码指纹核验完整源码身份。

| 简称 | 导出编号 | 所选记录时间 | 行数 | 定时异常样本 / 供给补充样本 |
| --- | --- | --- | ---: | ---: |
| A | 1796570346986 | 23:14:22.329–23:14:44.834 | 155 | 60 / 4 |
| B | 1796571320277 | 23:33:05.349–23:35:19.969 | 688 | 61 / 14 |
| C | 1796571464503 | 23:36:40.993–23:37:01.993 | 125 | 44 / 6 |
| D | 1796571929237 | 23:37:45.000–23:38:05.741 | 145 | 61 / 7 |
| E | 1796572335639 | 23:51:15.494–23:51:55.238 | 203 | 61 / 4 |

5个所选窗口共238.61秒。322条 `browserPlaybackAnomalySample` 分为287条带 `sampledAtMs` 的媒体样本和35条 `phase=frameSupply` 补充证据。后者保存Reader时序和GPU fence，统计时按各自字段解释。A、B、E的最新累计检查点分别覆盖31.117、15.058、15.050分钟，总计61.225分钟；检查点提供累计计数，逐帧诊断范围由实际保留窗口限定。manifest中的记录列表还列出其他异常和10分钟录制，本次ZIP保存的是所选诊断记录。

异常样本先用 `traceRunId + peerGeneration + videoGeneration + rendererGeneration + sampleId` 定位身份，再按 `sampledAtMs` 排序。前置样本的封装 `tsMs` 是导出或补发时间，样本发生时刻由对应manifest的 `timeOriginMs + sampledAtMs` 换算。各窗口约250ms样本均值、瞬时帧年龄、256帧留存分位数、GPU完成上下界分别列示。

## 与体感对应的异常

| 时间与原件锚点 | 已记录事实 | 诊断解释 |
| --- | --- | --- |
| 23:14:32.317，A seq37，sample 1:7430 | 接收/解码65.7fps；video呈现16.42fps、回调12.32fps、Renderer提交9.47fps；回调最大间隔217.6ms，最后提交年龄190.3ms；freezeCount 3→4 | 完整采样窗包含解码推进和显示供给停顿。支持浏览器交付/呈现短尾恶化；包到达与解码时序需完整健康证据进一步细分 |
| 23:34:18.497，B seq344，sample 1:3374 | 接收/解码63.2fps；回调31.6fps，最大间隔135.7ms；Renderer44.67fps；RTT21ms，音频1秒补偿6.25%；freezeCount保持1 | 回调与Renderer节拍短时下降，音频同时发生期限补偿；现有数据支持一次共同扰动 |
| 23:36:51.981，C seq27，sample 3:27 | 接收55.5fps、解码47.6fps、Renderer14.85fps；lossRatio4.89%；回调间隔175.3ms、提交年龄149.2ms；freezeCount 0→1；下一窗解码75.7fps、Renderer79.55fps | Home启动后的短时冻结与追赶，包含丢包投影。C seq19的2244ms Reader等待带 `startup=true`，属于首帧启动等待；该字段与播放期175ms停顿分别解释 |
| 23:37:54.982，D seq33→35→40 | 接收63.5fps，解码11.9fps、呈现11.91fps、Renderer16.53fps；回调225.4ms；下一窗 `framesDropped` 0→13；RTT8→162ms、jitter14ms；随后解码和Renderer恢复约60fps | 最强的接收→解码失配事件。浏览器累计丢帧和音频期限受损同时出现，网络时序扰动及Browser缓冲/解码恢复具有较高候选优先级 |
| 23:51:24–26，E seq30→32→44 | video帧年龄53.5ms；提交年龄56.4ms；回调间隔108.5ms；接收/解码仍持续推进，jitter升到13–20ms；Renderer最低34.57fps | 供给与提交节拍短时失配，可造成画面响应拖后和顿挫；相邻GPU完成证据也出现长尾 |

7个异常episode的 `end reason=recovered` 持续时间为1.244–3.750秒。这些时间包括检测器的健康收口期；真实停顿强度优先用回调间隔、Reader供给间隔、freeze计数增量和提交年龄取证。异常的 `windowEnd` 约10秒属于保留后置上下文长度。

## 六段健康诊断

### 网络健康

A/B/C/E异常样本RTT中位数分别6/5/7/6ms、最大16/21/11/7ms；D中位数5ms、最大162ms。`lossRatio` 按窗最大值为A0.0001（0.01%）、B/D/E为0、C0.0489（4.89%）。C的20份正值样本位于启动后23:36:51.981–23:36:56.732，滚动窗口可持续投影同一批损失；值按4位小数投影。到达抖动、播放期限和永久包缺失各有独立语义。

配置的码率上限为100Mbps；三个累计检查点的接收字节除以播放时长，折算约27–28Mbps。实际发送节拍、到包突发和配置上限分别取证，瞬时拥塞归因需要完整时间窗口。

D seq33的接收63.5fps、解码11.9fps与13帧浏览器丢弃，以及seq37完整1000.3ms音频窗口补偿21.5%（子窗峰73.08%），支持音视频共同受扰动。seq52记录网络状态离开stable，RTT基线5.12ms、delta79.77ms；seq93回stable。原始ICE响应计数、包到达突发、视频jitter驻留和多包组装细节受证据缺口限制，162ms沿用样本的独立测量资格仍需响应代次。

C明确出现 `homeConfigurationObserved`：配置已解析、1个可用地址、2个无效地址。随后正常进入接收/解码/显示，配置与媒体故障沿不同事实定位。当前导出可以确认C/D/E属于同一Home播放代次；A/B的具体Cloud/Home类型由其保留数据限定。

### 恢复链健康

最新累计检查点中的浏览器RTCP计数如下：

| 播放段 | NACK | PLI | FIR | 解码关键帧 | freezeCount |
| --- | ---: | ---: | ---: | ---: | ---: |
| A，31.117分钟 | 12 | 1 | 0 | 65 | 4 |
| B，15.058分钟 | 5 | 2 | 0 | 32 | 1 |
| C/D/E，15.050分钟 | 1 | 3 | 0 | 34 | 2 |

这些是浏览器累计反馈与结果计数。请求抑制/合并、某次PLI对应的usable IDR、NACK及时/晚到/跳过/过期、decoded→cleanAnchorCommitted→DisplayStable配对均需要逐次生命周期证据。当前Browser manifest将Native recovery gate标为 `unsupported`；导出中 `pictureRecoveryTransition`、`pictureRecoveryBlockerObserved`、`videoIngressTermination`、`firstFrameLatencyObserved`、H264 inspection及ReferenceChain决策事件均缺少可用记录。

5份receive脚本输出 `receiveFeedbackGate=PASS`，同时决策事件和keyframe chain各节点全部为0。这表示已启用的一致性断言在空事件集合上通过；恢复成功率、NACK有效率、建链率、repairability持久化和综合恢复评分均为缺证/能力限定。可确认的恢复结果来自异常结束、解码恢复和帧计数继续推进。C/D/E之间出现peer 1→3、video/reader 1→2的播放代次切换，切换原因由当前记录限定。

### Media supply：帧可用前的等待

A/B/D/E的Reader留存最大供给间隔分别208.9/112.3/254.0/131.1ms，读等待相应210.1/112.4/254.3/131.1ms。C播放期最大供给间隔171.0ms，Reader另有2244ms的首帧启动等待。

35份补充证据中的播放期Reader异常主要为 `readWait` 和 `receiveGap`，原样保留的epoch时间数组支持阶段拆分。例如E seq46：等待Reader返回71.9ms，随后到Render提交约1.0ms；D seq51：等待72.2ms，随后提交1.4ms。等待边界位于帧对应用可用之前，涵盖远端/网络、浏览器内部接收解码和Main Reader调度等候选来源。完整接收帧、jitter驻留和解码阶段时钟是下一步细分依据。

### Steady supply：持续帧节拍

287个异常附近样本的解码中位数均约59.7–60.2fps。B在两个完整检查点之间120.5002秒内，接收/解码推进59.801fps、Renderer提交59.660fps、video元素呈现49.444fps、rVFC回调47.104fps。B异常附近video呈现中位数48.66fps，C/D/E中位数约60fps。

WebGL2使用独立Decoded Frame Reader，`videoPresent`描述底层video元素的推进，`rendererSubmit`描述自定义canvas提交。B的差异证明两条观测节拍长期分离；真实canvas物理刷新需要scanout或屏幕录像证据。当前287个媒体样本加累计检查点支持局部和区间吞吐判断，持续六段验收依赖完整健康记录覆盖。

### Submit / present长尾：可用帧交接快，完成等待有峰

| 窗口 | 回调最大间隔 | 最后提交年龄最大值 | video帧年龄最大值 | 留存read→submit P95最大值 |
| --- | ---: | ---: | ---: | ---: |
| A | 217.6ms | 190.3ms | 41.0ms | 1.85ms |
| B | 135.7ms | 23.4ms | 43.0ms | 2.50ms |
| C | 175.3ms | 149.2ms | 36.1ms | 2.50ms |
| D | 225.4ms | 22.8ms | 46.9ms | 2.35ms |
| E | 108.5ms | 56.4ms | 53.5ms | 1.55ms |

`submitAgeMs` 表示距最后一次提交的时间；新鲜Worker快照使用生产者采样时钟，超过250ms的旧快照改用Main时钟。紧凑异常投影缺少每条提交年龄的具体观察时刻；`readToSubmit` 表示某帧实际交接耗时。两者共同说明供给空洞与快速交接可以同时存在，物理上屏年龄沿独立测量。播放稳定窗pending wait最大2ms、transfer最大2.5ms；read→submit留存最大19.2ms位于E，C首帧包含18.4ms冷启动交接。

`gpuMs`是GPU timer留存P99，在各异常窗口约0.55–0.81ms。GPU fence记录另外的完成等待：C seq76对应提交23:36:54.955，完成在30.3–62.5ms之间；E seq151对应提交23:51:44.116，完成在29.9–62.6ms之间。代码在前一次查询仍未signaled时记录下界，后一次查询signaled时记录上界，因此下界约30ms有真实未完成证据，上界包括轮询间隔。GPU执行耗时、排队/驱动完成等待和屏幕scanout分别取证。

Main/系统长任务投影为 `taskState=unavailable`、`longTasks=[]`，当前日志对Main阻塞和系统调度的归因能力有限。截图readback有一次完成记录，CPU历史峰22.7ms、等待峰51.3ms、pending/失败为0；记录属于累计历史峰，具体截图时刻缺少配对，相关因果需要截图操作时钟。

### Frame supply delta：按计数所有者解释差额

| 累计检查点 | received | decoded | videoPresent | rendererSubmit | Reader overwrite | stale drop |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| A seq124 | 111183 | 111183 | 94413 | 110718 | 72 | 0 |
| B seq669 | 53555 | 53555 | 44851 | 53389 | 34 | 0 |
| E seq169 | 53723 | 53706 | 53234 | 52846 | 26 | 1 |

received−decoded为0/0/17；decoded−rendererSubmit为465/166/860。差额覆盖媒体接收、video推进、Reader和Renderer各自生命周期与采样边界，需要按相同代次、相同时间区间验证具体处分。Browser累计 `framesDropped=13` 的增长已在D明确定位；Reader overwrite和stale drop沿其独立计数解释。B两检查点之间Reader overwrite仅增加3，稳定区间Renderer吞吐接近60fps。

## 输入与操作粘滞

176份Input执行快照中，最近handoff年龄最大1.25ms，各窗P95约0.35–1.25ms；保留的历史max为1.75–6.5ms。channel为open，pending inputs最多1、bufferedAmount最多67字节。UI健康记录中的实体手柄已连接，polling约326Hz，属于实体输入热采样资格。

这些字段支持已观察输入交接保持有界。物理手柄采样→远端游戏处理→编码→屏幕显示的完整输入响应时钟缺证，视频149–190ms提交停顿与约225ms冻结足以产生明显反馈粘滞。持续基础延迟仍需接收jitter驻留、decode、媒体时间戳年龄与物理屏幕响应共同测量。

音频方面，A seq95→106→146记录低缓冲提示请求、应用和 `hintImproved`；B/D扰动后完整1秒窗口的补偿比例回到0。实际长期buffer、minimum/target和声卡输出时钟受健康记录丢失限制，持续音画同步与声音响应仍需这些证据。Render资源快照维持单槽held frame和2个GPU对象，收尾为 `cleanupState=running` 的播放检查点；资源最终释放由结束会话记录取证。

`feedback.sendAge` 和 `deadlineMisses`描述视频帧处理反馈。A最终86292帧反馈、2651次超过16ms发送预算，约3.07%；B该段反馈miss为0，Home段最终2次。`resolutionFeedbackState=disabled`表示分辨率/防降档调整关闭；已有处理帧反馈继续沿当前协议发送。A的反馈长尾值得接续审计，控制器往返延迟按控制器自己的事件时间线判断。

## 闪烁与坏帧的候选原因

全部225份manifest记录为2560×1440输入/输出、60fps目标、WebGL2、SR关闭、锐度0、亮度/对比度/饱和度100。Decoded Frame格式为NV12，执行模式为 `window-read-worker-render`。当前实际配置支持重点审计源NV12帧、Worker交接、WebGL纹理上传、GPU/驱动与canvas合成。

闪烁来源有两类待区分的候选：远端参考帧/Browser解码内容出现视觉错误；本地纹理上传、帧资源生命期、GPU/驱动或合成出现视觉错误。13帧浏览器丢弃和freeze证明节拍受损，像素内容的具体错误需要源帧与输出画面配对。现有导出缺少坏帧图像、H264参考链、纹理错误、context loss和源/输出像素对照。

低风险对照优先使用现有“兼容模式”：相同游戏、同一网络、1440p60和相同码率，切到原生video呈现取90秒前台记录，并录下闪烁时间。若画面随呈现路径发生稳定差异，沿NV12→WebGL→合成审计；若两条路径同窗发生错误，沿远端/接收/解码审计。每轮只改变一个变量。

## 已确认的生产诊断问题

| 证据 | 健康记录尝试 / 成功 | producerRowOversized | 对应关系 |
| --- | ---: | ---: | --- |
| A seq124 | 1867 / 13 | 1854 | 1867−13=1854，成功率0.70% |
| B seq669 | 903 / 7 | 896 | 903−7=896，成功率0.78% |
| Home启动C seq1到E seq169 | 903 / 7 | 916→1812 | 1812−916=896，对应903−7 |

这是本轮最高置信度的工程问题。[`browser-playback-trace.ts`](../../src/streaming/runtime/browser-playback-trace.ts)仅在emit成功后增加 `healthRecords`；[`browser-runtime-trace.ts`](../../src/streaming/runtime/browser-runtime-trace.ts)对投影后记录按 `maxRowBytes−256` 拦截，超限同时累加oversized与drop；[生产合同](../../src/shared/diagnostics/production-trace-contract.json)给health的maxRowBytes为4096，实际params预算3840字节。上表的缺失量与超限计数精确对应，播放器内在覆盖率79%–96%和持久化健康记录成功率分别表示采集质量与日志交付质量。

完整媒体/音频事实出现后，health投影负载更大；当前ZIP仅保留5条启动期health，其中4条为unavailable，另1条fresh仅248.7ms有效、partial=true。后端writer `keyDropped/essentialDropped/ioDropped/ioFailures/oversizedDropped`、前端IPC失败/超时/缺ACK均为0，证据指向前端producer行预算边界。5份manifest均 `flushStatus=flushed`、`invalidOrMissingRows=0`、`rangeTruncated=false`，表示导出过程完整保存所选记录。

[`production_trace_health_report.py`](../../scripts/production_trace_health_report.py)当前 `traceLoss.status`关注essential/backend关键丢失，producer非essential超限1854时仍显示PASS。六段总gate实际为 `INSUFFICIENT_EVIDENCE`。工具的traceLoss子项、receive空事件PASS及临时解压文件freshness分别按其断言范围解释；日志日期由原始ts和manifest确认。

另有两处诊断完整性线索：`observedSourceFps`是源帧率估算上界，manifest值约60–104fps，displayRefresh来自rAF估算80/60/120Hz，实际请求目标保持60fps；补充样本缺少VideoFrame timestamp/duration及预算资格来源，90份Decoded Supply快照的交付预算全为50ms。`renderLocalActionPlanned`在A/E各一条，导出保留证据窗口和fallback字段，具体动作、原因和效果缺少完整投影。以上问题应与health预算一起完善。

## 处理顺序与最小验收

1. 修复health投影预算与成功发布统计，保留六段核心事实、完整1秒音频、代次和丢失账本。把producer的key记录超限纳入日志质量判断；用本次真实成熟payload回放做一次定向冒烟，后续实机90秒要求health发布≥95%、媒体有效≥90%、间隔≤3秒。
2. 对照WebGL2与现有兼容video模式，保留坏帧时刻、源/输出图像、NV12格式/色彩信息、纹理错误与context状态。GPU timer与fence完成等待共同复盘；保留单一Reader/Render/输入主线。
3. 补视频jitter驻留/target/minimum、decode、多包组装、received−decoded同窗增量、RTX/NACK结果及ICE响应代次，重点回放D的63.5→11.9fps和13帧丢弃。随后单独用30Mbps上限进行网络时序对照，观察供给长尾、补偿和恢复变化。
4. 补VideoFrame timestamp/duration、实际年龄下界、交付预算来源与稳定样本资格，核验60fps两帧预算约33.33ms；输入端采样和视频反馈发送分别取证。基础glass-to-glass与submit→物理present用端到端或系统级测量收口。

本轮5份summary、production、receive和browser报告各执行一次。production六段均为缺证，browser脚本退出2对应裁剪窗口缺少SDP、连接/首帧里程碑及原始getStats行，receive空集合PASS按Browser能力限定。完成原件/压缩归档哈希、行数、322条样本分类、关键数值/锚点、文档链接、工作区变更和diff最小验证；临时根及一次性脚本清理结果见[checks.json](../../dev-docs/validation/2026-12-07-livetime-diagnosis/checks.json)和[cleanup.json](../../dev-docs/validation/2026-12-07-livetime-diagnosis/cleanup.json)。
