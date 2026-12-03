# 验证修正记录

- 第一轮 xcodebuild 参数 `-clonedSourcePackagesDir` 无效，修正为 `-clonedSourcePackagesDirPath` 后 Simulator 编译与 5 项实际执行测试通过。
- 新增 trace 夹具曾把 `controlReady` 移到清理后的末尾，触发完整生命周期门禁；修正为终止事件之前，定向复验通过，12-03 完整 18 项通过。
- 第一轮两个生命周期 `only-testing` 过滤器使用了 `XBXRCTests` 类名；实际归属 `StreamingDisplayCallbackTests`。12-03 复用已有构建补测实际所属类，两项实际执行测试均通过。
