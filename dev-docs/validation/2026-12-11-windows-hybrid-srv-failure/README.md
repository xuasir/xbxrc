# Windows dev 原生视频 SRV 创建失败

## 范围与结论

- 调查正在运行的 `pnpm dev:mac-hybrid`；进程 28260，程序路径 `target/browser/debug/xbxrc.exe`。脚本名与产物目录名不代表实际使用 macOS 或 Browser 渲染后端。
- 最新运行日志：`runtime-logs/runtime-trace-1797002793402-1.jsonl`。本轮完整行快照覆盖 seq 1–1224，时间为 2026-12-11 23:26:33.403–23:33:55.121（UTC+08:00）。再次扫描原件到 seq 1380 / 23:36:35.236，新增 156 行全部为手柄采样，无新串流尝试或渲染结果。
- 构建：Native WIP / debug，提交 `8239a45e`，源码指纹 `bcc2d3144eba927251f4dba7d18ee5e7c42576a39db197485720840777446310`。dirty 标记来自诊断文档；本轮调查没有改动业务源码、配置、凭据或运行进程。
- 三次 Home 串流均复现 `CreateShaderResourceView1(plane=0) failed: 参数错误。 (0x80070057)`，之后重试一次仍失败并终止。直接阻断点是 Windows D3D11 NV12 纹理的平面采样视图创建，早于 Draw/Present，而不是网络断连或稳态绘制掉帧。
- MFT 已能输出 GPU 纹理；不能把前端 `decoded=0` 解释为硬解码器从未吐帧。实际纹理描述未被记录，因此尚不能断定是 BindFlags、格式、数组切片还是具体驱动兼容约束。

## 三次失败的最小时间线

| 尝试 | 首次 SRV 错误 | 首错 seq | 原生终止 seq | executionFailed seq | 原生接收 / 跳过 | 成功原生调用 / 提交 / 呈现 |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 23:30:26.283 | 595 | 614 | 619 | 31 / 27 | 0 / 0 / 0 |
| 2 | 23:30:50.722 | 791 | 796 | 801 | 6 / 2 | 0 / 0 / 0 |
| 3 | 23:32:01.605 | 1030 | 1048 | 1053 | 27 / 23 | 0 / 0 / 0 |

三次首次 SRV 错误分别出现在 WebRTC connected 后 885ms、374ms、441ms；原生快照均记录 `recoveries=1`，最终 `mode=failed`。

第一局具体链路：seq 578 connected → seq 595 首次 SRV 参数错误并等待 IDR → seq 614 同错终止 → seq 619 executionFailed → seq 628 收口摘要。第三局重复同一链路，未出现真实上屏回执。

## 六维证据

| 维度 | 事实与边界 |
| --- | --- |
| 网络健康 | 三局错误附近的 WebRTC 采样均 connected，RTT 约 2ms，视频 packetsLost=0；最后样本 packetsReceived 分别 1307 / 656 / 1340，bytesReceived 为 1422046 / 712240 / 1407920。可证明首错附近在接收，不能替代长测网络验收。 |
| 恢复链健康 | 每局首次本地错误后回到 waiting-idr，重试一次后再次失败。PLI 总量为 5 / 2 / 4，NACK 与 FIR 均 0；这些是浏览器反馈计数，不证明真实原帧恢复。未观测 cleanAnchorCommitted / DisplayStable；原生 ReferenceChain、关键帧建链成功率、NACK有效率及综合恢复评分为证据不足，不把脚本零值当成测得的失败率。 |
| media supply | Worker 确实收到原始编码帧，原生终止时 received 为 31 / 6 / 27。Rust 控制流只有 MFT 返回 GPU 纹理才调用 NV12 渲染函数；SRV 错误证明已到这一步。前端成功调用计数和实际提交/呈现仍为 0。 |
| steady supply | 三局均在首帧阶段结束，没有稳定显示窗口。不能给出有效稳态 FPS 或源帧率结论。 |
| submit/present 长尾 | submittedCount=0、presented=0，未产生原生时延样本；阻断在提交前，不是已有帧的 submit→present 长尾。 |
| 帧供给 delta | 同一原生终止快照中接收31/6/27、跳过27/2/23、提交0、呈现0。跳过同时含等IDR与队列清理，剩余差值不能当成丢包。浏览器 framesDecoded=25/6/23 属于哑帧，不与真实原帧成功解码计数混算。 |

## 代码定位与计数语义

