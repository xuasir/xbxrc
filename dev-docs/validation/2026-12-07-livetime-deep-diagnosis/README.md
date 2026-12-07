# livetime 离线深入诊断证据

[深入报告](../../../docs/reports/2026-12-07-livetime-deep-diagnosis.md)解释低RTT、低丢包下的供给期限、恢复突发、图形完成与健康判定机制。原件复用[前轮gzip归档](../2026-12-07-livetime-diagnosis/README.md)，日志日期2026-12-06，分析日期2026-12-07，时区Asia/Shanghai。

- [offline-facts.json](offline-facts.json)：直接从5份gzip提取的分窗数值、关键原始行、34个唯一GPU fence、Main摘要采样截至时刻、90份交付预算、源码与外部改动指纹。
- [offline-facts.py](offline-facts.py)：标准库提取方法，使用`python3 -B`从仓库根执行。
- [mechanism-replay.json](mechanism-replay.json)：当前仓库源码的四组模型回放结果与源码SHA256；模型输入具有合成资格。
- [replay-mechanisms.mjs](replay-mechanisms.mjs)：只读加载并转译当前FramePacer、FrameDeliveryBudget、rendererSubmitAge和BrowserRenderHealth，用Node执行并保存回放结果。
- [checks.json](checks.json)：一次最终锚点、修正、文件链接、源码指纹与diff冒烟。
- [cleanup.json](cleanup.json)：本轮临时创建清单为空，最终证据与原件保留。

两种资格分别保留：设备故障事实来自原gzip；机制回放解释源码行为。Main的256点摘要缺少留存窗起点；紧凑异常样本缺少提交年龄的具体Worker观察时间；GPU完成下界支持真实未完成，上界包含轮询间隔。原始facts JSON已正确记录C丢包4.89%，本轮修正前轮报告的全窗最大值与两条样本身份。

本轮全部工作由主窗口完成，业务源码写入次数为0。既有Stream页面与测试改动保持原样。
