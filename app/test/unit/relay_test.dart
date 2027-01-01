import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/relay/routes.dart';

void main() {
  test('a restarted sender can reuse a capture receipt only for the same photo and target', () {
    final id = photoTaskId('pc', 'photo.jpg', 1234);
    expect(photoTaskId('pc', 'photo.jpg', 1234), id);
    expect(photoTaskId('pc', 'photo.jpg', 1235), isNot(id));
    expect(photoTaskId('pc', 'other.jpg', 1234), isNot(id));
    expect(photoTaskId('other', 'photo.jpg', 1234), isNot(id));
    expect(id, matches(RegExp(r'^[0-9a-f-]{36}$')));
  });
  test('automatic retries require an explicit failure before uploading again', () {
    expect(retryDecision(verify: true, saved: null), RetryDecision.reject);
    expect(
      retryDecision(verify: true, saved: true),
      RetryDecision.acknowledge,
    );
    expect(retryDecision(verify: true, saved: false), RetryDecision.upload);
    expect(retryDecision(verify: false, saved: null), RetryDecision.upload);
    expect(
      retryDecision(verify: false, saved: true),
      RetryDecision.acknowledge,
    );
  });
  test('only bracketed captures survive a disconnect, without extending the deadline', () {
    final w = PhotoWindow();
    w.online(1000);
    expect(w.capture('old', 900, 1100), isFalse);
    expect(w.capture('confirmed', 1200, 1300), isTrue);
    expect(w.ready, isEmpty);
    w.online(2000);
    w.capture('unknown', 2100, 2200);
    w.offline(2300);
    w.capture('offline', 2400, 2500);
    w.online(3000);
    w.capture('late', 2500, 3200);
    w.offline(4000);
    w.online(5000);
    expect(w.ready, [('confirmed', 302300, 1200)]);
    w.online(302300);
    expect(w.ready, isEmpty);
  });
  test('a short stall needs another successful check before any photo goes out', () {
    final w = PhotoWindow()
      ..online(1000)
      ..capture('x', 1100, 1200)
      ..missed(3200);
    expect(w.canSend(3200), isFalse);
    expect(w.capture('y', 7600, 9000), isTrue);
    expect(w.ready, isEmpty);
    w.online(31000);
    expect(w.canSend(31000), isTrue);
    expect(w.ready, [('x', null, 1100), ('y', null, 7600)]);
    expect(w.pending, isEmpty);
  });
  test('a network change or a gap over 30 seconds breaks the capture window', () {
    for (final change in [true, false]) {
      final w = PhotoWindow()
        ..online(1000)
        ..capture('before', 1100, 1200);
      if (change) w.offline(1300);
      w.online(change ? 2500 : 31001);
      expect(w.capture('delayed', 1400, 32000), isFalse);
      expect(w.pending, isEmpty);
      expect(w.ready, isEmpty);
    }
  });
  test('delayed full-resolution photos use shutter time and the original retry deadline', () {
    final w = PhotoWindow()
      ..online(1000)
      ..online(16000)
      ..missed(17000)
      ..offline(18000)
      ..online(22000);
    expect(w.capture('original', 2000, 23000), isTrue);
    expect(w.capture('unknown', 19000, 23000), isFalse);
    expect(w.ready, [('original', 317000, 2000)]);
    w.online(317000);
    expect(w.ready, isEmpty);
    expect(w.capture('expired', 2000, 317100), isFalse);
  });
  test('bursts during a pause are eligible only when the same connection is confirmed again', () {
    final w = PhotoWindow()..online(1000);
    for (var i = 0; i < 20; i++) {
      expect(w.capture('photo-$i', 1500 + 300 * i, 12000), isTrue);
    }
    expect(w.ready, isEmpty);
    w.online(12500);
    w.online(13900);
    expect(w.ready.map((item) => item.$1), [
      for (var i = 0; i < 20; i++) 'photo-$i',
    ]);
    expect(w.capture('future', 18000, 14000), isFalse);
  });
  test('a restarted sender must reconfirm a recent interval from the camera service', () {
    final w = PhotoWindow()..restore(1000, 5000, 14000);
    expect(w.canSend(14000), isFalse);
    expect(w.capture('waiting', 7000, 14000), isTrue);
    expect(w.ready, isEmpty);
    w.online(15000);
    expect(w.ready.single.$1, 'waiting');
    final late = PhotoWindow()
      ..restore(1000, 5000, 35001)
      ..online(36000);
    expect(late.capture('expired', 6000, 37000), isFalse);
  });
  test('old receive prompts are ignored and unbinding stops camera sharing', () {
    final updated = Routes.fromJson({
      'ask': ['new'],
      'camera': 'new',
    });
    expect(updated.toJson().containsKey('ask'), isFalse);
    expect(updated.camera, 'new');
    expect(updated.update(remove: 'new').camera, isNull);
  });
  test('legacy groups never choose a recipient without an unambiguous binding', () {
    final routes = Routes.fromJson({
      'group': ['a', 'b'],
      'compact': true,
    });
    expect(routes.selected(['a', 'b']), isNull);
    expect(routes.selected(['a']), 'a');
    expect(routes.update(defaultId: 'b').selected(['a', 'b']), 'b');
    expect(routes.toJson().containsKey('group'), isFalse);
    expect(routes.toJson().containsKey('compact'), isFalse);
  });
  test('revocation persists', () {
    final saved = const Routes(primary: 'mac').update(remove: 'mac', copy: true);
    final restored = Routes.fromJson(jsonDecode(jsonEncode(saved.toJson())) as Map<String, dynamic>);
    expect(restored.primary, isNull);
    expect(restored.copyImage, isTrue);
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
