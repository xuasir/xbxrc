# iOS 胶囊、加载骨架与云首页密度验收

> 2026-12-02 证据精简：本地保留报告入口、必要摘要与诊断；历史验收明细按[清理记录](../2026-12-02-dev-docs-evidence-cleanup/README.md)收尾。下文的原始数量、哈希和采集过程对应[清理前版本](https://github.com/xuasir/xbxrc/tree/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-ui-loading-density)。

2026-11-23。触屏方向切换采用公共胶囊；“我的”页按身份和游戏概况呈现首次加载骨架；云首页精简游戏总数和全局更新行，来源更新与失败重试继续归各栏目。

[验收摘要](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-ui-loading-density/validation.json)记录14组原生绘制、4条UI交互、5个定向XCTest及iPhoneOS arm64构建通过。窄屏、窗口、平板、深浅色、中英文、大字号、部分资料先返回、首次失败和刷新快照均有截图。Swift主线程标注的首轮编译诊断及修复保存在[failure-diagnostics.json](failure-diagnostics.json)。

[清理记录](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-ui-loading-density/cleanup.json)确认临时测试源码还原，构建、结果包、日志与重复导出清理929.52MiB；19张验收截图、2张原参考图、测试与编译摘要、源哈希及复现探针归档。共享SDK、Rust缓存与模拟器保留。

[后续触屏全屏与刷新入口调整](../2026-11-23-ios-touch-workspace-refresh/README.md)接续最新界面反馈。
