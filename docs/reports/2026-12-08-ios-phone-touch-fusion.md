# iOS 手机触屏融合布局交付

「触屏融合」与「通用 Xbox」并列于控制器设置和 Cloud / Home 串流布局选择器，共用加载、切换、编辑保存和旧输入释放。Home 读取控制器设置中的布局偏好。Cloud 沿现有会话选择和游戏布局逻辑处理，快捷入口在通用布局与最近使用布局间切换。 [RFC](../rfcs/2026-12-08-ios-phone-touch-fusion.md)

左侧以落指处为移动原点，右侧以滑动速度驱动视角，停手后右轴归零。左右区和 17 个游戏键各自管理触点，View、Menu、Guide 固定在操作区右上角。按键、区域提示和外观可保存为个人模板，横竖屏位置分别记录。竖屏触控沿用画面下半区。

## 验证

63 组命中与安全区配置、34 组按键和双轴组合、取消及模板回存通过主机冒烟。iOS 26 Device 和 Simulator 应用源码及 Simulator XCTest 源码通过 Swift 6 类型检查。本机缺少 Metal Toolchain，完整 App 构建和 Simulator XCTest 执行待验。 [验证记录](../../dev-docs/validation/2026-12-08-phone-touch-fusion/README.md#原生工程冒烟)

真机先横屏分别进入 Cloud 和 Home，选择「触屏融合」并试左移、右瞄、同时按 RT，再打开 XBXRC 菜单核对输入归零。竖屏补验操作区、系统三键和安全区。
