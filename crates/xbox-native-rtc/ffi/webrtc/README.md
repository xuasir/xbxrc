# WebRTC Windows SDK 补齐源码

固定的 `livekit/rust-sdks` `webrtc-a6e4448` Windows SDK 导出了 `FieldTrialsRegistry`，但其 `webrtc.lib` 未包含 `FieldTrials` 实现。这里只在 Windows 编译官方实现，保持按会话注入及校验，不改用进程全局实验开关。

- 来源：`webrtc-sdk/webrtc`，`m150_release` 的固定提交 `dd2c26b5a752e1d42f43c28fab507de68ffbd4c1`。
- [官方源码](https://github.com/webrtc-sdk/webrtc/blob/dd2c26b5a752e1d42f43c28fab507de68ffbd4c1/api/field_trials.cc) 原样保留；SHA-256：`939234ee027657b885e2827291126ba05873e9d5679e3a8d5892c54de9fe0441`。
- 对应 `api/field_trials.h` 与固定 Windows SDK 的头文件仅有 CRLF/LF 差异；规范化 SHA-256：`761ea8bf34f3e0fc17fd39fc2b510b74decca032753d1ec614c594a6a19dfb5d`。
- [LICENSE](LICENSE) 与 [PATENTS](PATENTS) 来自同一提交；作者名单见[上游 AUTHORS](https://github.com/webrtc-sdk/webrtc/blob/dd2c26b5a752e1d42f43c28fab507de68ffbd4c1/AUTHORS)。

更新 SDK 时重新核验头文件与符号表；若 SDK 已包含该实现，应移除这项补齐，避免重复定义。macOS 继续只链接原 SDK。
