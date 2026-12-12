# 原生桌面开发与发行

主目录使用 `native` 分支，PC 固定装配 Rust libwebrtc、Metal/D3D11 原生视频与 ohmygamepad 原生输入。Vue UI、几何导航、认证、Xbox API、会话和信令沿用既有模块；iOS 与共享领域合同保持各自职责。

| 项目 | 当前约定 |
| --- | --- |
| 开发与构建 | `pnpm dev:native` / `pnpm build:native` |
| 默认 Cargo 特性 | `pure-native`（native-video、native-gamepad、native-rtc-libwebrtc） |
| 构建目录 | `target/native`；libwebrtc SDK 为 `target/webrtc-prebuilt` |
| 平台 | macOS arm64 / Windows x64；macOS 最低 26.0 |
| 应用名称与包身份 | 沿用 `xbxrc Native WIP` / `com.xuasir.xbxrc.native-wip` |
| 发行入口 | `release/native-wip`，源码必须属于 `origin/native` |
| 更新通道 | 既有 `native-wip` rolling release 与 latest.json |

仓库保持基础版本 `X.Y.Z`，发行流水线追加 `-native-wip.<run>`。SDK 准备脚本复用固定 release manifest 与 SHA-256 校验；指定 `XBX_LIBWEBRTC_DIR` 时校验库文件、头文件与 ABI 配置。

平台 manifest 绑定 edition、identifier、版本、架构、features、源码提交及文件 SHA-256。发布阶段核验两平台身份和版本，再生成通道内 latest.json；应用更新器核验身份、版本、下载地址并执行签名校验。默认开发 push、PR 与 workflow_dispatch 入口保持暂停。

最小本地检查使用 `pnpm typecheck`、`pnpm build`、受影响的定向测试、`cargo check -p xbxrc --bin xbxrc --locked` 与 `pnpm release:verify-pipeline`。真实发行包含签名与安装产物验证；登录、串流、手柄、退出回收和更新由用户实机验收。

历史 main/rust 双线、Browser 运行时及 hybrid 命令可从 Git 历史读取。当前迁移依据见 [RFC](../docs/rfcs/2026-12-12-native-only-development.md)。
