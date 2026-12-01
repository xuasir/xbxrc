# PC 视频启动切后台的播放中断修复

2026-12-01。工程修复与最小冒烟完成，实机结果保持 Validation Pending。

## 问题与当前行为

[最新实机日志](../2026-12-01-pc-log-review-1796116234867/README.md)在前两次启动的 ICE 交换阶段记录 hidden 与 `AbortError` 同拍，随后进入 executionFailed 并清理远端会话。旧 PlaybackService 将当前 `video.play()` 的所有拒绝直接广播到全局 error；日志的具体操作来源需要新版本证据确认。

修复局限于现有 PlaybackService：

- 当前视频元素在后台创建时，显式 play 等待可见窗口；回到前台时沿原视频与 renderer 继续播放。
- 在途 play 的 AbortError 同时满足“当前后台”或“该次请求经历可见性变化”时，记录 videoPlaybackInterrupted，保留当前媒体；前台恢复时发起一次续播。
- 重复可见性通知共用在途 play；后台拒绝晚于前台返回时，拒绝处理完成后自动续播。
- 可见性保持稳定的 AbortError、权限失败及其他播放错误仍进入全局错误通道；前台续播再次失败时结束该恢复尝试。
- 重建和退出使用既有视频元素身份与清理回调：释放 visibilitychange 监听，旧 promise 结果按旧元素身份隔离。
- 诊断沿既有 `media.resourcesObserved → browserMediaResourcesObserved` 通道记录 videoPlaybackDeferred / Interrupted / Resumed / Failed，携带 source=video.play、operation、visibility、visibilityRevision、paused 与错误 name/message。保留当前 trace profile 和准入行为。

主实现：[PlaybackService.ts](../../../src/player/app/media/PlaybackService.ts)。测试：[PlaybackService.test.ts](../../../src/player/app/media/PlaybackService.test.ts)。日志分析中的两次上游接收供给中断保持原窗口定位，本轮沿现有 WebRTC、独立 VideoFrame 供给与渲染装配执行。

## 最小验证

| 检查 | 结果 | 证据 |
| --- | --- | --- |
| 播放生命周期与独立帧 CPU 像素合同 | 2 文件 25 PASS；包含 9 项新的可见性中断、迟到结果、失败与监听释放回归 | [targeted-tests.log](targeted-tests.log) |
| pnpm lint:fix | PASS | [lint-fix.log](lint-fix.log) |
| pnpm typecheck | PASS | [typecheck.log](typecheck.log) |
| 差异与证据收口 | PASS | [checks.json](checks.json) |

首轮 lint 的五项单行多语句提示已修正，原诊断保留在 [lint-fix-initial.log](lint-fix-initial.log)。测试执行一次，最终通过后完成收尾。工程验证覆盖受控 Promise 与 EventTarget 生命周期；WebKit 实际后台行为由实机短测确认。

本轮测试输出直接归档，一次性脚本在内存执行，专属临时路径清单为空。所有本轮验证进程均已结束；原始用户日志、工作区已有修改与共享依赖缓存保留。源码哈希、变更快照、命令结果及磁盘核验见 [manifest.json](manifest.json) 和 [checks.json](checks.json)。

建议重启当前桌面应用，在连接等待阶段切后台后返回前台，确认原会话继续连接且出现 videoPlaybackInterrupted/Resumed 或 Deferred/Resumed；前台正常启动继续覆盖真实失败提示。再以原 1440p 场景短串流并正常退出，用新 trace 接续核对网络、Browser 公开恢复、media supply、steady supply、submit/present 长尾与帧供给 delta。
