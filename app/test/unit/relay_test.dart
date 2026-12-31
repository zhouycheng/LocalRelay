import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/relay/routes.dart';

void main() {
  const bound = ['mac', 'pc', 'tablet'];
  const routes = Routes(primary: 'mac', group: {'mac', 'pc'});
  test('single and group are independent, unique and restricted to paired devices', () {
    expect(routes.targets(ShareAction.single, bound), ['mac']);
    expect(routes.targets(ShareAction.group, [...bound, 'mac']), ['mac', 'pc']);
    expect(routes.targets(ShareAction.group, ['pc']), ['pc']);
    expect(routes.update(toggle: 'mac').targets(ShareAction.group, bound), ['pc']);
    expect(routes.update(toggle: 'mac').targets(ShareAction.single, bound), ['mac']);
    expect(const Routes().targets(ShareAction.single, bound), isEmpty);
    expect(const Routes().targets(ShareAction.group, bound), isEmpty);
  });

  test('revocation and clipboard settings survive restart', () {
    final saved = routes.update(remove: 'mac', copy: true, usePanel: true);
    final restored = Routes.fromJson(jsonDecode(jsonEncode(saved.toJson())) as Map<String, dynamic>);
    expect(restored.primary, isNull);
    expect(restored.group, {'pc'});
    expect(restored.compact, isTrue);
    expect(restored.copyImage, isTrue);
    expect(routes.copyImage, isFalse);
  });

  test('shares are explicit and partial results stay visible', () {
    expect(ShareAction.parse(null), isNull);
    expect(ShareAction.parse('--share'), isNull);
    for (final action in ShareAction.values) {
      expect(ShareAction.parse(action.flag), action);
    }
    expect(report(2, []), contains('发送成功'));
    expect(report(2, ['PC 离线']), contains('部分成功 · 1/2 台'));
    expect(report(2, ['PC 离线', 'Mac 离线']), contains('发送失败'));
  });

  test('the entire batch must fit without overflowing a signed byte count', () {
    expect(fitsStorage([3, 4], 7), isTrue);
    expect(fitsStorage([3, 4], 6), isFalse);
    expect(fitsStorage([0x7fffffffffffffff, 1], 0x7fffffffffffffff), isFalse);
    expect(fitsStorage([1], null), isTrue);
  });

  test('accept only flat file names', () {
    for (final name in ['', '.', '..', '../x', r'a\b', 'a:b', 'x\x00b']) {
      expect(safeName(name), isFalse);
    }
    expect(safeName('会议记录 01.pdf'), isTrue);
  });
}
