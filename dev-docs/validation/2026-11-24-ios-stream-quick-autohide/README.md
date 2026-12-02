# 串流快捷按钮自动隐藏与空白唤回验收

> 2026-12-02 证据精简：本地保留报告入口、必要摘要与诊断；历史验收明细按[清理记录](../2026-12-02-dev-docs-evidence-cleanup/README.md)收尾。下文的原始数量、哈希和采集过程对应[清理前版本](https://github.com/xuasir/xbxrc/tree/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide)。

2026-11-24。接续关联聊天的最后一项需求，沿现有串流控制层完成两个快捷入口共同显隐与触点分流。

- 首次进入、单击串流空白与手动收起菜单后显示两个入口；5秒空闲后共同隐藏。
- 空白单击恢复快捷入口；菜单由菜单按钮或双指向内手势打开。横屏、竖屏共用显隐逻辑。
- 虚拟手柄触点沿真实控件命中处理，快捷显隐保持游戏输入；布局加载期间暂停隐藏计时。

[验收汇总](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/validation.json)：iPhone 18 Pro / iOS 27.0 Simulator、arm64无签名构建及3项定向冒烟通过，范围格式化与差异检查通过。最低部署沿iOS26。

| 验收 | 证据 |
| --- | --- |
| 既有状态用例补充快捷显隐、详情保持与手动关闭 | [最终测试摘要](final-test-summary.json)、[用例结果](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/final-test-results.json) |
| 隐藏后的原生窗口命中TouchLayoutSurfaceView，输入接管为false | [原生命中](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/hidden-controls-hit-routing.json)、[复现探针](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/native-hit-smoke.swift) |
| 5秒共同隐藏、真实A键输出16、横竖屏空白唤回、8pt间距与双指菜单 | [构建与测试摘要](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/build-test-excerpts.txt) |
| 横屏隐藏、横屏唤回、竖屏唤回 | [隐藏](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/streaming-quick-buttons-hidden.png)、[横屏](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/streaming-quick-buttons-revealed.png)、[竖屏](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/streaming-quick-buttons-revealed-portrait.png) |

原生独立窗口使用100ms计时检查隐藏后的命中；UI流程采用生产同值5秒。首轮XCTest的虚拟元素isHittable断言失败，本轮通过实际按压输出与原生命中确认交互。接续构建期间社区布局接口与Swift绑定正在同步，生成完成后的构建和定向测试通过；[失败诊断](failure-diagnostics.json)保留来源与处理结果。

[任务差异](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/task-changes.diff)、[源哈希](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/source-hashes.json)、[范围格式化](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/final-swift-format.json)及[探针恢复记录](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/temporary-source-restoration.json)记录最终源码。临时探针已从正式测试源移除，既有状态用例的快捷显隐断言保留。

[清理记录](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-24-ios-stream-quick-autohide/cleanup.json)：构建、测试及导出进程结束后，本轮临时目录、DerivedData、结果包、日志与重复截图清理572.39MiB。保留3张最终截图、验收摘要、失败诊断和复现资料；共享Rust/WebRTC缓存沿用。

实机重点验收空白唤回与连续触屏操作的手感。
