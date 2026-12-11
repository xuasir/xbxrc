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

## 1440p60 呈现节奏

旧版等上一帧的系统呈现回执才提交下一帧。xHome 从首张到最后一张有效回执（seq 331 至 573），已解码帧增加 3,415，提交和确认呈现均增加 1,684，最新候选替换增加 1,731。58 个完整可见窗口的目标均为 60 FPS，接收、硬解和呈现的帧率中位数分别为 59.52、59.03 和 28.16 FPS。四个保留的原帧回执中，提交至呈现为 22.88 至 32.49 ms，60 FPS 的供帧间隔是 16.67 ms。

同期网络 RTT 中位数为 13 ms，抖动为 6 ms，采样窗口丢包率中位数为 0.03%。启动时的 207 次零时间回执集中在首张有效回执之前，页面恢复可见后约 60 ms 确认首帧。全程有两次启动呈现等待超时、两次压缩队列过载后重取关键帧。前台稳态的帧差可以在解码后的候选替换处对平。

本地对照向同一套呈现代码提供预先准备的 2560×1440 NV12 IOSurface，每秒 60 张。下表各段使用三个 drawable，预热 48 帧，计量 150 帧。音频目标对照设定 50 ms 超前量，产品在提交处把额外等待限制在一个源帧周期。

| 在途上限与显示目标 | 确认呈现 | 呈现 FPS | 提交至呈现 P95 | 解码后供帧至呈现 P95 |
| --- | ---: | ---: | ---: | ---: |
| 1 帧，保留目标 | 87/150 | 34.81 | 32.82 ms | 44.84 ms |
| 2 帧，保留目标 | 150/150 | 59.97 | 32.06 ms | 32.41 ms |
| 2 帧，立即提交呈现请求 | 150/150 | 59.98 | 22.41 ms | 23.06 ms |

两帧在途且保留目标时，构建 Metal 命令的墙钟 P95 为 0.53 ms，GPU 执行 P95 为 3.15 ms。解码后的像素由 VideoToolbox 以 NV12 IOSurface 交付，Core Image 持有引用，Metal 在 GPU 上缩放、合成并写入 drawable。CPU 仍整理 H.264 压缩字节、驱动 Tauri 二进制请求、提交命令及回执。该对照只覆盖解码之后的显示阶段。[六组对照与真流时序](../../dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/mac-present-pacing.json)

修正版采用三个 drawable、两帧在途和一个最新候选，继续使用原有音频目标。GPU 用完输入就释放图像引用，回执按提交顺序交付。顺序冒烟覆盖后一帧先完成、零呈现和 GPU 错误，四条回执按预期返回，名额全部归还。arm64 包已通过签名核对。

使用修正版呈现代码进行整窗冒烟，锁屏时 150 个 drawable 均返回零呈现时间。解锁后窗口在计量开始和结束时均可见，2560×1440 实际确认 150/150 帧，60.01 FPS，提交至呈现 P95 为 32.60 ms。零时间回执、GPU 错误和回执顺序错误均为 0。修正版的 xHome 帧率与实际声画偏差待实机采集。

## Metal System Trace 的逐帧对齐

14:58 在 M2 Pro 内置屏上，以 Instruments 27.2 的 Metal System Trace、Core Animation Server 和 Points of Interest 录制一次可见窗口。采用 `f43d4ae4` 的呈现器，夹具额外标记帧号、GPU 命令、drawable 和 IOSurface。输入为 1440p60 的共享 NV12，保留透明 WKWebView、三个 drawable 和两帧在途，逐帧请求立即呈现。预热 48 帧后的 150 帧全部收到有效回执，呈现 60.00 FPS。应用 GPU 完成至 Metal 呈现的 P50 为 18.94 ms，P95 为 25.06 ms。上次同类试次的 P95 为 21.06 ms。

在 146 帧上，应用命令写入的 IOSurface、系统显示记录中的应用帧号、WindowServer 合成命令的输入和输出、输出面的 swap ID 和内屏 VSYNC 能逐项对应。146 帧的 `direct-to-display` 均为 No，Metal 呈现时刻和对应系统换帧时刻相差最多 0.00057 ms。第 82、83 帧在回执时刻缺少显示面交换记录，第 84、85 帧的同刻显示记录标注了较早的原帧。分段统计采用已配对的 146 帧。

