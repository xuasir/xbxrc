# PC Rust 原生串流版顶层规划交付

## 结果

[顶层规划 RFC](../rfcs/2026-12-08-pc-native-streaming-top-level-plan.md)已完成首版制定与 2026-12-09 评审修订，明确 Windows x64 / macOS Apple Silicon（`arm64`，不投入 Intel）原生串流版产品架构、唯一 owner、执行域、能力与实施阶段。方案状态完成，工程状态 planned。

## 已交付

- 固定 Tauri/Vue 主界面、Rust 公共控制面、libwebrtc 完整接收链（含自定义 `VideoDecoderFactory` `serverDataKey` 反馈包装与自研薄 Windows MFT D3D11 硬解）、SDL3 输入、D3D11/Metal 原生媒体主线。
- 吸收 Browser 帧身份、供给空洞、微突发、反馈期限、GPU/present 资格、Windows 纹理同步、连续生产日志与 12-09 PC 画质优化/渲染链重构基线；明确 1Hz 4096B 健康行字段分层纪律。
- 定义 Session/Peer/SDL/Input/Render/Enhancement/Diagnostics/IO 执行域、60Hz 单 inflight / 120Hz 有界 `inflight <= 2` 调度、绝对 deadline、原生 Rust 输入 owner（四路震动与官方时序、聚焦窗口键盘、锁定测试页 raw 采样）与 Vue 几何导航投影。
- 规划单顶层窗口两态动态融合（纯净态撤出透明 WebView 保 Windows Independent Flip/VRR，交互态按需透明叠加 + 分区域降级），并将两态融合、MFT D3D11 硬解与 `serverDataKey` 包装列为 M0 强制原型门；补齐桌面 ADM 关麦禁录音防蓝牙 HFP 约束与 `RuntimePort` 跨运行时合同收口。
- 明确基础画质（结构门限 USM/CAS 锐化、方向保护去色带与 `RGBA16F`）前移至 M2/M3；M4 聚焦空间超分（双槽缓存）与 VRR/高刷；M5 明确 **macOS 直接复用 iOS 纯 Metal 轻量光流插帧成果、Windows 实现同源 HLSL Compute 轻量光流**（高分原帧与可调低分中间帧解耦、30→60 & 60→120、120Hz 联合预算守卫）。
- 明确源码沿用 `2026-11-02` 发行隔离机制，基于最新 `main` 在 `rust` 分支演进并按里程碑退出旧 `xbxengine`；目标产物固定 Windows x64 与 macOS arm64，不投入 macOS Intel。

## 验收与证据

本轮仅修改规划/报告/验收文档与局部任务登记。一次文档链接、结构、格式与来源快照冒烟，结果见[验收记录](../../dev-docs/validation/2026-12-08-pc-native-streaming-top-level-plan/README.md)。本轮临时文件、构建/测试进程和导出产物为零。

## 后续入口

从 M0 进入工程：在 `rust` 分支同步最新 `main` 基线并冻结旧 `xbxengine`，固定 Windows x64 / macOS arm64 libwebrtc 与 SDL3 供应链、落地 Windows MFT D3D11 `VideoDecoder` 与两平台 `serverDataKey` 反馈 wrapper、验证 Tauri 两态动态融合（含纯净态 Independent Flip/VRR 资格），再完成 Windows 基础纵向串流和 macOS arm64 同合同适配。M0 实施以此规划为输入进入独立 task-run 任务。
