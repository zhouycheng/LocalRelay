import 'dart:async';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/receive_history_provider.dart';
import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/relay/history.dart';
import 'package:localsend_app/relay/pair_dialog.dart';
import 'package:localsend_app/relay/relay.dart';
import 'package:localsend_app/util/native/autostart_helper.dart';
import 'package:localsend_app/util/native/channel/android_channel.dart' as android;
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/util/native/directories.dart';
import 'package:localsend_app/util/native/macos_channel.dart' as mac;
import 'package:localsend_app/util/native/pick_directory_path.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:refena_flutter/refena_flutter.dart';

class Dashboard extends StatefulWidget {
  const Dashboard({super.key});
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  int page = 0;
  Timer? timer;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (timer != null) return;
    final relay = context.ref.notifier(relayProvider);
    void refresh() {
      if (mounted && relay.polling == null) unawaited(relay.probe());
    }

    refresh();
    timer = Timer.periodic(const Duration(seconds: 5), (_) => refresh());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> destination({bool reset = false}) async {
    final settings = context.ref.notifier(settingsProvider);
    try {
      final path = reset ? null : await pickDirectoryPath();
      if (!reset && (path == null || path.isEmpty)) return;
      if (Platform.isMacOS) {
        if (path == null) {
          await mac.removeExistingDestinationAccess();
        } else {
          await mac.persistDestinationFolderAccess(path);
        }
      }
      await settings.setDestination(path);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('无法保存目录，请检查文件夹权限')));
    }
  }

  Future<void> pair() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const PairDialog(),
    );
  }

  Future<void> details(String name, String pin) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(name),
        content: SelectableText('设备码  ${pin.length >= 12 ? pin.substring(0, 12) : pin}\n\n证书指纹\n$pin'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('完成'))],
      ),
    );
  }

  Future<void> remove(FavoriteDevice d) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('解除与 ${d.alias} 的绑定？'),
        content: const Text('将停止与这台设备的传输并移除它的发送设置。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('解除绑定')),
        ],
      ),
    );
    if (mounted && confirm == true) await context.ref.notifier(relayProvider).unbind(d);
  }

  Future<void> send(FavoriteDevice target) async {
    final relay = context.ref.notifier(relayProvider);
    try {
      final files = Platform.isAndroid
          ? await Future.wait((await android.pickFilesAndroid() ?? []).map(CrossFileConverters.convertFileInfo))
          : await Future.wait((await openFiles()).map(CrossFileConverters.convertXFile));
      if (files.isNotEmpty) await relay.share(null, files, recipient: target.id);
    } catch (_) {
      await notifyRelay('无法读取文件，请检查文件权限');
    }
  }

  Future<void> camera(bool enabled, FavoriteDevice device) async {
    final relay = context.ref.notifier(relayProvider);
    if (enabled) {
      final sdk = context.read(deviceInfoProvider).androidSdkInt ?? 0;
      if (sdk < 30) return notifyRelay('拍照直传需要 Android 11 或更新版本');
      if (!(await (sdk >= 33 ? Permission.photos : Permission.storage).request()).isGranted || !(await Permission.notification.request()).isGranted) {
        relay.cameraStatus.value = '请在应用设置中允许读取全部照片并开启通知';
        return;
      }
    }
    if (!mounted || context.read(favoritesProvider).singleOrNull?.id != device.id) return;
    await relay.save(context.read(relayProvider).update(photo: enabled ? device.id : ''));
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = Color(dark ? 0xff8ee6cd : 0xff006e5b);
    final base = Color(dark ? 0xff121619 : 0xfff7f9fa);
    final surface = Color(dark ? 0xff1d2327 : 0xffffffff);
    final muted = Color(dark ? 0xffa4afb7 : 0xff58676f);
    final d = context.watch(favoritesProvider).singleOrNull;
    final relay = context.ref.notifier(relayProvider);
    final routes = context.watch(relayProvider);
    final listening = context.watch(serverProvider.select((s) => s != null));
    final settings = context.watch(settingsProvider);
    final folder = settings.destination;
    final gallery = checkPlatformWithGallery() && settings.saveToGallery;
    final compact = MediaQuery.sizeOf(context).width < 540;
    final title = ['LocalRelay', '传输记录', '设置'][page];
    return Theme(
      data: Theme.of(context).copyWith(
        colorScheme: Theme.of(context).colorScheme.copyWith(primary: accent, onPrimary: dark ? Colors.black : Colors.white),
        scaffoldBackgroundColor: base,
      ),
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 18 : 32),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        children: [
                          if (page != 0)
                            BackButton(onPressed: () => setState(() => page = 0))
                          else
                            Icon(Icons.wifi_tethering_rounded, color: accent, size: 26),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              title,
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (page == 0) ...[
                            IconButton(tooltip: '传输记录', onPressed: () => setState(() => page = 1), icon: const Icon(Icons.history_rounded)),
                            IconButton(tooltip: '设置', onPressed: () => setState(() => page = 2), icon: const Icon(Icons.tune_rounded)),
                          ],
                        ],
                      ),
                    ),
                    Expanded(
                      child: page == 1
                          ? TransferHistory(sent: context.watch(sentProvider), received: context.watch(receiveHistoryProvider))
                          : page == 2
                          ? ListView(
                              children: [
                                ListTile(
                                  title: Text(settings.alias),
                                  subtitle: const Text('本机 · 查看设备信息'),
                                  leading: Icon(Platform.isAndroid ? Icons.smartphone : Icons.computer),
                                  onTap: () => details(settings.alias, context.read(securityProvider).certificateHash),
                                ),
                                SwitchListTile(
                                  title: const Text('允许接收'),
                                  value: listening,
                                  onChanged: (v) async {
                                    try {
                                      await relay.receive(v);
                                    } catch (_) {
                                      await notifyRelay('请检查网络和通知权限');
                                    }
                                  },
                                ),
                                if (checkPlatformWithGallery())
                                  SwitchListTile(
                                    title: const Text('图片和视频存入相册'),
                                    subtitle: gallery && Platform.isAndroid ? const Text('相册 · LocalRelay') : null,
                                    value: gallery,
                                    onChanged: context.ref.notifier(settingsProvider).setSaveToGallery,
                                  ),
                                ListTile(
                                  leading: const Icon(Icons.folder_outlined),
                                  title: Text(gallery ? '其他文件保存位置' : '接收文件保存位置'),
                                  subtitle: folder == null
                                      ? FutureBuilder<String>(
                                          future: getDefaultDestinationDirectory(),
                                          builder: (_, snap) => Text(snap.data ?? '系统下载目录'),
                                        )
                                      : Text(folder.startsWith('content://') ? Uri.decodeComponent(folder.split('/').last) : folder),
                                  onTap: destination,
                                  trailing: const Icon(Icons.chevron_right),
                                ),
                                if (folder != null) TextButton(onPressed: () => destination(reset: true), child: const Text('恢复默认下载目录')),
                                if (Platform.isAndroid) ListTile(title: const Text('系统权限'), onTap: openAppSettings),
                                if (Platform.isMacOS || Platform.isWindows) ...[
                                  const _LoginSwitch(),
                                  SwitchListTile(
                                    title: const Text('自动复制单张图片'),
                                    value: routes.copyImage,
                                    onChanged: (v) => relay.save(routes.update(copy: v)),
                                  ),
                                ],
                                if (d != null) ...[
                                  const Divider(),
                                  ListTile(title: const Text('绑定详情'), subtitle: Text(d.alias), onTap: () => details(d.alias, d.fingerprint)),
                                  ListTile(title: const Text('解除绑定'), onTap: () => remove(d)),
                                ],
                              ],
                            )
                          : ValueListenableBuilder<String?>(
                              valueListenable: relay.reachable,
                              builder: (ctx, connected, _) {
                                final online = d != null && connected == d.id;
                                final color = online ? accent : muted;
                                return LayoutBuilder(
                                  builder: (ctx, box) => SingleChildScrollView(
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(minHeight: box.maxHeight),
                                      child: Column(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          Container(
                                            width: double.infinity,
                                            padding: EdgeInsets.symmetric(horizontal: 16, vertical: compact ? 32 : 26),
                                            decoration: BoxDecoration(
                                              borderRadius: BorderRadius.circular(26),
                                              gradient: LinearGradient(
                                                begin: Alignment.topCenter,
                                                end: Alignment.bottomCenter,
                                                colors: [Color.alphaBlend(color.withValues(alpha: .09), surface), surface],
                                              ),
                                              border: Border.all(color: color.withValues(alpha: .16)),
                                            ),
                                            child: Column(
                                              children: [
                                                Row(
                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                  children: [
                                                    for (final phone in [Platform.isAndroid, !Platform.isAndroid]) ...[
                                                      if (phone != Platform.isAndroid)
                                                        Padding(
                                                          padding: const EdgeInsets.symmetric(horizontal: 12),
                                                          child: Icon(
                                                            online ? Icons.sync_alt_rounded : Icons.more_horiz_rounded,
                                                            color: color,
                                                            size: 32,
                                                          ),
                                                        ),
                                                      Container(
                                                        width: 68,
                                                        height: 68,
                                                        decoration: BoxDecoration(
                                                          color: color.withValues(alpha: .11),
                                                          borderRadius: BorderRadius.circular(21),
                                                        ),
                                                        child: Icon(
                                                          phone ? Icons.phone_iphone_rounded : Icons.laptop_mac_rounded,
                                                          color: color,
                                                          size: 36,
                                                        ),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                                const SizedBox(height: 20),
                                                Row(
                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                  children: [
                                                    if (d != null) ...[
                                                      Tooltip(
                                                        message: online ? '在线' : '未连接，点击重试',
                                                        child: IconButton(
                                                          onPressed: relay.probe,
                                                          icon: Icon(online ? Icons.circle : Icons.circle_outlined, color: color, size: 12),
                                                        ),
                                                      ),
                                                    ],
                                                    Flexible(
                                                      child: Text(
                                                        d?.alias ?? '绑定你的设备',
                                                        textAlign: TextAlign.center,
                                                        style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700),
                                                      ),
                                                    ),
                                                    if (d != null) const SizedBox(width: 48),
                                                  ],
                                                ),
                                                const SizedBox(height: 24),
                                                FilledButton.icon(
                                                  style: FilledButton.styleFrom(minimumSize: const Size(184, 50)),
                                                  onPressed: d == null ? pair : () => send(d),
                                                  icon: Icon(d == null ? Icons.qr_code : Icons.arrow_upward_rounded),
                                                  label: Text(d == null ? (Platform.isAndroid ? '扫码绑定' : '显示二维码') : '发送文件'),
                                                ),
                                                if (d != null)
                                                  TextButton(
                                                    onPressed: pair,
                                                    child: Text('切换绑定设备', style: TextStyle(color: muted)),
                                                  ),
                                              ],
                                            ),
                                          ),
                                          if (Platform.isAndroid && d != null)
                                            Padding(
                                              padding: const EdgeInsets.only(top: 14),
                                              child: ValueListenableBuilder<String?>(
                                                valueListenable: relay.cameraStatus,
                                                builder: (_, status, _) => SwitchListTile(
                                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                                                  tileColor: surface,
                                                  secondary: const Icon(Icons.photo_camera_outlined),
                                                  title: const Text('拍照直传'),
                                                  subtitle: Text(
                                                    status ?? (routes.camera == d.id ? (online ? '等待新照片' : '等待电脑上线') : '授权读取照片后，在线时自动发送新拍照片'),
                                                  ),
                                                  value: routes.camera == d.id,
                                                  onChanged: (v) => camera(v, d),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LoginSwitch extends StatefulWidget {
  const _LoginSwitch();
  @override
  State<_LoginSwitch> createState() => _LoginSwitchState();
}

class _LoginSwitchState extends State<_LoginSwitch> {
  late Future<bool> enabled = isAutoStartEnabled();
  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: enabled,
    builder: (context, s) => SwitchListTile(
      title: const Text('开机后台自启'),
      subtitle: const Text('登录后运行，隐藏主窗口'),
      value: s.data ?? false,
      onChanged: s.connectionState != ConnectionState.done
          ? null
          : (v) async {
              final ok = v ? await enableAutoStart(startHidden: true) : await disableAutoStart();
              if (!ok) await notifyRelay('自启设置失败，请检查系统登录项');
              if (mounted) setState(() => enabled = isAutoStartEnabled());
            },
    ),
  );
}
