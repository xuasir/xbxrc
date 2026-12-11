# Windows NV12 SRV 首帧修复与回归

## 交付结论

- 本轮为局部 bugfix：修复 Windows MFT 输出 NV12 纹理与 D3D11 采样契约不兼容，并修复被前序 SRV 错误掩盖的全屏四边形绕序问题。
- 硬件 D3D11 GPU 回归 **7/7 通过**，扩大到原生视频模块 **14/14 通过**；Windows `cargo check/build --features mac-hybrid`、Rust 格式与 diff 检查通过。
- **工程验证完成，用户已确认新跑后正常看到游戏画面。** 本窗口未启动dev或操作实际串流；归档期间只读核验用户从外部启动的新运行。GPU测试读回与软件回执不等于物理上屏时延验收，稳态表现见后续性能报告。
- 网络、认证、凭据、公共媒体协议、macOS后端与前端代码均未改动；保留原始runtime日志及前轮诊断文档。

## 背景与修复范围

前轮 [诊断记录](../2026-12-11-windows-hybrid-srv-failure/README.md) 中三局均在 MFT 已输出 GPU 纹理后遇到 `CreateShaderResourceView1(plane=0)` 的 `0x80070057`，尚未成功提交或呈现。旧日志没有实际纹理 BindFlags 等完整描述，不能反推其具体资源布局或驱动根因。

