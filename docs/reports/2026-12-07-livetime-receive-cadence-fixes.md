# 长玩接收缓冲与源节拍修复

视频标准缓冲提示、原生源节拍计时、manifest去抖及生产时间源标签已完成工程修复。8个定向前端测试文件共112项、Rust共享合同1项、lint:fix与typecheck通过。原225份manifest通过当前发布实现回放后保留62份，减少163份重复发布；全部配置、能力、源时钟、代次与采样档位变化继续保留。

日期2026-12-07；原日志发生于12月6日。状态：工程完成，实机 Validation Pending。用户“修复”明确授权，[RFC](../rfcs/2026-12-07-livetime-receive-cadence-fixes.md)与[验收证据](../../dev-docs/validation/2026-12-07-livetime-receive-cadence-fixes/README.md)配套归档。前轮帧期限、Main峰值证据及页面改动按基线指纹保留。

## 实施结果

| 问题 | 当前行为 | 证据边界 |
| --- | --- | --- |
| 视频接收器使用默认缓冲目标 | 当前有效视频track交付前请求标准jitterBufferTarget=0，读回回执；换轨、退出及peer退休恢复原值 | 请求最低额外缓冲目标；网络到达、恢复与音视频同步所需最小值继续由浏览器自适应 |
| mediaTime推导约104fps、有效RTP推导60fps时优先mediaTime | 同一原生rVFC窗口按呈现计数与90kHz RTP估算，优先RTP；缺有效RTP时使用同窗mediaTime | 源节拍估算与物理屏幕刷新分别计量 |
| 备用轮询介入源节拍基线、重复计数仍可能推导FPS | 原生时间/计数独立保存；备用timeupdate/rAF继续报告画面推进，源FPS资格为unknown；重复和回退计数分别留证 | 原生回调恢复后继续使用匹配的原生基线；缺字段、回绕及30fps路径已覆盖 |
| 源时钟换代仍混用24点留存窗 | 时钟变化及超过1500ms观察空档时重新建立估算窗 | 至少6个有效样本重新资格化内容目标 |
| 连续FPS浮点变化产生重复manifest | 身份比较排除observedSourceFps连续数值；发布内容仍携带当时估算 | 源资格、时钟、配置、代次等变化继续发布 |
| 预计呈现时间源标签被生产合同丢弃 | 生产枚举保留expected-presentation-proxy；增加视频提示能力与数值回执，过滤trackId | receiveTime→expectedDisplayTime保留预计呈现代理语义，真实解码完成与canvas物理present独立取证 |

接收器控制复用[统一buffer controller](../../src/player/infra/webrtc/receiver-buffer-target.ts)，音频按原接口与track归属执行；视频能力经Transport、SessionService、PlayerClient进入既有manifest。API缺失或拒绝时交付继续，旧peer回调沿现有身份门隔离。反馈wire时序及Browser/Reader/Render主线按原归属执行。

## 原日志回放

[回放脚本](../../dev-docs/validation/2026-12-07-livetime-receive-cadence-fixes/replay-manifests.mjs)直接加载当前TS发布实现。输入复用原gzip，SHA256与前轮事实逐窗匹配；最小统计样本只提供历史代次、时钟和音频采样档位，发布保留seq与完整身份预期逐项一致。

| 窗口 | 历史manifest | 修复逻辑保留 |
| --- | ---: | ---: |
| A | 20 | 8 |
| B | 138 | 21 |
| C | 18 | 9 |
| D | 19 | 12 |
| E | 30 | 12 |
| 合计 | 225 | 62 |

重复发布减少72.44%属于原观测的机制回放收益。原生RTP优先后设备源时钟稳定程度、Main实际成本及视频缓冲时长，由新构建运行日志验证。

## 六维结论与实机边界

| 维度 | 当前结论及后续验收指标 |
| --- | --- |
| 网络健康 | 沿前轮A/B/E低RTT低丢包事实；标准target提示保留浏览器网络自适应，后续联合检查RTT/loss/jitterBufferMs |
| 恢复链健康 | Browser恢复计数沿现有主线；ReferenceChain、cleanAnchorCommitted、DisplayStable保持Browser能力资格，后续核对freeze/keyframe恢复 |
| Media supply | 基础接收→预计呈现代理A40.18/B35.47ms支持低额外缓冲请求；112–254ms空洞触发点继续沿Browser/Main证据定位 |
| Steady supply | RTP/mediaTime同窗资格及换钟重基线修复估算污染；备用观测继续报告画面推进，后续检查短空洞、源时钟和稳态供给 |
| Submit/present长尾 | 前轮期限和GPU完成下界治理保持；本轮减少冗余manifest，实际提交149–190ms长尾及物理上屏效果待验 |
| 帧供给delta | 备用轮询的newFrame及呈现增量继续推进；Browser丢弃、Reader/Render处分按代次分别差分，后续检查缓冲提示是否伴随freeze/drop变化 |

200ms级停顿的系统触发点及闪烁坏帧像素来源仍处于实机待验。当前完成了有源码依据的等待目标与计时修复；新构建需联合比较缓冲回执、实际jitter驻留、同帧Main派发峰、供给间隔与GPU完成下界。用户当前无法重新复现，本轮以原日志和离线验证完成工程验收。

## 验证与清理

前端定向覆盖视频0ms请求/换轨恢复/API拒绝/旧peer隔离、音频兼容、RTP优先/回绕/重复计数/轮询介入、时钟换代、manifest去抖、生产标签与预算；112项通过。Rust共享夹具投影1项通过，lint:fix、typecheck、diff冒烟通过。首次验证发现的引用、共享类型与测试接线问题已修正，复验仅覆盖受影响文件。

本轮系统临时目录、DerivedData与xcresult创建0；删除保护基线及重复中间日志，保留最终验证摘要、失败诊断、源码指纹与回放方法/结果。Downloads原件、归档gzip及本轮范围外源码按指纹保留；进程已结束，清理与磁盘核验记录见[checks](../../dev-docs/validation/2026-12-07-livetime-receive-cadence-fixes/checks.json)。

下一次自然游玩优先验收视频目标回执、jitterBufferMs、供帧间隔P95/最大值与freeze/drop变化，再用同帧Main和GPU证据定位残余200ms空洞。
