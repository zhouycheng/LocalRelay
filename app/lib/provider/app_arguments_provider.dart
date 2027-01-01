import 'dart:convert';
import 'dart:io';

import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/relay/relay.dart';
import 'package:localsend_app/relay/routes.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:share_handler/share_handler.dart';

final appArgumentsProvider = Provider((ref) => <String>[], debugLabel: 'appArgumentsProvider');

class HandleAppStartArgumentsAction extends AsyncGlobalAction {
  final List<String> args;
  final SharedMedia? media;
  HandleAppStartArgumentsAction({this.args = const [], this.media});

  @override
  Future<void> reduce() async {
    if (args.isEmpty && media == null) return;
    final files = <CrossFile>[];
    final action = media == null ? ShareAction.parse(args.firstOrNull) : null;
    Future<void> attachments(SharedMedia payload) async {
      for (final item in payload.attachments ?? <SharedAttachment>[]) {
        if (item == null) throw const FormatException();
        files.add(await CrossFileConverters.convertSharedAttachment(item));
      }
    }

    try {
      if (media != null) {
        await attachments(media!);
      } else if (args.first == '--share' && args.length == 2) {
        await attachments(SharedMedia.decode(jsonDecode(args.last)));
      } else {
        final paths = args.skip(action == null ? 0 : 1).where((path) => !path.startsWith('-')).toList();
        if (Platform.isMacOS && paths.isNotEmpty) {
          await ref.notifier(relayProvider).share(action, files, paths: paths);
          return;
        }
        for (final path in paths) {
          files.add(await CrossFileConverters.convertFile(File(path)));
        }
        if (files.isEmpty) return;
      }
    } catch (_) {
      Logger('Share').warning('Could not read the shared files.');
      await notifyRelay('发送失败，文件读取权限已失效或文件不可用');
      return;
    }
    Logger('Share').info('Starting ${action?.name ?? "chooser"} for ${files.length} files.');
    await ref.notifier(relayProvider).share(action, files);
  }
}
