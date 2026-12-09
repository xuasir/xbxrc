# iOS 纯 Metal 轻量光流插帧与高分辨率解耦架构验证证据

- 日期：2026-12-09
- 关联 RFC：[RFC](../../../docs/rfcs/2026-12-09-ios-metal-optical-flow-frame-generation.md)
- 关联报告：[Report](../../../docs/reports/2026-12-09-ios-metal-optical-flow-frame-generation.md)

## 验证产物

- [build-summary.txt](build-summary.txt)：`iPhoneOS metal -Wall`、设备 `build-for-testing`、Simulator arm64 `build-for-testing` 与 `git diff --check` 结果。
- [gpu-smoke.log](gpu-smoke.log)：Apple M2 Pro 真实 Metal GPU 实测日志（1080p/1440p 源 × 540p/720p/1080p 中间帧、中点位移与静态 HUD 保护、金字塔 Ping-Pong 逐像素一致 `maxDiff=0`、切镜检测 `SCENE_CUT_DETECTED true`、以及双槽 `rgba16Float` MetalFX 超分 + 锐化 + 去色带 + 调色 + 插帧联合渲染）。
- [logic-smoke.log](logic-smoke.log)：生产策略、30→60 / 60→120 节奏与单帧抖动容错、500 组 120Hz 有界时间轴、120Hz 超分联合预算守卫与 JSON 偏好编解码实测结果。
- [cleanup.txt](cleanup.txt)：此前工程实施轮的临时目录清理记录（释放 1,348.04 MiB，剩余 0 项），不是下方日志分析轮的清理结果。

## 本轮云游戏实机日志分析

- [trace-1796793978815-analysis.md](trace-1796793978815-analysis.md)：1080p 请求、超分 + 1080p 中间帧日志复盘；实际准备为 1440p→1080p / 720p→720p，插帧 158 张、尾段持续供帧但 cadence 拒绝；GPU 与真实呈现分开统计。
- [trace-1796793978815-summary.json](trace-1796793978815-summary.json)：输入指纹、门禁、实际尺寸、epoch 计数与呈现分位数、恢复动作、尾段供帧及计数口径。
- [trace-1796793978815-verification.json](trace-1796793978815-verification.json)：本轮归档一致性、文档/JSON 检查与临时清理结果；不替代真机 120Hz、画质与温升验收。
