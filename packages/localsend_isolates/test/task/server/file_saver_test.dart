import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/src/task/server/file_saver.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() {
    RustLib.initMock(api: _MockRustLibApi());
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('file_saver_test');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Future<String> digest(String parentDirectory, String fileName) async {
    final (path, _, _) = await digestFilePathAndPrepareDirectory(
      parentDirectory: parentDirectory,
      fileName: fileName,
      createdDirectories: {},
    );
    return path;
  }

  group('gallery routing', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const gallery = MethodChannel('gal');
    const android = MethodChannel('org.localsend.localsend_app/localsend');
    tearDown(() {
      messenger.setMockMethodCallHandler(gallery, null);
      messenger.setMockMethodCallHandler(android, null);
    });

    Future<(bool, String?)> save(File source, String destination, {bool image = true}) => saveCachedFileToGallery(
      cachedPath: source.path,
      destinationDirectory: destination,
      fileName: p.basename(source.path),
      isImage: image,
      createdDirectories: {},
    );

    test('images and videos go to the gallery separately, with a custom folder selected', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(gallery, (call) async {
        if (call.method == 'requestPermission') return true;
        calls.add(call.method);
        expect(File(call.arguments['path'] as String).readAsStringSync(), 'received');
        return null;
      });
      const folder = 'content://com.android.externalstorage.documents/tree/primary%3ADocuments';
      for (final name in ['photo.jpg', 'clip.mp4']) {
        final target = await prepareFileSaveTarget(
          destinationDirectory: folder,
          cacheDirectory: tempDir.path,
          fileName: name,
          saveToGallery: true,
          androidSdkInt: 35,
          createdDirectories: {},
        );
        final source = File(target.path!)..writeAsStringSync('received');
        expect(await save(source, folder, image: name.endsWith('.jpg')), (true, null));
        expect(source.existsSync(), isFalse);
      }
      expect(calls, ['putImage', 'putVideo']);
    });

    test('a gallery refusal preserves an existing file and saves a new copy', () async {
      messenger.setMockMethodCallHandler(gallery, (call) async => throw PlatformException(code: 'PERMISSION_DENIED'));
      final existing = File(p.join(tempDir.path, 'photo.jpg'))..writeAsStringSync('original');
      final source = File(p.join(tempDir.path, 'cache', 'photo.jpg'))
        ..createSync(recursive: true)
        ..writeAsStringSync('received');
      final (saved, path) = await save(source, tempDir.path);
      expect(saved, isFalse);
      expect(File(path!).readAsStringSync(), 'received');
      expect(existing.readAsStringSync(), 'original');
      expect(source.existsSync(), isFalse);
    });

    test('SAF fallback retains the cache until the provider succeeds', () async {
      const folder = 'content://com.android.externalstorage.documents/tree/primary%3ADocuments';
      final source = File(p.join(tempDir.path, 'photo.jpg'))..writeAsStringSync('received');
      messenger.setMockMethodCallHandler(gallery, (call) async => throw PlatformException(code: 'NOT_SUPPORTED_FORMAT'));
      messenger.setMockMethodCallHandler(android, (call) async => throw PlatformException(code: 'COPY_FAILED'));
      await expectLater(save(source, folder), throwsA(isA<PlatformException>()));
      expect(source.existsSync(), isTrue);
      messenger.setMockMethodCallHandler(android, (call) async {
        expect(call.method, 'createFile');
        expect(call.arguments['cachedPath'], source.path);
        expect(call.arguments['fileName'], 'photo.jpg');
        return 'content://test/saved';
      });
      expect(await save(source, folder), (false, 'content://test/saved'));
      expect(source.existsSync(), isFalse);
    });
  });

  test('creates the destination directory when it does not exist', () async {
    final destination = p.join(tempDir.path, 'gone');
    final path = await digest(destination, 'file.txt');

    expect(Directory(destination).existsSync(), isTrue);
    expect(path, p.join(destination, 'file.txt'));
  });

  test('creates the sub-directories of a folder transfer', () async {
    final path = await digest(tempDir.path, p.join('outer', 'inner', 'file.txt'));

    expect(Directory(p.join(tempDir.path, 'outer', 'inner')).existsSync(), isTrue);
    expect(path, p.join(tempDir.path, 'outer', 'inner', 'file.txt'));
  });

  test('keeps an existing directory and its content', () async {
    File(p.join(tempDir.path, 'file.txt')).writeAsStringSync('hello');

    final path = await digest(tempDir.path, 'file.txt');

    expect(path, p.join(tempDir.path, 'file (2).txt'));
    expect(File(p.join(tempDir.path, 'file.txt')).readAsStringSync(), 'hello');
  });

  test('reserves distinct paths for concurrent files with the same name', () async {
    final reserved = <String>{};
    final paths = await Future.wait(
      List.generate(2, (_) async {
        final (path, _, _) = await digestFilePathAndPrepareDirectory(
          parentDirectory: tempDir.path,
          fileName: 'photo.jpg',
          createdDirectories: {},
          reservedPaths: reserved,
        );
        return p.basename(path);
      }),
    );
    expect(paths, unorderedEquals(['photo.jpg', 'photo (2).jpg']));
    expect(tempDir.listSync(), isEmpty);
  });

  test('still rejects path traversal', () async {
    await expectLater(
      digest(tempDir.path, p.join('..', 'escaped', 'file.txt')),
      throwsA('Path traversal detected'),
    );
  });

  test('saves under an alternative name when a directory occupies the incoming name', () async {
    final existingDirectory = Directory(p.join(tempDir.path, 'file.txt'))..createSync();
    final existingContent = File(p.join(existingDirectory.path, 'keep.txt'))..writeAsStringSync('keep');
    final existingFile = File(p.join(tempDir.path, 'file (2).txt'))..writeAsStringSync('existing');

    final path = await digest(tempDir.path, 'file.txt');
    await File(path).writeAsString('received');

    expect(path, p.join(tempDir.path, 'file (3).txt'));
    expect(File(path).readAsStringSync(), 'received');
    expect(existingContent.readAsStringSync(), 'keep');
    expect(existingFile.readAsStringSync(), 'existing');
  });
}

/// The sanitizer lives in the Rust library, which is not loaded in unit tests.
class _MockRustLibApi implements RustLibApi {
  @override
  String crateApiFilenameSanitizeFileName({required String name}) => name;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Not mocked: ${invocation.memberName}');
}
