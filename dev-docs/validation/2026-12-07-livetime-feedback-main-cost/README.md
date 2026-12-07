# 长玩反馈与Main成本证据

2026-12-07，Asia/Shanghai。单窗口定向审查、局部反馈修复；工程通过，设备效果Validation Pending。

- [报告](../../../docs/reports/2026-12-07-livetime-feedback-main-cost.md)：发生时钟、反馈期限修复、Main生命周期、成本资格及六维结论。
- [timeline.json](timeline.json)：原gzip指纹、五窗反馈差分、媒体严重样本与Render累计成本。运行 `python3 dev-docs/validation/2026-12-07-livetime-feedback-main-cost/extract.py` 复算。
- [replay.json](replay.json)：五组实际源码反馈前后模型、Main接收/消费/复制代理/实际trace入口成本及源码指纹。运行 `node dev-docs/validation/2026-12-07-livetime-feedback-main-cost/replay.mjs` 复算；Node数值与历史设备数值分别解释。
- [verification-outputs.txt](verification-outputs.txt)：3文件45项、lint与typecheck摘要。
- [checks.json](checks.json)：最小指纹/锚点/链接/diff检查与临时清理。

原件继续复用前轮gzip，系统临时产物创建0。方法脚本和汇总属于保留的复算证据；临时typecheck-output.txt合并后清理。业务修改限InputCore与其Worker runtime测试。独立Diagnostics Worker继续按既有M3成本门暂缓。
