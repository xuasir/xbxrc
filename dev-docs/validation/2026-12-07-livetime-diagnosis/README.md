# livetime 长玩诊断证据

2026-12-07，单窗口分析；源日志发生于2026-12-06，采用Asia/Shanghai时区。[完整诊断报告](../../../docs/reports/2026-12-07-livetime-diagnosis.md)覆盖网络、恢复链、帧可用供给、稳定供给、提交/呈现长尾、帧供给delta及输入、音频、坏帧候选。

6份ZIP按trace内容去重为5窗，1316行。287份定时异常样本与35份frameSupply补充样本分别处理；所选记录共238.61秒，累计检查点描述3段约61.23分钟的播放。原件保存在用户Downloads目录，各编号子目录保留压缩trace、manifest、配置和原summary。

- [analysis-manifest.json](analysis-manifest.json)：来源、SHA256、重复关系、构建与本轮临时根。
- [diagnostic-facts.json](diagnostic-facts.json)：原样媒体样本、补充Reader/GPU时序、累计检查点、输入、音频、分位数与原件锚点。
- [analyze_livetime.py](analyze_livetime.py)：标准库事实计算方法；从仓库根执行，直接读取归档gzip。
- [anomaly-samples.csv](anomaly-samples.csv)：287条定时样本的紧凑导出，用于复查时序。
- [script-runs.json](script-runs.json)：5窗各4种分析器的退出码；每项执行一轮。
- [checks.json](checks.json)：原件/归档哈希、计数、锚点、链接、Git变更边界最小冒烟。
- [cleanup.json](cleanup.json)：本轮临时目录清理、释放量和保留项。

每个编号子目录的 `summary.json`、`production-health.json`、`receive-feedback.json`、`browser-behavior.json` 对应技能内四个分析器。输入为临时解压trace，导出完整性另由原manifest核验。临时文件freshness仅表示解压时间；日志日期按原始时间戳解释。production为INSUFFICIENT_EVIDENCE、receive为决策事件0的空集合PASS、browser退出2为裁剪窗口缺少生命周期/首帧证据，具体解释见报告。

分位数采用排序后的线性插值；媒体样本约250ms，Reader留存窗口与GPU timer留存P99单独统计；GPU fence下界来自仍未完成的查询，上界来自首次已完成查询。原样时间数组 `times[1]−times[0]` 为Reader等待，`times[4]−times[1]` 为Reader返回后到Render同步处理结束的耗时，`times[6]` 为ACK接收时刻。逐窗累计计数保持代次边界，跨窗聚合保留应用run与peer/video/renderer身份。

[接续深入诊断](../2026-12-07-livetime-deep-diagnosis/README.md)直接复用原gzip，修正全窗丢包文字（C最大4.89%）、B/C样本身份与Main采样年龄资格，补充实际源码机制回放。原始diagnostic-facts.json保留了正确的分窗原始数值。

任务范围为诊断与证据归档，本轮源码写入次数为0。验收期间工作区另有Stream页面、交互测试和自动隐藏任务证据变动，现有改动按原样保留；本轮验收按文件归属记录，失败诊断见[validation-failure.json](validation-failure.json)。原始ZIP、压缩证据、分析结果和文档作为后续修复/实机对照依据保留。
