# 优异网络条件下串流稳定性深入诊断

现有证据把粘滞和冻结定位到**媒体帧按时可用与图形按时完成之间的期限失配**。低RTT和低丢包提供了良好的传输基础；浏览器媒体交付、Window Reader调度、GPU/驱动和合成仍有各自的等待。当前实现用即时提交与平均吞吐保持响应速度，供给停顿、恢复突发和图形完成长尾的联合约束较弱，因此网络指标优秀时仍会出现明显顿挫。

结论分为三种资格：日志确认了供给空洞与图形完成长尾；源码与离线回放确认了调度和健康判定的机制缺口；每次冻结的具体系统触发点、闪烁像素的来源继续保留候选。分析沿用户现有导出完成，业务源码写入次数为0。日期为2026-12-07，日志发生于12月6日，时间均为北京时间。

[本轮证据与回放](../../dev-docs/validation/2026-12-07-livetime-deep-diagnosis/README.md)复用[前轮5份压缩原件](../../dev-docs/validation/2026-12-07-livetime-diagnosis/README.md)。现有导出覆盖5个所选窗、1316行、287份媒体异常样本和35份补充时序；累计检查点合计约61.23分钟，逐窗详细证据238.61秒。前轮20项标准分析器结果直接复用。

## 对前轮结论的校正

1. **丢包按窗解释。** A的`lossRatio`最大0.0001（0.01%）；B/D/E为0；C的最大值0.0489（4.89%），20份样本高于0.01%，时间23:36:51.981–23:36:56.732。该投影消费最近5秒丢包窗口，部分资格走累计兜底；连续20份样本可以反映同一批损失在窗口中的延续。C承担启动期网络/媒体恢复证据，其余四窗承担低丢包环境下的稳定性证据。前轮“全部窗口最大0.01%”的文字已修正，原始事实JSON本身保留了正确数值。
2. **样本身份。** B seq344为`1:3374`，23:34:18.497；seq345为`1:3375`，23:34:18.744。C seq27为`3:27`；下一窗seq30为`3:28`。
3. **Main采样年龄。** B seq348的UI投影读取了989ms前的手柄摘要，实际采样截至23:34:17.757，早于23:34:18.497异常。seq359的摘要截至23:34:18.770，留存256点最大gap7.2ms；日志省略了留存窗起点与poll序号。两条摘要对Main阻塞的证明范围由各自时间资格限定。
4. **提交年龄。** [`renderer-submit-age.ts`](../../src/player/app/stats/renderer-submit-age.ts)在Worker快照年龄≤250ms时使用Worker采样点计算；更旧快照改用Main当前时间。149.2/190.3ms沿原始观测值保留。紧凑异常样本省略了`rendererSubmitAgeObservedAtMs`与对应execution快照年龄，因此这些值属于最后提交年龄代理，具体物理上屏延迟由独立证据测量。

## 故障发生在哪一段

```mermaid
flowchart LR
  A[包到达与完整帧组装] --> B[Browser jitter buffer与解码]
  B --> C[Window TrackProcessor与Reader返回]
  C --> D[MessagePort与Render Worker]
  D --> E[NV12导入RGBA纹理与CPU提交]
  E --> F[GPU与驱动完成]
  F --> G[WebView合成与屏幕刷新]
```

| 等待边界 | 当前证据 | 能支持的结论 |
| --- | --- | --- |
| C之前：帧对应用可用之前 | 播放期Reader最大供给间隔约112–254ms；A接收/解码65.7fps的采样窗同时出现Renderer9.47fps与rVFC217.6ms间隔 | 帧按时交付已经失稳。该边界包含Browser内部媒体调度、解码交付、Window Reader调度及上游到达时序 |
| C→E：应用拿到帧之后 | read→submit留存P95最大约2.5ms，pending/transfer通常约1ms，队列与帧归属有界 | 已观察的应用交接成本较低；最强停顿元组受每秒一次取证和4条留存限制 |
| E→F：提交后的完成 | C/E各有一次fence在提交后约30ms仍未signaled，首次已完成观察约62.5ms | 图形提交/驱动/GPU完成存在真实长尾；具体shader耗时与排队等待分别计量 |
| F→G：真实屏幕呈现 | manifest标记`physicalPresent=unavailable`；video的rVFC与自定义canvas提交各有独立计数 | 屏幕帧年龄、合成丢帧和输入到像素响应保持能力限定 |

