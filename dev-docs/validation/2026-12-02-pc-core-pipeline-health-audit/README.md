# PC 核心串流链路健康与干扰审计

2026-12-02。**当前稳态解码、Reader 交付和 WebGL 绘制吞吐较好，整轮核心体验存在视频供给中断、输入浏览器队列排空长尾及音频高缓冲。** 健康判定需要同时验收帧供给、节拍和交互延迟。

范围是最新 macOS Home 实机日志 `runtime-trace-1796197920201-1.jsonl`，126.788 秒、328 个 WebRTC 原始采样；前台有效计数窗口 82.398 秒。配置为 1440p60、WebGL2 USM quality、锐度 3，Reader/Render/Input Worker 已启用。前序[六维分析](../2026-12-02-pc-log-review-1796197920201/README.md)、[RTX追查](../2026-12-02-pc-stall-deep-dive-1796197920201/README.md)和[统计连续性修复](../2026-12-02-pc-stats-continuity-fix/README.md)沿用同一冻结原件。刚完成的统计/诊断修复具有工程测试和回放证据，运行收益接续新构建短测；Windows/WebView2 与 ROG 需要对应设备样本。

## 五条链路

| 链路 | 运行证据 | 判定 |
| --- | --- | --- |
| 解码 | received/decode 各 4725，平均每帧 decode 3.271ms；首段稳定 1440p 的平均 4.170ms。8 次冻结共 6.878 秒；其中 2.018 秒 1487 个包全部 RTX，完整帧/decode 均 0 | 完整帧供给充足时解码吞吐配平；主要异常等待落在完整可用视频帧形成之前。逐帧 decode 队列和硬件占用继续依赖 Browser/系统观测 |
| 渲染交付 | 稳定 1440p 首段 submit 59.777fps，末段 59.533fps；全窗口 submit 4707，比 decode 少 18 帧，约 0.38%。Reader overwrite 17、submit failure/重复绘制/stale drop 均 0 | Worker 交付和绘制容量取得较好证据；提交节拍仍有抖动。末尾留存 256 帧的 interval P95/P99=27/35ms，历史最大 4252ms 与断供重合 |
| 后处理 | 当前 USM 锐度 3 整个上传/绘制 CPU 时长末窗 P95/P99=1/1ms、历史最大 9ms；GPU 完成代理上界 P95/P99=10/14ms，timeout 0 | 当前模式的 CPU 提交成本较低。GPU 精确计时和物理 canvas 上屏缺证；截图次数 0，截图/其他后处理模式的干扰继续需要触发验证 |
| 输入 | Main→Input Worker 交接历史 max 2ms，末窗观察→send P95/P99=5/5ms；历史观察→send max 197ms、本地队列等待 max 28ms。4 次 browser-buffer-aged，196 字节旧缓冲年龄升至 388ms，排空账本历史 max 489ms | 常态交接较快，Browser 发送队列存在明确背压长尾。send accepted、buffer 排空、远端执行和按键到屏幕各有独立验收资格 |
| 音频 | direct/ready、轨道 live，末窗 concealment 0；actual buffer 曾达 471.54ms，末尾 213.08ms，target/minimum 200ms。40ms hint 应用后效果 neutral，已恢复原提示 | 播放和恢复控制取得证据，高缓冲成为低延迟体验问题。实际设备声音延迟与 A/V 偏移仍需 playout/听感证据 |

CPU 分位数是末尾留存窗口，1ms 粒度限制对细小成本的解释。GPU fence 上界包含排队和轮询派发，video 元素呈现计数与 canvas 物理上屏分别判定。rVFC 约 43Hz 的全窗口通知频率与约 57fps 提交共存，通知合批计数继续结合 presented-frame 推进解读。

## 已观察到的阻塞与恢复

