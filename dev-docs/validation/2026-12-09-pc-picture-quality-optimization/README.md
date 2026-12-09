# PC 画质优化验收

2026-12-09，`release/test`，单窗口执行。工程结果见[报告](../../../docs/reports/2026-12-09-pc-picture-quality-optimization.md)。

- `pnpm lint:fix` 与 `pnpm typecheck` 各一次通过。
- 一次 `vitest` 定向运行 5 文件 150 项：`sharpening-math`、`webgl-color-target`、`fsr1-reconstruction-pass`、`Renderers`、`renderer-scheduling`。
- 一次隔离 Chromium / ANGLE SwiftShader 实际 shader 像素检查通过，覆盖周期纹理、弱边缘、暗部台阶、硬边缘、固定噪声、缩放锐化最终 pass、EASU 组合及扩展缺省回退。[读回数据](pixels.json)
- 半浮点和旧 RGBA8 中间纹理分别与同一 EASU RGBA32F GPU 参考比较；测试纹理 16×12 → 24×18，RGB 平均绝对误差由 0.0003986 降为 0.00003279。半浮点可过滤和可渲染、RGBA8 回退均由实际 GL 完成。
- [测试摘要](unit-tests.txt)、[lint](lint.txt)、[类型检查](typecheck.txt)及来源/工作区保护和清理结果 `checks.json` 保留。软件 GPU 像素证据和 Z2E 硬件成本、物理上屏各有验证范围。

本轮临时目录为 `/private/tmp/xbxrc-pc-picture-quality-awa_2o2g`，包含旧 shader 基线、一次性像素探针/HTML、独立 Chrome profile 和原始工具输出。进程结束后归档必要结果并清理，具体释放量及磁盘核验见 `checks.json`。
