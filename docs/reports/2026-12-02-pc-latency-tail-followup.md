# PC 空设备扫描、帧年龄与音频观察交付

新日志中，空设备仍承担约185Hz的Browser读取，媒体时间戳缺证时交付预算保持50ms，音频最低缓冲维持高位时40ms提示在5秒后结束观察。本轮在现有输入、DecodedFrameObserver与Rust监督内收敛这三处行为。

- 空设备每100ms探测和发布心跳，rAF在空载间隔内复用已有结果。连接/断开事件立即读取，发现实体设备后恢复4ms补采；事件能力缺失时由100ms探测接续。停止回收事件监听、rAF和计时器，旧代次回调保持隔离。
- 有效媒体时间戳差分优先，恒定或缺失时间戳由VideoFrame.duration补充。每个来源至少6个稳定间隔后形成20–50ms两帧预算；60fps约33.33ms。来源切换、非法时长和时间跳变重新取证。Main/Render共享观察器继续依据校准时钟的帧年龄下界释放旧帧，并完成ACK。
- 音频一般效果窗口保持5秒；minimum>100ms、target<=minimum+20ms且缓冲改善不足20ms时，观察最多到提示应用后的15秒。晚到改善按improved结算；到期neutral恢复，网络或concealment恶化继续恢复。标准receiver提示和每代次一次尝试沿原机制执行。

前端7文件97项、Rust恢复监督41项定向冒烟通过，覆盖热插拔、短按释放、Observer旧帧关闭/ACK、共享Render消费者、音频动作与恢复监督。cargo fmt、pnpm lint:fix/typecheck及diff检查通过。首轮lint发现新增夹具两处一行多语句，修正后通过；定向测试各执行一轮。证据、源码指纹、索引保护和本轮临时清理结果归档至[验收目录](../../dev-docs/validation/2026-12-02-pc-latency-tail-followup/README.md)。

当前工程证据覆盖应用侧交付与观察边界。新构建实机验收采用1440p60、USM锐度3、至少60秒连续前台串流，检查空设备扫描频率、实体手柄短按释放、帧预算和submit/present长尾，并复盘音频minimum/target及15秒效果窗口。视频断供、冻结和实际声音响应持续按网络、恢复链与帧供给事实归因。截图和协议网络共享遵循用户已限定的范围。

[RFC](../rfcs/2026-12-02-pc-latency-tail-followup.md) · [前置新日志](../../dev-docs/validation/2026-12-02-pc-log-review-1796204585244/README.md)