- 视频单独断供窗口 53.572–54.580 秒，视频包/完整帧/decode 为 0，音频仍有 51 包。后续记录 freeze 1.273 秒。
- 74.488–75.497 秒音视频共同到包下降；75.747–77.765 秒进入 RTX-only、完整帧持续缺失。应用 control 关键帧动作后约 1951ms 观察到关键帧成功解码，整次大冻结 4.241 秒。请求与远端响应的精确绑定、Native cleanAnchor/DisplayStable 和逐 NACK 有效/late/skipped/expired 保持 Browser 能力限定。
- 输入阻塞发生在 64.282–64.590 秒；主视频恢复停顿发生在 74.4–78.5 秒，两段事件分别定位。故障窗口 Worker 交接和快照持续响应，Render 为 ready、snapshot age 约 1–2ms；Input channel open、pending handoff/input 为 0。当前证据支持 Browser 传输与接收供给的等待，跨链直接因果关系需进一步测量。
- 网络整体存在 RTT/loss/到包停顿，恢复后完整帧和 decode 重新推进；steady supply 全窗口受冻结影响。submit/present 长尾与 supply delta 一起审计：received→decode 差 0、decode→submit 差 18；本地 CPU 快速提交和实际物理显示具有独立证据边界。

## 相互干扰的边界

1. **共享 WebRTC 网络与原生资源。** 音频、视频及 DataChannel 装配在同一 peer/ICE 路径，Worker 负责不同 JS 执行任务；网络拥塞和 Browser 传输背压可以影响多条链路。音视频共同到包下降和 input 旧缓冲分别已有运行事实，具体共享瓶颈需要 transport/系统证据绑定。
2. **按键与画面反馈共用 input 通道。** [InputCore.ts](../../../src/player/app/input/InputCore.ts:282)统一组包和字节准入；[networkProfile.ts](../../../src/player/protocol/networkProfile.ts:9)使用可靠有序通道。旧包在 Browser 队列中持续占位时，同流后续消息需要顺序交付。当前代码保留释放余量、输入优先和有界反馈队列；全轮反馈过期 12，最后 Input Worker 的 deadline miss 累计 4。远端接收和执行时间继续缺证。
3. **主线程仍影响采样与反馈。** [BrowserGamepadBackend](../../../src/shared/gamepad/browser-backend.ts:138)在 Main 使用 rAF 和 4ms 定时器取设备状态；[PlaybackService](../../../src/player/app/media/PlaybackService.ts:499)从 rVFC 产生反馈，经 InputService 转给 Worker。Main 同时处理 UI、getStats 和 trace 构造，压力可推迟新样本和反馈；Worker 保留源时间并独立执行失活归零。4 个菜单窗口采样 gap P99 为 9ms，getStats 全轮采集时长 max 10ms；全程 long-task 与 CPU profile 待补。
4. **渲染、后处理和截图共享 Worker/GPU。** [Reader](../../../src/player/infra/render/decoded-video-frame-worker-source.ts:80)连续读取，最新槽覆盖旧候选；[RenderWorkerFrameSource](../../../src/player/infra/render/render-worker-frame-source.ts:85)同步处理后 ACK，端口在途上限 1 帧、应用持有上限 3 帧，当前供给差值和计数支持有界交付。[WebGLFrameProcessor](../../../src/player/infra/render/webgl-frame-processor.ts:779)在同一 turn 上传和后处理。[WebglAsyncCapture](../../../src/player/infra/render/webgl-async-capture.ts:93)零超时轮询 GPU fence，完成后仍同步执行像素拷贝、翻转及 Worker 图像转换；能力回退路径同步 readPixels。截图可能占用渲染时隙，实测触发量当前为 0。
5. **音频同步由 Browser 媒体栈完成。** 当前 direct 输出使用音频元素；音量控制/单声道模式可装配 [AudioContext 原生节点](../../../src/player/app/media/AudioEffectsService.ts:207)。AudioContext 控制通过有界异步恢复，声音实时处理由 Browser 音频引擎执行。接收 jitter buffer 与 A/V 同步、设备输出时延需要各自观测；当前 estimated playout unavailable。

## 验收优先级

视频断供和 RTX 完整帧恢复时长、input 有序缓冲排空、音频高缓冲回落为当前优先项。随后用同档位短测覆盖持续转视角/移动、连续短按、截图一次和短网络扰动，联查实际帧间隔、feedback/input 长尾、音频回落及按键到屏幕响应。性能判据应采用“供给连续、帧龄与节拍有界、按键及时、声音低缓冲并同步”，对所有模块分别给出证据。

本轮沿分析与源码审计执行，源码保持上一轮修复结果，复用既有 91 项定向冒烟。新数值和最小锚点见 [findings.json](findings.json)，一次最终证据/哈希/文档冒烟见 [checks.json](checks.json)；[manifest.json](manifest.json)记录范围及清理。本轮临时路径 0，必要证据归档。
