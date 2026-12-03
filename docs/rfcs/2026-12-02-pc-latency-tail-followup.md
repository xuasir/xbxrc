# PC 新日志后的输入空载与媒体长尾优化

## 状态与授权

- 状态：工程完成、实机收益待验；主窗口单窗口执行。
- 用户在新日志分析后要求“继续优化”，沿既有输入、帧年龄预算和音频恢复机制推进本轮局部改动。
- 前置：[新日志](../../dev-docs/validation/2026-12-02-pc-log-review-1796204585244/README.md)、[媒体长尾 RFC](2026-12-02-pc-decode-render-input-fixes.md)。

## 问题与目标

新样本有效媒体46.872秒，输入排空max1ms、反馈过期和deadline miss为0。activeDeviceId始终null，Browser仍扫描约185Hz；帧年龄预算缺少VideoFrame.duration来源，timestamp缺证时保持50ms；音频minimum/target长期约160–200ms，40ms提示5秒后neutral并恢复，适应性最低缓冲尚在维持。

本轮减少空设备Main工作，完善已解码帧的低年龄交付，并对音频最低缓冲维持阶段保留有界效果观察。视频短停发生在Browser已解码供给之前，当前修改针对应用侧和恢复后长尾；实际冻结与声音响应接续新构建验收。

## 实施范围

1. BrowserGamepadBackend：设备存在时维持4ms计时读取和rAF；空设备时采用100ms扫描/心跳，rAF在空载间隔内复用已有结果。gamepadconnected/disconnected事件触发即时读取并切换计时周期，stop移除监听与计时器；事件缺失时100ms扫描保持热插拔检测。
2. FrameDeliveryBudget：有效timestamp差分优先，缺证时使用有效VideoFrame.duration；至少6个稳定间隔后形成20–50ms两帧预算。来源切换、明确时间跳变、duration失效重新取证，时钟不确定度与现有stale释放保持。
3. Rust AudioBufferState：一般效果窗口维持5秒；minimum>100ms且target贴近minimum、当前改善不足时，允许等待到15秒。观察到至少20ms改善沿既有improved路径；到期neutral恢复原提示。网络恶化、concealment、可见性/身份/动作失败继续立即恢复；每代次一次尝试。

标准receiver提示、WebRTC同步与音频伸缩继续由现有媒体栈执行。截图与网络共享遵循用户之前限定；协议格式、Worker归属、几何导航及唯一监督保持当前装配。

## 风险与最小验证

- 空设备探测依赖宿主gamepad事件取得及时性；事件缺失时最大100ms扫描，设备存在后的短按/释放保持4ms路径。验证监听回收、连接切换和读取计数。
- duration可能缺失或不可靠；来源和稳定性独立取证，验证0/缺失timestamp、duration变化/来源切换和真实observer过龄释放。
- 音频15秒窗口是最低缓冲适应性观察上限；它保持标准提示且不保证宿主最低缓冲下降。验证正常5秒回退、最低缓冲维持15秒、晚到改善及恶化恢复。
- 一轮定向前端/监督冒烟、pnpm lint:fix/typecheck、cargo fmt；前端Worker构建仅按实际装配变化决定。本轮必要证据归档，临时目录及时清理，实机收益保留待验。

## 进度

- [x] 输入空载扫描和热插拔事件
- [x] 帧时长来源与已解码交付
- [x] 最低缓冲维持时的有界音频观察
- [x] 最小验证、证据与清理

前端7文件97项、Rust恢复监督41项通过，cargo fmt、pnpm lint:fix/typecheck通过。首轮lint的两处新增夹具语句格式已修正，诊断保留；测试各执行一轮。[交付报告](../reports/2026-12-02-pc-latency-tail-followup.md) · [验收证据](../../dev-docs/validation/2026-12-02-pc-latency-tail-followup/README.md)。
