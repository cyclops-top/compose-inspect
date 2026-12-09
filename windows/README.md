# CompScope for Windows

C# / WinUI 3 原生桌面客户端，目标架构为 x64、ARM64。两个架构复用 Android SDK、协议和仓库内的签名采集器。设备须开启 USB 调试并授权，目标应用须接入 CompScope SDK。

## 本地运行

在 Windows 安装 .NET 8 SDK、Visual Studio 的 WinUI 开发工作负载与 Windows 10/11 SDK。用 Visual Studio 打开 CompScope.csproj，选择本机架构并部署。ADB 来自 Android SDK Platform-Tools，也可在右上角设置中输入 adb.exe 路径，再刷新设备。

选择设备，打开目标应用并点击“抓取”。组件树、截图、线框和源码位置支持联动。在“抓取选项”中可分别开启组件参数、布局样式、交互状态和列表视口，或按函数名跳过节点或整棵子树。保存后在下次抓取生效。问题描述和勾选字段用于生成定位文本。关联 Android 工程后可跳转到匹配的源码。支持窗口图像的 SDK 会把各窗口截图与组件树配对，全部窗口按叠放顺序合成。旧 SDK 使用 ADB 整屏截图。中央画布可切换 2D 和 3D。3D 模式支持拖动旋转、空格拖动平移、指针处滚轮缩放、点选图层和重置视角。

## 从 Windows 虚拟机测试连接在 Mac 上的 Android 设备

在 Mac 上用 `adb devices` 确认设备已授权。在 Windows 虚拟机中准备 Platform-Tools，并在 PowerShell 为当前测试用户设置 SDK 转发端口：

```powershell
[Environment]::SetEnvironmentVariable('COMPSCOPE_ADB_FORWARD_PORT', '27183', 'User')
```

在 Mac 上打开 SSH 隧道，末尾替换为 Windows 虚拟机的 SSH 别名。Windows 本地的 5037 和 27183 端口需要可用。

```sh
ssh -NT -o ExitOnForwardFailure=yes -R 127.0.0.1:5037:127.0.0.1:5037 -R 127.0.0.1:27183:127.0.0.1:27183 bs-w
```

保持隧道运行，在 Windows 客户端输入 adb.exe 路径并刷新设备。5037 用于 ADB 命令，27183 用于获取 SDK 组件树。结束测试时可用 Ctrl+C 关闭隧道。恢复动态端口时，在 Windows 将上述用户环境变量设为 `$null` 并重新打开客户端。

## 构建与 Drop 发布

命令行构建使用 Windows 上的 .NET 8 SDK 和 .NET 8 Desktop Runtime，打包工具由项目的 NuGet 依赖提供。在仓库根目录运行以下 PowerShell 命令。签名证书应在当前用户的个人证书存储中，含私钥，证书主题与 Package.appxmanifest 中的 Publisher 一致。分发设备需要信任该证书链。调整包版本时同步修改 manifest 的四段版本号与 Drop 软件版本。

```powershell
$env:COMPSCOPE_CERT_THUMBPRINT = '签名证书指纹'
drop build windows
drop publish windows --skip-build --software-version 2.0.1 --number 1
```

发布编号按 Windows 渠道递增。脚本分别生成两个自包含 MSIX，合成 bundle 后检查架构清单、签名并验证签名。Drop 收集 windows/dist/CompScope-Windows.msixbundle，绑定为 compose-inspect / compscope-windows / stable。

仅验证构建时运行 `./windows/scripts/build.ps1 -Unsigned`。GitHub Actions 的 Windows bundle 工作流使用相同脚本生成带 unsigned 后缀的测试制品。正式发布使用签名文件。
