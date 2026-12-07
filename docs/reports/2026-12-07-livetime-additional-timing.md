# 长玩日志中的基础呈现代理与观测切换

本轮新增确认两类有效信息：浏览器接收至预计呈现代理长期处于数十毫秒量级；B段实际出现两次备用rAF观测，源帧率计时依据频繁切换。它们补充基础粘滞与观测质量的调查方向。200ms级停顿和闪烁像素来源继续沿既有待验边界解释。

日期2026-12-07，原日志发生于12月6日。单窗口、只读分析，使用analyze-runtime-logs与task-run简单路径，业务源码改动0。[定向事实](../../dev-docs/validation/2026-12-07-livetime-additional-timing/facts.json)保留五窗1316行中222份反馈记录、11363份被计数元数据及225份manifest；复用前轮分析器结果，提取执行一次。

## 基础延迟代理可以从已有累计字段还原

[frame-feedback.ts](../../src/player/app/input/frame-feedback.ts)的rawFeedbackDeltaMs累计规范化后的decoded-submitted。[PlaybackService](../../src/player/app/media/PlaybackService.ts)用rVFC receiveTime和expectedDisplayTime填入这两个时间；expected字段缺失时采用callback时间，顺序规范化会钳制负差。因此该字段描述浏览器接收至预计呈现代理，实际解码完成和canvas物理呈现分别具有独立时钟。

每份反馈的平均代理为rawFeedbackDeltaMs/frameCount，跨记录按frameCount加权。processingDurationMs来自浏览器元数据processingDuration，按processingSamples加权：

| 窗口 | 反馈记录/元数据数量 | 接收→预计呈现代理均值 | 浏览器解码处理时长均值 | 单个记录的代理均值范围 |
| --- | --- | ---: | ---: | ---: |
| A | 22 / 1046 | 40.18ms | 1.40ms | 29.85–65.91ms |
| B | 131 / 6327 | 35.47ms | 1.32ms | 28.30–48.49ms |
| C | 12 / 631 | 35.29ms | 2.57ms | 11.45–69.56ms |
| D | 18 / 1055 | 24.37ms | 1.94ms | 8.07–41.77ms |
| E | 39 / 2304 | 23.05ms | 2.30ms | 11.59–48.36ms |

A seq71的记录累计2966.1ms/45份，平均65.91ms；seq116为1492.3ms/50份，平均29.85ms。B seq495/536分别约28.30/48.49ms。记录级范围属于一秒左右的反馈聚合均值，逐帧P95和最大延迟缺证。C包含启动及恢复，D受扰动；各窗按其播放范围解释，跨窗平均值保留不同会话和选窗资格。

这条信息支持把平时基础粘滞与偶发200ms空洞分开调查。接收之后的播放规划、驻留与交付具有数十毫秒代理，浏览器报告的解码处理平均约1–3ms。两个字段按各自时间边界解释，纯排队时长和input-to-photon依赖更完整的逐帧分解。原记录decodeTimingSource留存为0/222；当前合同已有字段白名单，expected-presentation-proxy字符串枚举仍缺失，本轮通过同HEAD的归一化源码还原含义。

## 实际备用观测与源时钟切换

B manifest记录两次原生videoFrameCallback→animationFrame→videoFrameCallback：

| 首份备用投影 | 下一份原生投影 | 原始seq |
| --- | --- | --- |
| 23:33:32.497 | 23:33:32.744 | 105→107 |
| 23:34:04.745 | 23:34:04.997 | 256→258 |

时间来自manifest的clock.wallTimeMs，表示事实封装观察点；实际回调切换起止受采样覆盖限定。四个trackingSource变化均位于B段，两次备用区间与已修复外部Worker看门狗的适用路径相符。原生回调逐次间隔、看门狗触发原因和同步Reader元组缺证，具体触发原因继续保留资格。B最强135.7ms异常观察在23:34:18.497，位于这两组备用观察之后。

五窗sourceFpsClock在mediaTime与rtpTimestamp之间分别变化7/16/8/11/11次，合计53次；observedSourceFps分别变化12/123/11/10/20次。runtime configuration字段变化均为0，1440p60、锐度0、SR关闭保持。源FPS约60–104属于metadata推导和上限估计，[resolveExpectedContentFps](../../src/streaming/runtime/browser-runtime-profile.ts)将52–120fps归为content60，目标60fps保持；屏幕scanout由物理呈现证据确认。

225份manifest中的capabilityChanged包含源FPS浮点估算和计时来源变化。[发布stamp](../../src/streaming/runtime/browser-playback-trace.ts)包含完整capabilities，故重复manifest可由估算变化产生。该信号描述观测依据变化；码率/分辨率策略动作沿各自事件账本判断。

## 既有六维结论的作用

- 网络：A/B/E低RTT低丢包仍有空洞，C的4.89%损失和D的RTT162ms按窗解释。
- 恢复：Browser恢复计数、解码继续推进与音频恢复沿既有证据；Native ReferenceChain/cleanAnchor/DisplayStable能力为unsupported。
- media supply：112–254ms空洞确认，基础接收至预计呈现代理新增可还原信息。
- steady supply：平均约60fps、短断供与追赶共存；备用观测和源时钟变化限定估算含义。
- submit/present：149–190ms提交年龄、约30msGPU完成下界保持独立；预计呈现代理与真实canvas上屏分别计量。
- 帧delta：D的13份Browser丢弃、Reader/Render处分沿既有计数解释，新增反馈累计支持独立元数据数量核对。

[资源与控制面报告](2026-12-07-livetime-supplementary-signals.md)的177份Render资源有界、176份Input通道open等事实继续降低应用帧队列持续增长的调查优先级。A/D的音视频同时受扰为共同播放期限提供补充，像素坏帧原因仍受导出能力限定。

建议下一步优先结合新构建自动留存的Main派发、视频jitter驻留/目标与同帧峰值，区分平时数十毫秒基础代理和偶发200ms断供；现有原日志已完成本轮可还原字段的定向复查。

## 最小验证与清理

一次定向提取后核对1316行/222反馈/11363元数据/225manifest、两次备用观测与53次时钟切换；原gzip和相关源码哈希、链接、diff冒烟通过。业务源码及原件保持，本轮系统临时目录、测试输出、DerivedData和xcresult创建0；仅保留报告、事实和复算脚本。[checks](../../dev-docs/validation/2026-12-07-livetime-additional-timing/checks.json)记录验证资格。
