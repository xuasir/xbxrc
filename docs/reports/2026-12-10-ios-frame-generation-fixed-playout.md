# iOS 帧生成固定播放延迟实施报告

2026-12-10。固定播放调度和串流横条已接入 iPhone、iPad 的现有 Metal 路径。首版通过 9 项定向 XCTest 后，实机暴露原帧饥饿。本轮修复通过 8 项定向 XCTest 和真机目标编译，修复后的实际帧率与延迟待新包采样。[设计 RFC](../rfcs/2026-12-10-ios-frame-generation-fixed-playout.md) · [首版验收记录](../../dev-docs/validation/2026-12-10-ios-frame-generation-fixed-playout/validation.json) · [实机原帧饥饿修复](#实机原帧饥饿修复)

## 手动与自动中间帧分辨率

2026-12-11。设置页和串流内画面调节共用四个分辨率选项。选择 540p、720p 或 1080p 时，光流按所选高度和实际源图像中较小的高度计算，保持宽高比。原帧交付抖动、播放时间校正与候选超期均保持手动尺寸。超期仅跳过对应中间帧，持续 GPU 超预算时优先显示原帧。“自动”档从 540p 建立播放时间轴，之后按现有压力和恢复规则在三档间调节。现有设置读取为同名手动档，默认仍为 720p。

新日志在 `videoPipeline.resolutionPreference` 记录 `540p`、`720p`、`1080p` 或 `automatic`，可与同一快照的 `workHeight` 及 `frameInterpolation.currentSource` 工作宽高核对。上次移动网络实测中，127 份有效尺寸快照均为 1440p 原帧、540p 中间帧。这份旧记录作为改动前基线。[移动网络实测](../../dev-docs/validation/2026-12-10-ios-frame-generation-fixed-playout/cloud-mobile-1796959275997-2.md)

iPhone 18 Pro 模拟器（iOS 27.2）一次冒烟通过 7 项串流 XCTest 和 12 项设计合同 XCTest。回归覆盖旧值回读、自动档升降范围、源尺寸封顶，以及三种手动档在 450 ms 交付停顿后重新定锚、候选错过时隙和持续 GPU 超预算时的行为。通用 iOS 设备 Debug 编译和串流会话边界检查通过。已清理约 1.05 GiB 临时 DerivedData、xcresult 和日志，清理后可用 25.3 GiB。新包的实际画质与生成帧率待同场景真机采样。[验收摘要](../../dev-docs/validation/2026-12-10-ios-frame-generation-fixed-playout/manual-resolution-smoke.json)

## 12 月 11 日横条时延修订

帧生成开启和关闭时均并列显示 RTT 与本地视频时延。RTT 取视频 ICE 路径的当前往返时延。优先读取 transport 指向的候选对，旧版统计按唯一的显式选中或已提名路径取值。样本有歧义时 RTT 显示 `--`。

本地时延取同一 RTC 观察窗口的两段均值之和。前段是 WebRTC 视频接收缓冲。后段从原帧提交本机解码开始，到 Metal 报告该原帧实际上屏为止。两段分别按出缓冲帧和已呈现原帧统计，横条以 `≈` 标记估算。详情可查看两个分项和原帧样本数。`rtcHealthSnapshot.localVideoLatency` 记录同一窗口的起止、两段均值、合计及样本数。原有 `playoutWindow` 继续保留渲染交付到上屏的分位数。Home 旧日志的 RTT 中位数为 4 ms，平衡和低延迟两段的 51.1 ms、37.6 ms 属于旧的渲染交付口径。[Home 实机记录](../../dev-docs/validation/2026-12-10-ios-frame-generation-fixed-playout/home-lan-1796898048125-1.md)

iPhone 18 Pro 模拟器一次运行 17 项 XCTest，全数通过。生产采样路径的用例在同一秒内呈现两张原帧，解码提交至上屏分别为 20 和 60 ms，加上 8 ms 接收缓冲，得到 48 ms。用例覆盖中间帧、窗口边界、画质切换、错误时间戳、缺项、失鲜、显示表面更换和 GPU 代理。通用 iOS 设备 Debug 编译与串流会话边界检查通过。

截图从上到下为中文手机窄屏开启帧生成、中文横屏关闭帧生成和英文 iPad 开启帧生成。图中 4 ms RTT 和约 60 ms 本地时延来自布局用例。实际新增时延请在同一主机、同一场景分别关闭和开启帧生成，对照新包的本地时延。[横条截图](../../dev-docs/validation/2026-12-10-ios-frame-generation-fixed-playout/local-video-latency-overlay.png)

本轮约 1.19 GiB 临时构建目录、依赖副本、测试包和重复截图已清理，已核验目录移除，卷可用约 26 GiB。仓库保留横条截图与本节验收记录。

横条最终采用 `FPS` 表示原帧实际上屏帧率，`Gen FPS` 表示开启帧生成后的总上屏帧率。“帧延迟”表示上述本地视频估算，RTT 单列。更名后一次模拟器冒烟通过 14 项 XCTest 和串流会话边界检查，已核对中文窄屏开启、中文横屏关闭及英文 iPad 开启三种布局。约 719 MiB 临时目录已清理，卷可用约 26 GiB。[更名后的横条截图](../../dev-docs/validation/2026-12-10-ios-frame-generation-fixed-playout/fps-gen-fps-labels.png)

## 播放调度

低延迟、平衡、流畅优先分别预留 1、2、3 个目标输出周期。平衡档在 30→60 下增加 33.3 ms，在 60→120 下增加 16.7 ms。调度器根据直通原帧的最早可用显示时隙定锚，之后按 90 kHz RTP 差推进逻辑时间，并把原帧及中点映射到屏幕刷新时隙。冷启动用两个物理刷新周期估计尚未测得的呈现提前量，后续使用实际回执。两秒到达偏差窗最多修正一个刷新周期，已排票据保持原目标。[播放调度器](../../iosapp/XBXRC/Platform/Streaming/StreamingPresentationScheduler.swift)

入口和 mailbox 共享四张未消费原帧的容量。B 到达后可使用 A 和 B 启动光流，G 的提交要求 A 已提交并且 B 仍有提交机会。晚到、切镜或编码失败只消费对应时隙。等待期间保留源图像和私有纹理，在最终绘制窗口才获取 drawable。固定播放启动和恢复从低工作分辨率开始，按实际期限及 GPU、热状态和内存余量治理。关闭帧生成时恢复最新原帧优先，SDK 原帧反馈继续归属原帧的 GPU 完成回调。[渲染入口](../../iosapp/XBXRC/Platform/Streaming/StreamingRenderWorker.swift) · [光流调度](../../iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift)

## 首版横条与诊断

帧生成开启后，横条并列显示原帧 FPS、生成后 FPS、帧延迟及 RTT。诊断、横条和 trace 共用 `playoutWindow`。输出帧率取同窗原帧与生成帧的真实 drawable 呈现增量；帧延迟取同一批原帧从渲染入口交付到实际上屏的 P50。详情保留 P95、P99、样本数和固定前瞻。有效秒窗零上屏显示 0 FPS，首窗、代际切换、过期与 GPU 代理使用缺测值。每张图像只按实际呈现票据计数。[呈现采样](../../iosapp/XBXRC/Platform/Streaming/StreamingMetalRenderer.swift) · [指标横条](../../iosapp/XBXRC/Platform/Streaming/StreamingDiagnosticsView.swift)

## 首版最小验收

- iPhone 18 Pro 模拟器的 9 项定向 XCTest 全部通过，覆盖两种输出模式与三档前瞻、RTP 回绕和突发、连续帧对的入口容量、直通路径、冷热恢复、原帧优先及统计窗口失效。
- RFC 示例中，首张原帧在交付后的 58.3 ms 排槽，第一个中间帧在 75.0 ms 排槽。模拟该中间帧超期后，B 和下一个中间帧仍保持 91.7 ms 和 108.3 ms 的目标。另一个用例对 30→60、60→120 各调度 120 张原帧及 119 张中间帧，检查票据顺序。
- 指标用例给定一秒窗内的呈现计数增量，原帧 30、生成帧 28，模型与 trace 都给出 58 FPS。三份原帧年龄 50、58、65 ms 在横条显示 58 ms。9 个相关词条的中英文资源、串流会话边界脚本均通过。
- Xcode 27.2 的通用 iOS 设备 `build-for-testing` 编译了真机 Metal 路径和测试包。结果为 0 个错误，6 条既有告警均来自设置持久化测试。

已清理本轮两份 DerivedData、本地依赖缓存副本、xcresult 和构建日志。隔离目录清理前占用约 1.24 GiB，删除后已核验路径消失、卷可用空间约 32.1 GiB。历史实机分析和本轮验收摘要保存在仓库。

## 实机验收

沿用上次 Cloud 30 FPS 场景，开启平衡档与紧凑性能横条，观察持续供帧期间每秒的原帧数、生成后 FPS 和帧延迟。60→120 使用实际刷新率达到 120 Hz 的设备。新 trace 可按同窗两类 drawable 增量、延迟尾部和跳过原因，对照原帧供给与网络、恢复状态。[上次实机报告](2026-12-10-ios-xbox-video-pipeline-trace-1796888668536-2.md)

## 实机原帧饥饿修复

2026-12-10 的 `runtime-trace-ios-1796897815131-2.jsonl` 记录了两次串流。按各自 peer、render、surface 和 playout 代际的单调时钟窗口对齐 RTC 和真实 drawable 计数，首版在两种播放时序下都损失了原帧。[原始窗口与计数差](../../dev-docs/validation/2026-12-10-ios-frame-generation-fixed-playout/trace-1796897815131-2.json)

| 旧包实机窗口 | 收帧与解码 | 原帧 / 生成帧实际呈现 | 关键证据 |
| --- | --- | --- | --- |
| 第一次复位后，2.046 秒，显示 seq 403–475 | 收到并解码 59 帧 | 0 / 0 | 原帧提交增量为 0。原帧过期累计 27→88，三个采样点的候选剩余预算为 −422 / −500 / −517 ms。此前的显示复位已确认，随后触发 `displayRecoveryFailed`。 |
| 第二次稳定供给，16.076 秒，显示 seq 847–951 | 收到并解码 482 帧，29.98 FPS，各窗供给 30–31 帧 | 110 / 17，原帧 6.84 FPS、总输出 7.90 FPS | 入口满载丢帧累计 674→1047。原帧提交和 GPU 完成各增加 109，实际呈现增加 110，包含窗口起点已经提交的票据。 |

两个窗口内，视频丢包、NACK、PLI、FIR 和冻结计数增量均为 0。第二次串流此前已累计视频丢包 969、NACK 157 和 PLI 9。尾窗结束时 RTT 85 ms、jitter 2 ms、解码耗时 2.57 ms，提交到 GPU 完成 P95 为 2.41 ms，提交到真实上屏 P95 为 20.91 ms。最后一个有效横条窗口有 7 张原帧、1 张生成帧，原帧交付到上屏 P50 为 559.23 ms。最后呈现的原帧与目标只差 0.012 ms。同次快照的交付到接纳耗时达 270.09 ms，旧调度器报告的允许年龄为 63.15 ms。

RTP 时钟与实际交付错开数百毫秒后，首版只在两秒漂移窗内缓慢校时。目标落后时，worker 在获取 drawable 和编码后都可能丢弃还能显示的原帧。目标超前时，等待中的旧图像占住窗口，入口持续丢弃新帧，接纳后的源帧间隔被进一步拉大。首版的匀速排票测试漏掉了这两种故障。

修复在每次接纳时约束物理目标，越界时跳过失配的中间帧，并保留仍可兑现的原帧。入口满载时保留已交接的 A/B，释放最旧的待交接图像，按 RTP 保留最新输入。已经完成编码的原帧晚醒时，按最后一张已提交票据和当前显示相位选择下一格。只有更新原帧也已进入绘制窗口时，worker 才按过期原因丢弃旧队首。新增 `phaseAheadReanchorCount`、`phaseBehindReanchorCount` 和 `lateOriginalSubmitCount` 供下一份 trace 对照。原帧与生成后 FPS 继续使用实际呈现回执。

本分片共 965 行，从 seq 37 开始。严格日志门禁记录 3 项启动锚点缺失和 7 个图片候选操作缺终点。JSON、schema、序列、隐私与体积检查各为 0 项违规。

最终代码在 iPhone 18 Pro 模拟器（iOS 27.2）上通过 8 项定向 XCTest。单调时钟用例覆盖相邻交付间 RTP 前进 450 ms，以及交付停顿 450 ms 后 RTP 只前进一帧。两个方向各校正一次，仍可按时显示的旧原帧保留。恢复后 30→60、60→120 各连续走完一秒的 30、60 个源帧间隔，期间每个间隔都有一个生成帧的模拟呈现回执。另覆盖 270 ms 排队后的首帧定锚、编码晚醒、四张共享额度和横条窗口。Xcode 27.2 通用 iOS 设备 Debug 构建成功，真机 Metal worker 编译通过。[本轮定向验收记录](../../dev-docs/validation/2026-12-10-ios-frame-generation-fixed-playout/trace-1796897815131-2.json)

已清理本轮 DerivedData、依赖副本、xcresult 与临时日志。隔离目录清理前占用约 1.16 GiB，已确认路径移除，卷剩余约 27.5 GiB。用户提供的原始日志和仓库中的脱敏计数摘要保留。新包实机验收沿用 Cloud 30 平衡档，按同一稳定供给窗口对照原帧呈现率、生成后帧率与交付到上屏的 P50/P95。
