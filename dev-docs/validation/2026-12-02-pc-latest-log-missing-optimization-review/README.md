# PC 最新日志缺失排查与近期优化基线复盘

2026-12-02。最近一次 `tauri dev` 游玩的原始 trace 当前缺失。腾讯柠檬在 **15:19:19.794** 的清理目标中包含整个 `/Users/guo.xu/Library/Logs/com.xuasir.xbxrc`，15:19:20.003 报告清理完成、leftSize=0；当前应用日志目录已经消失。三项证据共同支持外部清理导致日志缺失的高置信度判断。

本轮完成目录、源码与清理记录排查，并复盘可读取的最新归档。优化后的设备效果仍保留待验资格。

## 最近一次日志的去向

- [清理证据摘录](cleaner-evidence.txt) 保留原始行号、操作起止及目标目录，源日志其余内容保持原位置。
- 默认日志目录、应用数据目录、仓库、下载/桌面、临时回退目录及可读容器/废纸篓位置均完成查找；单次提权只读复核也取得相同缺失结果。
- 用户确认通过 `tauri dev` 游玩且已关闭应用；进程核对时 xbxrc 已退出，当前聊天没有附加的开发终端输出。该轮 trace 文件名、构建身份和逐帧内容因源文件缺失而未知。
- 当前 `src-tauri/src/shell/mod.rs` 将 trace 指向 Tauri `app_log_dir()/runtime-logs`；开发构建默认 dev，显式生产成本复验采用 production。`runtime_trace/writer.rs` 在关闭时 flush；保留策略仅裁剪历史 trace 文件，保留当前文件。
- 初始化目录失败会使 trace 降级为 off。这是源码中的候选路径，本轮清理证据提供了更强的外部移除解释；本次启动终端输出缺失，具体初始化结果仍未知。

清理记录仅提供目录级证据；该轮每个文件的删除回执与实际游玩起止没有保留。当前可读位置中，最近运行样本的恢复依据缺失。

## 可读取的最新基线

[原始归档与既有归一化事实](../2026-12-02-pc-log-review-1796179308193/README.md)：10:41:48.193–10:43:44.067，115.874秒、1893行；schema v3/dev、macOS Browser Cloud、2560×1440、WebGL2 quality USM、Render/Input Worker。构建41a36123/debug/dirty，采集早于五项修复交付。SHA-256为 `4bb9e298c06114d3acd9e590ef0fc02646884c4baf8e86bd4ac4bcf33494d2ff`。

| 维度 | 基线事实 | 与近期优化的关系 |
| --- | --- | --- |
| 网络健康 | 严格前台RTT中位117ms、P95约158ms、最大177ms；累计残留丢包约0.093%，RTX占接收包约3.46% | 网络延迟和重传负担持续存在；接收修复压力需要同类路径对照 |
| 恢复链健康 | 前台冻结0.211/0.200秒，共0.411秒；随后解码和呈现继续推进；keyframes=6、PLI=3、NACK=3157 | 两次冻结靠近丢包/NACK增长与91–93ms视频缓冲；Browser公开事实支持短暂停顿后恢复 |
| media supply | received=29.943fps、decoded=29.924fps，请求60fps | 客户端解码跟随实际入站；远端游戏/编码/服务适应责任需要发送侧证据 |
| steady supply | videoPresent=29.943fps、callback=28.555fps、rendererSubmit=29.813fps | 当前30Hz节拍接近配平；RTP cadence诊断可补齐mediaTime持续为0时的源节拍资格 |
| submit/present长尾 | 留存窗口draw/upload最大P95=1ms、P99=3ms；严格前台submitAge采样P95=36ms、videoPresentAge P95=43ms | 本地绘制成本较低；等待新帧、CPU提交、GPU完成代理、RVFC和物理上屏分别解释 |
| 帧供给delta | 同一54036ms：received1618→decoded1617→videoPresent1618→callbacks1543→rendererSubmit1611 | callback合批与独立Worker提交同时成立；跨阶段小差值保留边界资格 |

严格完整前台只有54.036秒，60秒稳定性资格为 `INSUFFICIENT_EVIDENCE`。脚本的 `steadyDurationMs=110222` 合并dev和production覆盖，正文采用相同前台计数窗口。media/steady/frameSupply三项在请求60fps口径下为FAIL；CPU分项通过，物理scanout与Native恢复链按能力解释。

## 原始异常锚点

