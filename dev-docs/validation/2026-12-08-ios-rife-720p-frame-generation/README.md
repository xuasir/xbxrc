# iOS 720p RIFE 生帧与 1080p MetalFX 工程验证

工程交付路径：手动 1280×720 原帧 → GPU RGB 适配 → RifeMetal `.balanced` 相位 0.5 → 720p 合成 → MetalFX 空间超分 1920×1080 → 既有 CAMetalLayer 呈现。720p 原帧也共用 1080p 增强输出。

- [最小验证](smoke.txt)：生产逻辑探针实际执行，尺寸、期限、统计与增强纹理尺寸通过。
- [应用构建](device-build-summary.txt)：Xcode iPhoneOS 27.2、Debug、generic iOS、无签名完整编译通过。
- [测试目标构建](device-tests-build-summary.txt)：XBXRCTests / XBXRCUITests 编译通过。
- [依赖解析](resolve-summary.txt)：RifeMetal 0.1.8、WebRTC local、swift-argument-parser 1.8.2。
- [资源清单](resources.json)：固定 commit、模型、iOS shader 目标及许可打包 SHA-256。
- [源指纹](source-sha256.txt)、[可复现探针](policy-probe.swift)、[清理记录](cleanup.txt)。

探针复现：`xcrun swiftc -swift-version 6 -module-cache-path <临时缓存> policy-probe.swift -o <临时可执行文件>`，随后执行该文件。

XCTest 本轮具备设备目标编译资格；host 探针具备实际执行资格。真机请手动选择 720p，先观察稳定约 30 FPS 原帧，打开帧生成后查看 RIFE 准备阶段、合成呈现计数、1920×1080 增强处理尺寸、处理/提交/实际呈现长尾，再对照输入响应、音画同步、暗部渐变和持续温升。当前 14 ms 提交期限、原帧反馈/恢复事实与回退合同保持。均匀 60 FPS 和 iPhone 处理预算由真机记录确认，后续降频由本轮线路验收承接。

临时清单仅 `/private/tmp/xbxrc-ios-rife720-4q6t2unf`。其中包含上游 tarball/源码、SourcePackages、DerivedData、构建日志、逻辑探针及缓存。保留精简验证与指纹，构建包和重复上游资源随临时目录清理。

## 首轮 iPad 实测

[iPad Cloud 分析](ipad-cloud-1796723776869.md) · [精简统计](ipad-cloud-1796723776869-summary.json) · [分析清理记录](ipad-cloud-1796723776869-cleanup.txt)。用户提供一份 889 行 dev 日志，门禁 PASS；iPad8,6 的实际 720p / 420f、RIFE balanced 准备 ready、原帧 1920×1080 增强处理已确认。581 次合成尝试全部提交前丢弃，实际合成呈现 0；末窗 RIFE 处理 P95/P99 49.26 / 64.03 ms，超出当前 14 ms 提交期限。下一阶段优先 fast 与缓存重建/纯推理计时，线路通过后承接降频。
