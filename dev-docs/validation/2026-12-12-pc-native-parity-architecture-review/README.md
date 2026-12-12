# PC 原生能力、架构与全链路整改：证据索引

## 原架构审查证据

- 日期：2026-12-12（Asia/Shanghai）。
- 工作区：codex/macos-hybrid-present。
- RFC：[浏览器能力对齐与顶层架构审查](../../../docs/rfcs/2026-12-12-pc-native-parity-architecture-review.md)。
- 基线：bd09e4dc，含现有开发工作树；main b374d765已同步。
- 本轮交付：审查RFC、任务台账登记与文档最小冒烟摘要。
- 审查覆盖：B01–B36功能矩阵、A01–A12架构责任、F01–F17问题/整改/完成门。
- 证据层级：源码确认、待复现、待实机分别记账；工程整改planned。

## 原审查已核对事实

原生服务中固定visibility/closing、SDK统计占位值、ICE restart参数、L2实际执行与完成回执生成位置已源码核对。Browser音频码率/分辨率协商、四通道合同、原生映射/截图/文本/输入与窗口接口已按入口和消费者对照。

现有Browser源码边界检查在当前原生工作区报告 `Browser 源码边界包含原生 WIP: crates/ohmygamepad`，作为开发checkout发行合同待统一的证据。该结果的作用域为当前原生checkout。

Windows约59.28FPS记录来自混合RTC+原生视频；纯原生旧局约59.53FPS与FG探针保留各自构建、路径和观测资格。真实物理显示、AV、恢复与双端功能门沿RFC待验项执行。

## 原审查最小验证与清理

最终摘要见 [smoke-summary.json](smoke-summary.json)。本轮执行一次文档结构、相对链接、台账唯一性、基线与diff检查；应用测试与重编译沿后续整改阶段安排。

本轮临时目录、一次性脚本文件、截图、日志导出和构建产物为零。原有源码、任务进度、证据、运行日志与共享构建缓存保留。

## 2026-12-12 文档融合

本轮在 `native` 主目录、文档基线 `6c3ff78a` 融合原架构 RFC 与[全链路剩余问题报告](../../../docs/reports/2026-12-12-pc-native-audit-remaining-fixes.md)。后续统一入口为[融合 RFC](../../../docs/rfcs/2026-12-12-pc-native-parity-architecture-review.md)。

- 内容覆盖：B01–B36、A01–A12、F01–F18；R1-1–R5-8 共 32 项，源报告严重度为 8 P0 / 19 P1 / 5 P2。
- 状态裁决：RTC 主修复20/20、SDK restart 参数、FFI 差分均值与音轨控制保留来源完成资格；当前 native 迁移成果继承原任务证据。32 项候选在 M0 对当前源码逐项对账。
- 计划融合：D0 文档完成；M0 对账，M1 安全/事实，M2 恢复/信令，M3 输入/反馈/配置，M4 渲染/Capture，M5 原生控制/系统，M6 双端/发行。
- 验证范围：一次文档结构、链接、编号/严重度、阶段归属、台账状态与 diff 冒烟；来源报告正文保留核对。摘要见 [rfc-merge-smoke.json](rfc-merge-smoke.json)。
- 证据边界：原 [smoke-summary.json](smoke-summary.json) 保留原审查基线；本轮工程测试成绩沿来源记录，当前实现及实机关闭资格继续分项记账。
- 清理：heredoc 直接执行，临时目录/脚本文件/构建/截图/日志导出产物为零，已有证据与共享缓存保留。

## 2026-12-12 合理性复核

[源码与 SDK 合同复核](reasonableness-review.md)记录确定缺陷、待证实风险和实现方案校准，结论已回写融合 RFC 的来源裁决与对应 R 项。原文档融合验收摘要保留其原快照资格；本轮最小文档验收见 [reasonableness-smoke.json](reasonableness-smoke.json)。本轮业务源码变更及临时产物为零。

复核收尾时共享工作区出现协议 crates 与窗口 streaming_desktop 的并行修改；本轮结论对应源码读取时实现，后续关闭资格在 M0 对账。本任务工具写入范围为 RFC、任务记录与证据文档，相关并行修改保留。
