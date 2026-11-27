# CompScope

CompScope 2.0 从运行中的 Compose 调试应用读取组件树、源码位置与窗口截图，可选采集参数、样式和交互详情。Android Gradle 插件接入轻量启动器，首次抓取通过 ADB LocalSocket 加载桌面内置的签名采集器，后续抓取复用。

原生桌面客户端与 Android 采集工具开发工作区。

- [macOS 应用工程](macOS/README.md) 支持从 Android 设备抓取静态页面、检查组件并记录本轮问题。
- [Windows 原生客户端](windows/README.md) 使用 C# 和 WinUI 3，面向 x64 和 ARM64。
- [Android 采集 SDK 和验证工程](android/README.md) 提供调试包接入说明和真机验证步骤。
- [UI 设计](docs/ui-design/README.md)：macOS 三栏布局与静态线框图。

运行 macOS 应用只需 ADB 和已接入 [采集 SDK](android/README.md) 的调试包，无需安装 Java。

```sh
open macOS/ComposeInspect.xcodeproj
```

或执行 `./macOS/scripts/build-app.sh` 后打开 `macOS/dist/CompScope.app`。在设备上停留到目标页面稳定后，点击相机抓取。

## 通过 Drop 发布 macOS 应用

在项目根目录运行 `drop build macos`，会编译并签名 Release 应用，再生成 `macOS/dist/CompScope-macOS.zip`。

项目已将 `compscope-macos` 绑定到 [compose-inspect 仓库](https://drop.tick-tick.cn/r/compose-inspect) 的 `stable` 渠道。用 `drop targets` 查看绑定。登录有发布权限的账号后，可按应用版本和本次发布编号执行，例如：

```sh
drop publish macos --software-version 0.1.0 --number 1
```

后续发布需使用更大的编号。需要重新绑定时运行 `drop bind compscope-macos drop://drop.tick-tick.cn/compose-inspect compscope-macos stable`。

## 通过 Drop 发布 Windows 版

在 Windows 构建机上运行 `drop build windows`，生成包含 x64 和 ARM64 的签名 MSIX bundle。`compscope-windows` 已绑定到同一仓库的独立 stable 渠道。签名与发布步骤见 [Windows 构建说明](windows/README.md)。
