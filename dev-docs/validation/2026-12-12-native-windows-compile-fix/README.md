# Native Windows 编译修复验收

## 结果

当前 `native` 分支 Windows x64 默认 `pure-native` 已完成编译、真实 libwebrtc 链接及 D3D11/HLSL 定向验收。

- `pnpm build:native --debug --no-bundle` 成功，最终 Rust 构建 34.86 秒，生成 `target/native/debug/xbxrc.exe`。
- libwebrtc 21 项全部通过，包含真实 H.264 双端回环、四通道握手、实验配置和新增 UTF-8 错误回传测试。
- 原生视频 25 项全部通过，包含真实 NV12 GPU 像素验证、缓存复用/改尺寸/裁剪及新增全部帧生成 compute shader 编译测试。
- 前端 typecheck、lint、生产 build 通过；Rust fmt 和 diff 检查通过。
- 不改变默认特性、依赖锁文件、安装身份、更新源或协议策略。未启动开发服务器或执行安装、签名与发布；macOS 和真实 Xbox 串流仍由后续实机验收覆盖。

## 修复与失败诊断

1. **MSVC 源码编码**：UTF-8 C++ 桥接源码被按本地代码页解析，首先出现 C4819，继而有大量语法连锁错误。Windows 显式 `/utf-8`；新增 C ABI 中文错误消息字节回归。
2. **C++ 运行库不匹配**：固定 `webrtc.lib` 为 `/MT`，原桥接层为 `/MD`，真实链接报 LNK2038 和 C++ 重复符号。仅桥接层对齐静态 C++ CRT，不通过忽略错误绕过。
3. **SDK 缺失 FieldTrials 实现**：符号表仅有 `FieldTrialsRegistry`，链接失败于 `FieldTrials::Create`。Windows 补编固定提交的官方实现；头文件规范化后与 SDK 一致，源码和许可证原样保留，见[来源说明](../../../crates/xbox-native-rtc/ffi/webrtc/README.md)。macOS 不补编该源码。
4. **Windows 旧预算引用**：`DEFAULT_SR_BUDGET_BYTES` 已移除，Windows 后端仍导入。对齐现有 `DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES`，不增加兼容别名或第二套预算。
5. **Winsock 未初始化**：编译后回环双方候选为 0，定向诊断得到 WSAStartup 未调用（10093）。在现有 RTC 初始化入口使用官方 `WinsockInitializer`，保持进程生命周期并回传初始化失败。随后真实回环及全部 21 项通过。
6. **测试源码过期**：D3D11 测试仍访问 `nv12_copy`，导致 7 处 E0609。测试同步到双槽 `nv12_copies`，继续验证当前原帧槽的复用和改尺寸，并检查直采不创建任何拷贝槽。
7. **库测试缺清单**：Tauri 默认只为应用 bin 链接资源，库测试没有 Common Controls v6 清单，加载 `TaskDialogIndirect` 时退出 0xc0000139。只在 Windows 库测试链接 Tauri 已生成的资源，并加入输出目录搜索路径。诊断中曾尝试通用资源链接导致 VERSION 重复、whole-archive 方式不适用于原始资源；均已移除，最终应用与测试均通过。
8. **HLSL 帧生成类型未对齐**：原帧 plane SRV 已为二维，帧生成声明及函数参数仍为数组纹理，D3DCompile 报 X3017。两路 NV12 统一二维类型及采样坐标；新测试编译全部帧生成 compute 入口，原有 24 组合像素验证保持。

## 验证日志

- [libwebrtc 21 项](libwebrtc-tests.txt)
- [原生视频 25 项](native-video-tests.txt)
- [完整 Native 应用构建](native-build.txt)
- [前端类型检查](typecheck.txt)
- [前端生产构建](frontend-build.txt)
- [前端 lint](lint.txt)
- [最终 Rust check](cargo-check.txt)
- [最终核对](final-checks.json)

保留已有 6 条未使用导入/死代码告警，不扩大本轮范围。当前无编译阻塞；不将编译和本机回环冒烟等同于真实 Xbox 串流或发行验收。

## 临时清理

本轮临时文件统一在会话 scratch 的 `compile-fix` 目录，含编译日志、上游只读克隆、源码下载、DLL 导入和清单诊断。最终摘要及必要日志归档后删除整个任务临时目录；保留 `target/native`、libwebrtc SDK 缓存和最终应用。释放量与清理结果记录于 `final-checks.json`。
