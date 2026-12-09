# PC 解码、处理与上屏成本改造报告（第一批：M0–M2）

- 日期：2026-12-09
- 关联 RFC：[2026-12-09-pc-render-chain-cost-refactor.md](../rfcs/2026-12-09-pc-render-chain-cost-refactor.md)
- 验收目录：[dev-docs/validation/2026-12-09-pc-render-chain-cost-refactor](../../dev-docs/validation/2026-12-09-pc-render-chain-cost-refactor/README.md)
- 状态：第一批工程完成（`Validation Pending`，待 Windows/Z2E 实机对照定标后准入 M3/M4 或显示网格缩小专项）

## 1. 评审收敛与架构决策

在实施前对照仓库源码完成了 RFC 评审并直接修订以下关键点：

1. **剔除高风险/低净值设计**：
   - 不引入脆弱的全量 GL 状态缓存（单 pass 稳态仅约 5 次 GL 调用，省下微秒级开销远小于 canvas resize、多纹理单元与 PBO 异步读回穿插造成的状态失步风险）。
   - 不引入 `KHR_parallel_shader_compile` 驱动的 `requested/committed` 双配置状态机，避免破坏 `RenderWorkerHost` 的 `configurationInFlight`/`configured` ACK 合同与 `probe()` 同步首帧像素验证。
   - 不在 `GpuFrameTimer` 上做 4 阶段硬轮换（避免 0.25Hz 稀释、跨帧不可加与 `texImage2D` 延迟冲刷误导），默认保持 `full` 主样本并显式标注 `stage` 与 `scope: 'glCommandRange'`。
2. **补全后续阶段准入合同**：
   - M3 明确 `UNPACK_FLIP_Y_WEBGL=false` 候选的强制坐标约定：中间 FBO 统一保持标准 WebGL bottom-up，仅在直接采样 `videoTexture` 入口处翻转 Y。
   - M4 明确压力闭环优先放在 Render Worker 本地并设置滞回窗口，默认采用同步相位滤波（不引入排队等待，严格保留立即 CPU ACK）。
   - Validation 补入候选量化参考门槛与无收益回退门。

## 2. 本轮工程改动摘要

### M0：轻量化全链路事实与资源/阶段观测
- 新增 [render-execution-plan.ts](../../src/player/infra/render/render-execution-plan.ts)：编译缓存不可变 `FrameExecutionPlan`（`programKey`、`passes`、`usesReconstruction`、`usesSharpenTarget`、1:1 采样判定、上传策略与色彩仿射预计算）。
- 更新 [webgl-color-target.ts](../../src/player/infra/render/webgl-color-target.ts) 与 [fsr1-reconstruction-pass.ts](../../src/player/infra/render/fsr1-reconstruction-pass.ts)：暴露中间目标真实 `precision`（`float16` / `unorm8`）、`width`、`height` 与 `allocatedBytes`；单 pass 如实报告 `none` / `0B`。
- 更新 [gpu-frame-timer.ts](../../src/player/infra/render/gpu-frame-timer.ts)：保持单 query、异步、≤1Hz 约束，为样本补充 `scope: 'glCommandRange'` 与 `stage: 'full' | 'drawOnly'`（默认 `'full'`）。
- 更新 [media.ts](../../src/player/domain/media.ts)、[stats.ts](../../src/player/domain/stats.ts)、[render-observation.ts](../../src/player/infra/render/render-observation.ts)、[browser-stats.ts](../../src/player/app/stats/browser-stats.ts)、[StatsService.ts](../../src/player/app/stats/StatsService.ts) 与 [playback-health.ts](../../src/streaming/runtime/playback-health.ts)：打通 `processingDelayMs` 同窗差分与紧凑 `rendererPlan` 事实，并确保 1Hz 健康行维持在 4096B 预算内。

### M1：低风险热路径精简
- 更新 [render-worker-frame-source.ts](../../src/player/infra/render/render-worker-frame-source.ts)：改为单 slot 快路径 + 多订阅者 Map 兜底，消除稳态每帧 `[...this.pending.entries()]` 展开与临时数组分配，完整保留 `cancel`、回调内重入与同步 ACK 语义。
- 更新 [render-metadata-bytes.ts](../../src/player/infra/render/render-metadata-bytes.ts)：精确字节统计支持 `depth <= 8` 与纯数组；审查后 [render-worker-host.ts](../../src/player/infra/render/render-worker-host.ts) 收端深层快照恢复本地 V8 更快的原生 JSON 计量，帧/ACK 和控制发端沿既有浅层路径。详见[审查后修正](2026-12-09-pc-render-chain-cost-review-fixes.md)。

