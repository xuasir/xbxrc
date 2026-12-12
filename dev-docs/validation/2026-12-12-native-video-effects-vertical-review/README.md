# Native Video 增强链专项审查证据

2026-12-12，静态审查完成。实际目标工作区为 `/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc`，HEAD `bd09e4dcba8a7e7211b8b5e921d38f8f8b5c138d`，包含已有待提交修改。

- [审查报告](../../../docs/reports/2026-12-12-native-video-effects-vertical-review.md)：V01–V08、优先级、画质取舍和推荐实施顺序。
- [源码清单](source-manifest.json)：26 份双平台/core 生产与测试源的 SHA-256，绑定实际工作树。
- [最小核对摘要](smoke-summary.json)：8 类发现的生产调用、零预算、成本回调、源尺寸输出与逻辑采样核对；输出尺寸/字节独立算术。
- [桌面质量方向冒烟](quality-direction-smoke.json)：3 个本地来源链接和 30/60FPS × 2×/4× 的 4 组共同播放延迟因果算术通过；方向归档到 [ISU](../../../docs/isu/2026-12-12-desktop-gpu-frame-generation-quality.md)。本轮新增临时产物为 0。
- [现成方案资料核对](existing-solutions-smoke.json)：FSR、FidelityFX 光流、LSFG、RIFE 与 MetalFX 的输入、许可和探针边界归档；本次补充只核对文档链接与选型边界，GPU 性能由后续同设备离屏实验确认。

## 核对结果

一次静态冒烟通过：生产域统一票据调用为 0；Windows 同次解码内 Present 两次；macOS 两处零预算采用默认值；Windows 零预算跳过上限、旧池命中提前返回；生成 SR 的 GPU 成本 observer 为 0；NV12 view 存在三个实际调用点；两平台 warp 均按源尺寸输出；FG 回执使用 last GPU 成本。26 份源文件在本次冒烟前后指纹一致。

尺寸算术确认：1440p/1080p/720p/540p RGBA16F 单槽为 28.125/15.820/7.031/3.955MiB。720p 和 540p 相对 1440p 输出像素分别减少 75% 和 85.94%，这些比例适用于输出像素与存储字节。

本轮验证范围为源码、既有报告和算术。新增工程、GPU 冒烟和实流性能验证属于后续整改验收。

## 使用的既有证据

- [12-12 原生 Gen FPS 与 Metal 后端探针](/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc/dev-docs/validation/2026-12-12-native-gen-fps-zero/README.md)：150 原帧、74 有效生成、63 个生成 `-203`；治理器被探针绕过，持续实流待验。
- [12-12 Windows 原生性能](/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc/dev-docs/validation/2026-12-12-windows-hybrid-performance/README.md)：原帧供给约 59.16FPS 的有效稳态计数，574ms/109ms 回执空窗；软件 Present 回执具有物理上屏资格限制。
- [桌面视频设计与 Phase 3/4 记录](/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc/docs/rfcs/2026-12-11-pc-native-video-pipeline-redesign.md)：明确全分辨率 warp、共享预算和统一票据目标，保留历史 SR GPU 冒烟口径。
- [iOS 候选成本与探测修复](../../../docs/reports/2026-12-10-ios-video-cost-probe-refinement.md)：连续金字塔/源导入复用、单 command buffer、输出租约和按代际采样的迁移参考。

## 清理

本轮临时产物清单为 0，未创建临时构建、日志、一次性脚本文件或 GPU 进程。保留本目录最终证据与审查报告；既有工作区、原始日志、共享缓存和运行中 dev 保留。静态冒烟结束时仓库卷可用约 25.10GiB。

## 成果工作区归属修正

2026-12-12，7 份成果与两条原任务记录迁入当前 native 工作区 `codex/macos-hybrid-present`；main 中本轮成果和任务条目已清理。[迁移与最小核对](relocation-smoke.json)。本轮临时产物为 0。