- seq165/167：后台attach延后显式播放；seq248/250：前台沿原元素、peer与代次续播。runtime error、execution failure及sampling unavailable均为0。
- seq1709/1710，10:43:28附近：新增丢包19、NACK64，视频缓冲93.19ms，音频concealment约9.83%；冻结0.211秒。
- seq1740/1741，10:43:29附近：新增丢包50、NACK119，视频缓冲91.21ms；冻结0.200秒，后续解码/呈现追赶。
- seq1838：readWaitMax=210ms、receiveIntervalMax=212ms；read→submit留存P95=2ms、max7ms，receive→submit max2ms、pendingWaitMax=0。高置信度瓶颈位于新帧供给之前，网络修复与解码等待的逐包分配仍待更多事实。
- seq1843/1844：Input neutralAccepted=true；Render关闭15ms确认，heldFrames=0、gpuObjects=0。producer/backend flush与执行清理完成。

`trackingSource=videoFrameCallback`；55条telemetry中renderStable=50、frameDeliveryLimited=5，callbackGap合计15、presentedJump合计81，最大回调间隔217ms；dropped-like为回调/推进现象，Browser实际framesDropped=2。源mediaTime持续为0，使旧sourceFpsEstimate缺证；RTP与原生呈现字段已经在原始诊断中出现。

关键帧、NACK的逐请求抑制/合并、响应、late/skipped/expired和有效率缺少公开对应事件。Native ReferenceChain、cleanAnchorCommitted、DisplayStable、建链率、repairability连续性及综合恢复评分均为UNSUPPORTED；Browser依据关键帧解码、冻结结束和连续推进判断恢复。

## 五项近期修复的验收判断

| 已交付改动 | 基线提供的对应事实 | 当前设备验收资格 |
| --- | --- | --- |
| 输入源时间保真、前台250ms/keep-active后台2000ms租约 | seq1805物理样本年龄历史最大664ms，输入交接max1ms、队列P95=3ms；正常退出neutral通过 | 需要新trace中的失活归零、恢复和前后台资格；历史最大值需按当时可见性解释 |
| mediaTime/RTP双源cadence与unknown诊断 | 旧mediaTime为0，源FPS缺证；实际入站约30fps、请求60fps，供给差值episode持续53.768秒 | RTP后备字段具备基线依据；新sourceFpsClock、unknown收敛和局部交付判断待验 |
| Rust音频40ms receiver提示、5秒效果观察及恢复 | actual初期约200ms，末尾85.83ms；target/minimum末尾100ms，audio ready、recoveryAttempts=0 | 缓冲回落是明确目标；hint支持、动作/效果与听感均需要新样本，宿主minimum继续约束实际效果 |
| 单PBO/fence异步截图 | 基线rendererCaptureFramesTotal=0 | 基线未触发截图；新captureReadback路径、截图窗长尾和资源归零待验 |
| 两帧20–50ms交付年龄预算 | seq1838仍为固定50ms；健康read→submit约2ms | 稳定30fps两帧仍钳制50ms，稳定60fps约33ms；主要收益窗口为繁忙/截图/驱动受压，设备收益待验 |

本轮范围为日志排查与分析，既有五项修复及体验连贯性任务继续保持Validation Pending。首帧等待/取消、来源返回及再次游玩的新行为也需要优化后构建身份对应的实际样本。

## 最小验收与收尾

summary、production health、Browser behavior各执行一次；退出码0/2/2，后两项的FAIL与60fps供给及证据资格相符。JSON解析、原始哈希、清理证据链及退出顺序核验见 [checks.json](checks.json)。

归档保留本轮报告、数值、原始锚点和最少量清理摘录；原始trace复用既有gzip。临时解压和分析输出清理结果见 [manifest.json](manifest.json)。

建议将 `/Users/guo.xu/Library/Logs/com.xuasir.xbxrc` 加入腾讯柠檬清理忽略列表。随后用当前 `tauri dev` 取一次连续前台至少60秒的同档样本，包含短按、一次截图和独立前后台窗口；关闭后及时归档，以同配置比较帧率资格、音频回落、输入租约及截图长尾。

后续交付：用户明确要求开发与发行日志分流后，debug已改为当前项目 `runtime-logs/`，release沿系统应用日志目录；production采样复验在debug中继续写项目目录。实现与5项最小冒烟见[分流证据](../2026-12-02-pc-dev-release-trace-root-split/README.md)。上述清理证据对应分流前的运行样本。
