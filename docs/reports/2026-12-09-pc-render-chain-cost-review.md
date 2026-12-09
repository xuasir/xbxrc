# PC 渲染成本改造审查

- 日期：2026-12-09
- 范围：`release/test` / `005cbfb2` 工作区中的 PC 成本改造，第一批 M0–M2。
- 关联：[改造 RFC](../rfcs/2026-12-09-pc-render-chain-cost-refactor.md)、[实施报告](2026-12-09-pc-render-chain-cost-refactor.md)、[审查证据](../../dev-docs/validation/2026-12-09-pc-render-chain-cost-review/README.md)。
- 本轮业务源码修改：0；审查与证据归档由主窗口直接完成。

## 审查结论

2026-12-09 后续：两项发现已按[审查后修正](2026-12-09-pc-render-chain-cost-review-fixes.md)落实；下述内容保留审查当时的复现与判断，当前验收以修正报告和证据为准。

发现一项资源计量问题（P2）与一项低量级 CPU 成本回退（P3）。专用 shader、色彩矩阵与 EASU 兼容读取通过本轮逻辑和软件 GPU 冒烟。第一批工程覆盖执行计划、shader 与观察成本；导入、解码表面及合成排队的实际收益仍待 Windows/Z2E 证据。

### P2：单 pass 计划隐藏仍驻留的 EASU 中间目标

位置：[webgl-frame-processor.ts](../../src/player/infra/render/webgl-frame-processor.ts:326)。

触发条件：保持 SR 开启，先收到小于输出目标的源帧并完成重建，再收到尺寸达到输出目标的源帧。`usesReconstruction` 随尺寸变化变为 false；`refresh()` 只释放闲置锐化目标，EASU 的 FBO/纹理持续保留。新增 `snapshotPlan()` 按当前执行分支选择目标，此时输出 `precision=none / allocatedBytes=0`。

实际 WebGL 复现：16×12→24×18 分配 3456B FP16 目标；源增至 24×18 后计划变为 1 pass / 0B，真实 FBO 数仍为 1，`reconstruction.targetInfo` 仍为 3456B；destroy 后 FBO 数归零。该保留有界，生命周期最终释放正常。相同情况发生于 2560×1440 目标时，可隐藏 28.125MiB 的逻辑纹理容量。

建议：在重建退出当前执行计划时释放闲置目标，或明确增加 resident 资源账本并区分当前使用量与驻留量。补充现有“源尺寸达到输出尺寸时跳过重建”用例的释放/驻留断言，使实际资源与日志中的 bytes 对齐。

### P3：收端递归字节计量增加即时 CPU 耗时

位置：[render-worker-host.ts](../../src/player/infra/render/render-worker-host.ts:190)、[render-metadata-bytes.ts](../../src/player/infra/render/render-metadata-bytes.ts:77)。

原收端通过 V8 原生 `JSON.stringify(message).length * 2` 计量；本次替换为逐对象 `Object.keys`、递归、Map 查询与逐数值字符串转换。扩展后的单测证明字节等价，性能目标需要对照成本证据。

本轮 Chrome 155/V8 对照采用当前真实 processor 的资源/上下文/帧源数据构建 Worker 快照，9 份轻量与 1 份详细，预热后执行 60 个交错批次，每批 300 次。字节数完全一致；旧路径均值 1.22μs/条，新路径 2.89μs/条，约 2.36 倍。按 10Hz 快照估算即时 CPU 增量约 0.017ms/秒，量级很小。该探针覆盖本地 V8 调用成本，GC 总成本及 Windows/WebView2 净收益继续由设备对照确认。

建议：收端深层快照优先保留原生计量，浅层固定消息保留已验证的快路径；或使用固定协议字段计量并验证净收益，遵循 RFC 的无收益回退门。

## 用户指定成本的覆盖

| 方向 | 第一批实际落地 | 仍需完成的成本验证与改造 |
| --- | --- | --- |
| 帧交接、GPU 导入、Canvas 合成 | 单 slot 回调减少每帧数组展开；保留 VideoFrame transfer、帧身份纹理复用、CPU ACK | 新帧仍走 `texImage2D(VideoFrame)`；NV12→RGB、GPU 复制、跨 adapter 同步与合成内部缓冲行为待 ETW/PresentMon 旁证。M3 导入策略待设备准入，整链 GPU 零拷贝资格待取证。 |
| 锐化、去色带、超分、FP16 与上屏 | 不可变执行计划、专用 shader、≤6 program LRU、色彩仿射预计算、EASU 兼容 16→12 有效读取、精度/容量观察 | 驻留账本问题见 P2；M4 容量准入与排队治理尚在后续阶段。GPU query 当前采集 full GL 命令范围，实际 present 继续依赖独立观察。 |
| 硬解、接收缓冲、解码后驻留 | 新增 `processingDelayMs` 同窗累计差分，与已有 decode/jitter buffer 事实配合 | 硬解实现、解码与渲染所用 adapter、解码后到 Reader 的等待仍待实机核验；本批保持浏览器解码调度与表面池归属。 |

常用 1440p 请求 / 1080p 屏幕 / USM+去色带 / SR 关闭场景继续按 2560×1440 单 pass 增强绘制，之后合成缩小。增强网格为 3.6864M 像素，1080p 网格为 2.0736M 像素；显示网格缩小在像素量上存在约 43.75% 的收缩空间。该数字仅描述网格，实际耗时还取决于过滤质量、采样、导入和合成。建议修正本轮发现后，以同机分段数据决定显示网格缩小、M3 或 M4 的优先级。

## 验证与证据边界

- 一次定向 Vitest：4 文件、134 项通过，覆盖 execution plan、帧源交接、元数据计量和 renderer scheduling。
- 一次实际 WebGL2 冒烟：32 个 main 与 8 个 present shader 组合编译通过。
- 合成样本 RGBA8 像素对照：EASU 旧 16 次与新 12 次兼容路径最大差 0；none/USM/CAS + 去色带下色彩矩阵与标量路径最大差均为 0。
- 实际 processor 的动态尺寸/资源生命周期复现确认 P2；同入参 V8 成本探针提供 P3 证据。
- 环境为 macOS Chrome 155 / ANGLE SwiftShader。本轮证据用于编译、像素样本、生命周期及本地 CPU 成本；Z2E 硬件 GPU 收益、温升和驱动资格待设备验收。
- 原改造证据目录的 `checks.json` 仍写有“工程 planned / 业务源码变更0”，与实施报告的 58 文件 618 项结果存在记录差异。本轮独立归档 134 项复验与 GL/CPU 结果；原报告声称的全量、lint、类型检查、预算结果沿用原报告，建议补齐对应最终摘要。

实机验收应同时采集网络健康、恢复链、media supply、steady supply、submit/present 长尾和独立源帧供给 delta。当前合成探针仅覆盖应用渲染成本，六维运行健康保持待测状态。

## 收口

审查源码指纹、文档链接及 diff 冒烟结果见独立证据目录。测试进程和隔离 Chrome 已结束；本轮临时脚本、profile 和重复输出按创建清单清理，保留必要测试摘要、探针结果与启动失败诊断。