在60fps下，一个周期约16.67ms，112–254ms供给空洞覆盖约7–15个目标周期。用户等待画面反馈时，即使输入包已经快速发送，这些空洞也会表现为按键粘滞、拖动迟缓和随后追赶。

## 低丢包窗口与受扰窗口分别解释

### A：交付/显示供给停顿，触发点位于应用可用帧之前

23:14:32.317，seq37：接收和解码65.7fps，Renderer9.47fps，rVFC12.32fps，最大回调间隔217.6ms，freeze3→4，RTT6ms、lossRatio0。随后Reader留存最大供给间隔208.9ms、readWait210.1ms，而read→submit P95约1.15ms。紧邻的音频记录seq41也有1247ms窗口补偿12.4%、子窗峰64.57%。

这组事实支持音视频供给期限共同受扰。约250ms内的解码吞吐65.7fps与约209ms读取空洞可以同时成立：帧在短停顿后成批推进，统计窗仍算出接近或高于60fps的吞吐。包到达、解码完成逐帧时刻与Main长任务缺证，Browser媒体管线/Window读取调度拥有较高调查优先级。纯视频shader耗时对这次音频补偿的解释范围有限。

### B/E：吞吐尚可，交付节拍仍有缺口

B seq344：RTT21ms、lossRatio0，接收/解码63.2fps，回调135.7ms间隔，Renderer44.67fps。Reader留存最大112.3ms，下一窗Renderer64.87fps。B两个累计检查点间120.5002秒提交59.66fps、解码59.80fps，video元素推进49.44fps、rVFC47.10fps；自定义canvas与底层video两条路径的节拍已经分离。

E seq32：RTT4ms、lossRatio0，解码65.2fps，Renderer46.22fps，提交年龄56.4ms；邻近窗最低提交34.57fps，Reader最大供给间隔131.1ms。E存在多次短时波动，平均吞吐需要配合间隔与帧年龄判断。B视频回调较低的长期结果描述video元素观察，canvas真实屏幕推进继续由物理present证据限定。

### C/D：网络/浏览器媒体恢复也参与了故障

C seq27：启动后lossRatio4.89%、接收55.5fps、解码47.6fps、Renderer14.85fps、175.3ms回调间隔；下一窗解码75.7fps、提交79.55fps。启动首帧Reader等待2244ms带`startup=true`，播放期等待单独统计。

D seq33：接收63.5fps、解码11.9fps、回调225.4ms间隔，RTT从约8ms升至162ms；随后浏览器累计framesDropped0→13。音频完整1秒窗口补偿21.5%、子窗峰73.08%。该事件较强地指向Browser接收/播放期限、缓冲/解码恢复或系统共同调度扰动。当前RTT消费候选对的`currentRoundTripTime`，同一个162ms值连续出现可包含测量保持；逐次ICE响应代次缺证。

这些事件共同说明“日常RTT很低”和“某帧按时可用”属于不同事实。5秒丢包率、短窗完整帧吞吐、jitter、解码产出、音频补偿和屏幕期限需要联合判断。

## 源码中三个会放大或漏过问题的机制

### 1. 最新帧单槽约束CPU交接，图形完成拥有独立时序

[`DecodedVideoFrameWorkerSource`](../../src/player/infra/render/decoded-video-frame-worker-source.ts)持续`reader.read()`，TrackProcessor缓冲上限1，应用有一个pending latest与一个inflight。Render在同步提交或丢弃结束后发送ACK，Reader收到ACK立即释放token。ACK确认的是应用CPU处理完成。

[`RenderWorkerFrameSource`](../../src/player/infra/render/render-worker-frame-source.ts)持有当前VideoFrame，下一帧到达时关闭前一帧；[`WebGLFrameProcessor`](../../src/player/infra/render/webgl-frame-processor.ts)对新帧调用`texImage2D(VideoFrame)`，再draw并记录提交。WebGL/浏览器负责异步命令与资源同步。该所有权实现保持有界，逐帧GPU完成和物理present继续由后续队列承担；单槽应用帧数约束的范围至CPU交接。

