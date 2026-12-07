# 长玩日志中的附加有效信息

现有日志还提供了视频处理反馈、诊断线程成本、输入交接、资源账本、控制面及配置方面的有效信息。**接续调查优先关注A段视频反馈发送期限，以及Render观察元数据在Main的接收成本。** 本轮复用五窗1316行原件，业务源码改动0，临时文件创建0；主问题结论和[帧期限修复](2026-12-07-browser-frame-deadlines.md)保持。

## 视频处理反馈存在独立节拍异常

A的Input执行快照seq44→151，同一channelGeneration：发送视频处理反馈85762→86292份，超过16ms预算2635→2651次，即所选区间530份中16份超期，约3.02%；最终累计比例2651/86292=3.07%。该窗反馈年龄P95约15.25–16.00ms，历史最大21.85ms。B的同类超期0，C/D/E后续累计2次，其P95主要约9.55–11.25ms。

[InputCore](../../src/player/app/input/InputCore.ts)把`feedback.sendAge`定义为视频处理反馈入队到发送的年龄；反馈批处理8ms，发送预算16ms，保留预算100ms。[Input Worker](../../src/player/app/input/input-worker-runtime.ts)把Main入队时间转换到Worker时钟。因此这条信息支持反馈交付/排队/定时器派发在A段更慢，远端收到本地处理信息也相应更晚。控制器采样→发送拥有独立指标，远端根据反馈改变行为的具体结果仍缺证。

这些反馈的expiredFrames/overflowFrames为0，说明已观测反馈最终仍发出。后续优先把A的16次新增超期与媒体空洞、线程观察时刻配对，再审查8ms批处理的实际定时器派发。

## 诊断消息拥有可量化的持续开销

177份Render执行快照按同scope/同renderEpoch首尾差分，得到：

| 窗口 | 观察区间 | 快照频率 | 详细聚合频率 | Worker collect CPU | 元数据交付估算 |
| --- | ---: | ---: | ---: | ---: | ---: |
| A seq49→154 | 11.34s | 9.70Hz | 0.97Hz | 1.77ms/s | 50.04KB/s |
| B seq25→684 | 123.32s | 9.89Hz | 0.99Hz | 1.74ms/s | 51.04KB/s |
| C seq25→124 | 10.11s | 9.89Hz | 0.99Hz | 1.96ms/s | 49.83KB/s |
| D seq41→144 | 10.11s | 9.89Hz | 0.99Hz | 1.63ms/s | 50.50KB/s |
| E seq47→201 | 28.30s | 9.90Hz | 0.99Hz | 1.85ms/s | 55.27KB/s |

元数据字节来自`controlBytesReceived`，属于内部线程消息估算。[RenderWorkerRuntime.collect](../../src/player/infra/render/render-worker-runtime.ts)在postMessage之前结束CPU计量，因此以上1.6–2.0ms/s覆盖Worker快照构造，postMessage复制、Main消费和GC分别需要证据。该数据支持继续审查持续诊断成本；它对某次200ms停顿的因果证明仍有限。

## 输入与资源账本有明确的稳定证据

176份Input执行快照的channel均open，待发输入最多1份，bufferedAmount最大67字节，最近Main→Worker handoff年龄最大1.25ms。B的11份UI摘要failureCount均0，已留存焦点状态为valid；active/inactive操作记录描述scope生命周期。手柄采样窗起点和逐按钮发送时钟在旧投影中缺失，完整输入到像素延迟继续由独立证据确定。

177份Render快照的GPU对象数均2、heldFrames均1、frameRequests均1，rejectedFrames为0。这些指标证明已观察应用帧归属与请求数量有界；进程堆、浏览器媒体缓冲和驱动内部内存各有独立范围。对长期游玩问题，资源账本稳定使应用帧队列持续增长方向的调查优先级降低。

E seq47另外保留一次截图readback的累计结果：completed1、failures/timeouts0，CPU峰22.7ms、等待峰51.3ms，当前pending0。它说明截图路径曾有额外图形成本；实际截图时刻缺少配对，闪烁的同帧因果继续待验。

## 音频恢复与控制面可继续缩小范围

A seq95记录降低buffer提示已applied，seq146记录hintImproved与improved；B/D扰动后存在完整窗补偿比例回到0的记录。恢复逻辑确实运行并观察到改善，实际长期音频buffer值与物理声卡输出时钟仍受旧health缺失限制。

B/C/D/E保留的9份会话控制摘要为playerState=started、phase=sessionReady、pollFailures=0，支持这些观察点控制面继续正常工作。`streamState=Provisioning`属于远端状态字段，`statusTextKey=startingPlayer`是SessionReady的默认文案映射；本地会话与播放器资格分别读取。

[SessionControlTraces](../../src-tauri/src/mods/streaming/runtime_state.rs)将`durationMs`定义为累计轮询墙钟耗时。B后续出现约21.7秒的durationMs，表示累计多次请求耗时；媒体冻结时长使用媒体时钟和帧年龄取证。

## 配置与导出边界提供重要解释资格

225份runtime manifest均记录1440p输入/输出、60fps目标、WebGL2、锐度0、SR关闭、Window Reader→Render Worker；每窗配置投影只有1种。该证据把本次故障调查重点放在NV12导入、浏览器媒体交付、WebGL/合成链。码率上限100Mbps，实际累计接收约27–28Mbps，两者按各自含义使用。

`observedSourceFps`约59.87–104.14fps，rAF刷新估算按窗80/60/120Hz；目标配置保持60fps。估算源FPS、目标FPS和物理屏幕刷新率分别取证，物理高帧率与scanout目前缺证。配置快照的manifest也明确标记export-time，历史游玩配置优先读取runtime manifest。

B手工录制从23:33:15.349到23:35:19.969，实际124.620秒，预设到期为10分钟。ZIP保存所选记录，五窗详细证据共238.61秒；约61.23分钟来自累计检查点。整体长玩体感可以与累计统计关联，逐次故障原因仍由实际留存窗确定。

本轮[原始附加事实](../../dev-docs/validation/2026-12-07-livetime-supplementary-signals/facts.json)保留原件哈希、具体seq与计算口径；一次最小计数/指纹/链接/diff冒烟见[checks](../../dev-docs/validation/2026-12-07-livetime-supplementary-signals/checks.json)。临时创建与清理范围为空，原件及现有业务改动保留。

后续优先复盘A的视频反馈超期，再补齐诊断消息的Main消费成本；两条方向都能复用当前代码和已有日志开展离线审查。
