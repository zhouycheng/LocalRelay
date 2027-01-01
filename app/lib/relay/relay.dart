import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/relay/archive.dart';
import 'package:localsend_app/relay/routes.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';

import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_status.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_isolates/rust/api/model.dart' as model;
import 'package:localsend_isolates/util/file_size_helper.dart';
import 'package:localsend_isolates/util/rust.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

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
    List<dynamic>? media,
    List<Map<String, dynamic>> results = const [],
  }) async {
    final expired = state.length >= 100 ? state.last : null;
    state = [
      jsonEncode({
        'media': ?media,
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
    if (await ref.read(persistenceProvider).setSentHistory(state) && expired != null && Platform.isAndroid) {
      try {
        for (final pair in jsonDecode(expired)['media'] ?? []) {
          final path = pair?[1] as String?;
          if (path != null && RegExp(r'/no_backup/lr-[a-f0-9-]{36}\.jpg$').hasMatch(path)) await File(path).delete();
        }
      } catch (_) {
        debugPrint('历史缩略图清理失败');
      }
    }
  }
}

class Relay extends Notifier<Routes> {
  bool busy = false;
  Timer? polling;
  PhotoWindow window = PhotoWindow();
  Future<void>? probing;
  final reachable = ValueNotifier<String?>(null);
  final cameraStatus = ValueNotifier<String?>(null);

  int now() => DateTime.now().millisecondsSinceEpoch;
  void monitor() {
    polling?.cancel();
    polling = null;
    window = PhotoWindow();
    cameraStatus.value = null;
    if (!Platform.isAndroid || state.camera == null) return;
    polling = Timer.periodic(const Duration(milliseconds: 1400), (_) => probe());
    unawaited(probe());
  }

  Device? verified;
  int lastAnnouncement = 0;
  int _network = 0;

  void cameraNetworkChanged() {
    _network++;
    window.offline(now());
    reachable.value = null;
    if (polling != null) unawaited(probe());
  }

  Future<Device> connect(FavoriteDevice device) async {
    final me = ref.read(deviceFullInfoProvider);
    final found = ref.read(nearbyDevicesProvider).devices[device.fingerprint];
    final addresses = <(String, int)>{
      if (verified?.fingerprint == device.fingerprint) (verified!.ip!, verified!.port),
      (device.ip, device.port),
      if (found != null && found.https && found.ip != null) (found.ip!, found.port),
      for (final channel in found?.channels.whereType<HttpChannel>() ?? const <HttpChannel>[])
        if (channel.https) (channel.host, channel.port),
    }..removeWhere((a) => a.$1.isEmpty);
    if (addresses.isEmpty) throw StateError('没有设备地址');
    final client = ref.read(httpProvider).probeFor(device.fingerprint);
    final winner = Completer<Device>();
    final probes = addresses.take(reachable.value == device.id && verified?.fingerprint == device.fingerprint ? 1 : 6).toList();
    var remaining = probes.length;
    for (final (host, port) in probes) {
      unawaited(() async {
        try {
          await client.register(
            protocol: model.ProtocolType.https,
            ip: host,
            port: port,
            payload: model.RegisterDto(
              alias: me.alias,
              version: me.version,
              deviceModel: me.deviceModel,
              deviceType: me.deviceType.toRust(),
              token: me.fingerprint,
              port: me.port,
              protocol: model.ProtocolType.https,
              hasWebInterface: me.download,
            ),
          );
          if (!winner.isCompleted) {
            winner.complete(Device.empty.copyWith(alias: device.alias, ip: host, port: port, https: true, fingerprint: device.fingerprint));
          }
        } catch (e) {
          if (--remaining == 0 && !winner.isCompleted) winner.completeError(e);
        }
      }());
    }
    return winner.future;
  }

  Future<void> probe() => probing ??= _probe().whenComplete(() => probing = null);

  Future<void> _probe() async {
    final device = ref.read(favoritesProvider).singleOrNull;
    if (device == null) return;
    final generation = polling;
    final network = _network;
    try {
      final target = await connect(device);
      if (generation != polling || network != _network) return;
      if (ref.read(favoritesProvider).singleOrNull?.id != device.id) return;
      verified = target;
      reachable.value = device.id;
      if (state.camera != device.id) return;
      final pending = window.pending.isNotEmpty;
      window.online(now());
      if (Platform.isAndroid) {
        unawaited(nativeRelay.invokeMethod<void>('cameraOnline', [window.since, window.last]).catchError((Object _) {}));
      }
      if (pending && window.ready.isEmpty) cameraStatus.value = '连接中断，已跳过';
      unawaited(drain());
    } catch (_) {
      if (generation == polling && network == _network) {
        reachable.value = null;
        final pending = window.pending.isNotEmpty;
        window.missed(now());
        if (pending) cameraStatus.value = window.pending.isEmpty ? '拍摄时未确认连接，已跳过' : '正在重新确认电脑连接';
        if (device.ip.isNotEmpty && now() - lastAnnouncement >= 10000) {
          lastAnnouncement = now();
          ref.redux(nearbyDevicesProvider).dispatch(StartMulticastScan());
        }
      }
    }
  }

  void photo(List args) {
    final time = args[2] as int;
    if (args[0] != state.camera) return;
    final accepted = window.capture(args[1] as String, time, now());
    cameraStatus.value = accepted ? '正在确认连接' : '拍摄时未确认连接，已跳过';
    if (accepted) {
      if (window.pending.isNotEmpty || !window.canSend(now())) unawaited(probe());
      unawaited(drain());
    }
  }

  bool draining = false;
  Future<void> drain() async {
    if (draining || busy) return;
    draining = true;
    try {
      while (window.ready.isNotEmpty && !busy && window.canSend(now())) {
        final target = state.camera;
        final (path, deadline, taken) = window.ready.first;
        if (target == null) return;
        final task = photoTaskId(target, path, taken);
        if ((deadline != null && now() >= deadline) || ref.read(sentProvider).any((entry) => entry.contains('"id":"$task"'))) {
          window.ready.removeAt(0);
          continue;
        }
        final current = window;
        try {
          final f = await CrossFileConverters.convertFile(File(path));
          if (current != window || busy || !window.canSend(now()) || window.ready.firstOrNull?.$1 != path) return;
          final expires = window.ready.removeAt(0).$2;
          if (expires != null && now() >= expires) continue;
          cameraStatus.value = '正在准备照片';
          await share(ShareAction.single, [f], recipient: target, cameraTask: task, deadline: expires);
        } catch (_) {
          if (current == window && window.ready.firstOrNull?.$1 == path) window.ready.removeAt(0);
          cameraStatus.value = '照片读取失败，请检查权限';
          await notifyRelay('照片发送失败，请检查读取权限');
        }
      }
    } finally {
      draining = false;
    }
  }

  Completer<void>? pause;
  int lastUpdate = 0;
  String? batchId;
  void progress(String name, List<int> active, int count, int bytes, int total) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - lastUpdate < 300 && bytes != total && active.isNotEmpty) return;
    lastUpdate = now;
    final percent = total == 0 ? 0 : (100 * bytes / total).floor().clamp(0, 100);
    if (draining) cameraStatus.value = bytes == total ? '正在确认保存' : '正在发送 · $percent%';
    final index = active.isEmpty ? (bytes == total ? '等待确认' : '处理中') : '第 ${active.join("、")} 项';
    unawaited(
      nativeRelay
          .invokeMethod<void>('progress', [
            batchId,
            '$name · $index，共 $count 项 · $percent%\n${bytes.asReadableFileSize} / ${total.asReadableFileSize}',
            percent,
          ])
          .catchError((Object _) {}),
    );
  }

  void resume() {
    pause?.complete();
    pause = null;
  }

  Future<void> waitForResume() async {
    if (pause != null) await pause!.future;
  }

  MacBatch? _batch;
  bool _canceled = false;

  void cancelSending() {
    if (draining) {
      window.ready.clear();
      window.pending.clear();
    }
    resume();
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
      final changed = state.camera != next.camera;
      state = next;
      if (changed && Platform.isAndroid) {
        resume();
        monitor();
        try {
          await nativeRelay.invokeMethod<void>('watch', next.camera != null);
        } catch (_) {
          await notifyRelay('请重新打开应用启用直传');
        }
      }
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

  Future<void> share(
    ShareAction? action,
    List<CrossFile> files, {
    List<String>? paths,
    String? recipient,
    String? cameraTask,
    int? deadline,
  }) async {
    if (busy) return notifyRelay('正在发送，请稍后重新分享');
    busy = true;
    _canceled = false;
    final automatic = cameraTask != null;
    final task = cameraTask ?? const Uuid().v4();
    batchId = task;
    lastUpdate = 0;
    try {
      final bound = ref.read(favoritesProvider);
      final device = bound.singleOrNull;
      if (device == null) return notifyRelay('请在 LocalRelay 中先绑定设备');
      if (recipient != null && recipient != device.id) return notifyRelay('原设备已解除配对');
      final peer = device.alias;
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
      final details = <String>[];
      final result = <String, dynamic>{'device': device.id, 'alias': device.alias};
      results.add(result);
      var error = await _send(device, files, details, result, photoId: automatic ? 'lr1-$task' : null);
      if (automatic && error != null) {
        final expires = deadline ?? now() + PhotoWindow.retryLimit;
        bool verify = false;
        while (!_canceled && state.camera == device.id && now() < expires && ['离线或连接失败', '设备忙碌', '保存结果未确认'].contains(error)) {
          verify = verify || error == '保存结果未确认';
          final remaining = (expires - now()) ~/ 1000;
          final retry = switch (error) {
            '设备忙碌' => '电脑忙碌，稍后重试',
            '保存结果未确认' => '正在核实保存结果',
            _ => '正在重新连接',
          };
          cameraStatus.value = '$retry · 剩余 $remaining 秒';
          unawaited(nativeRelay.invokeMethod<void>('progress', [batchId, cameraStatus.value, 0]).catchError((Object _) {}));
          await Future<void>.delayed(const Duration(seconds: 2));
          if (now() >= expires || state.camera != device.id || _canceled) break;
          if (!window.canSend(now())) continue;
          await waitForResume();
          if (now() >= expires || state.camera != device.id || _canceled) break;
          details.clear();
          error = await _send(device, files, details, result, photoId: verify ? 'lr2-$task' : 'lr1-$task');
        }
        if (_canceled) error = '已取消';
        if (verify && error != null && !_canceled) error = '待确认';
      }
      if (automatic) cameraStatus.value = error ?? '最近一张照片已发送';
      result['error'] = error;
      final summary = error == null ? '发送成功 · ${files.length} 项' : '发送失败 · $error';
      await notifyRelay('$summary · $peer');
      List<dynamic>? media;
      if (Platform.isAndroid) {
        try {
          media = await nativeRelay.invokeListMethod<dynamic>('history', files.map((f) => f.path).toList());
        } catch (_) {
          debugPrint('缩略图生成失败');
        }
      }
      await ref
          .notifier(sentProvider)
          .add(
            summary,
            details,
            media: media,
            id: task,
            peer: peer,
            items: {for (final (i, f) in files.indexed) '$i/${f.name}': f.size},
            results: results,
          );
    } finally {
      try {
        await _batch?.dispose();
      } on FileSystemException {
        await notifyRelay('临时压缩包清理失败');
      }
      _batch = null;
      if (automatic && (window.ready.isNotEmpty || window.pending.isNotEmpty)) await waitForResume();
      resume();
      batchId = null;
      busy = false;
      if (Platform.isAndroid) await nativeRelay.invokeMethod<void>('finishProgress');
    }
  }

  Future<String?> _send(FavoriteDevice device, List<CrossFile> files, List<String> details, Map<String, dynamic> record, {String? photoId}) async {
    final saved = List<bool>.filled(files.length, false);
    record['saved'] = saved;
    if (_canceled || !ref.read(favoritesProvider).any((d) => d.id == device.id)) {
      final error = _canceled ? '已取消' : '绑定已撤销';
      details.add('${device.alias} · $error\n${files.map((f) => "未发送 · ${f.name}").join("\n")}');
      return error;
    }
    if (reachable.value != device.id || verified?.fingerprint != device.fingerprint) await probe();
    if (_canceled || ref.read(favoritesProvider).singleOrNull?.id != device.id) return '已取消';
    final target = verified?.fingerprint == device.fingerprint
        ? verified!
        : Device.empty.copyWith(alias: device.alias, ip: device.ip, port: device.port, https: true, fingerprint: device.fingerprint);
    final sender = ref.notifier(sendProvider);
    final id = const Uuid().v4();
    final timer = Stopwatch()..start();
    String? error;
    try {
      if (photoId != null) cameraStatus.value = photoId.startsWith('lr2-') ? '正在核实保存结果' : '正在连接电脑';
      await sender.startSession(target: target, files: files, background: true, relaySessionId: id, photoId: photoId);
      final result = ref.read(sendProvider)[id];
      final statuses = ref.read(fileTransferProvider).getStatuses(id).toList();
      if (result?.status != SessionStatus.finished || statuses.length != files.length || !statuses.every((s) => s == FileStatus.finished)) {
        error = switch (result?.status) {
          SessionStatus.recipientBusy => '设备忙碌',
          SessionStatus.declined => '对方未接收，请检查接收通知和绑定',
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
        record['hashes'] = [for (final f in s.files.values) f.file.hash];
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
