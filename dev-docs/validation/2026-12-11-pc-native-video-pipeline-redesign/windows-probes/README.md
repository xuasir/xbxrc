# Windows 零 FFmpeg 混合底座三项前置门禁探针

执行 Phase 2 Windows 实机验收前，先按顺序运行以下三项 10 分钟最小探针，确认目标机（例如 Windows x64 / Z2 Extreme）与驱动满足低延迟与透明合成合同：

## Probe 1 · WebView2 截流与哑 IDR 零自发 PLI 门禁
- 文件：`probe1-webview2-keepalive.mjs`
- 目标：在真实 WebView2（Chromium）中验证 `RTCRtpScriptTransform` 消费 H.264 编码帧并向 `writable` 回写 48B 16×16 哑 IDR 后，稳态 30 秒内 `pliDelta === 0`、音频包持续推进且浏览器自身视频解码增量为 `0`。
- 通过条件：`pliDelta === 0`，编码帧持续吐出，音频未停滞。

## Probe 2 · Media Foundation H.264 MFT 低延迟吐帧与动态分辨率门禁
- 对应生产代码：`src-tauri/src/mods/native_video/windows/decoder_mf.rs`
- 独立探针源码：`probe2-mf-mft-low-latency.rs`
- 目标：验证 `CLSID_MSH264DecoderMFT` + `IMFDXGIDeviceManager` + `CODECAPI_AVLowLatencyMode = TRUE` 对无 B 帧 1440p60 流满足 **1 帧进、1 帧立刻出**（无 2–4 帧内部攒帧），且 1440p ↔ 720p 切换经 `MF_E_TRANSFORM_STREAM_CHANGE` 自动重协商 NV12 零拷贝纹理（无 CPU 回读）。
- 通过条件：首 IDR 立即出帧（延迟 < 8 ms）、稳态 1:1 吐帧、分辨率切换 0 报错且输出实现 `IMFDXGIBuffer`。

## Probe 3 · DirectComposition + 透明 WebView2 缩放 / 全屏 / 高 DPI 门禁
- 对应生产代码：`src-tauri/src/mods/native_video/windows/surface_host.rs`
- 验收清单：
  1. 启动 `pnpm dev:native-hybrid` 进入 1440p60 xHome 会话，确认底层视频可见且顶层透明 Vue 菜单可点击、焦点与键盘事件正常；
  2. 分别在 100% / 125% / 150% DPI 缩放下拖动窗口尺寸与切换全屏/窗口化，确认 `ResizeBuffers` 无黑边、无撕裂、无卡死；
  3. 实时调节画幅（Contain/Zoom/Stretch）、亮度/对比度/饱和度、去色带、USM/CAS 锐化，确认单 Pass 即时生效且截图入本地相册正常；
  4. 记录 PresentMon/ETW 合成模式与 submit→present P50/P95/P99，留档至本目录。
