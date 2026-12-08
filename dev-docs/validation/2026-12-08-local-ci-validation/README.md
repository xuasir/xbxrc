# 当前工作区本地 CI 校验

2026-12-08，`release/test`，HEAD `14f8ad3a323f577fb4df5864b2fcfd1ba088276b`。校验覆盖当前未提交改动；主窗口直接执行，工作流沿现有触发规则。

本地可执行的 Desktop Build 校验全部通过，另完成 Vite 生产构建冒烟。

| 校验 | 结果 |
| --- | --- |
| Browser 来源与依赖边界 | 通过 |
| 锁定依赖安装 | frozen-lockfile 安装通过，锁文件保持 |
| lint / typecheck | 通过 |
| Vitest | 149 文件、1276 项通过 |
| 工具 / 发行合同 | 4 / 9 项通过 |
| 生命周期 | 3 项通过 |
| Rust fmt | 通过 |
| Rust 三包 lib 测试 | xbox-streaming 208、protocol 11、xbxrc 216，共 435 项通过 |
| Vite 生产构建 | 通过 |

本地 Node 24.21.0、Rust 1.93.1 与 CI 主版本一致；pnpm 使用现有 12.4.2，工作流使用 9；Python 使用 3.13.3，工作流使用 3.12。通过 `CI=true` 和 `npm_package_version=0.1.0-beta.54` 验证 beta 条件，版本源文件保留基础版本。Rust 使用工作流原命令及已有 `target/browser` 缓存，离线解析锁定 Rust 依赖，回环 HTTP 模拟测试在获准环境运行。

初始离线依赖安装遇到 readdirp 缓存缺包，导致四个前端工具入口启动失败；随后 frozen-lockfile 安装恢复，前端实际测试执行一轮。[安装诊断](dependency-setup.txt)记录初始错误与恢复结果。Vite 大 chunk 和 xcrun SDK 查询警告的退出码均为 0。

[机器可读验收](validation.json)保存命令、耗时、环境和测试数量；[测试摘要](test-summary.txt)保存必要输出。902 份源码、配置、工作流、脚本及测试文件的初始 SHA-256 均与验收后匹配，业务代码保持原内容。

补充 `git diff --check` 的工作区差异检查通过；`git diff --cached --check` 发现既有证据 `trace-summary.txt:116/119` 的行尾空白，以及 `chromium-resource-evidence.md:426` 的结尾空行。该附加检查保留诊断，Desktop Build 的有效校验仍全部通过。

Windows MSVC 完整构建、macOS/Windows 安装包、签名与更新资产，以及远端 runner 环境接续平台 CI 验收。

本轮临时根 `/private/tmp/xbxrc-local-ci-20261208-r1-w40dzyrt`，包含隔离 TMPDIR、原始日志、校验状态及 Vite dist。所有本轮命令会话已结束后清理；现有 node_modules 和共享 Rust target 缓存保留。[清理记录](cleanup.json)记录释放量和剩余空间。
