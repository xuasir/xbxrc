# 长玩供给/GPU/回调看门狗证据

2026-12-07，Asia/Shanghai；单窗口局部修复与深入审查，实机效果Validation Pending。

- [报告](../../../docs/reports/2026-12-07-livetime-supply-gpu-audit.md)：看门狗修复、Main/Browser供给边界、最强元组覆盖、GPU前缀与像素资格。
- [facts.json](facts.json)：原gzip指纹、35份时序、34份GPU探针、严重媒体样本及补充观察年龄、截图检查点、六ZIP文件清单。运行 `python3 dev-docs/validation/2026-12-07-livetime-supply-gpu-audit/extract.py` 复算。
- [replay.json](replay.json)：实际Reader/Observer的两种200ms等待来源、异常采样压制和GPU异步命令前缀模型。运行 `node dev-docs/validation/2026-12-07-livetime-supply-gpu-audit/replay.mjs` 复算。
- [verification-outputs.txt](verification-outputs.txt)：原实现预期失败、41项定向验收、局部修正与lint/typecheck摘要。
- [checks.json](checks.json)：最终指纹、计数、链接、diff与临时清理。

运行时源码改动限video-frame-source及其测试。方法脚本和汇总保留；5份临时文本输出已合并清理，系统临时产物创建0。媒体/图形/设备实际根因与自然游玩效果按报告中的证据资格解释。
