# iOS Xbox 视频链路 M1–M4 工程证据

- [工程报告](../../../docs/reports/2026-12-10-ios-xbox-video-pipeline-m1-m4.md) · [RFC](../../../docs/rfcs/2026-12-10-ios-xbox-video-pipeline-redesign.md)
- [验收摘要](validation.json)：31项正式用例的生产类型主机冒烟、两种连续节奏、iOS build-for-testing、会话边界、词条检查。
- [主机输出](host-smoke.txt) · [可复现探针](host-smoke.swift) · [来源](host-provenance.json)：生产纯类型与正式测试方法逐字提取，依赖使用已有轻量stub；XCTest入口添加objc注解，词条用例保留原sourceLocation。
- [GPU数据](gpu-smoke.json) · [GPU探针](gpu-probe.swift)：当前与实施前生产光流的静态像素一致、切镜与lease配平；MetalFX色彩/锐化/最终单次抖动。依赖库使用同一生产Metal源码的运行时编译。
- [编译诊断](build-diagnostics.txt) · [会话边界](session-boundary.txt) · [词条](localization.json) · [源边界](source-boundary.json)。完整Xcode环境清单和临时app/DerivedData按本轮清单清理。

GPU比较采样自Apple M2 Pro的8个暖态540p静态帧对；iOS真实网络、运动伪影、功耗、持续帧率、输入到画面和A/V需要真机取证。音频继续由现有SDK管理。

[Cloud30仅FG实测与修复](trace-1796879370107-2/README.md)：生成收益极低；时钟失鲜/预算呈现票据/显示delta修复、34项冒烟及iOS编译通过，实际设备复测待验。

[新包Cloud30日志复核](trace-1796882156630-2/README.md)：基线8样本与稳态原帧29.944FPS配平，生成8提交/8呈现；成本过期/质量循环与未来时钟样本机制已复现，下一轮成本与探测修复待实施。
