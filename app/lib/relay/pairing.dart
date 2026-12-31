import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_isolates/model/stored_security_context.dart';
import 'package:uuid/uuid.dart';

typedef Packet = Map<String, dynamic>;
typedef SavePeer = Future<void> Function(FavoriteDevice);
typedef Approval = Future<bool> Function(String name, String code);

bool isLan(String ip) {
  final bytes = InternetAddress.tryParse(ip)?.rawAddress;
  return bytes != null &&
      bytes.length == 4 &&
      (bytes[0] == 10 ||
          bytes[0] == 192 && bytes[1] == 168 ||
          bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 ||
          bytes[0] == 169 && bytes[1] == 254);
}

int _port(dynamic value) {
  if (value is! int || value < 1024 || value > 65535) throw const FormatException();
  return value;
}

String _pin(dynamic value) {
  if (value is! String || !RegExp(r'^[0-9A-F]{64}$').hasMatch(value)) throw const FormatException();
  return value;
}

String _nonce(dynamic value) {
  if (value is! String || !RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$').hasMatch(value)) {
    throw const FormatException();
  }
  return value;
}

class Invitation {
  final List<String> addresses;
  final int port;
  final String pin;
  final String? token;
  final int? expires;
  Invitation(this.addresses, this.port, this.pin, [this.token, this.expires]);
  String encode() => jsonEncode({'relay': 2, 'ip': addresses, 'port': port, 'pin': pin, 'token': token, 'exp': expires});

  static Invitation parse(String data) {
    if (data.length > 1024) throw const FormatException();
    final x = jsonDecode(data);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (x is! Packet || x['relay'] != 2 || x['ip'] is! List || x['exp'] is! int || (x['exp'] as int) <= now || (x['exp'] as int) > now + 180000) {
      throw const FormatException();
    }
    final ips = x['ip'] as List;
    if (ips.isEmpty || ips.length > 8 || !ips.every((ip) => ip is String && isLan(ip))) throw const FormatException();
    return Invitation(ips.cast<String>(), _port(x['port']), _pin(x['pin']), _nonce(x['token']), x['exp'] as int);
  }
}

class _Channel {
  final SecureSocket socket;
  int _received = 0;
  late final lines = StreamIterator(
    socket
        .map<List<int>>((chunk) {
          _received += chunk.length;
          if (_received > 8192) throw const FormatException();
          return chunk;
        })
        .transform(utf8.decoder)
        .transform(const LineSplitter()),
  );
  _Channel(this.socket);
  Future<void> send(Packet data) async {
    socket.writeln(jsonEncode(data));
    await socket.flush();
  }

  Future<Packet> read([int seconds = 6]) async {
    if (!await lines.moveNext().timeout(Duration(seconds: seconds)) || lines.current.length > 2048) throw const FormatException();
    return jsonDecode(lines.current) as Packet;
  }

  void close() => socket.destroy();
}

class PairSession {
  final StoredSecurityContext identity;
  final String alias;
  final int port;
  final SavePeer save;
  final _token = const Uuid().v4();
  final deadline = DateTime.now().add(const Duration(minutes: 2));
  final _active = <_Channel>{};
  SecureServerSocket? _server;
  bool _closed = false;
  bool _used = false;
  bool _busy = false;
  final _last = Stopwatch();
  PairSession(this.identity, this.alias, this.port, this.save);

  Packet get _me => {'pin': identity.certificateHash, 'alias': alias, 'port': port};

