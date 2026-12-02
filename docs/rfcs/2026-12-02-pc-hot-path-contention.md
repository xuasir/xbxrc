# PC 输入、主线程与渲染观测热路径收敛

## Status

- Completion: 工程交付完成，实机收益待验
- Current State: completed
- Owner: 主窗口单窗口执行
- Last Updated: 2026-12-02
- 执行授权：用户本轮明确要求处理输入与反馈、主线程、渲染资源共享；按现有执行域做局部优化。

## Background

最新 Home 日志的 Worker 交接保持约 1–2ms，但 input 浏览器队列出现旧缓冲长尾。源码中反馈批次可占满 input 软缓冲；Main 单次资源快照重复读取当前 renderer 四次；Render 100ms 快照重复读取 context 固定属性。此前已具备独立 Reader/Render/Input Worker、有界队列、固定协议和唯一 Rust 监督。

## Goal / Scope

降低应用可控的反馈占位、重复采样和 GL 观测开销，保持输入新鲜度、释放顺序、反馈资格与资源代次。截图退出优化和性能验收范围；peer、可靠有序 input 通道、协议格式、WebRTC 网络共享、Rust 监督和现有 Worker 装配沿当前合同保持。

## Plan

1. InputCore：反馈只使用输入预留后的软预算；为待发控制状态和未来两个输入包留空间。按键/释放仍按原序交付，已接受的浏览器旧字节继续由现有年龄准入约束。InputWorkerHost 对重复反馈可用性只在状态切换时投递，重启重建资格。
2. PlaybackService：同一次资源快照对每个 renderer 采样一次，复用到当前事实、renderer observation 与资源列表；不同代次分别取证，外部采样继续读取最新事实。
3. WebGLFrameProcessor：context attributes 在每次 setup 时采集，context 恢复重新采集、释放清空，常态观测复用缓存。context lost 的当前资格继续沿现有查询/事件处理，GL 绘制和后处理输出保持原路径。

## Risks / Validation

- 反馈预留会降低受压时单批 metadata 数；保留 16ms 发送预算与 100ms 过期淘汰，回归 30/60fps、拒绝发送、释放及多边沿顺序。
- 单次资源复用要求 renderer 代次一致；验证当前/待提交资源分别采一次以及 observation/资源列表计数一致。
- Context attributes 绑定 setup 代次；验证常态快照复用、恢复重新采集及销毁释放。
- 一轮定向输入/Worker/Playback/Renderer/Stats 冒烟，pnpm lint:fix 和 typecheck。截图专项与完整构建退出本轮验收；必要失败修复只回归受影响范围。
- 最新实机日志为优化前基线，按键到屏幕和提交间隔收益接续同档位新构建短测。

## Progress

- [x] M1 输入与反馈预算及 Main→Worker 重复通知收敛
- [x] M2 主线程资源采样复用
- [x] M3 Render context 属性观测缓存
- [x] 定向冒烟：9 文件、211 项，lint/typecheck 通过；首轮夹具/类型诊断归档后仅复验受影响 2 文件、135 项
- [x] 证据归档与本轮清理，临时目录 0

## Execution Notes

- InputCore 预留未来两个 39 字节输入包，并按当前待发控制数进一步保留预算；反馈只使用软预算剩余。受压反馈分批排空，16ms 发送期限和 100ms 过期规则继续取证。
- 同状态反馈资格通知合并，60 次重复调用只产生一次状态通知，重启后重新建立资格。
- Main 同次资源采样中当前 renderer 读取 4→1 次，当前/待提交代次各自取证。Render context 属性每个 setup 一次，恢复重新读取、释放清空。
- [Report](../reports/2026-12-02-pc-hot-path-contention.md)记录工程结果；[证据](../../dev-docs/validation/2026-12-02-pc-hot-path-contention/README.md)包含定向验证与失败诊断。