### M2：精简同步 Shader 专用化与资源清理
- 新增 [webgl-program-cache.ts](../../src/player/infra/render/webgl-program-cache.ts) 并收敛 [debanding-shader.ts](../../src/player/infra/render/debanding-shader.ts) 单一真源：按 USM/CAS/原画、1:1/缩放网格、去色带与色彩开关同步编译专用 fragment shader；每 context 使用 LRU 缓存至多 6 个 program（满容淘汰并调用 `deleteProgram`，context lost/destroy 全量释放）。
- 非中性色彩预计算为列主序 `mat3 colorMatrix + vec3 colorOffset`（真实 WebGL2 走矩阵路径，受限 mock 自动兼容标量路径），与原三步公式数学误差 `< 1e-5`（远低于 1 LSB）。
- 更新 [webgl-frame-processor.ts](../../src/player/infra/render/webgl-frame-processor.ts)：由 `FrameExecutionPlan` 与 `WebglProgramCache` 统一驱动绘制与资源计量。
- 更新 [fsr1-reconstruction-pass.ts](../../src/player/infra/render/fsr1-reconstruction-pass.ts)：保留原生 `textureGather` 默认主路径不变，将回退兼容路径 `EASU_FRAGMENT_COMPAT` 从 16 次 `texelFetch` 精简为 12 次有效读取。
- 审查后补齐动态尺寸的资源释放：源尺寸达到输出尺寸时释放 EASU 纹理/FBO，保留已编译程序；后续恢复重建时重新分配目标并复用程序，容量快照与资源驻留对齐。

## 3. 验证结果

- **定向及关联单测（全部通过）**：
  - `src/player/infra/render` + `src/player/app/stats` + `src/streaming/runtime/playback-health.test.ts`：**33 文件 390 项通过**（含新增 [render-execution-plan.test.ts](../../src/player/infra/render/render-execution-plan.test.ts) 与同步更新的 6 个渲染测试文件）。
  - `src/streaming/runtime` 全量：**26 文件 242 项通过**（与上面去重合计 **58 文件 618 项**）。
- **30 分钟生产日志预算与成本门（`PRODUCTION_TRACE_VERIFY_COST=1`，通过）**：
  - `healthRecords = 1801`
  - `maxHealthRowBytes = 3882B`（≤ 4096B）
  - `normalBytesPerMinute = 308585.1B`（≤ 327680B）
  - `anomalyBytesPerMinute = 128585B`（≤ 131072B）
  - `healthEncodingP95Ms = 0.287ms`（≤ 0.5ms）
  - `dropped = 0`, `producerRowOversized = 0`, `ipcFailed = 0`
- **静态检查与格式**：
  - `pnpm lint:fix`：0 错误 0 警告
  - `pnpm exec vue-tsc --noEmit`：0 错误
  - `git diff --check`：通过
- **临时产物清理**：本轮仅在 `$PI_SCRATCH_DIR` 创建过 1 份临时预算指标 JSON（`budget-metrics.json`），读取后已立即删除，当前无残留临时文件。

## 4. 待实机验收与下一步

- **Windows/Z2E 统一 3～5 分钟同机对照（待用户实机执行）**：
  - 采集 1440p 请求 / 1080p 屏幕下当前完整增强（USM+去色带）vs 短原画 video 基准（同步覆盖前轮 12/09 画质优化成本定标），并附 PresentMon/ETW 旁证。
  - 根据实测瓶颈占比决定下一批主战场：若 fragment/带宽占比居首，直接推进 **1440p→1080p 显示网格缩小专项**；若导入/跨 adapter 占比高，推进 **M3**；若 GPU/合成排队受压，推进 **M4**。

## 第二批接续结果（2026-12-09）

用户已授权并完成 M3/M4 三项工程：GPU 压力样本资格、上传前同步准入、采样端 Y 映射候选。14 文件 233 项、12 组实际 GL 像素差 0，生产健康行 3947B/编码 P95 0.361ms通过；默认策略由 Windows/Z2E 四组同机对照决定。见[第二批实施报告](2026-12-09-pc-import-queue-implementation.md)与[证据](../../dev-docs/validation/2026-12-09-pc-import-queue-implementation/README.md)。
