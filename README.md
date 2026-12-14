# macOS 虚拟化管理系统

在 Mac 上按需启动虚拟机和容器服务，用完后停止，释放宿主机内存。

## 首版目标

- 通过 macOS 菜单栏图标查看虚拟机和容器服务。
- 管理 Tart 中的 macOS 虚拟机和 Lima 中的 Linux 虚拟机。列表显示虚拟机名称、系统类型和运行状态。
- 查看 Podman 容器服务的运行状态。
- 按需启动和停止单个工作负载，并确认操作后的实际状态。
- 停止服务前检查正在运行的任务和服务依赖，避免中断构建、CI 或数据库写入。

当前版本为菜单栏应用开发预览。

## 本地构建

此版本面向 Apple Silicon Mac。用 Xcode 自带的 Swift 工具链构建应用。

```sh
swift test
./scripts/build-app.sh
open .build/VirtualizationManager.app
```

应用启动后从菜单栏的服务器图标打开。默认会读取 Tart 和默认 Lima 目录中的虚拟机。每次打开菜单都会重新读取实际状态，底部显示读取时间。也可以点击右上角手动刷新，点击服务组名称查看容器详情。

## 接入现有虚拟机和服务

将 [示例配置](Support/config.example.json) 复制到 `~/Library/Application Support/VirtualizationManager/config.json`，按本机环境修改后在菜单中点刷新。该文件可省略。

- `limaHomes` 指定额外的 Lima 目录，支持外置盘。默认同时读取 Lima 自己的目录。
- `machines` 为现有虚拟机设置特殊配置。Tart 实例已有用户级 launchd 启动任务时，可用 `launchdService` 指定任务的完整名称。通过 `affectedServices` 登记关机时要显示的其他服务，例如 K3s 中的服务。
- `podman` 指定运行 Podman 的 Lima 虚拟机及服务组。`containers` 按启动顺序填写已有容器名，停止时会按依赖顺序执行。多个组可引用同一个数据库容器。已有健康检查的容器会等到就绪，再继续启动下一个容器。
- `busyProbe` 可在虚拟机或服务组上指定本机探测程序。它接受 `executable` 的绝对路径和 `arguments` 参数数组。退出码 `0` 表示仍有任务，`1` 表示未检测到任务，其他情况会显示为状态未知。只有探测实际覆盖的任务可以据此判断。
- `bootPolicy` 使用 `existing` 时，从虚拟机行启动已关闭的 Lima 实例。只有已配置为按需启动容器的实例才使用 `onDemand`，此模式可从关闭状态启动单个服务组。

首次读取外置磁盘上的虚拟机时，macOS 可能会询问是否允许「虚拟化管理」访问外置磁盘。允许后从菜单刷新状态。 [Apple 外置磁盘权限说明](https://developer.apple.com/documentation/bundleresources/information-property-list/nsremovablevolumesusagedescription)
