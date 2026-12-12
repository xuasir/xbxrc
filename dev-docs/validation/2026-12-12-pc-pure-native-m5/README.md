# M5 最小冒烟证据

本轮在 `native` 分支实施 G10–G12 和键盘模拟手柄的原生采样/映射，使用定向测试验证状态、协议和生命周期。实际屏幕、手柄、键鼠与休眠/漫游由 M6 真机验收。

| 验证 | 结果 |
| --- | --- |
| `cargo test -p xbox-streaming-protocol` | 15/15；3 组原始浏览器编包向量和 28B 反馈合批 |
| `cargo test -p ohmygamepad keyboard` | 1/1；默认/自定义/组合/固定 UI/编辑与失焦屏障 |
| `cargo test -p xbxrc --lib shell::streaming_desktop` | 3/3；四态唤醒锁存、会话 keepawake/休眠/漫游冷却、MKB 背压释放 |
| `cargo test -p xbxrc --lib mods::native_rtc` | 13/13；含同会话 Restart/信令去重与分层预算 |
| 前端四文件定向测试 | 33/33；页面 UI、键盘权威交接、原生后端与 NativeRuntime |
| fmt / lint:fix / typecheck / diff | 通过 |
| macOS 原生构建和 `--no-default-features --bin xbxrc` | 通过；现存 data 模块 dead-code 警告保留 |
| Windows SDK C++ `/Zs` | 通过；完整链接和硬件交互进入 M6 |
| 原生 Trace 门禁 / 最终同会话 Restart 冒烟 | 各 1/1 |

`validation.json` 汇总命令和结果，`logs/` 保存最终输出。字节向量保存在 `crates/xbox-streaming-protocol/tests/fixtures/mkb-browser-vectors.json`，记录原始浏览器源码提交。

修正过的验证失败：初次编译修正信令 channel 的 Option 类型和 Manager trait 导入；键盘护栏改用后端键盘权威标记。旧 Trace 脚本引用已清理的浏览器测试，已接入现有 Rust 预算测试。Windows SDK 用户态缺少 ProcessorInformation 结果结构声明，已按官方六个 ULONG 的固定 ABI 定义并通过语法检查。新前端上下文函数已修正多语句行格式。

临时清单仅包含 `/private/tmp/xbxrc-m5-20261212` 中的日志、一次性向量脚本和参考浏览器源文件。构建/测试结束后归档最终日志并删除目录，保留共用 `target/native` 开发缓存。清理结果见 `validation.json`。
