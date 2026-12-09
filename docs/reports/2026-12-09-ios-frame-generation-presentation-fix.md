# iOS 插帧原帧排程与呈现相位修复

工程修复完成，9 项生产逻辑/真实 Telemetry 冒烟与一次 generic iOS build-for-testing 通过，进入真机验收。[RFC](../rfcs/2026-12-09-ios-frame-generation-presentation-fix.md) · [证据](../../dev-docs/validation/2026-12-09-ios-frame-generation-presentation-fix/README.md)。

## 交付

- 候选启动前绑定已提交原帧，检查身份与目标顺序；失败时当前原帧继续获得提交机会。提交前沿用同一判定，trace 分别记录 `previousOriginalIdentityMismatch` 与 `previousOriginalTargetUnordered`，附带期望/实际前帧 ID 和目标。
- 原帧提交前瞻覆盖现有 1.5 个源间隔上限，及时进入现有有序流水。候选 GPU 计算、latest-only、scope/surface fence、旧结果退役及前原帧 GPU 失败清凭据沿用现有实现。
- 原帧与中间帧共享真实 request→drawable presented 定标。8 样本中位数、3 样本启动，排除负数、非有限、反向回调和超过20ms的长尾；实际提前量受半个源间隔封顶。render/surface/active 代际变化清理定标。
- logical target 表示期望真实上屏；实际 `present(atTime:)` 请求减去该候选的提前量。时间轴在原有 1.5 个源间隔前瞻中保留计算空间，deadline 按实际请求时间减现有提交余量。异步候选持有固定 request，回调定标变化作用于后续帧。
- trace 追加原帧与中间帧 target/request/submit/present、最新配对身份/目标及 `estimatedRequestToPresentDelayMs`/定标样本数。原帧 GPU 完成、实际显示、合成计数、媒体反馈与恢复事实继续独立记录。

## 验证与边界

从生产源码逐字提取纯类型、真实 StreamingDisplayTelemetry 和正式 XCTest 方法，主机 Swift 6 XCTestSuite 执行9项、0失败：30/60模式时间轴与240组批量交付窗口、前原帧身份/顺序、共同定标/异常回调/半间隔封顶、实际请求 deadline、surface 退役、trace 与原帧/合成计数隔离。

设备端 App、XBXRCTests、XBXRCUITests **TEST BUILD SUCCEEDED**，约33.2秒。首次主机探针编译缺少 XCTest Swift overlay 路径，补齐 Developer/usr/lib 后完成唯一一次测试执行；环境诊断归档。设备编译保留现有 OpticalFlow 回调捕获与其他测试/fixture 警告，详见证据；本轮业务修复集中在四个呈现文件和 StreamingExecutionTests。

新日志基线为实际33.97 FPS、mailbox覆盖6308、前原帧配对丢弃6173、共同约+16ms偏移。以上工程验证确认实现及边界，实际 FPS、显示间隔、网络/接收冻结、图像观感、音画同步与输入响应由新真机日志判定。60→120时定标提前量最多半个源间隔，超过该预算的显示排队仍需对应实机证据。

推荐同机同场景、超分开启，插帧开关各记录约60秒；同时核对网络健康、恢复监督、media/steady supply、原帧 submit/present 长尾及帧供给 delta。重点看原帧保留比例、配对失败原因分布、合计实际 FPS、targetOffset 与全部显示间隔。

本轮构建、测试进程均已结束，隔离 DerivedData、SourcePackages 副本、Swift/Clang缓存、xcresult及一次性脚本按清单清理；保留必要探针、编译摘要、诊断与源码指纹。[清理结果](../../dev-docs/validation/2026-12-09-ios-frame-generation-presentation-fix/cleanup.json)。
