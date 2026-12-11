# iOS Xbox 视频链路重设计：方案验证证据

本轮验证对象为[重设计RFC](../../../docs/rfcs/2026-12-10-ios-xbox-video-pipeline-redesign.md)与[方案报告](../../../docs/reports/2026-12-10-ios-xbox-video-pipeline-redesign.md)。交付类型为方案，工程实施与真机验收进入后续阶段。

最小冒烟核对本地引用、方案结构、双帧生成因果数值条件，以及既有工作区改动与串流源码指纹。合成时序模型按明确参数验证必要条件，性能和生成画质由后续真实链路验证。

- [最终核验](verification.json)：文档/模型/改动边界检查与清理结果。
- [时序模型](timing-model.json)：Cloud30/60、Home60与60/30内容模式、实际刷新不足、过载及晚到源帧场景。
- [源指纹](source-sha256.json)：审查时的HEAD与43份串流Swift/Metal/工程/定向测试文件指纹。

本轮临时目录：`/private/tmp/xbxrc-ios-xbox-pipeline-design-t3qnth_t`，仅用于保存审查前的工作区指纹。最小冒烟结束后按本轮清单清理；最终证据保留在本目录。

既有证据引用来自归档Home日志分析与近期RFC，本轮保持已有输入和验证数据。当前工作区其他任务的文件与临时目录保留各自所有权。
