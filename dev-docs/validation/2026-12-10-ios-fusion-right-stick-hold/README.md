# iOS 融合触屏右摇杆持续推杆修复

右侧输入使用内置预设的相对 joystick，复用左侧固定落指原点与独占触点。偏移持续输出，返回原点或结束/取消时归零；触点移动经过按钮或分区边界时继续保持摇杆归属。

## 原因与最小验证

- 原预设右区使用 touchpad，TouchControlRuntime.advance 在静止 20ms 后清零速度。真实 Rust 编译器 IR 与生产 Swift 回放显示：21ms 后右轴 0.4→0，左轴 0.5→0.5。
- 修复后 6 项生产 XCTest 用例在 macOS 主机执行通过，包含 17 键与双轴两种按下顺序、同键多指、指针独占和归属、双轴时间推进 60 秒保持、同位置回调、越界返回原点、右轴 ended/cancelled 时左轴与 RT 保持、菜单/视口取消。
- 既有独立 touchpad 的速度过期用例通过，持续使用其速度输入语义。
- 一次 generic iOS 无签名 build-for-testing 通过，完整 App 与 XCTest 源码完成编译；Swift 格式、串流会话边界、工程 plist 与 diff 检查通过。

host-smoke-summary.json 记录旧逻辑复现数值和测试摘要；host-smoke-tests.txt 保留 XCTest 输出。主机冒烟直接执行生产 Swift 源码与正式测试方法，布局调用真实 xbox-touch-layouts Rust 编译器；主机调用边界通过 Process 替代 UniFFI。60 秒为确定性时间推进，实际触点采集和游戏反馈由真机验收承接。当前已启动的 Simulator 列表为空，本轮保留主机冒烟和设备目标编译证据。

初次主机脚本使用了 Linux XCTest 的闭包初始化方式，改为 macOS XCTest selector 后编译及执行通过，诊断保留于 swiftCompile-diagnostics.txt。

## 真机验收

在 Cloud/Home 中选择「触屏融合」，左右各拖住同一方向 30–60 秒，再同时按 RT；松开右指时确认左轴和 RT 持续生效，返回落指原点时确认视角停转，打开串流菜单时确认所有输入归零。细瞄灵敏度沿当前 44pt 满幅偏移设置体验确认。

## 产物清理

本轮临时目录、结果包、主机脚本和缓存登记于 artifact-manifest.json，测试与编译进程结束后统一清理。最终路径检查、释放量和磁盘空间记录于 verification.json，保留本目录的摘要、失败诊断与源码指纹。
