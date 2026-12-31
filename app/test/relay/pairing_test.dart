import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/relay/pairing.dart';
import 'package:localsend_isolates/model/stored_security_context.dart';
import 'package:uuid/uuid.dart';

Future<StoredSecurityContext> identity() async {
  final dir = await Directory.systemTemp.createTemp('pair-fixture');
  try {
    final process = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-days',
      '1',
      '-subj',
      '/CN=pair',
      '-keyout',
      'key',
      '-out',
      'cert',
    ], workingDirectory: dir.path);
    expect(process.exitCode, 0);
    final cert = await File('${dir.path}/cert').readAsString();
    final key = await File('${dir.path}/key').readAsString();
    final der = base64.decode(cert.split('\n').where((s) => !s.startsWith('-')).join());
    return StoredSecurityContext(privateKey: key, publicKey: '', certificate: cert, certificateHash: sha256.convert(der).toString().toUpperCase());
  } finally {
    await dir.delete(recursive: true);
  }
}

void main() {
  test('reject expired, external, malformed or oversized invitations', () {
    final exp = DateTime.now().millisecondsSinceEpoch;
    final token = const Uuid().v4();
    for (final data in [
      Invitation(['192.168.1.2'], 50443, 'A' * 64, token, exp - 1).encode(),
      Invitation(['203.0.113.10'], 50443, 'A' * 64, token, exp + 5000).encode(),
      Invitation(['192.168.1.2'], 80, 'A' * 64, token, exp + 5000).encode(),
      'https://example.org',
      '0' * 1025,
    ]) {
      expect(() => Invitation.parse(data), throwsFormatException);
    }
  });
  test('two TLS peers verify one invitation and persist only after approval', () async {
    final ips = (await NetworkInterface.list()).expand((i) => i.addresses).map((a) => a.address).where(isLan).toList();
    if (ips.isEmpty) {
      markTestSkipped('Needs a LAN interface');
      return;
    }
    final host = await identity();
    final client = await identity();
    for (final accept in [true, false]) {
      final saved = <String>[];
      final temp = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
      final port = temp.port - 1;
      await temp.close();
      final a = PairSession(host, 'desktop', port, (d) async => saved.add(d.alias));
      final b = PairSession(client, 'phone', 43444, (d) async => saved.add(d.alias));
      addTearDown(a.close);
      addTearDown(b.close);
      String? left;
      String? right;
      final invite = await a.offer(ips, (name, code) async {
        left = code;
        return accept;
      }, (_) {});
      final result = await b.request(Invitation.parse(invite.encode()), (name, code) {
        right = code;
      });
      expect(left, isNotNull);
      expect(left, right);
      expect(result, contains(accept ? '已绑定' : '拒绝'));
      expect(saved, accept ? ['phone', 'desktop'] : isEmpty);
      a.close();
    }
  }, skip: !Platform.isMacOS);
}
