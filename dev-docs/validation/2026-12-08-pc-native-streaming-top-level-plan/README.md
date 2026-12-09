# PC Rust 原生串流版顶层规划验收

- 日期：2026-12-08（2026-12-09 评审修订）；主窗口单窗口执行。
- 产出：[RFC](../../../docs/rfcs/2026-12-08-pc-native-streaming-top-level-plan.md)、[报告](../../../docs/reports/2026-12-08-pc-native-streaming-top-level-plan.md)、任务 `2026-12-08-pc-native-streaming-top-level-plan`。
- 证据范围：Browser/iOS 历史报告、12-09 新增 iOS 纯 Metal 轻量光流插帧与 PC 画质/渲染链重构基线、当前公共运行时/协议/Vue 串流页、本地 `rust` 历史源码；方案中的预算/工期/API 选型属于规划，平台表现由 M0–M6 实机门证明。
- 2026-12-09 评审修订要点：明确 macOS 仅投入 Apple Silicon（`arm64`）、不投入 Intel；M5 明确 macOS 直接复用后续 iOS 纯 Metal 轻量光流插帧成果、Windows 实现同源 HLSL Compute 轻量光流；补齐 `VideoDecoderFactory` `serverDataKey` 逐帧反馈包装、自研薄 Windows MFT D3D11 `VideoDecoder`、单顶层窗口两态动态融合（纯净态保 Windows Independent Flip/VRR）、桌面 ADM 关麦禁录音防蓝牙 HFP、基础画质（含去色带）前移至 M2/M3、四路震动与官方时序/聚焦窗口键盘/锁定测试 raw 投影、120Hz `inflight <= 2`、1Hz 4096B 健康行字段分层纪律、以及源码沿用 `2026-11-02` 隔离机制在 `rust` 演进退出 `xbxengine`。
- 来源 manifest：[source-manifest.json](source-manifest.json) 保留首版来源 SHA-256 快照及分支 HEAD，修订轮另补全新增引用文件的存在性与链接核验。
- 冒烟结果：通过。3 份文档、36 个本地链接、7 个里程碑（M0–M6）、任务单行登记、代码围栏/空白及 `git diff --check` 检查全部通过；无失效链接与格式告警。
- 临时产物与本轮启动的构建/测试/导出进程：0。保留内容为规划、报告、验收记录和来源 manifest。
