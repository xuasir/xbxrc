# iOS Metal 4 插帧接入与呈现调度

工程完成，真机效果待验。[RFC](../../../docs/rfcs/2026-12-09-ios-frame-generation-scheduling.md) · [报告](../../../docs/reports/2026-12-09-ios-frame-generation-scheduling.md)。

本轮保持手动 720p 原帧、约 30 FPS 源和统一 1080p 空间超分，交付有界 RTP 呈现时间轴、生成启动解耦、GPU event 依赖、连续前帧缓存与 native 输出纹理 lease。

| 验证 | 结果与证据 |
| --- | --- |
| 完整 iOS build-for-testing | 应用、XBXRCTests、XBXRCUITests 编译通过；最终时序上限/失败退役修正复验通过。[摘要](build-summary.txt)。设备 XCTest 执行待真机。 |
| 主机 Metal 4 GPU | M2 Pro 原生 Metal4FX；720p 输出 RGB=[32,64,96]，连续缓存/跳跃重建通过；两纹理池持有/耗尽/释放/复用通过。[日志](host-runtime.log) · [探针](host-probe.swift)。 |
| GPU 运动缓存一致性 | 连续平移的缓存金字塔与完整重建逐值一致，960 个检查向量；静止场与运动方向仍通过。[日志](motion-reuse-runtime.log) · [探针](motion-reuse-probe.swift)。 |
| 源时间轴/诊断 | 显示相位、A/中间帧/B 间隔、RTP 回绕、cadence 回退、deadline/身份、reset、500 组抖动上限、失败候选全程耗时和120样本环通过。[结果](policy-runtime.txt) · [探针](policy-probe.swift)。 |
| 最终源码 | [SHA256](source-sha256.txt)。完整构建后 native 最终完成状态发布汇合修正再做 Swift6 定向编译，GPU 编码/资源/运动路径保持已通过的探针实现。 |

主机实测的连续候选颜色 GPU 为0.070ms、运动 GPU为0.434ms、native 单次GPU为6.799ms、prime为0；对应单次功能冒烟，测量设备为 M2 Pro，性能结论以 iPhone 同场景日志为准。

默认沙箱的依赖代理/Xcode缓存权限阻断首次构建；授权环境构建成功。首次探针编译暴露脚本替换定位错误，已修复；最终 native 编译通过。Metal 工具通过显式隔离模块缓存完成编译。以上环境/编译失败已收敛，无残留构建进程。

复现 GPU 探针：按上一轮[工具链说明](../2026-12-08-ios-metal4-frame-interpolation/README.md)创建独立临时 app，编译当前 Streaming.metal 为 macOS default.metallib，使用 Swift6/macOS26 构建所附探针；主机类型仅适配 metadata/clock/pipeline。正式 iOS 工程包含当前生产类型与 XCTest。

真机同场景至少覆盖：原帧/合成实际间隔与目标偏差、候选成功/到期、native 单次/prime GPU 时间和缓存命中；同步核对网络、恢复、media/steady supply、原帧提交/呈现 delta、P95/P99、音画同步和输入响应。目标前瞻约33～50ms（30FPS），它单列于源清晰度与帧率；1080p源准入接续实测推进。

[清理清单](temporary-paths.txt) · [清理结果](cleanup.txt)。保留必要日志/探针与生产单测，删除本轮隔离 DerivedData、SourcePackages副本、模块缓存、app、临时日志和 xcresult；共享依赖缓存保留供后续构建使用。
