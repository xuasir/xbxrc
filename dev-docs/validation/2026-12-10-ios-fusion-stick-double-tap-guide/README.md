# iOS 融合摇杆双击与布局内学习

左右摇杆区域双击分别输出 L3/R3。第二下按住可持续摇杆按下并同时拖动，松手/取消释放；两侧与其他按键分别管理触点。按用户选择移除独立 L3/R3 按钮，预设保留原数组空槽，其他控件 ID 与模板位置沿用，15 个游戏按键常驻。

## 画布说明

仅在「控制器 → 触屏手柄 → 调整布局与试按」的融合布局试按中显示两侧触屏区域说明。文字靠近各自区域的默认操作位置，避开常驻按键，空闲时直接显示文字。普通按键沿用原图标、字号和尺寸。真实串流沿用关闭教学的 Surface 默认值。

左侧说明移动和双击 L3，右侧说明视角和双击 R3；文案随落指、推杆、双击保持及释放切换，位置固定于操作区，触点反馈继续跟手。显示和输入复用既有 UIKit/CALayer 渲染路径，模式切换沿既有释放路径处理。10 条分区状态文案提供中英文。

## 最小验证

- 双击输入及原区域反馈的 11 项生产 Swift/XCTest 主机冒烟通过，含 63 组视口/安全区/缩放、30 组 15 键与双轴按下顺序，以及 60 秒确定性持续推杆。该轮输入验证发生于教学文字改动前，输入实现沿用通过版本。
- 最终双区域说明的 3 项定向冒烟通过：两侧状态文案、固定文字位置与试按关闭、4 组窄/常规/宽画布的文字避让几何。仅对受影响的教学部分复验。
- 2 项生产 UIDesignContractTests 主机冒烟通过：深浅主题对比度、全 CJK 英文翻译覆盖。串流边界、Swift 格式和源码调用范围检查通过。
- 最终 generic iOS 无签名 build-for-testing 编译 App、XCTest 与 UI test 源码，结果见 ios-build-summary.json 和 verification.json。
- 真实 xbox-touch-layouts Rust 编译器生成 IR；主机 Process 适配 UniFFI，区域及教学绘制通过 macOS 颜色/椭圆 API 适配，翻译读取生产 xcstrings。原始测试输出与对应摘要均保留。
- inline-phone-idle.png、inline-phone-active.png、inline-narrow-english.png 为生产区域与教学文字方法的主机 CALayer 渲染，按钮外圈/居中文本为最小适配，用于文案位置核对。图片范围为触摸画布；实际 UIKit/Simulator 交互和真机手感接续验收。

320pt 窄画布初始说明遮挡肩键，已用两行短文案和分区内空位布局修正；初始失败诊断保留于 narrow-frame-initial-failure.txt。用户最终确认只保留左右区域说明，按键说明及其排版调整全部移除。

新增 testControllerFusionTrialShowsInlineLearningForItsRegions 从真实控制器设置进入融合布局，检查仅试按显示左右文字、独立 L3/R3 消失、退出试按收起；testFusionLearningSurfaceKeepsHintFixedAndLimitsItToTrial 检查仅两个文字层、固定位置与编辑/默认关闭。两项 UIKit/UI 测试源码已编译，实际执行待 Simulator/真机。

## 真机动作

选择融合布局进入试按，拖住两侧确认文字更新；快速双击并保持第二下，继续拖动并同时按 RT。分别松开左指与右指确认局部释放。进入 Cloud/Home 串流检查游戏 L3/R3 行为、持续推杆及握持手感。

## 清理

本轮临时根、一次性脚本、Rust/Swift 构建缓存、过时说明页产物和 xcresult 按 artifact-manifest.json 登记。进程结束后整体清理，保留最终画布图片、测试摘要、源码指纹与必要失败诊断。释放量与剩余磁盘空间见 verification.json。