- [MFT 纹理输出](../../../src-tauri/src/mods/native_video/windows/decoder_mf.rs:218) 从 `IMFDXGIBuffer` 获取纹理与 subresource index，虽然读取 GetDesc，但未将 Format、BindFlags、MipLevels、ArraySize 等信息写入失败诊断。
- [Windows decode→render 链路](../../../src-tauri/src/mods/native_video/windows/mod.rs:102) 在 MFT 返回帧后递增 Rust 解码数，然后调用 `render_nv12_to_rtv`；渲染失败通过 `?` 返回，未执行提交计数和 Present，也未发送回执。
- [NV12 渲染入口](../../../src-tauri/src/mods/native_video/windows/d3d11_engine.rs:239) 直接对 MFT 输出纹理创建 Y/UV 两个 SRV；plane=0 失败时尚未 Draw。
- [平面 SRV 描述](../../../src-tauri/src/mods/native_video/windows/d3d11_engine.rs:393) 固定使用 `TEXTURE2DARRAY`、R8/R8G8 平面格式，并把 subresource index 直接作为 FirstArraySlice。没有先确认输出纹理可被 shader 采样，也没有对不兼容的解码纹理做可采样资源适配。
- 高置信度结论是 **MFT 输出 GPU 纹理与当前 SRV 创建契约不兼容**。缺 shader-resource 绑定能力、切片/格式约束均为待确认原因，不能仅凭 HRESULT 指定其中之一。
- [前端调用计数](../../../src/player/infra/render/native-hybrid/session.ts:275) 仅在完整 `native_video_frame` 请求成功返回时 `decoded++`；本次渲染错误会使它保持 0，并在第二次错误终止。所以这个字段不是 MFT 裸解码输出计数。
- [Worker 保活](../../../src/player/infra/render/native-hybrid/worker.ts:151) 将写回浏览器的编码帧替换成 16×16 黑色 IDR。三局浏览器 stats 的16×16、framesDecoded和keyFramesDecoded不能证明真实游戏帧已解码/上屏。
- [兼容标签](../../../src/player/app/media/PlaybackService.ts:64) 仍使用 `macHybridVideo` 事件名，[渲染观测](../../../src/player/app/media/PlaybackService.ts:390) 仍硬编码 kind=metal；这是跨平台原型的诊断标签，不能据此把 Windows D3D11 故障归因到 Metal。浏览器初始 `webgl2_sr` 策略事件也不代表原生失败后成功兜底。
- 查询到 Intel Arc 和 Oray 虚拟显示设备；日志未记录 D3D11 实际选中的 adapter，不能直接归因于任一设备或驱动。

## 检查与证据

- `summarize_runtime_trace.py --exclude-categories log` 正常解析1224行，schema v3 / dev，native_video维度12行；未观测 traceBudgetNotice。
- `trace_browser_webrtc_behavior_report.py` 退出2，gate=FAIL，原因为 `missing browser firstPresented timeline event`。它的 firstDecoded/firstKeyframeDecoded 里程碑取自浏览器哑帧，只作为浏览器行为报告使用。
- 独立审计验证序列连续、三次相同HRESULT、失败先于原生提交/呈现、三局网络/计数锚点；[结构化证据](audit.json)记录最小数据。
- 最新尾部检查没有新增串流/原生事件。本轮没有构建或执行项目单元测试，也没有进行屏幕像素/物理上屏验收。

## 下一步与收尾

1. 优先在同一 Windows D3D11 后端核对输出纹理 Format、BindFlags、MipLevels、ArraySize、SampleDesc 和 subresource，验证平面 SRV 的创建条件。
2. 对无法直接采样的 MFT 输出，按格式与切片适配到可采样 NV12 GPU 纹理，再创建合法视图；沿用现有解码/渲染后端，不改网络、认证或另建管线。
3. 修复后先验证真实尺寸首帧、提交/呈现均大于0，再测稳态供给与时延；本轮只诊断，没有宣称修复。

临时产物隔离在本会话 scratch 的 `dev-render-1797002793402`（快照、汇总、行为报告、审计与尾部元数据），以及本轮一次自动保存的长工具输出。归档后清理这些本轮产物；正在使用的原始 runtime 日志、dev 进程和上一轮诊断证据保留。

收尾核验：已删除6份隔离分析文件及本轮自动保存的长输出，共1,703,259字节（1.62MiB），目标路径均已消失。进程28260仍运行且Responding=true；业务源码diff为空，git diff --check通过。上一轮登录诊断与原始运行日志保留。
