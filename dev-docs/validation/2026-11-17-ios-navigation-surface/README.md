# iOS 导航、背景与页面留白修订

> 2026-12-02 证据精简：本地保留报告入口、必要摘要与诊断；历史验收明细按[清理记录](../2026-12-02-dev-docs-evidence-cleanup/README.md)收尾。下文的原始数量、哈希和采集过程对应[清理前版本](https://github.com/xuasir/xbxrc/tree/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-17-ios-navigation-surface)。

本轮按用户连续批注直接实施。前序证据保留历史版本。

| 清单 | 修改 | 验收 |
| --- | --- | --- |
| N01 | 所有根页/子页顶部背景连续，图片通顶，消除顶部色条 | 手机/iPad 原生窗口与真实图片夹具 |
| N02 | 云目录常态状态紧跟标题，异常保留正文提示 | 中文/英文、窄屏 |
| N03 | 我的概况精简到游戏数与解锁成就，完整统计由子页承载 | 长数字、零时长记录 |
| N04 | 云详情一张通顶图片；游玩面板全内容宽度，说明左、按钮右 | 手机/宽窗/大字号 |
| N05 | 暗色画布加深，透明表面与高对比文字保留 | 深浅色 |
| N06 | 页面外边距统一24pt | 根页/子页/空态/登录/媒体栏目 |
| N07 | 底部导航悬浮覆盖内容，页面占用完整功能区域 | 末项到达、点击区域 |
| N08 | 根页与页面内切换动画，原生子页进退动画 | 连续切换、返回恢复、减少动态效果 |
| N09 | 底栏/侧栏/页面内导航选中效果 | 清晰状态与VoiceOver |
| N10 | 五个根页共用头像槽位、标题起点与导航高度；根页切换采用固定位置的淡入 | 连续切换的原生几何与返回恢复 |
| N11 | 页首色彩和图片覆盖状态栏与导航区，页面背景在切换中保持连续 | 原生全窗口截图、深浅主题 |
| N12 | 短提示带图标、紧贴对应控件表面下方，手柄采用图示步骤，个人信息合并重复状态 | 提示与控件距离、中英、窄屏/大字号 |

## 2026-11-18 最新十条批注

原图：[用户批注前布局](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-17-ios-navigation-surface/2026-11-18-review/user-review-before.jpg)。以下要求覆盖前一轮的独立说明展开方案。

| 批注 | 当前执行要求 | 验收 |
| --- | --- | --- |
| B01 | 设置、控制器与信息页统一字号调配 | 320pt、中英、辅助字号 |
| B02 | 串流设置的菜单快捷入口合并到控制器菜单 | 串流设置与控制器入口回归 |
| B03 | 生效时机与操作提示贴附对应控件下方 | 图标、透明背景、自然文字高度 |
| B04 | 分辨率策略提供真实消费的开关 | 旧值兼容、会话快照、发送协议与策略 |
| B05 | 控制器菜单按触屏和手柄形成清晰分区 | 卡片边界、操作与说明关联 |
| B06 | 宽窗采用 PC 式单行二级菜单 | 左侧仅功能标题、完整可达 |
| B07 | 宽窗左右背景使用连续画布 | 原生手机/iPad窗口深浅主题 |
| B08 | 底栏在底部安全区上方保留8pt留白 | 原生底部几何、最后操作可达 |
| B09 | 导航选中采用轻主题色磨砂表面 | 深浅主题、选中无边框 |
| B10 | 通用设置短提示紧贴开关下方，控件与说明自然成组 | 触屏、VoiceOver、辅助字号 |

## 接续四张批注（2026-11-18）

| 清单 | 当前执行要求 | 原图 |
| --- | --- | --- |
| C01 | 所有根页与子页的顶部使用同一画布遮盖滚动内容，身份图片连续延伸 | [顶部遮挡](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-17-ios-navigation-surface/2026-11-18-review/user-top-occlusion.png) |
| C02 | 头像固定40pt圆形、标题位置统一；根页正文统一淡入，子页采用原生转场；底栏抬高并保留8pt安全区外留白 | [头像与底栏](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-17-ios-navigation-surface/2026-11-18-review/user-avatar-navigation.png) |
| C03 | 所有设置提示位于控件表面下方，4pt间隔、前置说明图标 | [提示位置](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-17-ios-navigation-surface/2026-11-18-review/user-hint-placement.png) |
| C04 | 单台设备直接展示居中的主机身份区，多台设备保留横向切换 | [单台设备](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-17-ios-navigation-surface/2026-11-18-review/user-single-host.png) |

本次接续临时文件位于 `/private/tmp/xbxrc-ios-navigation-reading-20261118/r3`，复用r1的临时DerivedData。本次与前两轮证据归档后，统一清理该任务根目录。

2026-11-18 接续验收的临时产物登记在 `/private/tmp/xbxrc-ios-navigation-reading-20261118/r1`，含源码基线、DerivedData、结果包、导出截图和一次性脚本。复用的既有依赖缓存保留在 Xcode DerivedData 的 SourcePackages；本轮完成后归档必要证据并清理登记目录。

## 2026-11-18 最终验收

N/B/C接续修订已完成自动验收，覆盖顶部遮挡、五页头部横向对齐、正文与底栏独立动效、控件下方图标提示及单机居中。手机迁移50项与最终8项复验、最终iPad50项、Rust65项和设备构建通过；两阶段各342张布局绘制已完成。关键截图、测试摘要与清理结果见[最终证据](../2026-11-18-ios-navigation-reading/README.md)和[交付报告](../../../docs/reports/2026-11-18-ios-navigation-reading-followups.md)。
