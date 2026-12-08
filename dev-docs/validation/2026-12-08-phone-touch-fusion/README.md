# 手机触屏融合概念验证

- 最终方案：17 个游戏动作常驻；View / Menu / Guide 在右上角；肩键沿拇指弧线；左移动、右滑动视角与按键独立多指。
- `final-checks.json`：2026-12-08 最终离线回放摘要，四视口各 177/177，共 708/708；12 套配置均无设计命中重叠和页面溢出。
- `concept-final.jpg`：最终 full-page 截图，SHA-256 `2d30ee7c250e21652dd29dbc44ba1323ad5cc453be51d6c7b40d7f5f7175c18b`。
- `pre-final-checks.json`：保留真实历史 707/708 失败，不作为最终通过证据。历史宽屏 1160×1000，最终宽屏 1160×798。
- `concept.html` / `replay.js`：概念和可重复执行的回放用例。最终浏览器内存完整报告在续接时已不可用，本目录归档的是已读取的最终摘要，不宣称包含全部原始事件。

## 验证边界

合成 PointerEvents 不是真机多指；44 设计单位不等于缩放后的 iPhone 44pt；同源 iframe/srcdoc 只验证 CSS 子视口，不是设备模拟。未进行真实串流、系统边缘手势、握持和疲劳验收。原生 XCTest 与编译结果另记于本目录及实施 Report。

## 原生工程冒烟

2026-12-08 用 Xcode 27.2、实际 WebRTC SDK 制品与现有 UniFFI 头文件检查了 iOS 26 部署目标。Device 和 Simulator 的 129 个应用 Swift 源文件通过 Swift 6 严格并发类型检查，Simulator 的 19 个 XCTest 源文件通过类型检查。

- 主机冒烟执行生产 Swift 输入代码并链接公共 Rust 布局编译器。63 组视口、缩放和安全区配置通过，覆盖 17 个至少 44 × 44 pt 的独立按键命中框、右上系统键和左右分区。
- 双轴与 17 键的两种按下顺序共 34 组通过。同键多指局部释放、拒绝轴抢占及迟到归属、右轴静止归零和旋转取消通过。内置布局 ID、最近使用 ID、融合模板 JSON 回存及旧模板兼容通过。
- 串流会话范围检查、Xcode 工程 plist 检查及 `git diff --check` 通过。3 条新增文案具备中英文翻译，字符串目录的中文键英文覆盖检查通过。
- 本机未安装 Metal Toolchain，`metal -v` 返回编译工具不可用。完整 App 构建、Simulator XCTest 执行和原生截图待验。现有截图记录离线概念版。

验证进程退出后已删除本轮临时目录 `/private/tmp/xbxrc-phone-touch-fusion.XSq96W`，清理约 276 MiB，并核验目录路径已移除，临时卷可用 24 GiB。保留本目录的验证摘要和概念截图。
