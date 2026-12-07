# 音视频到达空洞与首帧冷启动证据

接收方向空洞已取得传输总量与系统显示层交叉证据；首帧 406ms 包含 VideoFrame 导入和首次导入后的 GPU 错误检查。GL 准备阶段为 6ms。具体系统触发点与两项调用耗时分配继续待边界取证。

- [诊断报告](../../../docs/reports/2026-12-07-pc-arrival-cold-start-investigation.md)：结论、时序、当前有效约束与后续取证。
- [facts.json](facts.json)：1920行归档来源、10个RTC窗口、17条执行域心跳、首帧准备/上传与峰值。
- [probe-upload-measurement.cjs](probe-upload-measurement.cjs) / [结果](probe-result.json)：直接加载当前 TS 实现的受控 GL 耗时模型，三组均 upload406ms，后一帧1ms。
- [read-system-window.py](read-system-window.py) / [汇总](system-window-summary.json) / [必要脱敏记录](system-window.jsonl.gz)：本次14秒系统窗口，1299条定向记录，显示层693.861333ms间隔独立复现。
- [source-manifest.json](source-manifest.json)：6个相关源码文件 SHA256，最终与原构建提交和当前文件核对。
- [checks.json](checks.json)：最小核对、源码保护、链接与临时清理结果。

复算模型：在仓库根目录执行 `node dev-docs/validation/2026-12-07-pc-arrival-cold-start-investigation/probe-upload-measurement.cjs`。系统读取脚本限定本次窗口及进程，读取 macOS 系统日志需要相应系统权限。原会话归档复用前轮证据，本轮保留必要诊断与复算方法，临时文件创建0。
