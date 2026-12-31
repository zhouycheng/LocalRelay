import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/logging/discovery_logs_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/relay/dashboard.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/stored_security_context.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  String get alias => '工作室 Mac';
}

class _Config extends SettingsService {
  _Config(super.persistence);
  @override
  SettingsState init() => _Settings();
}

class _Isolates extends Fake implements IsolateController {}

class _Prefs extends MockPersistenceService {
  @override
  String getRelaySettings() => jsonEncode({
    'primary': '随身手机',
    'group': ['工作电脑'],
  });
  @override
  Future<bool> setRelaySettings(String value) async => true;
  @override
  List<String> getSentHistory() {
    final now = DateTime.now();
    return [
      jsonEncode({
        'at': now.toIso8601String(),
        'summary': '部分成功 · 1/2 台',
        'peer': '预发列表',
        'items': {'0/IMG_1042.jpg': 2000000, '1/测试图片.jpg': 3050000},
        'details': ['随身手机 · 已保存', '工作电脑 · 离线'],
      }),
      jsonEncode({
        'at': now.subtract(const Duration(days: 1)).toIso8601String(),
        'summary': '旧版记录',
        'details': ['旧版详情'],
      }),
      jsonEncode({
        'at': now.toIso8601String(),
        'summary': '已保存',
        'peer': '工作电脑',
        'incoming': true,
        'items': {'0/项目方案.pdf': 1640000},
        'details': ['已保存'],
      }),
      jsonEncode({
        'at': now.toIso8601String(),
        'summary': '发送成功',
        'peer': '随身手机',
        'items': {'0/${'现场照片' * 15}.jpg': 1940000},
        'details': ['已保存'],
      }),
    ];
  }
}

void main() {
  for (final width in [820, 390, 320]) {
    testWidgets('device routes and history at width $width', (tester) async {
      final prefs = _Prefs();
      when(prefs.getFavorites()).thenReturn([
        for (final name in ['随身手机', '工作电脑', '客厅平板']) FavoriteDevice(id: name, alias: name, ip: '', port: 43444, fingerprint: name * 16),
      ]);
      when(prefs.getSecurityContext()).thenReturn(StoredSecurityContext(privateKey: '', publicKey: '', certificate: '', certificateHash: 'A' * 64));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), width == 820 ? 540 : 830);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        RefenaScope(
          overrides: [
            persistenceProvider.overrideWithValue(prefs),
            settingsProvider.overrideWithNotifier((_) => _Config(prefs)),
            nearbyDevicesProvider.overrideWithNotifier(
              (ref) => NearbyDevicesService(
                isolateController: _Isolates(),
                favoriteService: ref.notifier(favoritesProvider),
                discoveryLogs: DiscoveryLogger(),
              ),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(brightness: width == 320 ? Brightness.light : Brightness.dark),
            home: MediaQuery(
              data: MediaQueryData(size: tester.view.physicalSize, textScaler: TextScaler.linear(width == 320 ? 1.6 : 1)),
              child: const Dashboard(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('二维码'), findsOneWidget);
      expect(find.text('预发列表'), findsNothing);
      await tester.tap(width == 820 ? find.text('预发').first : find.byTooltip('预发').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('预发 2'), findsOneWidget);
      await tester.tap(find.text('传输记录'));
      await tester.pumpAndSettle();
      expect(find.text('二维码'), findsNothing);
      expect(find.text('旧版记录'), findsOneWidget);
      await tester.tap(find.textContaining('IMG_1042'));
      await tester.pumpAndSettle();
      expect(find.textContaining('工作电脑 · 离线'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
