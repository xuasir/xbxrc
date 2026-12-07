# 基础呈现代理与观测切换证据

[报告](../../../docs/reports/2026-12-07-livetime-additional-timing.md)。

- `extract.py`：直接读取五份既有gzip，只提取反馈代理与manifest切换。
- `facts.json`：222份反馈聚合、五窗加权均值、原始seq与manifest观察时间、原件/源码指纹。
- `checks.json`：计数、公式、时钟切换、链接/diff和清理结果。

receiveTime→expectedDisplayTime属于预计呈现代理，record范围为选择窗口。processingDuration属于浏览器元数据。物理canvas上屏、逐帧延迟分位数与坏帧像素沿既有能力资格限定。
