# 音视频到达空洞与首帧冷启动追查

本轮确认了两条更精确的边界：**693ms 冻结对应接收方向的真实供给空洞；406ms 首帧长尾落在 VideoFrame 导入与导入后强制 GPU 错误检查的共同计时段。** 系统日志独立记录显示层 693.86ms 帧间隔，GL 准备阶段仅 6ms。远端产出/发送、网络排队到达与 Browser 接收调度之间的最终归因，以及首帧两个 GL 调用的耗时分配，继续需要对应边界取证。

日期为 2026-12-07，时间均为北京时间。使用 task-run 简单分析路径、analyze-runtime-logs 与 decision-trace，单窗口执行，业务源码改动 0。[证据目录](../../dev-docs/validation/2026-12-07-pc-arrival-cold-start-investigation/README.md)保存一次实际源码模型、定向系统记录、源指纹和最小检查。

## 接收空洞的证据链

复用上一轮保存的 1920 行完整会话，构建为 Browser/debug `bd2dda9f`，1440p60、USM 锐度 3、worker-direct。下列 seq 使用原运行日志编号，导出通过 sourceSequence 对应。

| seq | 时间 | 视频入包 / 音频入包 | ICE 传输收包 / 收字节 / 发字节增量 |
| --- | --- | --- | --- |
| 693 | 13:51:44.114 | 511 / 12 | 545 / 586007 / 2542 |
| 720 | 13:51:44.370 | 8 / 13 | 43 / 7438 / 1326 |
| 725 | 13:51:44.621 | 0 / 3 | 7 / 693 / 403 |
| 732 | 13:51:44.872 | 0 / 0 | 0 / 0 / 391 |
| 745 | 13:51:45.116 | 530 / 34 | 595 / 618251 / 2207 |

视频连续两个 251/253ms 采样窗零入包，完整帧和解码增量也为 0。视频最后包时间停在 13:51:44.225614；整个 candidate pair 最后收包时间停在 13:51:44.417。空洞期间出站字节继续推进，ICE/DTLS 保持 connected，pair 身份保持，接收恢复后 consent request/response 从 7/7 变为 8/8。RTT 12–14ms 表达最近有效测量，零到达窗的即时健康按独立收包事实判断。

seq801 保存同一帧 sequence521 的峰值元组：Reader 13:51:44.229–44.922 等待 693ms，接收间隔 695ms，随后交接约 3ms、consume 0ms。系统 GPU 进程于 13:51:44.912759 记录 `LocalSampleBufferDisplayLayer::enqueueVideoFrame` 间隔 **693.861333ms**；同一显示层在首帧与后续帧持续出现，来源与本次应用关联。WebCore 每 60 帧的 OnFrame 里程碑从 frame480 的 13:51:43.561 推进到 frame540 的 13:51:45.223，用时约 1.662 秒，进一步确认 Browser 媒体供给边界的停顿。

应用执行域仍有活动：空洞内存在输入发送和 Main 采样事件；相邻 Render 快照交接年龄 1ms，控制消息 127→137，Input 通道 open、积压为 0。整个 Main 持续冻结 700ms 的解释优先级降低。诊断菜单首次打开时间为 13:51:50.088，位于冻结恢复后约 5 秒。

恢复时关键帧与 PLI 增量均为 0，正常 delta 帧解码恢复；该窗视频丢包增量 1、NACK 增量 1。大规模丢包破坏参考链的解释优先级降低。高优先级候选为远端视频产出/发送暂停、传输排队后交付、Browser 接收执行域调度。三者需要发送/到达边界的同窗观测进一步区分。

## 系统日志与背景异常

读取 13:51:32–13:51:46 的 14 秒窗口，按本次应用与相关 WebKit PID、WebRTC 和错误类别收敛为 1299 条，保留脱敏 JSONL gzip。主应用 PID 与运行 trace 的 PID 一致；GPU/WebContent 的显示层和轨道 ID 构成关联旁证。

- 1092 条 `IPC::Signal::signal ... error 10000003` 在 13:51:36–43 的流畅区间也以约 112–122 条/秒出现。冻结秒的数量下降，与帧供给下降同向；这些错误作为持续背景异常保存。
- `getDefaultIPAddress connect failed, useIPv4=0` 约每 2 秒出现一次，IPv6 无路由记录属于该地址族。选中串流路径的身份稳定；该枚举错误保留独立资格。
- Wi-Fi 相关命中主要为 `GET WIFI ASSIST OVERRIDE REASONS` 请求不受支持。漫游、接口断开及逐包网络到达的直接证据仍缺。
- 13:51:32.433 有一次 `pending main thread dispatch stuck for 0.52s`，位于启动/attach 阶段；它是新增的启动调度旁证，和 13:51:44 的播放冻结分别解释。