  FavoriteDevice _device(Packet x, String ip) {
    final name = x['alias'];
    final hash = _pin(x['pin']);
    if (hash == identity.certificateHash ||
        name is! String ||
        name.trim().isEmpty ||
        name.length > 128 ||
        RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]').hasMatch(name)) {
      throw const FormatException();
    }
    return FavoriteDevice.fromValues(fingerprint: hash, ip: ip, port: _port(x['port']), alias: name).copyWith(customAlias: true);
  }

  void _check() {
    if (_closed || DateTime.now().isAfter(deadline)) throw const FormatException();
  }

  Future<SecureServerSocket> _listen(int number) async {
    final context = SecurityContext(withTrustedRoots: false)
      ..useCertificateChainBytes(utf8.encode(identity.certificate))
      ..usePrivateKeyBytes(utf8.encode(identity.privateKey));
    final server = await SecureServerSocket.bind(InternetAddress.anyIPv4, number, context);
    _server = server;
    if (_closed) await server.close();
    _check();
    return server;
  }

  Future<_Channel> _connect(String ip, int number, String pin) async {
    _check();
    if (!isLan(ip)) throw const FormatException();
    bool matches(X509Certificate cert) => sha256.convert(cert.der).toString().toUpperCase() == pin;
    final socket = await SecureSocket.connect(
      ip,
      _port(number),
      context: SecurityContext(withTrustedRoots: false),
      onBadCertificate: matches,
      timeout: const Duration(seconds: 3),
    );
    if (_closed || socket.peerCertificate == null || !matches(socket.peerCertificate!)) {
      socket.destroy();
      throw const FormatException();
    }
    final conn = _Channel(socket);
    _active.add(conn);
    return conn;
  }

  void close() {
    _closed = true;
    unawaited(_server?.close());
    for (final conn in _active) {
      conn.close();
    }
    _active.clear();
  }

  Future<Invitation> offer(List<String> ips, Approval approve, void Function(String) result) async {
    final server = await _listen(_port(port + 1));
    server.listen((socket) async {
      final ip = socket.remoteAddress.address;
      if (!isLan(ip) || _busy || _used || _closed || (_last.isRunning && _last.elapsedMilliseconds < 800)) {
        socket.destroy();
        return;
      }
      _busy = true;
      _last
        ..reset()
        ..start();
      final link = _Channel(socket);
      _active.add(link);
      var prompted = false;
      try {
        final request = await link.read();
        _check();
        if (request['relay'] != 2 || request['target'] != identity.certificateHash || (request['token'] != null && request['token'] != _token)) {
          throw const FormatException();
        }
        final id = _nonce(request['id']);
        final peer = _device(request, ip);
        // Only the owner of the claimed certificate can obtain the challenge on this return connection.
        final proof = await _connect(ip, _port(request['reply']), peer.fingerprint);
        final secret = const Uuid().v4();
        await proof.send({'id': id, 'secret': secret});
        if ((await link.read())['proof'] != secret) throw const FormatException();
        _check();
        _used = true;
        prompted = true;
        final code = _code(secret, peer.fingerprint, identity.certificateHash);
        await link.send({..._me, 'id': id});
        final ok = await approve(peer.alias, code).timeout(deadline.difference(DateTime.now()));
        _check();
        await link.send({'approved': ok, 'id': id});
        if (!ok) {
          result('已拒绝绑定');
          return;
        }
        if ((await link.read())['ack'] != id) throw const FormatException();
        _check();
        await save(peer);
        await link.send({'done': id});
        result('已绑定 · ${peer.alias}');
      } catch (_) {
        if (prompted && !_closed) result('配对中断，请核对两端设备列表后重试');
      } finally {
        for (final c in _active) {
          c.close();
        }
        _active.clear();
        _busy = false;
      }
    }, onError: (Object _) {});
    return Invitation(ips.where(isLan).take(8).toList(), server.port, identity.certificateHash, _token, deadline.millisecondsSinceEpoch);
  }

  String _code(String secret, String caller, String host) {
    final bytes = sha256.convert(utf8.encode('$secret$caller$host')).bytes;
    return (((bytes[0] << 16) + (bytes[1] << 8) + bytes[2]) % 1000000).toString().padLeft(6, '0');
  }

  Future<String> request(Invitation invite, void Function(String, String) waiting) async {
    try {
      _pin(invite.pin);
      if (invite.pin == identity.certificateHash || (invite.expires != null && invite.expires! <= DateTime.now().millisecondsSinceEpoch)) {
        throw const FormatException();
      }
      final id = const Uuid().v4();
      final callback = await _listen(0);
      _Channel? link;
      for (final ip in invite.addresses) {
        try {
          link = await _connect(ip, invite.port, invite.pin);
          break;
        } on Exception {
          continue;
        }
      }
      if (link == null) throw const FormatException();
      final ip = link.socket.remoteAddress.address;
      final proof = Completer<String>();
      callback.listen((s) async {
        final back = _Channel(s);
        try {
          if (s.remoteAddress.address != ip || proof.isCompleted) return;
          final challenge = await back.read();
          if (challenge['id'] == id && !proof.isCompleted) proof.complete(_nonce(challenge['secret']));
        } catch (_) {
          // Discard unrelated callbacks.
        } finally {
          back.close();
        }
      }, onError: (Object _) {});
      await link.send({..._me, 'target': invite.pin, 'relay': 2, 'token': invite.token, 'id': id, 'reply': callback.port});
      final secret = await proof.future.timeout(const Duration(seconds: 7));
      await link.send({'proof': secret});
      final hello = await link.read();
      final peer = _device(hello, ip);
      if (hello['id'] != id || peer.fingerprint != invite.pin) throw const FormatException();
      waiting(peer.alias, _code(secret, identity.certificateHash, invite.pin));
      final answer = await link.read(120);
      if (answer['id'] != id) throw const FormatException();
      if (answer['approved'] != true) return '对方已拒绝绑定';
      _check();
      await link.send({'ack': id});
      if ((await link.read())['done'] != id) throw const FormatException();
      _check();
      await save(peer);
      return '已绑定 · ${peer.alias}';
    } finally {
      close();
    }
  }
}
