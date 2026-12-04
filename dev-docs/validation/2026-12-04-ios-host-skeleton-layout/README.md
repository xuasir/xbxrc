# iOS 主机页骨架屏布局对齐

日期：2026-12-04。

`HostListLoadingView` 复用 `HostOverviewHero`、`HostFactsSection`，以本地占位模型及 SwiftUI redaction 展示骨架。冷加载与真实内容共用 `HostOverviewPage`，统一 24pt 页面留白、16pt 章节间距、1040pt 最大内容宽度及底部留白。

主机图统一位于信息右侧，图像宽高随内容宽度缩放；操作区共用真实组件的 460pt 内宽断点及按钮换行，能力/存储卡共用 540pt 断点。文字沿用真实 `appFont` 与动态字号。主操作占位使用中性底面，图像使用同尺寸矩形占位；占位按钮禁用，滚动容器沿用现有刷新入口。占位模型只供视图排版，首次请求与已有快照的刷新规则沿现有数据层执行。主机数量、名称长度、网络告警和存储设备数量由真实响应决定。

最小源码冒烟：

- `xcrun swiftc -frontend -parse iosapp/XBXRC/Features/Hosts/HostListView.swift`：通过。
- `xcrun swift-format lint --strict --configuration '{"indentation":{"spaces":4}}' iosapp/XBXRC/Features/Hosts/HostListView.swift`：通过。
- `bash iosapp/scripts/check-streaming-session-boundary.sh`：通过。
- `git diff --check`：通过。

模拟器验证：一次定向 `xcodebuild test` 选择 `UIDesignContractTests` 与 `CapabilityMigrationTests/testHostOverviewRendersAtPhoneWindowTabletAndAccessibilitySizes`，持续停留在 `Resolve Package Graph`（WebRTC 二进制依赖解析）。为保持最小验收范围，已结束本轮进程（退出码 143）。本轮编译、XCTest 和截图处于待验状态，诊断见 [依赖解析日志](dependency-resolution.log)。实机验收重点为主机页冷加载到真实内容的过渡、手机/iPad 排版与动态字号。

源码 SHA-256：`35868e10ae9a17806b77b52aa4f113c8c20e1ec83c2f48fcaa7f0335c9fe052a`。

临时创建清单：`/private/tmp/xbxrc-ios-host-skeleton-20261204-r1`（预定 DerivedData、tests.xcresult 与构建日志均位于该目录）。构建进程已结束，本轮目录已删除并核验；清理文件占用 8192 字节，清理后磁盘可用空间 56.46 GiB。保留本摘要和依赖解析日志；已有共享 Rust/SDK 缓存沿原归属保留。
