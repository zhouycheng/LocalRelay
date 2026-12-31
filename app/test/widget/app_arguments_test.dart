import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/provider/app_arguments_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/relay/relay.dart';
import 'package:localsend_app/relay/routes.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:refena_flutter/addons.dart';
import 'package:refena_flutter/refena_flutter.dart';

class _Prefs extends Fake implements PersistenceService {}

class _Relay extends Relay {
  @override
  Routes init() => const Routes(primary: 'mac', group: {'mac', 'pc'});
}

void main() {
  late RefenaContainer ref;
  Future<void> mount(WidgetTester tester) async {
    for (final channel in [nativeRelay, const MethodChannel('main-delegate-channel')]) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async => null);
    }
    ref = RefenaContainer(
      overrides: [
        relayProvider.overrideWithNotifier((_) => _Relay()),
        favoritesProvider.overrideWithInitialState(
          notifier: (_) => FavoritesService(_Prefs()),
          initialState: [
            for (final name in ['mac', 'pc']) FavoriteDevice(id: name, alias: name, ip: '', port: 1, fingerprint: name),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ref.read(navigationProvider).key,
        home: const Scaffold(body: Text('绑定设备')),
      ),
    );
  }

  testWidgets('a hidden launch does not start a transfer', (tester) async {
    await mount(tester);
    await ref.global.dispatchAsync(HandleAppStartArgumentsAction(args: ['--hidden']));
    await tester.pumpAndSettle();
    expect(find.byType(SimpleDialog), findsNothing);
    expect(find.text('绑定设备'), findsOneWidget);
  });

  testWidgets('a generic share offers both actions and can be cancelled', (tester) async {
    await mount(tester);
    final relay = ref.notifier(relayProvider);
    final request = relay.share(null, [
      const CrossFile(
        name: 'a.png',
        fileType: FileType.image,
        size: 1,
        thumbnail: null,
        asset: null,
        path: null,
        bytes: [1],
        lastModified: null,
        lastAccessed: null,
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('发给默认设备'), findsOneWidget);
    expect(find.text('mac'), findsOneWidget);
    expect(find.text('发给预发列表'), findsOneWidget);
    expect(find.text('2 台设备'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await request;
    expect(relay.busy, isFalse);
    expect(find.text('绑定设备'), findsOneWidget);
  });

  testWidgets('a failed handoff preserves the existing dialog', (tester) async {
    await mount(tester);
    final navigator = ref.read(navigationProvider).key.currentState!;
    final dialog = showDialog<void>(
      context: navigator.overlay!.context,
      builder: (_) => const AlertDialog(title: Text('已有对话框')),
    );
    await tester.pumpAndSettle();
    await ref.global.dispatchAsync(HandleAppStartArgumentsAction(args: ['--share', '{']));
    expect(find.text('已有对话框'), findsOneWidget);
    expect(ref.notifier(relayProvider).busy, isFalse);
    navigator.pop();
    await tester.pumpAndSettle();
    await dialog;
  });
}