| GPU 完成后的阶段 | 146 帧 P50 | 146 帧 P95 | 第 179 帧 |
| --- | ---: | ---: | ---: |
| 应用 GPU 完成至 WindowServer 合成命令开始在 GPU 执行 | 5.25 ms | 12.24 ms | 11.32 ms |
| WindowServer 合成命令首个至末个 GPU 执行区间的跨度 | 1.18 ms | 2.44 ms | 0.84 ms |
| 合成 GPU 完成至显示面实际换帧 | 12.46 ms | 14.06 ms | 12.90 ms |
| 应用 GPU 完成至实际换帧 | 18.94 ms | 25.06 ms | 25.06 ms |

第 179 帧恰好位于整组回执和已配对样本的总 P95，末列按同一帧连续分段。以应用 GPU 完成为零点，该 swap 的 generation 在 +9.57 ms，显示队列入队在 +11.28 ms，合成 GPU 执行从 +11.32 到 +12.15 ms。显示队列记录的目标时刻为 +24.04 ms，实际换帧在 +25.06 ms。+16.72 ms 时已经发生过一次刷新。显示队列等待与合成 GPU 执行有重叠。Core Animation Server 的 CPU 记录使用未指定的 swap ID，第一段保留了调度和 CPU 准备的合计耗时。

![第 179 帧从应用 GPU 完成到显示换帧的时间线](../../dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/metal-system-trace-timeline.png)

原始录制保存在主检出目录的 `target/macos-hybrid-prototype/2026-12-11/metal-system-trace/1440p60-immediate.trace`。[测量口径与统计](../../dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/metal-system-trace.json) · [150 帧关联记录](../../dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/metal-system-trace-frames.jsonl)

## 融合窗口与纯 Metal 窗口对照

在同一块 M2 Pro 内置屏上录制了两份 Metal System Trace。每次录制按 A1/B1/A2/B2/A3 交替，窗口位置和尺寸恒定。夹具按同一时钟每秒提供 60 张 2560×1440 的共享 NV12 原帧，使用三个 drawable、两帧在途，立即请求呈现。A 段由 Metal 视频与含静态 148×42 pt 控件的透明 WKWebView 组成。第一份录制的 B 段隐藏该 Web 视图。第二份录制的 B 段将整个 Web 视图层级移出窗口，直接用同一个 Metal 视图作为窗口内容，读回确认 Web 视图已离开窗口且 drawable 尺寸相同。每段预热 30 帧，计量 120 帧，第二份录制在计量后再供给 4 帧才切换布局。

| 同一次录制内的窗口内容 | 原帧确认 | 同帧完整配对 | GPU 完成至呈现 P95 | 原帧可用至呈现 P95 |
| --- | ---: | ---: | ---: | ---: |
| 显隐对照，显示静态 Web 控件（3 段） | 360/360 | 356 | 24.26–24.44 ms | 29.45–30.01 ms |
| 显隐对照，隐藏 Web 视图（2 段） | 240/240 | 237 | 24.23–24.28 ms | 30.23–30.25 ms |
| 窗口结构对照，融合布局（3 段） | 360/360 | 359 | 23.37–29.26 ms | 25.21–30.99 ms |
| 窗口结构对照，纯 Metal 内容视图（2 段） | 240/240 | 235 | 24.46–25.11 ms | 25.85–27.43 ms |

表中区间是各段 P95 的最小值至最大值，分母包含该段全部有效呈现回执。两次共 1,200 个原帧获得有效回执，其中 1,187 帧完成命令、源面、WindowServer 合成、目标面和内屏换帧的完整匹配。每个完整匹配帧都经过合成，直接显示标记均为 No。纯 Metal 两段完整匹配的 235 帧中，合成前等待 P95 分别为 15.22、13.94 ms，合成完成至换帧 P95 分别为 14.35、14.50 ms。合成前的时间包含系统准备与调度。各分段 P95 独立计算，同一帧的三段时长才可相加。

