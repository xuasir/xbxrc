# macOS 首帧原生视频原型

2026-12-11 · Apple Silicon · xHome 原生呈现已实测，同帧光声对照待验

B 在 SDP 协商前接入视频接收器。第一张可解码的 H.264 IDR 直接交给 VideoToolbox，Metal 显示原画，后续故障在同一条原生路径重取关键帧。WebKit 继续承载标准 WebRTC、浏览器音频、手柄与 Xbox DataChannel。A 使用独立启动的 Browser 基线。[设计与通过条件](../rfcs/2026-12-11-pc-hybrid-present-av-prototype.md)

## 已取得的证据

| 项目 | 结果 |
| --- | --- |
| 当前 Mac，系统 27.2.1 | 用只编码一次的样片取出首个 IDR，经产品的 H.264 打包器和 VT 解码入口，无窗口实测得到 2560×1440、NV12、IOSurface，系统硬解属性为真。 |
| 原生独占与恢复 | 定向回归 8 个文件、59 项通过。新用例驱动真实 ReadableStream，验证启动预测帧丢弃、分开发送的 SPS/PPS、首个 IDR、重取 IDR、换 SSRC、RTP 零值和终止。播放层检查 HTML 视频创建次数为 0，跳过或重复的 Metal 回执产生 0 条新反馈。时钟覆盖迟到的音频、回绕和重锚。 |
| 构建 | 前端 lint、类型检查、夹具类型检查及 Rust 格式化通过。release 包为 arm64，部署下限 26.0，本地 ad-hoc 签名核验通过。应用名为 xbxrc Native WIP，沿用 Native WIP 身份及其应用数据目录。 |
| xHome 实机 | 13:55 的生产日志记录 2560×1440 原画。挂载音频时 Metal 已接管，HTML 视频元素为 0。会话结束时接收 3,716 帧、硬解 3,665 帧、有效 Metal 呈现 1,685 帧。Vue 菜单的鼠标交互也有记录。 |
| 节奏 | 连接后 5.02 秒收到第一条有效呈现回执，之前 207 个 drawable 返回零呈现时间。首帧以后 58 个完整可见窗口中，解码帧率中位数 59.0 FPS，实际呈现帧率中位数 28.2 FPS。最后一个呈现回执记录 1,771 次候选替换。 |
| 输入 | 最后一次输入统计中 DataChannel 为 open，已发出 1,673 条原帧反馈。独立原型使用默认实体手柄模式，稳定版保存为键盘模式，两者的键位绑定相同。在「控制器 → 手柄设置 → 操控」开启「键盘模拟输入」，关闭串流菜单后测试方向键与 J（Xbox A）。14:04 原型已写入键盘模式，相关 3 项定向测试通过，主机实际响应待实机按键确认。 |
| 当前版本待验 | 同源受控回环、光学帧龄与扬声器相位需要独立采集。用户这次 xHome 真流已验证从接收端编码帧到实际 Metal 呈现的完整路径。 |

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
