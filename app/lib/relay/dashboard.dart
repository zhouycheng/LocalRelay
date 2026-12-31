import 'dart:io';

import 'package:flutter/material.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/receive_history_provider.dart';
import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/relay/history.dart';
import 'package:localsend_app/relay/pair_dialog.dart';
import 'package:localsend_app/relay/relay.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:refena_flutter/refena_flutter.dart';

class Dashboard extends StatefulWidget {
  const Dashboard({super.key});
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  bool history = false;

  Future<void> pair([Device? device]) async {
    await showDialog<void>(
      context: context,
      builder: (_) => PairDialog(target: device),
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

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xff08776a), brightness: Theme.of(context).brightness).copyWith(
      primary: Color(dark ? 0xff71d9c6 : 0xff006b5c),
      surface: Color(dark ? 0xff111717 : 0xfffafcfc),
      surfaceContainer: Color(dark ? 0xff1c2626 : 0xffeaf2f1),
      outlineVariant: Color(dark ? 0xff303a3a : 0xffdbe4e3),
    );
    final base = Theme.of(context);
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
    return Theme(
      data: base.copyWith(
        colorScheme: scheme,
        scaffoldBackgroundColor: scheme.surface,
        dividerColor: scheme.outlineVariant,
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(shape: shape, minimumSize: const Size(44, 44)),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(shape: shape, minimumSize: const Size(44, 44)),
        ),
        listTileTheme: const ListTileThemeData(contentPadding: EdgeInsets.zero, horizontalTitleGap: 12, minLeadingWidth: 24),
      ),
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: LayoutBuilder(
                builder: (ctx, box) {
                  final scale = MediaQuery.textScalerOf(ctx).scale(14) / 14;
                  final narrow = box.maxWidth < 520 * scale;
                  final tabs = Wrap(
                    spacing: 22,
                    children: [
                      for (final show in [false, true])
                        Semantics(
                          selected: history == show,
                          button: true,
                          child: InkWell(
                            onTap: () => setState(() => history = show),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 15),
                              decoration: BoxDecoration(
                                border: Border(bottom: BorderSide(width: 2, color: history == show ? scheme.primary : Colors.transparent)),
                              ),
                              child: Text(
                                show ? '传输记录' : '设备列表',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 16,
                                  color: history == show ? scheme.primary : scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                  final actions = Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    alignment: WrapAlignment.end,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => context.redux(nearbyDevicesProvider).dispatch(StartMulticastScan()),
                        icon: const Icon(Icons.refresh, size: 18),
                        label: const Text('刷新'),
                      ),
                      FilledButton.icon(onPressed: () => pair(), icon: const Icon(Icons.qr_code, size: 18), label: const Text('二维码')),
                    ],
                  );
                  return Padding(
                    padding: EdgeInsets.fromLTRB(narrow ? 16 : 32, narrow ? 8 : 16, narrow ? 16 : 32, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(child: tabs),
                            if (!history && !narrow) actions,
                          ],
                        ),
                        const Divider(height: 1),
                        if (!history && narrow) Padding(padding: const EdgeInsets.only(top: 10), child: actions),
                        Expanded(
                          child: history
                              ? TransferHistory(sent: ctx.watch(sentProvider), received: ctx.watch(receiveHistoryProvider))
                              : _devices(ctx),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _devices(BuildContext ctx) {
    final routes = ctx.watch(relayProvider);
    final relay = context.ref.notifier(relayProvider);
    final bound = ctx.watch(favoritesProvider);
    final online = ctx.watch(nearbyDevicesProvider).devices;
    final listening = ctx.watch(serverProvider.select((s) => s != null));
    final me = ctx.watch(securityProvider).certificateHash;
    final alias = ctx.watch(settingsProvider).alias;
    final nearby = online.values.where(
      (d) =>
          d.https &&
          d.ip != null &&
          RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(d.fingerprint) &&
          d.fingerprint != me &&
          !bound.any((b) => b.fingerprint == d.fingerprint),
    );
    final theme = Theme.of(ctx);
    final colors = theme.colorScheme;
    Widget section(String text) => Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 6),
      child: Text(text, style: theme.textTheme.labelMedium?.copyWith(color: colors.onSurfaceVariant)),
    );
    return ListView(
      padding: const EdgeInsets.only(top: 18, bottom: 22),
      children: [
        Material(
          borderRadius: BorderRadius.circular(12),
          color: colors.surfaceContainer,
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 14),
            onTap: () => details(alias, me),
            leading: Icon(Platform.isAndroid ? Icons.smartphone : Icons.desktop_mac_outlined, color: colors.primary),
            title: Text(
              alias,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(listening ? '本机 · 允许接收' : '本机 · 仅发送'),
            trailing: Semantics(
              label: '允许接收',
              child: Switch(
                value: listening,
                onChanged: (enabled) async {
                  try {
                    await relay.receive(enabled);
                  } catch (_) {
                    await notifyRelay('接收状态更新失败，请检查权限和网络');
                  }
                },
              ),
            ),
          ),
        ),
        section('已绑定 ${bound.length}　·　预发 ${bound.where((d) => routes.group.contains(d.id)).length}'),
        if (bound.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 14), child: Text('打开电脑上的二维码，用手机扫码绑定。')),
        for (final d in bound) ...[
          DeviceRow(
            key: ValueKey(d.id),
            name: d.alias,
            online: online.containsKey(d.fingerprint),
            primary: routes.primary == d.id,
            group: routes.group.contains(d.id),
            onDefault: () => relay.save(routes.update(defaultId: d.id)),
            onGroup: () => relay.save(routes.update(toggle: d.id)),
            onDetails: () => details(d.alias, d.fingerprint),
            onRemove: () => remove(d),
          ),
          const Divider(height: 1),
        ],
        if (nearby.isNotEmpty || bound.isEmpty) ...[
          section('附近设备'),
          if (nearby.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('暂未发现新设备')),
          for (final d in nearby)
            ListTile(
              leading: const Icon(Icons.devices),
              title: Text(d.alias),
              subtitle: const Text('请对方打开配对面板'),
              trailing: const Icon(Icons.add_link),
              onTap: () => pair(d),
            ),
          const Divider(height: 1),
        ],
        if (Platform.isAndroid)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('分享时显示两个按钮'),
            subtitle: const Text('系统合并分享入口时开启'),
            value: routes.compact,
            onChanged: (v) => relay.save(routes.update(usePanel: v)),
          ),
        if (Platform.isMacOS || Platform.isWindows)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('自动复制单张图片'),
            value: routes.copyImage,
            onChanged: (v) => relay.save(routes.update(copy: v)),
          ),
      ],
    );
  }
}

