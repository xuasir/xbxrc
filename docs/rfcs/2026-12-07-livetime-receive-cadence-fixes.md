# 长玩接收缓冲与源节拍修复

状态：Validation Pending（工程完成，实机待验）。日期2026-12-07。用户“修复”明确授权承接基础呈现代理与观测切换报告，单窗口执行。[报告](../reports/2026-12-07-livetime-receive-cadence-fixes.md)与[验收证据](../../dev-docs/validation/2026-12-07-livetime-receive-cadence-fixes/README.md)已归档。

## 问题与目标

原日志接收至预计呈现代理A40.18/B35.47ms，解码处理约1–3ms；B两次备用rAF，源时钟切换53次。视频接收器当前采用浏览器默认缓冲目标，源节拍选择优先mediaTime并允许备用观察推进基线，capabilities浮点源FPS参与manifest身份。

## 实施边界

1. 复用已有receiver buffer controller，统一为音频/视频按track精确选择的单一控制模块。当前视频track到达时请求标准RTCRtpReceiver.jitterBufferTarget=0，读回并记录applied/unsupported/failed；浏览器自适应最小播放延迟继续有效。旧track/peer退休恢复原值，音频既有控制保持同一行为。
2. 源节拍只使用原生videoFrameCallback的匹配时间/计数基线；RTP 90kHz优先，mediaTime作为缺RTP后备，保持回绕与缺字段重基线。备用轮询继续报告呈现推进，原生重复计数提供unknown资格。运行时源时钟改变时重置源FPS留存窗。
3. manifest身份忽略连续observedSourceFps数值；源能力、时钟、目标配置/期望内容变化继续产生新manifest。事件内容保留发布时的原始估算。
4. 补齐expected-presentation-proxy生产枚举。缓冲hint回执加入既有manifest能力字段，实际缓冲效果沿既有连续健康桶jitterBufferMs、供给delta和冻结计数验证。

## 风险与验收

标准target=0是最低额外缓冲请求，浏览器仍按网络到达、恢复及音视频同步计算最小值，实际35–40ms改善幅度待新构建自然游玩。API缺失/拒绝采用能力资格；原有Peer/Reader/Render/输入协议、feedback wire时序保持。备用看门狗此前续期修复保持，真正停顿的后备轮询继续可用。

最小定向验证：视频hint选中/恢复/拒绝/旧peer隔离，音频兼容；原生RTP与media差异、重复counter、轮询介入、回绕/30–60fps与时钟换代；manifest数值去抖与真实能力变化，生产资格/字节预算及Rust共享投影。最后lint:fix/typecheck与归档清理，实机体验标记待验。

## 完成记录

统一receiver控制与视频0ms请求、原生RTP优先/备用隔离、24点换钟重基线、manifest数值去抖及共享生产资格已完成；8个定向前端文件112项、Rust合同1项、lint:fix/typecheck通过。原manifest通过当前TS实现回放225→62，全部配置、能力、源时钟与代次变化保留。200ms空洞的系统触发点、实际缓冲改善及像素闪烁接续新构建自然游玩验收。
