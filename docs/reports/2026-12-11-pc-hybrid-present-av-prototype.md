# macOS 首帧原生视频原型

2026-12-11 · Apple Silicon · 实机串流与声画验收待做

B 在 SDP 协商前接入视频接收器。第一张可解码的 H.264 IDR 直接交给 VideoToolbox，Metal 显示原画，后续故障在同一条原生路径重取关键帧。WebKit 继续承载标准 WebRTC、浏览器音频、手柄与 Xbox DataChannel。A 使用独立启动的 Browser 基线。[设计与通过条件](../rfcs/2026-12-11-pc-hybrid-present-av-prototype.md)

## 已取得的证据

| 项目 | 结果 |
| --- | --- |
| 当前 Mac，系统 27.2.1 | 用只编码一次的样片取出首个 IDR，经产品的 H.264 打包器和 VT 解码入口，无窗口实测得到 2560×1440、NV12、IOSurface，系统硬解属性为真。 |
| 原生独占与恢复 | 定向回归 8 个文件、59 项通过。新用例驱动真实 ReadableStream，验证启动预测帧丢弃、分开发送的 SPS/PPS、首个 IDR、重取 IDR、换 SSRC、RTP 零值和终止。播放层检查 HTML 视频创建次数为 0，跳过或重复的 Metal 回执产生 0 条新反馈。时钟覆盖迟到的音频、回绕和重锚。 |
| 构建 | 前端 lint、类型检查、夹具类型检查及 Rust 格式化通过。release 包为 arm64，部署下限 26.0，本地 ad-hoc 签名核验通过。应用名为 xbxrc Native WIP，沿用 Native WIP 身份及其应用数据目录。 |
| 当前版本待验 | 完整 WKWebView 从绑定 receiver 到第一张 Metal 画面、后续持续供帧、同 Peer 的真实音轨和 Xbox 通道需要整窗回环及 xHome 实测。自动审批服务在启动最终回环前返回 review failure，命令未执行。绝对声画误差及相对 Browser 的同帧收益待光声采集。 |

已替换的暖机版本在 640×360 本地回环曾有 61 张 Metal 帧与 61 个反馈键对应。该版本的 1440p60 B 遇到压缩队列过载，计量段有效帧为 0。两次 A 的 rVFC 覆盖也不同。这些记录用于追踪故障原因，当前直连版本的实测栏单独保留。[机器可读证据](../../dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/mac-first-idr.json)

## 本机操作

双击本地构建的 `xbxrc Native WIP.app`，进入 xHome。用约一分钟观察启动、游玩中打开和关闭菜单、手柄输入和声音，再退出串流。在诊断面板确认 `VideoToolbox / Metal`。开发运行从本实验工作树执行以下命令，`pnpm dev:mac-baseline` 可单独启动 A。

```sh
pnpm install --frozen-lockfile
pnpm dev:mac-hybrid
```

先运行本地合成回环可独立核对首帧、音轨推进、原生重取 IDR、浏览器解码总数和反馈配对。夹具使用本机 Peer 和单独的测试窗口。

```sh
fixture=dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/fixture
trial_dir=$(mktemp -d)
node "$fixture/run.mjs" "$trial_dir/loopback.json"
```

受控 A1/B/A2 需要 FFmpeg、GStreamer 的 WebRTC/H.264/Opus 插件及 PyGObject。将参考窗口置于参考屏，固定屏幕刷新率和音频输出，使用同步录音的相机或共时钟光电/麦克风装置。只生成一次素材供三段使用。默认用 Homebrew 的 Python 启动 GStreamer，可通过 `GST_PYTHON` 指向已安装 PyGObject 的解释器。

```sh
python3 "$fixture/prepare.py" "$trial_dir/source.mkv"
node "$fixture/run.mjs" "$trial_dir/comparison.json" "$trial_dir/source.mkv" --reference
```

软件数据保留 A 的 rVFC 预计显示时刻、B 的 Metal 系统呈现时刻、实际供给、网络状态和各段源码帧号。相同帧的物理晚到 P95 以及屏幕闪光减扬声器脉冲的误差按 RFC 计算。音轨前进、相对时钟和发送成功分别用于定位音频停滞、节奏漂移和反馈堵塞。超分、插帧、原生截图均在后续实验范围。[回环与对照夹具](../../dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/fixture/)
