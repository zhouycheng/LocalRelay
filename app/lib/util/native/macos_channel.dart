import 'dart:async';

import 'package:flutter/services.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/relay/relay.dart';
import 'package:localsend_app/util/native/taskbar_helper.dart';
import 'package:localsend_app/util/native/tray_helper.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_status.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:refena_flutter/refena_flutter.dart';

const _methodChannel = MethodChannel('main-delegate-channel');

Future<bool> restoreWindowFrame() async {
  return await _methodChannel.invokeMethod<bool>('restoreWindowFrame') ?? false;
}

Future<void> configureWindowFrameAutosave({required bool enabled}) async {
  await _methodChannel.invokeMethod('configureWindowFrameAutosave', {
    'enabled': enabled,
  });
}

Future<void> setupStatusBar() async {
  await _methodChannel.invokeMethod('setupStatusBar', {
    'open': t.tray.open,
    'quit': t.tray.close,
  });
}

final statusBarProgressProvider = ViewProvider<int?>((ref) {
  final sends = ref.watch(sendProvider).values;
  final receive = ref.watch(serverProvider)?.session;
  final transfers = ref.watch(fileTransferProvider);
  return statusBarPercent(transfers, [
    for (final send in sends)
      if (send.status == SessionStatus.sending) (send.sessionId, send.files.values.map((f) => f.file)),
    if (receive != null && receive.status == SessionStatus.sending) (receive.sessionId, receive.files.values.map((f) => f.file)),
  ]);
});

int? statusBarPercent(FileTransferNotifier transfers, List<(String, Iterable<FileDto>)> sessions) {
  if (sessions.isEmpty) return null;
  var total = 0;
  var done = 0;
  for (final (id, files) in sessions) {
    for (final file in files) {
      final status = transfers.getStatus(sessionId: id, fileId: file.id);
      if (status == FileStatus.skipped) continue;
      total += file.size;
      done += status == FileStatus.finished ? file.size : (file.size * transfers.getProgress(sessionId: id, fileId: file.id)).round();
    }
  }
  return total == 0 ? 0 : (done / total * 100).floor().clamp(0, 100);
}

Future<void> updateStatusBarProgress(int? percent) => _methodChannel.invokeMethod<void>('updateStatusBarProgress', percent);

Future<void> removeExistingDestinationAccess() async {
  await _methodChannel.invokeMethod('removeExistingDestinationAccess');
}

Future<void> persistDestinationFolderAccess(String path) async {
  await _methodChannel.invokeMethod('persistDestinationFolderAccess', path);
}

Future<void> updateDockProgress(double progress) async {
  await _methodChannel.invokeMethod('updateDockProgress', progress);
}

Future<void> setLaunchAtLogin(bool value) async {
  await _methodChannel.invokeMethod('setLaunchAtLogin', value);
}

Future<bool> getLaunchAtLogin() async {
  return await _methodChannel.invokeMethod('getLaunchAtLogin');
}

Future<void> setLaunchAtLoginMinimized(bool value) async {
  await _methodChannel.invokeMethod('setLaunchAtLoginMinimized', value);
}

Future<bool> getLaunchAtLoginMinimized() async {
  return await _methodChannel.invokeMethod('getLaunchAtLoginMinimized');
}

Future<bool> isLaunchedAsLoginItem() async {
  return await _methodChannel.invokeMethod('isLaunchedAsLoginItem');
}

Future<void> setDockIcon(TaskbarIcon icon) async {
  await _methodChannel.invokeMethod('setDockIcon', icon.index);
}

Future<bool> isReduceMotionEnabledMacOs() async {
  return await _methodChannel.invokeMethod('isReduceMotionEnabled') ?? false;
}

Future<void> openFirewallSettings() async {
  await _methodChannel.invokeMethod('openFirewallSettings');
}

// This happens:
/// - on macOS when text is dropped onto the app Dock icon
/// - on macOS when text is dropped onto the app menu bar icon
/// - on macOS when text\web link are shared to the app using the share extension (i.e. the system share menu)
final _pendingFilesStreamController = StreamController<List<String>>.broadcast();
Stream<List<String>> get pendingFilesStream => _pendingFilesStreamController.stream;

/// This happens:
/// - on macOS when text is dropped onto the app Dock icon
/// - on macOS when text is dropped onto the app menu bar icon
/// - on macOS when text\web link are shared to the app using the share extension (i.e. the system share menu)
final _pendingStringsStreamController = StreamController<List<String>>.broadcast();
Stream<List<String>> get pendingStringsStream => _pendingStringsStreamController.stream;

/// Sets up the method call handler.
/// Any call from swift native code is dropped until this method is called.
Future<void> setupMethodCallHandler() async {
  _methodChannel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'shareFailed':
        await notifyRelay('发送失败，请检查文件读取权限');
        break;
      case 'onPendingFiles':
        _pendingFilesStreamController.add((call.arguments as List).cast<String>());
        break;
      case 'onPendingStrings':
        _pendingStringsStreamController.add((call.arguments as List).cast<String>());
        break;
      case 'showLocalRelayFromMenuBar':
        await showFromTray();
        break;
    }
  });

  await _methodChannel.invokeMethod('methodChannelInitialized');
}
