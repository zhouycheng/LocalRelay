# LocalRelay 第二版 · 局域网传文件

在电脑的「设备列表」点「二维码」，Android 手机打开同一入口扫码。核对两端的六位数字后，在电脑上点一次「同意绑定」。两端完成后都能看到对方。已有设备沿用第一版的绑定和发送设置。

## 设备列表

- 星标设置唯一默认设备，勾选「预发」加入群发。同一台设备可以同时选中。每台设备独立保存这两项选择。
- 点击一行可查看身份信息。更多菜单里的「解除绑定」会移除本机对应的默认与预发设置。只绑定信任的设备，开启接收后会自动保存它们发送的文件。
- 配对邀请有效期两分钟。电脑之间或手机无法扫码时，在电脑打开二维码面板，另一端从「附近设备」发起请求。双方需要第二版，连接同一局域网，允许双向通信。配对使用局域网 IPv4，电脑监听传输端口加一，发起方临时开放回连端口。配对中断时先核对两端列表，再重新扫码。
- 电脑端可开启「自动复制单张图片」。仅单图任务会在保存成功后替换剪贴板内容。

## 系统分享

| 平台 | 操作 |
| --- | --- |
| Apple 芯片 Mac，macOS 12 起 | Finder 选中项目，点共享，直接选择「LocalRelay 单发」或「LocalRelay 群发」。系统「服务」也保留两个发送命令。 |
| Android ARM64 | 从相册或文件管理器分享，选择「发给默认设备」或「发给预发列表」。部分系统合并入口时可开启「分享时显示两个按钮」。 |
| Windows | 安装后启动一次，在资源管理器右键「发送到」里选择单发或群发。本次提供源码。 |

Mac 共享菜单的两个动作会直接发送。单发使用默认设备，群发发给所有勾选的预发设备。若菜单未列出完整的两个动作，请先退出旧版，打开一次新版，并在 Finder「共享 → 编辑扩展」里启用两项。Mac 测试包采用本机临时签名，未经 Apple 公证，换机可能需要重新启用。

Mac 支持混合分享，每个文件夹或应用包分别打包成 ZIP，普通文件原样发送。群发复用同一份压缩包，接收端只保存。可以在「传输记录」里取消打包。不要打开或运行来源不明的应用。

Android 打开应用时请求通知和接收权限，后台接收期间保留通知，可从通知关闭接收。关闭后通过系统分享仍可发文件。扫码需要相机权限。测试 APK 使用与第一版相同的测试签名。将来若更换签名，可能需要重新安装和配对。

## 传输记录

收发按日期合并。展开一条任务可查看各台设备和各个文件的结果。旧记录按原粒度显示。失败后从原应用重新分享。整组重发可能让已成功的设备再存一份，补发前可调整勾选范围。

## 开发与复测

基于 [LocalSend v1.19.1](https://github.com/localsend/localsend/tree/e81861cbb444a423a86262b2731c917ba7ed2eaf) 修改，保留上游 [Apache 2.0 许可](LICENSE) 与原作者署名。LocalRelay 为暂定名称。上游 README 介绍原项目。本分支重做了管理页面、系统入口、设备路由、信任校验和保存流程。主代码见 [路由和任务](app/lib/relay/relay.dart)、[界面](app/lib/relay/dashboard.dart) 和 [校验与落盘](packages/core/src/http/server/common/save.rs)。

使用 Flutter 3.41.9、Rust 1.97.1、flutter_rust_bridge 2.12.0。Android 构建使用 JDK 21 和 Android SDK 36。macOS 需要 Xcode 和 CocoaPods。以下命令从源码根目录执行，使用固定版本 Flutter。

```sh
flutter pub get
cargo build -p rust_lib_localsend_app
(cd app && flutter test)
(cd packages/localsend_isolates && flutter test)
(cd packages/core && cargo test --features full)
(cd app && flutter build apk --profile --target-platform android-arm64 --split-per-abi)
```

Mac 本地测试构建只针对 Apple 芯片。下面的临时配置关闭开发者证书签名。构建后使用本机临时签名验证启动与收发。若出现 Rust 编译插件 LINKEDIT 对齐错误，保留下面两个 Cargo 环境变量。

```sh
(
  cd app
  export CARGO_PROFILE_RELEASE_STRIP=none
  export CARGO_PROFILE_RELEASE_BUILD_OVERRIDE_DEBUG=1
  export XCODE_XCCONFIG_FILE="$(mktemp -t LocalRelay)"
  trap 'rm -f "$XCODE_XCCONFIG_FILE"' EXIT
  printf '%s\n' 'ARCHS = arm64' 'ONLY_ACTIVE_ARCH = YES' 'MACOSX_DEPLOYMENT_TARGET = 12.0' 'CODE_SIGNING_ALLOWED = NO' 'CODE_SIGNING_REQUIRED = NO' 'CODE_SIGN_STYLE = Manual' 'CODE_SIGN_IDENTITY = -' > "$XCODE_XCCONFIG_FILE"
  flutter build macos --release
  app=build/macos/Build/Products/Release/LocalRelay.app
  codesign -fs - --deep "$app"
  for extension in "$app"/Contents/PlugIns/*.appex; do
    codesign -fs - --entitlements macos/ShareExtension/ShareExtension.entitlements "$extension"
  done
  codesign -fs - "$app"
  codesign --verify --deep --strict "$app"
)
python3 support/scripts/smoke_macos.py app/build/macos/Build/Products/Release/LocalRelay.app
```

复测脚本使用三个隔离进程、临时身份与收件目录，验证 TLS 单发、群发、同名文件、部分成功、离线、撤销、应用包签名和文件夹结构。首次打开新版并启用共享扩展后，可运行下面的命令查询菜单，脚本不会发送文件。

```sh
swift support/scripts/check_macos_share.swift
```

Android 需要在真机上复测冷启动、后台发送、关闭接收、取消、文件授权和相机扫码。Windows 需要在 Windows 系统构建并验证。在不同网络环境下，大文件、空间不足和系统终止进程的恢复仍需专项测试。
