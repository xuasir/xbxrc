# PC 渲染成本改造审查证据

2026-12-09，单窗口，只审查 PC M0–M2；业务源码修改 0。

- [审查报告](../../../docs/reports/2026-12-09-pc-render-chain-cost-review.md)
- [源码与已有工作区基线](source-baseline.json)
- [定向测试摘要](unit-tests.txt)：一次 4 文件、134 项通过。
- [实际 GL 与 CPU 探针](gpu-and-cost-probe.json)：40 个 shader 编译通过；EASU 12 次读取、色彩矩阵样本像素差 0；复现 EASU 退出计划后 FBO 保留与 0B 快照；新计量即时 CPU 均值约为原路径 2.36 倍，绝对增量约 1.7μs/条。
- [启动失败诊断](probe-diagnostics.md)
- [最终冒烟与临时清理](checks.json)

环境：已安装 Chrome 155，隔离临时 profile，ANGLE SwiftShader；所有输入为本地合成帧。探针直接运行当前 WebGLFrameProcessor / RenderWorkerFrameSource，以 HEAD 旧 EASU shader 作像素对照。CPU 对照使用真实 processor 资源生成的快照结构，9 份轻量/1 份详细，1000 次预热、60 个交错批次、每批 300 次。

本轮证据覆盖逻辑、编译、像素样本、资源生命周期及本地 V8 调用成本。Windows/Z2E 驱动、整链 GPU 拷贝次数、GC 净成本、六维运行健康及呈现长尾待实机验证。