本次配置锐度0、SR关闭仍使用1440p WebGL2，因此NV12→RGBA导入、canvas绘制与合成链继续工作。GPU/浏览器/驱动实现是合理的本地长尾候选；驱动型号、WebView版本、硬件解码栈和系统GPU调度证据尚缺。

### 2. 60fps准入允许恢复突发，年龄判断从Reader返回开始

[`FramePacer`](../../src/player/infra/render/frame-pacer.ts)在目标≥60fps时直接放行每个新候选。离线执行当前源码，12帧在11ms内到达会全部准入；30fps显式限流只准入1帧。设备C的79.55fps恢复窗与这种策略相容，单个250ms吞吐窗对逐帧突发形状的证明能力仍有限。

[`DecodedFrameObserver`](../../src/player/infra/render/decoded-frame-observer.ts)的stale条件使用“Render接收时刻−Reader完成时刻−时钟误差”。一张帧在Browser内部等候较久、随后在1ms内交付应用时，可以通过该交付年龄条件。该算法保护应用跨线程交付期限，源媒体年龄、Browser内部驻留与GPU队列年龄有各自的边界。

90份Decoded Supply投影的预算均为50ms。[`FrameDeliveryBudget`](../../src/player/infra/render/frame-delivery-budget.ts)要求至少6个近似稳定间隔，跨度比≤1.15时才采用两帧预算；回放均匀60fps得到33.33ms，交替14/19ms保持50ms。设备日志省略timestamp/duration与预算资格来源，预算保持50ms的具体触发原因属于候选。

工程风险是：停顿后恢复供给、候选逐个即时提交、图形异步完成发生叠加。后续应在现有最新帧主线中保留普通供给的即时性，并对恢复突发、媒体帧年龄和图形在途期限建立联合处理。

### 3. 平均吞吐健康门可以漏过短停顿与完成长尾

[`BrowserRenderHealth`](../../src/streaming/runtime/browser-render-health.ts)主要消费3秒平均接收/解码/提交，持续压力再等待3秒。direct Reader路径以提交达到源期望速率判为`renderStable`；`fallback=false`，动作在[`browser-runtime.ts`](../../src/streaming/runtime/browser-runtime.ts)中仅记录建议。

离线回放给出3秒均值60fps、当前提交0fps、提交年龄200ms、最新候选与已提交序号相等，实际分类结果为`renderStable`，连续观察产生建议0条。该模型说明短空洞和恢复追赶可以被平均值稀释，也说明“没有新候选可提交”的供给空洞对渲染层outstanding条件有独立边界。模型用来验证判定机制，设备事件的精确状态由原始日志资格限定。

健康判定还把期望速率取为接收、解码和预算的最小值。当上游同时降速时，应用提交追上降速源便可获得局部健康资格。远程游戏体验需要另行保留目标60fps的期限满足率、提交间隔峰、媒体帧年龄与图形完成长尾。

## GPU长尾怎样解释，闪烁怎样定级

35份补充记录去重得到34个GPU完成样本。其中2个下界超过29ms：C提交23:36:54.955，30.3–62.5ms；E提交23:51:44.116，29.9–62.6ms。fence插入延迟分别约0.2/0.1ms，下界来自一次查询仍未完成，上界含下一次轮询等待。该证据确认图形完成长尾；GPU timer约0.55–0.81ms描述低频留存执行耗时，等待队列与shader执行沿各自计量解释。

这两个提交时刻分别晚于最强冻结约3秒和主要E波动约18秒。它们支持本地图形链存在独立长尾，冻结的逐次因果配对保持中等以下资格。把约30ms直接叠加到某次190ms提交年龄，会混合不同帧、不同窗和不同阶段；报告分别列出两者。

闪烁/坏帧当前分三级：

| 现象 | 当前资格 | 处理方向 |
| --- | --- | --- |
| 冻结、跳变、追赶 | 高：freeze增量、回调/Reader空洞、提交节拍下降、13帧Browser丢弃 | 联合治理媒体供给期限与本地提交/完成 |
| 本地纹理/合成短时错误 | 候选：NV12导入、OffscreenCanvas/WebGL2、图形完成长尾 | 审计同帧纹理身份、资源生命期、context错误及源/输出配对 |
| 解码内容或H264参考帧损坏 | 候选：C损失与D恢复扰动；逐帧参考链和像素证据缺失 | 沿Browser标准恢复与关键帧结果取证 |

