# iOS 串流去色带与帧生成交付

2026-12-08 完成工程接线。设置和串流内的「画面调节」均提供「去色带」及「帧生成（实验）」，两项默认关闭。旧 JSON 的超分、锐化和色彩参数可以继续加载。串流内可以即时调整或保存为下次串流默认值。 [RFC](../rfcs/2026-12-08-ios-stream-picture-effects.md)

- 去色带使用两像素半径的四点取样，按约 1–3 级 8-bit 局部色差衰减平滑，保留高对比边缘。最终的 8-bit drawable 输出在固定屏幕坐标添加最多半级的抖动。
- 帧生成使用 iOS 26 VideoToolbox 的纯时间插帧。三段 RTP 间隔与到达节拍符合约 30 FPS 后进入候选，系统检查设备、输入格式和分辨率支持。后台预热，缓冲池最多分配两张输出，合成提交截止为后一张原帧到达后 14 ms。过期或出现更新原帧则呈现原帧。
- 合成帧的实际呈现计数单列在串流诊断及显示健康 Trace 中。兼容显示直接走原画，保留两个开关值。

iOS 26 Device/Simulator Swift 6 定向类型检查通过，主机逻辑冒烟覆盖旧偏好、两个开关回存、稳定节拍、截止和呈现事实隔离。本机缺少 WebRTC 制品和 Metal Toolchain，系统运行时未能取得 Metal GPU，完整 App 构建与画面像素仍待具备条件的环境验收。临时目录已清理。 [验证记录](../../dev-docs/validation/2026-12-08-ios-stream-picture-effects/README.md)

实机先分别开关两项，用暗部渐变和 HUD 核对去色带效果，再用稳定 30 FPS 串流对照真实帧和合成帧呈现、输入到画面时延、音画同步与温升。

## 帧生成日志专项

`displayHealthSnapshot.payload.frameInterpolation` 汇总尝试、就绪、提交、实际呈现与准时呈现，分列准入跳过、提交前超时和原帧抢占。VT 排队、处理、原帧到达至输出就绪、drawable 获取、提交至实际呈现和目标偏差提供有界 P95/P99。最近一次合成呈现带原帧 ID、目标、提交和实际呈现时间。目标按上一张原帧实际呈现后的名义 60 Hz 间隔估算。

iOS 26 双 SDK 定向类型检查及主机聚合冒烟通过。合成的生产快照为 2,513 B，schema、序号、预算和隐私门通过。接下来在稳定 30 FPS 真机串流导出 Trace，按渲染代次和图层配置读插帧数据。 [专项验收](../../dev-docs/validation/2026-12-08-ios-stream-picture-effects/README.md#帧生成日志专项)

Mac 首轮实测聚合了 931 次处理器未就绪。本轮已补充 `frameInterpolationPreparation`，记录失败阶段、实际解码缓冲区尺寸、FourCC、系统支持格式与原始状态码。实际 WebRTC 装配的 Device/Simulator 定向类型检查和合成 Trace 校验通过。 [VT 初始化验收](../../dev-docs/validation/2026-12-08-ios-stream-picture-effects/README.md#vt-初始化分段)

Mac 新日志确认 1440p 与 720p 的 `420f` 输入都停在 `sourcePixelFormat`，VT 支持列表为 `420v`。同窗实际呈现 30.00 FPS，合成帧为 0。优先用实际 720p 验证范围转换，再核对 1080p 和移动真机。 [Mac 帧生成复测](../../dev-docs/validation/2026-12-08-ios-stream-picture-effects/mac-cloud-1796711512119.md)
