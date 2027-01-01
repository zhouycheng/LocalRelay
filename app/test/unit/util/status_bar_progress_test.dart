import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/util/native/macos_channel.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_status.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:test/test.dart';

void main() {
  test('menu bar combines active bytes and restores idle only after both directions stop', () {
    FileDto file(String id, int size) =>
        FileDto(id: id, fileName: id, size: size, fileType: FileType.other, hash: null, preview: null, metadata: null);
    final transfers = FileTransferNotifier();
    final send = ('send', [file('a', 100), file('b', 500)]);
    final receive = ('receive', [file('a', 300)]);
    expect(statusBarPercent(transfers, [send]), 0);
    transfers.setStatus(sessionId: 'send', fileId: 'b', status: FileStatus.skipped);
    transfers.setStatus(sessionId: 'send', fileId: 'a', status: FileStatus.finished);
    transfers.setProgress(sessionId: 'receive', fileId: 'a', progress: 0.6);
    expect(statusBarPercent(transfers, [send, receive]), 70);
    expect(statusBarPercent(transfers, [receive]), 60);
    expect(statusBarPercent(transfers, []), isNull);
  });
}