`desynchronized=true`属于请求的context属性，日志对实际属性与scanout的证明范围有限。当前源码持帧与关闭顺序具有明确归属；现有证据对错误关闭、纹理污染、黑帧或驱动缺陷的精确归因能力有限。像素来源继续保留待验状态。

## 历史设计为何形成当前边界

[`11月5日最新帧调度RFC`](../rfcs/2026-11-05-browser-latest-frame-scheduling.md)依据此前固定时间槽造成的候选损失，采用即时追逐最新帧；设备GPU/合成队列已列入待验。该方向继续服务低延迟目标。

[`11月26日执行域RFC`](../rfcs/2026-11-26-pc-streaming-execution-domains.md)允许Windows使用Window Reader→Render Worker，Main仍负责实体Gamepad、rVFC、peer和UI。macOS的worker-direct收益、Windows Window Reader资格与系统调度各有设备边界。

[`历史上传比较`](../../dev-docs/validation/2026-11-26-pc-upload-historical-comparison/README.md)显示子上传约8.29ms，相同历史档位texImage约0.30–0.34ms，因此已恢复texImage。当前新证据支持继续审计异步完成、媒体年龄与突发处理，上传API选择继续结合实机成本。当前执行域任务仍为Validation Pending。

## 现有证据即可开展的处理顺序

1. **先修生产证据交付与年龄资格。** A1854、B896、Home896份health缺失与producer行超限精确对应，发布成功率仅约0.7%–0.8%。成熟payload可直接用现有日志/合同离线回放，修六段核心字段预算、producer key损失门，以及各快照的独立采样时间。该缺陷影响诊断完整性；运行卡顿成本需要独立CPU证据。
2. **治理现有最新帧主线的期限。** 核验VideoFrame timestamp/duration资格，建立Browser内部/应用交付/图形完成的分阶段年龄；候选到达后继续即时处理，用latest覆盖与有界local drop处理恢复突发。GPU完成代理维持异步、单探针、有界；实施方案应评估图形在途预算，避免把完成观察变成逐帧同步等待。用本次A/C/E时序和实际源码做稀疏供给、追赶、过期帧与慢完成回放。
3. **健康门同时消费吞吐和期限。** 在原3s/15s监督中保留100–250ms供给空洞、最长提交间隔、媒体年龄与图形完成长尾。代次与数据覆盖保持明确；轻度波动沿局部动作，持续故障沿既有renderer恢复所有者。自动兼容迁移涉及当前用户画质意图合同，作为独立方案审查。
4. **坏帧沿现有两种呈现路径取证。** 可直接进行纹理身份/关闭顺序/context与截图同帧静态审计；下一次自然游玩时再使用现有兼容video路径与WebGL2对照，收口像素来源和真实体感。当前诊断与前三项离线工程准备可以持续推进。

网络健康：A/B/E维持低丢包，C启动期损失、D到达/期限扰动分别定位。恢复健康：Browser累计PLI/NACK/关键帧及freeze恢复有证据，ReferenceChain/cleanAnchor/DisplayStable由Browser能力限定。Media supply：应用可用帧之前的等待是已确认问题。Steady supply：部分区间平均接近60fps，期限稳定性继续单独衡量。Submit/present：CPU交接短，图形完成有长尾，物理present缺证。帧供给delta：D的13帧丢弃明确，received/decoded/Reader/submit差额保持同代、同窗、同采样时钟的资格。

## 最小验证与收口

本轮原gzip离线取数执行一次，实际源码机制回放执行一次；四组回放通过。最终对1316行/287媒体样本/34唯一fence/90预算样本、关键锚点/修正、源码指纹、相对链接与diff完成一次定向冒烟。前轮标准分析器结果复用；本轮临时文件创建清单为空，最终证据与分析方法保留。验收结果见[checks.json](../../dev-docs/validation/2026-12-07-livetime-deep-diagnosis/checks.json)，清理记录见[cleanup.json](../../dev-docs/validation/2026-12-07-livetime-deep-diagnosis/cleanup.json)。
