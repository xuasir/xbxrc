# PC 原生能力与架构审查：本轮证据

- 日期：2026-12-12（Asia/Shanghai）。
- 工作区：codex/macos-hybrid-present。
- RFC：[浏览器能力对齐与顶层架构审查](../../../docs/rfcs/2026-12-12-pc-native-parity-architecture-review.md)。
- 基线：bd09e4dc，含现有开发工作树；main b374d765已同步。
- 本轮交付：审查RFC、任务台账登记与文档最小冒烟摘要。
- 审查覆盖：B01–B36功能矩阵、A01–A12架构责任、F01–F17问题/整改/完成门。
- 证据层级：源码确认、待复现、待实机分别记账；工程整改planned。

## 已核对事实

原生服务中固定visibility/closing、SDK统计占位值、ICE restart参数、L2实际执行与完成回执生成位置已源码核对。Browser音频码率/分辨率协商、四通道合同、原生映射/截图/文本/输入与窗口接口已按入口和消费者对照。

现有Browser源码边界检查在当前原生工作区报告 `Browser 源码边界包含原生 WIP: crates/ohmygamepad`，作为开发checkout发行合同待统一的证据。该结果的作用域为当前原生checkout。

Windows约59.28FPS记录来自混合RTC+原生视频；纯原生旧局约59.53FPS与FG探针保留各自构建、路径和观测资格。真实物理显示、AV、恢复与双端功能门沿RFC待验项执行。

## 最小验证与清理

最终摘要见 [smoke-summary.json](smoke-summary.json)。本轮执行一次文档结构、相对链接、台账唯一性、基线与diff检查；应用测试与重编译沿后续整改阶段安排。

本轮临时目录、一次性脚本文件、截图、日志导出和构建产物为零。原有源码、任务进度、证据、运行日志与共享构建缓存保留。
