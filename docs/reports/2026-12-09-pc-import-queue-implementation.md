# PC 导入优化与排队治理实施报告

日期：2026-12-09。状态：第二批工程完成，Windows/Z2E 默认策略与运动观感待实机验收。

关联 [RFC](../rfcs/2026-12-09-pc-render-chain-cost-refactor.md) 与 [验收证据](../../dev-docs/validation/2026-12-09-pc-import-queue-implementation/README.md)。本轮沿上一对话中用户“实施123”的授权，主窗口直接执行三项。

## 实施结果

1. **GPU 压力样本资格**：`GpuCompletionProbe` 保存探针代次、sampleId、实际覆盖提交序号、帧身份、请求/插入/观察时刻与派发误差。等待下界从实际 fence 插入计算；完成样本提供上界，超时样本提供下界。保持 1Hz、单 fence、零等待查询，插入及查询 CPU 成本超过 4ms 时退役探针。反馈须在 2500ms 内、插入和轮询派发误差在 min(20ms, 源周期) 内。截图、暂停/配置、context、reader/link、源尺寸/格式及时间跳变退役相关资格。
2. **上传前同步准入**：Main/Worker 复用 `RenderAdmission`，执行顺序为帧身份与校准年龄下界、现有 FPS 准入、本地 GPU 压力过滤、`texImage2D`、完整增强、CPU ACK。源周期直接消费 Reader 的既有 `FrameDeliveryBudget` 资格；未知周期使用配置 FPS。连续两份完成等待下界超过两个源周期的独立样本进入压力模式，保持至少 1s，连续三份健康样本恢复；样本失效即时回到正常准入。压力模式最多一帧额度、半周期相位容差，过滤微突发并在长停顿后即时推进。Reader 保持 latest 槽与单帧在途；过期候选沿 `stale` ACK，压力/身份过滤沿现有 `rateLimited` ACK。
3. **Y 映射导入候选**：`renderVideoImportY='sample'` 使用 `UNPACK_FLIP_Y_WEBGL=false`，直接视频纹理采样执行等价 Y 映射；中间 FBO 保持 bottom-up。主 pass 的 USM/CAS/去色带、present 的 `sourceVideo`、EASU 12 点整数读取与原生 gather 分量顺序均有对应映射。配置同步切换并使上传身份失效；截图重新导入同身份帧。

`StatsService` 和生产 trace 记录执行计划、准入模式/理由/代次、源周期与释放累计值。健康桶增加压力、候选过期和身份释放的同窗 delta；详细供给异常保留 fence 范围和派发资格。生产白名单登记固定字段及执行计划 key 语法，保留日志隐私与预算合同。

## 默认配置与设备准入

内部可序列化配置供 Main 和 Worker 共用：

```ts
// 基线
{ renderVideoImportY: 'upload', renderAdmission: 'baseline' }
// 仅导入
{ renderVideoImportY: 'sample', renderAdmission: 'baseline' }
// 仅排队
{ renderVideoImportY: 'upload', renderAdmission: 'gpu-pressure' }
// 组合
{ renderVideoImportY: 'sample', renderAdmission: 'gpu-pressure' }
```

省略字段时沿基线；用户现有画质选项与 1440p 处理网格保持。当前 context 沿既有 `high-performance` 和 `desynchronized=false`。Z2E 同机结果决定候选默认启用、压力阈值与后续 adapter 策略。

## 最小验证

- 最终一次定向验证：14 文件、233 项通过。覆盖 30/60FPS 与抖动、微突发、滞回/失效、时钟年龄、身份、暂停/代次、源尺寸/格式、配置切换、截图重导入、同步 ACK 和生产投影。
- 本地隔离 Chrome + ANGLE/SwiftShader，非对称 RGBA `VideoFrame(canvas)`，17×13→25×19；单 pass、缩放锐化及 EASU × USM/CAS × 去色带，共 12 组与上传翻转基线像素差均为 0。原画上下角和截图方向对应源图。当前 WebGL2 支持 EASU 12 点兼容路径；原生 `textureGather` 在本次 GLSL 环境中返回能力错误，沿既有兼容回退完成验证。
- 30min 合成生产预算：1801 条健康行，最大 3947B ≤4096B；编码 P95 0.361ms ≤0.5ms；常规 312639.1B/min ≤327680B/min，异常 128619B/min ≤131072B/min；丢弃、超限、IPC 失败均为 0。
- `pnpm lint:fix`、`vue-tsc --noEmit`、`git diff --check` 通过。Rust 源码保持；现有 iOS 与其他任务改动保留。
- 临时路径、进程结束和清理结果见 [checks.json](../../dev-docs/validation/2026-12-09-pc-import-queue-implementation/checks.json)。保留测试摘要、像素结果、预算指标和源码指纹。

## Windows/Z2E 验收

固定同局游戏、1440p 源档、FPS、电源/刷新率、USM+去色带和输出网格，分别采集基线、仅导入、仅排队、组合的 3～5 分钟窗口，附 PresentMon/ETW。稳定供给提交覆盖参考 ≥98%；压力窗核对新鲜源帧呈现率、帧龄与 submit/present 长尾。

| 健康维度 | 需要核对的事实 |
| --- | --- |
| 网络 | 同窗 RTT、jitter、loss、实际码率 |
| 恢复链 | Browser 原反馈、恢复事件与能力资格 |
| Media supply | receive/decode/read FPS、读取空洞与 processing 驻留 |
| Steady supply | 独立提交/呈现帧率与持续间隔 |
| Submit/present | 导入 CPU、GPU 完成、合成/呈现等待及来源资格 |
| 帧供给 delta | decode→read→submit→present、压力/过期/身份释放与覆盖 |

本次软件 GPU 像素结果证明坐标与效果合同。Windows 导入成本、排队净收益、真实呈现长尾与运动观感由目标设备验收。
