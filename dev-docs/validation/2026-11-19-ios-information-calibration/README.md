# iOS 全页面信息校准证据

> 2026-12-02 证据精简：本地保留报告入口、必要摘要与诊断；历史验收明细按[清理记录](../2026-12-02-dev-docs-evidence-cleanup/README.md)收尾。下文的原始数量、哈希和采集过程对应[清理前版本](https://github.com/xuasir/xbxrc/tree/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration)。

2026-11-19完成。手机10项独立检查、iPad7项、iPhoneOS设备构建与静态门禁通过。两端生成756张实际原生布局截图，归档11张关键PNG、1张最终预览及5张用户原图。

![最终效果](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/preview.jpg)

## 当前规范与结果

- [iOS / iPad设计规范](../../../iosapp/DESIGN.md)
- [验收报告](../../../docs/reports/2026-11-19-ios-information-calibration.md)
- [验证摘要](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/validation.json)、[设备构建摘要](device-build-summary.json)
- [截图来源与SHA-256](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/retained-images.json)、[清理记录](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/cleanup.json)

## 关键界面

| 范围 | 图片 |
| --- | --- |
| 成就摘要、同行胶囊与居中分页 | [手机成就](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/phone-achievements.png) |
| 搜索、筛选与排序 | [手机工具区](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/phone-cloud-tools.png) · [iPad工具区](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/ipad-cloud-tools.png) |
| 连接信息与输入记录 | [连接卡片](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/phone-controller-card.png) · [输入条](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/phone-controller-input.png) |
| 游戏身份与分组卡片 | [手机详情](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/phone-cloud-detail-dark.png) · [iPad详情](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/ipad-cloud-detail-dark.png) |
| 统一导航与列表密度 | [iPad设置](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/ipad-settings-navigation.png) · [好友列表](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/ipad-friends.png) |
| 最大辅助字号 | [输入记录](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/accessibility-input-history.png) · [内容标签](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-19-ios-information-calibration/accessibility-content-tabs.png) |

`sources/`保留五张用户批注原图与来源预览。`diagnostics/`保留首轮、复验和iPad测试摘要、Swift parse、格式/lint、边界门禁与失败历史。手机首批两项失败经修正后复验通过，最终状态见`validation.json`。

本轮r1～r4临时目录已清理，释放约4.90GiB；最终文件以本目录为准，JSON中的`/private/tmp`路径仅用于记录历史来源。共享依赖与其他任务临时目录沿各自任务保留。
