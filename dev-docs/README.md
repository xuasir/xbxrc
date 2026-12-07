# 开发与验收入口

| 文档 | 用途 |
| --- | --- |
| [rust-mod-organization.md](rust-mod-organization.md) | Tauri Rust 模块职责与命名规范 |
| [production-logging.md](production-logging.md) | 生产日志采集、完整会话导出、预算与证据质量 |
| [gamepad-navigation.md](gamepad-navigation.md) | 几何导航、焦点与公共输入接入 |
| [first-frame-to-priming-scheduling.md](first-frame-to-priming-scheduling.md) | 原生视频首帧到 priming 的调度参考 |
| [streaming-reliability-local-validation.md](streaming-reliability-local-validation.md) | 当前串流公共生命周期、恢复与实机验收 |
| [desktop-editions.md](desktop-editions.md) | Browser / Native WIP 版型、装配与发行入口 |
| [validation/](validation/README.md) | 桌面与 iOS 的必要验收证据、正式回归夹具与待验资料 |

任务方案和结果进入 [docs/](../docs/README.md)，历史 pipeline 分析统一进入 [docs/isu/](../docs/isu/)。可复用工具见 [scripts/](../scripts/README.md)，日志门禁回归见 [tests/](../tests/README.md)。

`dev-docs` 根目录保存长期开发规范；`validation` 按任务保存必要证据。每轮归档聚焦最终测试摘要、关键界面截图和失败诊断；过程清单、源码副本、重复截图及一次性脚本随任务收尾清理。正式工具依赖和进行中、待验资料沿原入口保留；已提交的历史产物由 Git 版本追溯，整理结果见[证据精简记录](validation/2026-12-02-dev-docs-evidence-cleanup/README.md)。
