# iOS 插帧配对连续性与显示恢复截止联动

工程修复已完成，8项Rust恢复回归、12项生产Swift/Telemetry冒烟及generic iOS build-for-testing通过，进入真机验收。[RFC](../rfcs/2026-12-09-ios-frame-generation-recovery-continuity-fix.md) · [证据](../../dev-docs/validation/2026-12-09-ios-frame-generation-recovery-continuity-fix/README.md)。

## 交付

- Rust显示恢复区分完整帧供给中断与持续显示故障。供给中断记录`displayRecoveryAwaitingSupply`，4秒基础观察到期后以`displayRecoverySupplyInterrupted/superseded`交还既有媒体监督；已恢复的新代际原帧获得最多3秒附加稳定观察，总观察期限7秒，连续3秒改善成功优先判断。持续供给且显示停滞保持原4秒故障出口，episode单次预算保持。
- 中间帧目标取已提交相邻原帧目标与当前原帧目标的中点，修正重锚后固定半间隔造成的目标反转。身份变化、目标容量不足、scope/surface退役及提交前配对门禁沿现有实现。
- 原帧前瞻使用当前candidate/drawable P95预算、生成提交余量、1ms抖动余量和半个源间隔，保持1.5源间隔封顶。原帧和合成图像、共同相位定标、固定异步请求、deadline与独立媒体反馈沿现有装配。

## 验证

Rust显示恢复8项、0失败：晚到恢复首帧、供给中断交还媒体监督、持续显示故障、间歇首帧观察上限及原有作用域/episode预算回归。cargo fmt完成。

主机Swift6从当前生产纯类型、真实StreamingDisplayTelemetry和正式XCTest方法逐字提取，12项、0失败；覆盖30/60模式重锚目标、中点、身份/容量门禁、实测预算deadline、原帧提交、共同定标及生成计数隔离。

generic iOS App、XBXRCTests、XBXRCUITests **TEST BUILD SUCCEEDED**，32.262秒；构建重新编译修改后的xbox-streaming和xbox-ios-bridge。首次Rust筛选命中0项、首次Xcode在SwiftPM缓存权限处停止，环境修正后完成有效回归和业务构建，诊断保留。编译保留已有OpticalFlow回调捕获及测试fixture警告，见证据摘要。

## 真机验收与清理

本轮工程验证确认恢复分支、目标数学关系和装配编译。实际FPS、均匀上屏、尾部完整帧停滞、submit/present长尾、HUD/文字画质及输入/音画体验由新真机日志确认。重锚后的目标间隔仍受屏幕刷新量化，有界稳定观察按采样节奏消费。

推荐同机同场景记录1080p请求＋超分＋插帧约60秒，重点核对恢复终态、`displayRecoveryStabilizing`与供给中断原因、目标顺序拒绝数、原帧保留、实际FPS及上屏P95/P99。

本轮构建、测试进程已结束；隔离DerivedData、两个xcresult、SourcePackages副本、模块缓存、临时二进制及一次性内容按清单清理。生产源码、源码指纹、正式探针、测试/编译摘要和共享Cargo/SwiftPM缓存保留。[验收与清理](../../dev-docs/validation/2026-12-09-ios-frame-generation-recovery-continuity-fix/verification.json)。
