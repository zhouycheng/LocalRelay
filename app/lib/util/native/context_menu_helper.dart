import 'dart:io';

import 'package:localsend_app/relay/routes.dart';
import 'package:logging/logging.dart';

final _logger = Logger('ContextMenuHelper');

File _shortcut(ShareAction action) => File('${Platform.environment["APPDATA"]}/Microsoft/Windows/SendTo/LocalRelay - ${action.label}.lnk');

Future<bool> enableContextMenu() async {
  if (!Platform.isWindows) return false;
  try {
    for (final action in ShareAction.values) {
      const script = r'''
$ErrorActionPreference = 'Stop'
$shell = New-Object -ComObject WScript.Shell
foreach ($old in '发给默认设备','发给预发列表') {
  $path = Join-Path (Split-Path $env:RELAY_LINK) "LocalRelay - $old.lnk"
  if ((Test-Path -LiteralPath $path) -and $shell.CreateShortcut($path).TargetPath -eq $env:RELAY_EXE) { Remove-Item -LiteralPath $path }
}
$shortcut = $shell.CreateShortcut($env:RELAY_LINK)
$shortcut.TargetPath = $env:RELAY_EXE
$shortcut.Arguments = $env:RELAY_ACTION
$shortcut.Save()
''';
      final result = await Process.run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-Command', script],
        environment: {
          'RELAY_LINK': _shortcut(action).absolute.path.replaceAll('/', r'\'),
          'RELAY_EXE': Platform.resolvedExecutable,
          'RELAY_ACTION': action.flag,
        },
      );
      if (result.exitCode != 0) throw ProcessException('powershell', [], result.stderr.toString(), result.exitCode);
    }
    return await isContextMenuEnabled();
  } on Exception catch (e) {
    _logger.warning('Unable to register SendTo commands', e);
    return false;
  }
}

Future<bool> disableContextMenu() async {
  if (!Platform.isWindows) return false;
  try {
    for (final action in ShareAction.values) {
      final file = _shortcut(action);
      if (await file.exists()) await file.delete();
    }
    return true;
  } on FileSystemException catch (e) {
    _logger.warning('Unable to remove SendTo commands', e);
    return false;
  }
}

Future<bool> isContextMenuEnabled() async {
  if (!Platform.isWindows) return false;
  for (final action in ShareAction.values) {
    if (!await _shortcut(action).exists()) return false;
  }
  return true;
}
