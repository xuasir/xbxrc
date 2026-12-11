# iOS 原帧与帧生成统一呈现调度验收

2026-12-10 工程改造完成，20 项当前生产纯类型/Telemetry/正式 XCTest 主机冒烟通过，generic iOS `build-for-testing` 无签名编译通过（37.963 秒）。实际设备上的 FPS、呈现长尾、输入延迟、音画同步和图像质量进入手动验收。

## 改造与证据

- [RFC](../../../docs/rfcs/2026-12-09-ios-unified-presentation-scheduler.md) · [工程报告](../../../docs/reports/2026-12-09-ios-unified-presentation-scheduler.md)。
- `StreamingPresentationScheduler` 收敛原帧计划、已提交身份、共同相位、固定请求票据及 GPU/drawable 容量。interpolator 保持 cadence、像素历史与纯 Metal 光流；worker 执行获取、编码与提交。
- 实际请求前瞻保持 1.5T，真实显示目标额外携带最多 20ms 的共同相位。候选 deadline 同时保护生成请求与原帧 GPU 提交机会；容量不足时当前 drawable 交给原帧。相位切换、浮点比较和最新源帧覆盖保持连续性。
- 完成回调与真实上屏回调分别归还资源；作用域退役保留已提交资源，旧票据归还自身容量。原帧 GPU/真实显示事实继续投影到恢复监督，生成帧统计独立。

| 验证 | 结果 | 证据 |
| --- | --- | --- |
| 主机定向冒烟 | 20 项，0 失败 | [摘要](swift-smoke-summary.json)、[输出](swift-smoke.txt)、[生产提取探针](presentation-smoke.swift)、[来源](probe-provenance.json) |
| 连续 30/60 FPS 异步模型 | 各180张原帧均取得下一源帧前的GPU提交机会；稳态160对候选均准入 | [模型摘要](pipeline-smoke-summary.json) |
| generic iOS 编译 | App、单测与UI测试装配通过 | [编译摘要](ios-build-summary.json)、[诊断](build-diagnostics.txt) |
| 静态与清理 | diff/项目文件检查和临时清理 | [收口](verification.json)、[路径](temporary-paths.json) |

连续模型使用 18.53ms 共同相位、0.4ms 派发等待、4.5ms 原帧 GPU 成本及3张drawable；它验证时间合同与容量规则。真实硬件吞吐、队列竞争和显示相位由设备日志评估。双drawable、GPU/present反序、GPU失败、资源退役、请求顺序、容量保护、原帧期限另有定向测试。

[修改指纹](implementation-source-manifest.json) · [工程patch](implementation.patch) · [修复过的验证问题](failure-review.json)。[原日志分析](../2026-12-09-ios-home-1440-sr-frame-generation/trace-1796808217249-4/README.md)稳定段为58.47原帧+15.06生成帧=73.53 FPS；网络RTT P95=26ms、丢包约0.027%，121个稳态窗口完整帧供给为正。新代码收益以新设备日志为依据。

## 真机验收

同一 Home 1440p60 场景，帧生成关闭/开启各约60秒；同步核对网络、恢复链、media/steady supply、帧供给delta、原帧保留、生成FPS与target/request/submit/present P95/P99。超分的实际启用尺寸和光流工作分辨率保持独立核对。真实上屏回调长期缺失及温升场景继续由设备恢复链验证。

## 清理

清理仅覆盖本任务 `temporary-paths.json` 登记的两个隔离目录，包含前次中断的审查探针、本轮DerivedData、两个xcresult、WebRTC缓存副本、模块缓存、二进制及一次性脚本。保留仓库源码、最终探针/测试与编译摘要、分析文件及用户原始日志；释放量记录在 `verification.json`。

两个目录已清理并核验消失，按du统计释放990.13 MiB，清理后可用磁盘28.11 GiB。最终Swift源码指纹与通过编译的指纹一致，工程装配和diff检查通过。
