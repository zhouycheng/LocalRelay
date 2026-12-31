import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/relay/archive.dart';
import 'package:localsend_app/relay/routes.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/util/native/tray_helper.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_status.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:refena_flutter/addons.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:uuid/uuid.dart';

const nativeRelay = MethodChannel('localrelay/actions');

MethodChannel get _actions => Platform.isMacOS ? const MethodChannel('main-delegate-channel') : nativeRelay;

Future<int?> availableBytes(String path) async {
  try {
    return await _actions.invokeMethod<int>('availableBytes', path);
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

Future<void> notifyRelay(String message) async {
  try {
    await _actions.invokeMethod<void>('relayResult', message);
  } on PlatformException {
    debugPrint('系统通知不可用');
  } on MissingPluginException {
    debugPrint('当前平台未注册通知');
  }
}

final relayProvider = NotifierProvider<Relay, Routes>((ref) => Relay());
final packingName = ValueNotifier<String?>(null);
final sentProvider = NotifierProvider<SentLog, List<String>>((ref) => SentLog());

class SentLog extends Notifier<List<String>> {
  @override
  List<String> init() => ref.read(persistenceProvider).getSentHistory();

  Future<void> add(
    String summary,
    List<String> details, {
    required String id,
    required String peer,
    required Map<String, int> items,
    bool incoming = false,
    List<Map<String, dynamic>> results = const [],
  }) async {
    state = [
      jsonEncode({
        'at': DateTime.now().toIso8601String(),
        'summary': summary,
        'details': details,
        'id': id,
        'peer': peer,
        'incoming': incoming,
        'items': items,
        'results': results,
      }),
      ...state,
    ].take(100).toList();
    await ref.read(persistenceProvider).setSentHistory(state);
  }
}

class Relay extends Notifier<Routes> {
  bool busy = false;
  MacBatch? _batch;
  bool _canceled = false;

  void cancelSending() {
    _canceled = busy;
    _batch?.cancel();
    for (final id in ref.read(sendProvider).keys.toList()) {
      ref.notifier(sendProvider).cancelSession(id);
    }
  }

  void cancelTransfers() {
    cancelSending();
    if (ref.read(serverProvider)?.session != null) ref.notifier(serverProvider).cancelSession();
  }

  @override
  Routes init() {
    final saved = ref.read(persistenceProvider).getRelaySettings();
    return saved == null ? const Routes() : Routes.fromJson(jsonDecode(saved) as Map<String, dynamic>);
  }

  Future<void> save(Routes next) async {
    if (await ref.read(persistenceProvider).setRelaySettings(jsonEncode(next.toJson()))) {
      state = next;
    } else {
      await notifyRelay('配置保存失败');
    }
  }

  Future<void> unbind(FavoriteDevice device) async {
    for (final session in ref.read(sendProvider).values.toList()) {
      if (session.target.fingerprint == device.fingerprint) ref.notifier(sendProvider).cancelSession(session.sessionId);
    }
    if (ref.read(serverProvider)?.session?.sender.fingerprint == device.fingerprint) {
      ref.notifier(serverProvider).cancelSession();
    }
    await ref.redux(favoritesProvider).dispatchAsync(RemoveFavoriteAction(deviceFingerprint: device.fingerprint));
    await save(state.update(remove: device.id));
  }

  Future<void> receive(bool enabled) async {
    final server = ref.notifier(serverProvider);
    if (!enabled) {
      await server.stopServer();
      if (Platform.isAndroid) await nativeRelay.invokeMethod<void>('stop');
      return;
    }
    if (ref.read(serverProvider) != null) return;
    if (Platform.isAndroid) {
      if (!(await Permission.notification.request()).isGranted) {
        await notifyRelay('通知未授权，当前仅可发送');
        return;
      }
      await nativeRelay.invokeMethod<void>('start');
    }
    try {
      await server.startServerFromSettings();
    } finally {
      if (Platform.isAndroid && ref.read(serverProvider) == null) await nativeRelay.invokeMethod<void>('stop');
    }
  }

  Future<ShareAction?> _choose(List<FavoriteDevice> bound) async {
    if (defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.windows) await showFromTray();
    final name = bound.where((d) => d.id == state.primary).firstOrNull?.alias;
    final count = state.targets(ShareAction.group, bound.map((d) => d.id)).length;
    final context = ref.read(navigationProvider).key.currentState!.overlay!.context;
    if (!context.mounted) return null;
    return showDialog<ShareAction>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('发送到'),
        children: [
          for (final action in ShareAction.values)
            ListTile(
              leading: Icon(action == ShareAction.single ? Icons.devices : Icons.groups_outlined),
              title: Text(action.label),
              subtitle: Text(action == ShareAction.single ? name ?? '尚未设置' : '$count 台设备'),
              onTap: () => Navigator.pop(context, action),
            ),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        ],
      ),
    );
  }

  Future<void> share(ShareAction? action, List<CrossFile> files, {List<String>? paths}) async {
    if (busy) return notifyRelay('正在发送，请稍后重新分享');
    busy = true;
    _canceled = false;
    final task = const Uuid().v4();
    try {
      final bound = ref.read(favoritesProvider);
      final snapshot = state;
      action ??= await _choose(bound);
      if (action == null) return;
      final targets = snapshot.targets(action, bound.map((d) => d.id));
      if (targets.isEmpty) {
        await notifyRelay(action == ShareAction.single ? '请先设置默认设备' : '预发列表为空，请先添加设备');
        return;
      }
      final peer = action == ShareAction.group ? '预发列表 · ${targets.length} 台' : bound.firstWhere((d) => d.id == targets.first).alias;
      if (paths != null) {
        final batch = _batch = MacBatch();
        var name = '';
        try {
          for (final item in paths.indexed) {
            name = p.basename(item.$2);
            final path = await batch.prepare(item.$2, item.$1, (n) => packingName.value = n);
            files.add(await CrossFileConverters.convertFile(File(path)));
          }
        } catch (_) {
          final message = _canceled ? '已取消' : '准备失败，请检查权限和可用空间';
          await ref.notifier(sentProvider).add(message, [name], id: task, peer: peer, items: {});
          await notifyRelay('$message · $name');
          return;
        } finally {
          packingName.value = null;
        }
      }
      if (files.isEmpty || files.any((f) => !safeName(f.name))) return notifyRelay('发送失败，请选择可读取的文件');
      final results = <Map<String, dynamic>>[];
      final pending = targets.iterator;
      final failures = <String>[];
      final details = <String>[];
      Future<void> worker() async {
        while (pending.moveNext()) {
          final device = bound.firstWhere((d) => d.id == pending.current);
          final result = <String, dynamic>{'device': device.id, 'alias': device.alias};
          results.add(result);
          final error = await _send(device, files, details, result);
          result['error'] = error;
          if (error != null) {
            failures.add('${device.alias} · $error');
            if (targets.length > 1) await notifyRelay(failures.last);
          }
        }
      }

      await Future.wait([worker(), if (targets.length > 1) worker()]);
      final summary = report(targets.length, failures);
      await notifyRelay(failures.isEmpty && targets.length == 1 ? '$summary · ${bound.firstWhere((d) => d.id == targets.first).alias}' : summary);
      await ref
          .notifier(sentProvider)
          .add(summary, details, id: task, peer: peer, items: {for (final (i, f) in files.indexed) '$i/${f.name}': f.size}, results: results);
    } finally {
      try {
        await _batch?.dispose();
      } on FileSystemException {
        await notifyRelay('临时压缩包清理失败');
      }
      _batch = null;
      busy = false;
    }
  }

  Future<String?> _send(FavoriteDevice device, List<CrossFile> files, List<String> details, Map<String, dynamic> record) async {
    final saved = List<bool>.filled(files.length, false);
    record['saved'] = saved;
    if (_canceled || !ref.read(favoritesProvider).any((d) => d.id == device.id)) {
      final error = _canceled ? '已取消' : '绑定已撤销';
      details.add('${device.alias} · $error\n${files.map((f) => "未发送 · ${f.name}").join("\n")}');
      return error;
    }
    final online = ref.read(nearbyDevicesProvider).devices[device.fingerprint];
    final target = online != null && online.https && online.ip != null
        ? online
        : Device.empty.copyWith(
            alias: device.alias,
            ip: device.ip,
            port: device.port,
            https: true,
            fingerprint: device.fingerprint,
          );
    final sender = ref.notifier(sendProvider);
    final id = const Uuid().v4();
    final timer = Stopwatch()..start();
    String? error;
    try {
      await sender.startSession(target: target, files: files, background: true, relaySessionId: id);
      final result = ref.read(sendProvider)[id];
      final statuses = ref.read(fileTransferProvider).getStatuses(id).toList();
      if (result?.status != SessionStatus.finished || statuses.length != files.length || !statuses.every((s) => s == FileStatus.finished)) {
        error = switch (result?.status) {
          SessionStatus.recipientBusy => '设备忙碌',
          SessionStatus.declined => '接收端拒绝，请检查双向绑定',
          SessionStatus.canceledByReceiver || SessionStatus.canceledBySender || null => '已取消',
          _ => result?.remoteSessionId == null ? '离线或连接失败' : '保存结果未确认',
        };
      }
    } catch (_) {
      error = '文件读取、校验或传输失败';
    } finally {
      final s = ref.read(sendProvider)[id];
      final seconds = timer.elapsedMilliseconds / 1000;
      var bytes = 0;
      final names = <String>[];
      if (s != null) {
        for (final entry in s.files.entries) {
          final ok = ref.read(fileTransferProvider).getStatus(sessionId: id, fileId: entry.key) == FileStatus.finished;
          if (names.length < saved.length) saved[names.length] = ok;
          if (ok) bytes += entry.value.file.size;
          names.add('${ok ? "已保存" : "未确认"} · ${entry.value.file.fileName}');
        }
      }
      if (names.isEmpty) names.addAll(files.map((f) => '未发送 · ${f.name}'));
      final speed = seconds == 0 ? 0 : bytes / seconds / 1048576;
      details.add('${device.alias} · ${error ?? "成功"} · ${seconds.toStringAsFixed(1)} 秒 · ${speed.toStringAsFixed(2)} MB/s\n${names.join("\n")}');
      if (error == null) {
        sender.closeSession(id);
      } else {
        sender.cancelSession(id);
      }
    }
    return error;
  }
}
