# LocalRelay · 局域网传文件

电脑点「显示二维码」，手机点「扫码绑定」。核对两端六位数字并同意绑定。首页显示绑定设备和连接状态，点「发送文件」选完即发。

## 绑定设备

- 每端只绑定一台设备。升级时沿用唯一设备或原默认设备。原有多台且未指定默认设备时，请重新扫码。
- 点「切换绑定设备」配对新设备。设置里可以查看绑定详情、解除绑定或更改接收文件保存位置。开启接收后，已绑定设备发送的文件会自动保存。
- 两端连接同一局域网，允许双向通信。配对邀请有效期两分钟。
- 电脑端可开启「自动复制单张图片」。仅单图任务会在保存成功后替换剪贴板内容。

## 手机接收

默认把图片和视频存入系统相册。Android 上可在「LocalRelay」相册查看。文档、压缩包等文件存入「设置 → 其他文件保存位置」指定的文件夹，Android 默认使用下载目录。

同一次传输里的文件会分别保存。相册写入失败时，应用会尝试存入文件夹。展开传输记录可查看每个文件的保存位置。关闭「图片和视频存入相册」后，所有文件都使用指定的文件夹。

## 系统分享

| 平台 | 操作 |
| --- | --- |
| Apple 芯片 Mac，macOS 12 起 | Finder 选中项目，在共享菜单选择 LocalRelay。 |
| Android ARM64 | 从相册或文件管理器分享到 LocalRelay，直接发给绑定设备。 |
| Windows | 启动一次应用后，从资源管理器右键菜单的「发送到」选择 LocalRelay。 |

如需启用 Mac 共享扩展，请打开 Finder 的「共享 → 编辑扩展」，勾选 LocalRelay。Mac 测试包采用本机临时签名，未经 Apple 公证。

Mac 分享文件夹或应用包时会分别打包成 ZIP，普通文件原样发送。

## 拍照直传

Android 11 及以上可开启「拍照直传」，请允许读取全部照片并开启通知。应用只处理开启后由本机相机写入相机目录的新照片。截图可从相册手动分享。

部分手机连拍时会先写入预览图。LocalRelay 会等照片写入稳定，在 iQOO 上等待成片可能需要约 30 秒。手机应用读取到的照片和相机原件可能有不同的 EXIF 元数据。

短暂中断时，手机网络保持不变，且拍摄前后两次验证同一台绑定电脑的间隔在 30 秒内，照片才会自动发送。已确认的照片在传输中断后最多补传五分钟。若系统停止了拍照直传服务，请打开 LocalRelay 或通过系统分享恢复。

## 传输记录

收发记录按日期合并。展开任务可查看文件和传输结果。旧记录保留原有详情。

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

复测脚本使用三个隔离进程、临时身份与收件目录，验证 TLS 单设备发送、同名文件、离线、撤销、应用包签名和文件夹结构。首次打开新版并启用共享扩展后，可运行下面的命令查询菜单，脚本不会发送文件。

```sh
swift support/scripts/check_macos_share.swift
```

Android 需要在真机上复测冷启动、后台发送、关闭接收、取消、文件授权和相机扫码。Windows 需要在 Windows 系统构建并验证。在不同网络环境下，大文件、空间不足和系统终止进程的恢复仍需专项测试。
