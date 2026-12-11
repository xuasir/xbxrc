# iOS 串流控制中心可见性调整

日期：2026-12-10。工程改动与一次定向原生冒烟完成。

控制中心打开时增加全屏 12% 深色轻蒙层，覆盖安全区并支持空白点击收起；圆形底色提高到 28%，普通图标提高到 88%、激活图标提高到 100%。独立入口共用增强后的圆形样式。主题色、无边框、按钮几何及菜单输入状态沿用当前实现，Reduce Transparency 继续使用实体底色回退。

## 最小验证

- 一次 Xcode test 编译 App、单元与 UI 测试，16 项通过、0 失败，构建与测试合计 139.998 秒。
- 12 项 UIDesignContractTests：深浅主题对比、双语目录及既有设计合同。
- 3 项 StreamingControlsStateTests：主机/云游戏三排全集、大字体可达、功能页返回与入口状态。
- 1 项 UI 冒烟：菜单打开与触屏释放、文字页返回、收起后实际 A/B 掩码输入恢复，45.384 秒。
- Swift 语法、严格格式、串流边界及 diff 检查通过。结果见 static-checks.json、test-summary.json、test-tests.json 和 build-summary.json；编译警告及测试诊断保留在 test-diagnostics.txt。

## 最终截图

![控制中心原生截图](control-center-final.png)

截图来自本轮实际模拟器 UI 用例及 DEBUG 渐变画面夹具，中央 generic、掩码、suppressed 和布局文字为验收标记。来源见 screenshot-source.json，源码版本见 source-sha256.json。真实游戏画面对比由更新安装后的实机体验承接。

## 清理

本轮临时目录与内容登记在 temporary-paths.json。构建、测试与导出进程已结束，既有模拟器自动恢复关闭状态；清理隔离 DerivedData、SourcePackages 副本、SwiftPMCache、xcresult、重复导出截图、日志与一次性脚本。最终截图、摘要和必要诊断归档保留，共享缓存与其他任务产物继续保留。目录占用、清理后路径和可用磁盘空间见 cleanup.json。
