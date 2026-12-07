# beta #53 Windows ZIP 压缩后端修复

2026-12-07 15:45:48（北京时间）的 [beta #53](https://github.com/xuasir/xbxrc/actions/runs/47774474967) 来自 `release/test`，提交 `7a12e7d7`。Windows 在 `Validate lifecycle and Rust contracts` 编译 `flate2 1.1.9` 时报 `No compression backend selected`；macOS 的测试、打包和产物上传成功，整次发布因 Windows 失败而跳过。具体步骤保存在 [CI 记录](ci-failure.json)，首个编译错误保存在 [错误摘录](ci-error-excerpt.txt)。

`zip 4.6.1` 的 `deflate-flate2` 仅启用 flate2 依赖。Cargo resolver 2 分离构建依赖与运行时依赖的 feature：Windows 的构建侧 png 提供的 Rust 后端仅作用于构建依赖；macOS 的运行侧 muda/png 和 updater 提供了默认 Rust 后端，补齐了运行时依赖。独立工程使用原 ZIP feature 后复现了相同错误，退出码 101。

修复将 `src-tauri/Cargo.toml` 的 ZIP feature 改为 `deflate-flate2-zlib-rs`，由 ZIP 官方 feature 显式选择纯 Rust 后端。锁文件新增 `zlib-rs 0.6.9`，原依赖版本保留。日志正文继续采用 Deflate 一级压缩；两平台运行时闭包均包含 `xbxrc -> zip -> flate2 -> zlib-rs`，详见 [Windows 依赖树](windows-backend-tree.txt) 与 [macOS 依赖树](macos-backend-tree.txt)。

最小验证完成：Windows MSVC 目标的独立压缩闭包通过 cargo check；一级压缩后读回 4200 字节并逐字节相等；现有诊断导出 6 项测试通过；cargo fmt 与最终差异检查通过。[检查清单](checks.json)、[测试摘要](test-summary.txt) 与 [源码指纹](source-identity.json) 保存验收证据。Windows 完整应用编译、安装包和远端发行继续由同步补丁后的 `release/test` CI 验收；main 开发构建入口沿现有暂停策略。

本轮临时根目录、独立工程、编译缓存、完整下载日志和 API 响应已按清单清理，释放量与剩余空间见 [清理记录](cleanup.json)。保留本目录中的必要失败摘录和验证摘要，以及供后续开发使用的仓库共享 target 缓存。