class DeviceRow extends StatelessWidget {
  final String name;
  final bool online, primary, group;
  final VoidCallback onDefault, onGroup, onDetails, onRemove;
  const DeviceRow({
    super.key,
    required this.name,
    required this.online,
    required this.primary,
    required this.group,
    required this.onDefault,
    required this.onGroup,
    required this.onDetails,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth * 14 / MediaQuery.textScalerOf(context).scale(14);
        Widget toggle(String label, IconData icon, bool selected, VoidCallback tap) {
          final color = selected ? colors.primary : colors.onSurfaceVariant;
          return Semantics(
            toggled: selected,
            child: width < 430
                ? IconButton(
                    tooltip: label,
                    onPressed: tap,
                    icon: Icon(icon, color: color, size: 21),
                  )
                : TextButton.icon(
                    onPressed: tap,
                    icon: Icon(icon, size: 19, color: color),
                    label: Text(label, style: TextStyle(color: color)),
                  ),
          );
        }

        final actions = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            toggle('默认', primary ? Icons.star : Icons.star_border, primary, onDefault),
            toggle('预发', group ? Icons.check_box_outlined : Icons.check_box_outline_blank, group, onGroup),
            PopupMenuButton<String>(
              tooltip: '更多操作',
              icon: const Icon(Icons.more_horiz, size: 20),
              onSelected: (s) => s == 'info' ? onDetails() : onRemove(),
              itemBuilder: (_) => const [PopupMenuItem(value: 'info', child: Text('设备详情')), PopupMenuItem(value: 'remove', child: Text('解除绑定'))],
            ),
          ],
        );
        final info = InkWell(
          onTap: onDetails,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                if (width >= 285) ...[const Icon(Icons.devices_outlined, size: 21), const SizedBox(width: 12)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      Text(online ? '已发现' : '未发现', style: TextStyle(fontSize: 13, color: online ? colors.primary : colors.onSurfaceVariant)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
        if (width < 260) return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [info, actions]);
        return Row(
          children: [
            Expanded(child: info),
            actions,
          ],
        );
      },
    );
  }
}