Microsoft [D3D11_BIND_FLAG 文档](https://learn.microsoft.com/en-us/windows/win32/api/d3d11/ne-d3d11-d3d11_bind_flag) 明确：带 `D3D11_BIND_DECODER` 的纹理数组不能用于创建 shader-resource view。本轮真实硬件构造的 decoder-only NV12 数组在旧实现上复现相同 HRESULT；这是资源契约的独立复现，不冒充旧局实际纹理描述。

### 代码修复

1. [采样适配](../../../src-tauri/src/mods/native_video/windows/d3d11_engine.rs:171) 获取并校验 NV12 描述：格式、单 mip、单采样、有效子资源、正数偶数可见尺寸与边界。
2. 完整、可 shader 采样且无 decoder binding 的单张纹理保持直接采样；其他合法输入按 `frame.subresource_index` 使用 `CopySubresourceRegion`，复制到单张 `D3D11_USAGE_DEFAULT` / `D3D11_BIND_SHADER_RESOURCE` NV12 纹理。
3. `D3D11_BOX` 按可见尺寸裁掉对齐 padding；同尺寸复用一张适配纹理及 Y/UV 两个视图，尺寸变化时重建。同一 immediate context 保持 Copy→Draw 顺序，绘制后继续解绑 SRV。
4. Y/UV 使用 [二维平面视图](../../../src-tauri/src/mods/native_video/windows/d3d11_engine.rs:529)（R8/R8G8、`TEXTURE2D`），[HLSL](../../../src-tauri/src/mods/native_video/windows/shaders/streaming.hlsl:36) 同步使用 `Texture2D` 与二维 UV。
5. 修正 [全屏顶点与 UV 绕序](../../../src-tauri/src/mods/native_video/windows/shaders/streaming.hlsl:60)，使其适配 D3D11 默认背面剔除，保持原画方向。没有在生产或最终测试中关闭剔除来绕过缺陷。
6. [安全错误描述](../../../src-tauri/src/mods/native_video/windows/d3d11_engine.rs:492) 附格式、纹理/可见尺寸、mip、数组、绑定位、采样数与子资源数字；不记录纹理句柄、账号、token 或 URL。

正常播放路径没有增加 CPU 像素读回；不兼容输入增加的是 GPU 内部复制。既有显式截图路径保持 Staging 读回，回归测试使用该路径做像素断言。没有声称 GPU 复制零成本或已经完成稳态性能验收。

## RED → GREEN 验证

完整命令输出、失败诊断和构建环境保存在 [validation.txt](validation.txt)。

| 阶段 | 实测结果 | 解释 |
| --- | --- | --- |
| 旧实现基线 | 0/3，通过 0 项 | decoder-only 数组非零切片触发 `0x80070057`；单张 shader-readable NV12 返回黑像素 `[0,0,0,255]`；非法切片没有安全前置校验。 |
| 首次采样适配 | 2/7，通过 2 项 | 资源校验通过，原 SRV 参数错误消除，但五项像素测试仍全黑，不能据此交付。 |
| 剔除状态临时对照 | 1/1，通过 | 仅在单张纹理测试中临时设 `CULL_NONE`，白像素恢复，定位到顶点绕序；诊断代码随后移除。 |
| 最终 GPU 回归 | 7/7，通过 | 最终代码、不覆盖默认剔除状态；正确切片、缓存复用/尺寸变化/无旧像素、padding 裁剪、安全诊断、24 种 shader 配置及四象限方向断言通过。 |
| 原生视频模块 | 14/14，通过 | 包含新增 7 项与现有公共核心 7 项；不是 21 项独立用例。 |
| Windows 检查与 debug 构建 | 退出码均 0 | 本机 MSVC 构建出 `target/browser/debug/xbxrc.exe`；没有制作安装包或执行发布。 |
| 格式/空白检查 | 通过 | 执行 `cargo fmt --all`、`cargo fmt --all -- --check` 与 `git diff --check`。 |

新增 [GPU 回归文件](../../../src-tauri/src/mods/native_video/windows/d3d11_engine.test.rs:1) 使用 `D3d11Engine::new()` 创建真实硬件设备，不使用 WARP，不把硬件失败改为 skip。黑/白 NV12 luma 为 16/235，UV 为 128；白像素 RGB≥253、alpha=255，黑像素 RGB≤2。四象限验证左上白色、其余黑色，防止水平/垂直翻转。

### 最终验证命令

```powershell
cargo fmt --all
cargo fmt --all -- --check
git diff --check
cargo test -p xbxrc --lib --features mac-hybrid native_video::windows::d3d11_engine::tests -- --test-threads=1 --nocapture
cargo test -p xbxrc --lib --features mac-hybrid native_video -- --test-threads=1 --nocapture
cargo check -p xbxrc --features mac-hybrid
cargo build -p xbxrc --features mac-hybrid
```

测试编译报告 3 个不相关 warning（shell 的 unused import 与 lib 的 unused window/event）；check/build 另有 data 模块的 3 个 dead-code warning，共 6 个。本轮不做无关清理。未修改 Vue/TypeScript，未运行前端 lint/build。

## 验证身份

- 工作区：`D:\Code\xbxrc`，分支 `codex/macos-hybrid-present`。
- HEAD：`08abc62a07b4653505af876bb7553af39a9920c5`；修复未提交，构建 dirty=true。
- 主机工具链：`rustc 1.93.1`，`x86_64-pc-windows-msvc`。
- 系统枚举：Intel Arc Graphics，驱动 `32.0.101.8132`；另有 OrayIddDriver Device。测试使用硬件设备，但未单独查询 D3D11 实际 adapter，不能把枚举结果视作 adapter 绑定证据。
- 本地 `mac-hybrid` feature 包含 `native-hybrid`；Windows 实际使用 MFT/D3D11，脚本与 target 目录名不代表 Metal/Browser 后端。
- 构建身份：Native WIP，`com.xuasir.xbxrc.native-wip`，profile=debug。
- 构建源码指纹：`72198280d773e13fa01585b29319425cfe3c9e3ae335929ca9f2145c04417489`。本窗口独立构建timestamp=`1797006304572`；用户随后启动dev重新构建，timestamp=`1797006739877`，两者源码指纹相同。
- 独立 `cargo build` 产物于00:25:30核验：41,041,920字节、SHA-256=`bde916522dcbe8b42f680963ca82b4248d28153ff56e1133d1f4c7f69cab2dc4`。它随后被用户dev重建覆盖；当前exe于00:32:47写入，SHA-256=`2c90583155f2e3995213d2e91eb2bd50f1214ce6f4be99dfcadcde5418d559ca`，大小相同。
- 三份最终源码的SHA-256及归档时观察的用户dev构建身份见 [validation.txt](validation.txt)，不与前次独立构建哈希混用。

## 用户新跑验收

归档期间用户从外部启动了 `pnpm dev:mac-hybrid`，新日志为 `runtime-logs/runtime-trace-1797006770041-1.jsonl`，seq2源码指纹匹配本修复。seq196出现2560×1440原生首帧；结束seq2029接收4443、提交/呈现4442，recoveries=0，未再出现SRV错误。用户明确确认正常看到游戏画面，首帧故障修复验收完成。

约75秒实际播放仍有574ms与109ms原生回执间隔，不将工程测试/画面恢复宣称为完美稳定60FPS或物理上屏通过。[新运行性能报告](../2026-12-12-windows-hybrid-performance/README.md)区分六维健康、供帧空窗、排队尾巴与软件回执边界。

网络/认证逻辑保持；前序登录超时仍是独立诊断。本修复无已知工程阻塞，后续稳态长测、实际上屏与AV时延另行验收。

## 收尾

本轮临时目录：`$env:PI_SCRATCH_DIR\windows-nv12-fix-20261212`，包含文档下载及各轮编译/测试日志。完整验证输出归档后仅清理该目录；保留共享 `target/browser` 构建缓存、最终 exe、原始 runtime 日志、前轮证据及其他会话产物。

最终收尾：修复与后续性能分析合计清理21份临时文件/8,257,191字节（7.87MiB），两个隔离目录及两份自动保存的长输出均已消失。相关测试/编译/分析进程已结束，原始日志与最终exe仍存在；用户Git暂存区不动。性能指标的哈希、原生计数、帧率复算、文档链接及工作区diff检查通过；Git仅提示归档文本CRLF将按仓库设置转为LF。
