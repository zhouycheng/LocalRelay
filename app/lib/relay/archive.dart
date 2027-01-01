import 'dart:io';

import 'package:localsend_app/relay/routes.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class MacBatch {
  Directory? _scratch;
  Process? _process;
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    _process?.kill();
  }

  Future<void> dispose() async {
    final scratch = _scratch;
    if (scratch != null && await scratch.exists()) await scratch.delete(recursive: true);
  }

  Future<String> prepare(String path, int index, void Function(String) packing) async {
    final source = p.normalize(path);
    final name = p.basename(source);
    if (_cancelled || !p.isAbsolute(source) || !safeName(name)) throw const FormatException();
    final type = await FileSystemEntity.type(source, followLinks: false);
    if (type == FileSystemEntityType.file) return source;
    if (type != FileSystemEntityType.directory || !safeName('$name.zip')) throw const FormatException();
    packing(name);
    if (_scratch == null) {
      final root = Directory(p.join((await getTemporaryDirectory()).path, 'LocalRelay-archives'));
      await root.create(recursive: true);
      await for (final item in root.list(followLinks: false)) {
        if (item is Directory && p.basename(item.path).startsWith('batch-') && DateTime.now().difference((await item.stat()).modified).inDays >= 1) {
          await item.delete(recursive: true);
        }
      }
      _scratch = await root.createTemp('batch-');
    }
    if (p.isWithin(await Directory(source).resolveSymbolicLinks(), await _scratch!.resolveSymbolicLinks())) {
      throw const FormatException();
    }
    final dir = await Directory(p.join(_scratch!.path, '$index')).create();
    final zip = File(p.join(dir.path, '$name.zip'));
    final job = _process = await Process.start('/usr/bin/ditto', ['-c', '-k', '--keepParent', source, zip.path]);
    if (_cancelled) job.kill();
    final (code, _, _) = await (job.exitCode, job.stdout.drain<void>(), job.stderr.drain<void>()).wait;
    _process = null;
    if (_cancelled || code != 0 || await zip.length() == 0) throw const FileSystemException();
    return zip.path;
  }
}
