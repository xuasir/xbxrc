# 本地 GL 探针启动诊断

首次调用在默认沙箱内启动隔离 Chrome 失败：Playwright 返回 `Target page, context or browser has been closed`，进程以 `SIGABRT` 结束，清理期间报告 `kill EPERM`。失败发生于浏览器启动阶段，产品 processor 尚未执行。

随后经自动审批，在相同临时配置目录与本地合成输入下执行隔离 Chrome。探针成功完成，结果归档于 `gpu-and-cost-probe.json`，Chrome context 在 finally 中关闭。该启动限制归属测试环境。

本轮临时内容：`/private/tmp/xbxrc-pc-render-cost-review-8r6c_mmb` 中的 `review.mjs`、`chrome-profile`、`unit-tests.txt` 与 `probe-output.txt`。最终保留独立测试摘要和 JSON 结果，其余按清单删除，路径和释放量见 `checks.json`。

收尾时默认沙箱拒绝 `ps` 进程清单读取（EPERM）。测试会话 24124 已结束；成功探针会话 60507 以 exitCode=0 结束，脚本 finally 已 await context.close。进程结束资格沿这两项已返回的会话事实确认。
