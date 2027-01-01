<p align="center"><strong>LocalRelay</strong></p>

<p align="center">
  <img src="docs/visuals/desktop.webp" alt="LocalRelay 桌面端设备绑定与文件发送界面" width="100%">
</p>

<p align="center">
  <a href="https://flutter.dev/"><img src="https://img.shields.io/badge/Flutter-3.41.9-02569B" alt="Flutter 3.41.9"></a>
  <a href="https://www.rust-lang.org/"><img src="https://img.shields.io/badge/Rust-Protocol-CE422B" alt="Rust 协议层"></a>
  <br>
  <a href="#使用">使用</a> ·
  <a href="#功能">功能</a> ·
  <a href="#本地开发">本地开发</a> ·
  <a href="LOCALRELAY.md">使用与构建说明</a> ·
  <a href="LICENSE">许可证</a>
</p>

LocalRelay 是基于 [LocalSend](https://github.com/localsend/localsend) 的局域网文件传输工具。绑定一台设备后，可以直接发送文件、从系统分享菜单发送内容，或在 Android 上开启拍照直传。

## 使用

1. 在同一局域网内打开两端的 LocalRelay，在电脑上显示二维码，使用手机扫码绑定。
2. 在设备页面选择「发送文件」，或从系统分享菜单选择 LocalRelay。
3. 已绑定设备发送的文件会自动保存。点击历史图标查看收发记录，点击设置图标调整保存位置。

macOS 在传输期间会将菜单栏图标切换为环形进度条。Android 的拍照直传需要照片读取和通知权限。平台操作与权限说明见 [使用与构建说明](LOCALRELAY.md)。

## 功能

- 单设备绑定，支持切换设备和查看绑定详情。
- 文件收发使用设备身份校验，接收记录保留文件保存结果。
- Android 支持拍照直传、后台接收和传输进度操作。
- macOS 和 Windows 支持系统分享入口，Mac 分享文件夹时会打包为 ZIP。
- 图片和视频可保存到相册，其他文件保存到指定文件夹。

截图使用独立示例配置。实际界面会显示绑定设备的名称和连接状态。

## 本地开发

使用 [.fvmrc](.fvmrc) 指定的 Flutter 版本，Rust 工具链由 [rust-toolchain.toml](rust-toolchain.toml) 指定。

```sh
cd app
fvm flutter pub get
fvm flutter run
```

项目使用 Flutter 构建界面，Rust 实现协议与网络传输。Dart 包共享根目录的依赖锁文件，Rust crate 共享 Cargo 工作区。

## 验证

```sh
cd app
fvm flutter analyze
fvm flutter test
```

Rust 协议层可在仓库根目录运行以下命令。

```sh
cargo test -p localsend --features full
```

macOS 本地构建、签名和端到端复测步骤见 [LOCALRELAY.md](LOCALRELAY.md)。上游开发说明见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可与致谢

本项目基于 LocalSend，使用 [Apache 2.0 许可证](LICENSE)。原项目及其贡献者的信息见 [LocalSend](https://github.com/localsend/localsend)。
