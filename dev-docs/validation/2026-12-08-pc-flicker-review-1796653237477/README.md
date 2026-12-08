# Windows 全屏花帧诊断证据

结论：用户导出后切换video兜底使全屏花帧消失，优先排查VideoFrame纹理导入与Canvas合成；包内保留WebGL2单路径。业务源码变更0。

[完整报告](../../../docs/reports/2026-12-08-pc-flicker-review-1796653237477.md) · [事实](facts.json) · [生产健康报告](production-health.json) · [预算探针](health-budget-probe.json) · [源码资格](source-fingerprint.json) · [验收清理](checks.json)。

高频反馈接续：[回归核对](regression-audit.json)。用户确认频率很高、感觉此前较低、起点记不清；优先利用现有main/Worker WebGL执行入口隔离执行域，实际像素正确性保持实机资格。

原件ZIP保留于Downloads。`runtime-trace.jsonl.gz`为原trace逐字压缩，`analyze.py`提取同帧峰值、持续checkpoint差分、代际及丢失配对。运行：

```sh
python3 -B dev-docs/validation/2026-12-08-pc-flicker-review-1796653237477/analyze.py dev-docs/validation/2026-12-08-pc-flicker-review-1796653237477/runtime-trace.jsonl.gz
```

最小验收覆盖1162行、126/271健康窗、145次producer超限、seq690的797.6ms等待与seq686的800.6ms回调空洞，原trace解压哈希一致、引用路径与diff通过。临时目录清单与清理结果由checks记录。