## 首帧冷启动的调用边界

seq500 的 lifecycle/resources 给出：

| 阶段 | 记录 |
| --- | --- |
| renderer attach | started300888 → completed301601，713ms，Main 时钟资格 |
| Render GL preparation | started301593 → finished301599，6ms，Worker 校准时钟资格 |
| 首个候选/首绘开始 | 304622，sequence1 |
| 首绘提交/renderer commit | 305028，draw406ms、upload406ms、submit0ms |
| 资源 | texImage2D 完整导入1次、GPU错误检查2次、SR关闭、输入NV12/输出RGBA |

校准时钟对应首绘约 13:51:35.666–13:51:36.072。GL 准备与首帧调用段分别取证，shader/link 的 6ms 准备记录降低其作为这次 406ms 主因的调查优先级。VideoFrame 已抵达后，`renderFrame` 的上传计时包含：

`bindTexture → texImage2D(VideoFrame) → 首次导入后的 guard.check(force=true)/getError → uploadFinished`

[webgl-frame-processor.ts](../../src/player/infra/render/webgl-frame-processor.ts:817)中的 upload 同时覆盖导入和首次强制检查；[WebglRuntimeGuard.check](../../src/player/infra/render/webgl-runtime-guard.ts:39)调用同步 `getError()`。首帧资源 gpuErrorChecks=2，分别对应 setup 和首次导入检查。对 WebKit 内部颜色转换、GPU资源创建、跨进程调用与驱动等待，各自占比继续保留待证。

实际 TS 源码受控模型分别注入 texImage/getError 耗时 406/0、0/406、200/206ms，三组均报告 cold upload406、draw406、submit0；随后一帧 upload1ms。该结果证明当前字段对两个调用具有相同投影。模型 GL 准备阶段预先完成，模型数值用于检查计时边界；设备耗时依据原日志。首帧 GPU fence 样本数为 0，之后的低频 fence 完成上界约 9ms 保留后续窗口资格。

在首帧之后、冻结之前，seq640 的末 256 帧 upload 均值 0.254ms、P95/P99 均 1ms。此前[实机上传对照](../../dev-docs/validation/2026-11-26-pc-upload-historical-comparison/README.md)记录 texImage2D 稳态约 0.30–0.34ms，texSubImage2D 约 8.29–8.34ms；当前继续保留 texImage2D、同帧复用与现有 Worker/context 归属。

## 六维资格与下一步

网络：接收方向空洞获得传输总量与系统显示层交叉证据。恢复链：普通 delta 恢复、PLI/keyframe 增量 0，Browser Native 门保持 unsupported。Media supply：Reader 的 693ms 等待与系统入显示层的 693.86ms 一致。Steady supply：此前独立 64.068 秒段接收/解码/呈现约 59.1fps，短空洞单列。Submit/present：首帧 406ms 计时分解待证，空洞帧交接约 3ms，物理上屏继续缺证。帧供给 delta：终态 Reader3817 = overwrite31 + delivered3786，ACK3786、held/GPU归零；完整统计见[前轮六维报告](../../dev-docs/validation/2026-12-07-pc-play-log-review-1796622390528/README.md)。音频恢复后的 447–469ms 缓冲拖尾沿前轮同窗事实保留。

下一步优先在同一 Render Worker 内补齐首帧 VideoFrame 导入与导入后 GPU 错误检查的独立计时，保留原 upload 总量、首帧身份、格式和尺寸。接收侧采用同窗 UDP/系统网络到达与 WebRTC 输入计数区分远端发送、网络排队和 Browser 接收调度，再决定有针对性的预热或治理。

## 最小验证与清理

实际源码模型一次执行三组注入及后一帧冒烟通过。定向日志提取、sourceSequence、系统 693.86ms 显示层锚点、6/406ms首帧分段、构建源码指纹与文档链接作一次最终核对。业务源码改动0；保留复算脚本、脱敏必要系统记录和最终诊断，广域系统输出仅用于定位并释放工具存储。临时文件、DerivedData、xcresult、构建与测试进程创建0；系统日志读取进程均已结束。检查与磁盘结果见证据目录 checks.json。
