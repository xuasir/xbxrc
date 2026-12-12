# 三组2×离屏快速对照证据

2026-12-12，native工作区 `codex/macos-hybrid-present`，M2 Pro 16核GPU。三档源/工作/输出分别为720p、1080p、1440p。

- [报告与选型结论](../../../docs/reports/2026-12-12-native-fg-offline-three-way.md)
- [最终成本与画质摘要](result-summary.json)：9组、每组12个样本，完整就绪P50/P95、GPU时钟资格与全图/HUD/遮挡指标。
- [首轮暖运行摘要](first-pass-summary.json)：保留RIFE成本波动，RIFE原始末段GPU数据具有分段覆盖限制，选型使用ready_ms。
- [输入合同](fixture-manifest.json) · [源码/运行时/模型身份](source-manifest.json)
- [720p对照](comparison-720.png) · [1440p对照](comparison-1440.png)
- 原始计时位于 `metrics/`，逐帧画质位于 `quality/`；第一方最小复现源码、官方依赖临时装配/计时补丁位于 `fixture/`，依赖归因位于 `licenses/`。
- [最小验收](smoke-summary.json) · [临时清单与清理](cleanup.json)

原型使用连续金字塔/特征缓存；现有生产shader保持原样，host属于离屏实验。FidelityFX为官方算法的Metal移植、双向估计与现有重建，msad4/SPD、SCD、HDR与原生DX12/Vulkan资格分别确认。RIFE v4.25 fast采用四分之一内部网格，具体lite模型独立评估。

复现：按source-manifest固定版本下载RIFE官方归档，在临时目录应用 `fixture/rife-instrumentation.patch`，将 `fixture/probe.swift` 放到 `Sources/FGProbe/main.swift`；生成素材，拼接native streaming.metal与ffx-port.metal为probe.metal，编译fg-probe。依次运行 `fg-probe <临时根目录> <720|1080|1440> <native|ffx_port|rife_fast>`。测量与分析完成后清理临时依赖与大文件。

本次成本覆盖GPU驻留NV12至候选完成，包含转色/推理/重建；解码、上传、SR、锐化与上屏由集成实验计入。真实游戏泛化、冷/暖稳态和持续热功耗具有各自验证范围。

清理完成：删除本轮隔离临时目录，释放目录占用约1.76GiB；临时路径剩余0，清理后可用空间约26.60GiB。
