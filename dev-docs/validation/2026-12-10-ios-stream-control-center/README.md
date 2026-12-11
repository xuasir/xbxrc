# iOS 串流控制中心验收

工程交付完成；真实串流的画面对比、多指握持与 iPad 辅助功能体验由真机验收承接。

## 结果

- 中央三排倒梯形：主机 6＋5＋3，云游戏 6＋4＋2；全部快捷操作同层直达。
- 48pt 无边框圆形、窄屏至少 44pt 命中、16% 局部透明底色；普通/激活图标不透明度 64%/80%，颜色取自 AppThemePalette。
- 固定独立入口，按钮/控制器/可访问性动作呼出，显式收起；窗口级内捏与空白唤回已清理。
- 布局、画面、文字与诊断功能复用现有会话动作；文字页支持输入/粘贴和显式发送，最多 512 字符。
- 菜单接管时游戏输入释放、游戏按钮视觉收起；收起后新 B 键触点产生掩码 32。

## 首次实施验证

| 项目 | 结果 | 证据 |
| --- | --- | --- |
| StreamingControlsStateTests | 14 项通过 | initial-diagnostics.txt |
| UIDesignContractTests | 12 项通过，含主题对比与英文目录完整性 | initial-diagnostics.txt |
| 横屏快捷操作、诊断与画面页返回 | 通过 | streaming-control-center-landscape.png |
| 竖屏安全区、退出取消与诊断返回 | 通过 | streaming-control-center-portrait.png |
| 游戏手势、文字页与新触点恢复 | 最终单项通过 | final-test-summary.json、final-diagnostics.txt |
| 原型主交互 | 声音切换、诊断详情、收起与独立入口通过 | prototype.html、verification.json |
| Swift 格式、工程配置、串流边界与 diff | 通过 | verification.json |

合并统计为 29 个不同用例通过。实际 UI 目标为 iPhone 18 Pro / iOS 27.2 Simulator。主机/云游戏操作全集与大字体分行由生产布局单测覆盖；iPad 控制中心与 VoiceOver/Reduce Transparency 的实际交互仍待设备验收。

## 定向续验诊断

首次保留 26 项单元和 2 项界面通过结果，持续只执行剩余的一项界面冒烟。该项依次校准启动后的方向同步、UIKit 自定义隐藏节点的验收判据，并补齐文字面板的独立访问性子元素容器。最终通过新的 B 键触摸与输入掩码变化核验恢复。各轮失败与最终摘要保留于本目录，最后一轮 TEST SUCCEEDED，耗时见 final-build-summary.json。

## 截图与来源

- streaming-hidden-landscape.png：独立常驻入口。
- streaming-control-center-landscape.png / streaming-control-center-portrait.png：中央三排与安全区。
- streaming-diagnostics-upper-right.png / streaming-picture-bottom-sheet.png：现有具体功能页。
- streaming-input-suppressed-control-center.png / streaming-control-center-entry-restored.png：菜单接管与游戏输入恢复。
- theme-tokens.json：颜色 token、主题源码哈希与功能映射。
- source-sha256.json：本轮控制中心相关源码指纹。
- [实施 RFC](../../../docs/rfcs/2026-12-10-ios-stream-control-center.md) · [实施报告](../../../docs/reports/2026-12-10-ios-stream-control-center.md)。

## 清理

本轮及接续聊天的临时目录见 temporary-paths.json。测试、预览服务与导出结束后清理隔离 DerivedData、SourcePackages 副本、xcresult、模块缓存、临时截图、日志和一次性脚本。最终原型、7 张必要截图、摘要及失败诊断归档保留；共享构建缓存与其他聊天改动继续保留。清理占用与磁盘空间见 cleanup.json。

## 最新样式收尾

[style-refinement](style-refinement/README.md)归档无边框、16% 背景和柔和图标的最新原型与截图。本目录原始截图、prototype.html、source-sha256.json 与 29 项测试记录对应首次实施版本；样式收尾的独立证据记录本轮最小检查。

## 原生布局返回修复

[native-return-fix](native-return-fix/README.md)记录串流页显式关闭全屏布局编辑弹窗的修复。单个 UI 用例覆盖两类布局的返回、放弃、保存及其他功能页关闭，共 10 条路径，最终通过；2 张最终截图、首次失败诊断、构建与测试摘要归档，临时产物按该轮清单清理。

## 触屏自动显示与纯图标入口

[touch-visibility](touch-visibility/README.md)记录无手柄默认触屏、手柄连接隐藏、菜单隐藏与恢复的统一规则。3 项单元与 1 项 UI 冒烟通过，真实 A/B 输入得到验证；常驻入口仅保留圆形图标和辅助功能名称，追加增量编译与启动截图通过。各轮失败诊断、最终截图、摘要和本轮临时清理独立归档。