隐藏静态控件时，B1 的原帧可用至呈现中位数比前一段短 6.05 ms，B2 与前一段仅差 0.18 ms。纯 Metal 内容视图与融合内容视图都有窗口合成和刷新等待。普通窗口的 P95 随试次波动，移除 Web 视图层级没有带来可重复的降幅。本次在带标题的可见窗口使用静态控件，全屏直显与菜单动画需要单独采样。

## 显示时钟对照

保留融合窗口与同一 60 fps 源，用 Metal 回执单独比较到帧提交（A）与 CAMetalDisplayLink（B）。B 在回调里取系统提供的 drawable，交给相同的渲染队列绘制最新原帧。preferredFrameLatency 读回为 1，刷新率偏好设为 60–120 Hz、优先 120 Hz。两个在途名额均在 GPU 完成且收到呈现回执后归还。各段都用原帧实际可用时刻至有效 presentedTime 衡量帧龄。

| 段与策略 | 原帧确认 | 已供给未提交 | 零时间回执 | 原帧可用至呈现 P95 | GPU 完成至呈现 P95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| A1 到帧提交 | 84/120 | 0 | 36 | 28.96 ms | 24.04 ms |
| B1 显示时钟 | 81/120 | 39 | 0 | 55.48 ms | 40.53 ms |
| A2 到帧提交 | 120/120 | 0 | 0 | 24.09 ms | 20.78 ms |
| B2 显示时钟 | 80/120 | 40 | 0 | 56.89 ms | 40.47 ms |
| A3 到帧提交 | 120/120 | 0 | 0 | 29.16 ms | 24.03 ms |

A1 的 36 个零时间回执集中在第 37–72 帧，此段延迟只统计 84 个有效回执。两段 B 各记录 238 次回调，约 120 次/秒。按原帧所属段统计，B1、B2 各有一张末帧在切回 A 后才提交。实际由显示时钟提交的 159 帧中，157 帧在回调给出的目标时刻前后 1 ms 内呈现。该目标比实际提交晚约 41 ms（两段中位数 41.03、40.89 ms）。在这组回调和名额配置下，呈现前长期占用名额，两个 B 段合计有 79 张已供给原帧未提交。

建议保留窗口融合与到帧提交，优先验证音频同步目标的额外等待。较早的同配置离线对照中，限制音频目标的额外等待为一个源帧周期时，提交至呈现 P95 为 32.06 ms，立即呈现为 22.41 ms，两段均确认 150/150 帧。修正版带目标冒烟单独测得 32.60 ms。真实 xHome 流以同源帧龄、确认帧率和声画偏差决定是否收紧音频目标。上述窗口对照的起点在解码之后，信号终点在系统换帧，实流供给和网络见前文。

两份新增原始录制保存在主检出目录的 `target/macos-hybrid-prototype/2026-12-11/metal-system-trace/`，文件名分别为 `wk-overlay-ab.trace` 和 `metal-content-root-ab.trace`。[分段统计与口径](../../dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/mac-window-presentation.json) · [全部计量原帧](../../dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/mac-window-presentation-frames.jsonl)

## 本机操作

双击本地构建的 `xbxrc Native WIP.app`，进入 xHome。用约一分钟观察启动、游玩中打开和关闭菜单、手柄输入和声音，再退出串流。在诊断面板确认 `VideoToolbox / Metal`。开发运行从本实验工作树执行以下命令，`pnpm dev:mac-baseline` 可单独启动 A。

```sh
pnpm install --frozen-lockfile
pnpm dev:mac-hybrid
```

仅测试解码后的呈现可在解锁的本地桌面运行以下夹具，窗口持续约 4 秒。`--receipt-order` 用例可在无窗口环境执行。

```sh
fixture=dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/fixture
pacing_dir=$(mktemp -d)
clang -O2 -mmacosx-version-min=26.0 -fobjc-arc -fblocks \
  -framework AppKit -framework WebKit -framework VideoToolbox -framework CoreMedia \
  -framework CoreVideo -framework QuartzCore -framework Metal -framework CoreImage \
  "$fixture/present-smoke.m" -o "$pacing_dir/present-smoke"
"$pacing_dir/present-smoke" --receipt-order
"$pacing_dir/present-smoke"
rm -f "$pacing_dir/present-smoke"
rmdir "$pacing_dir"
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
