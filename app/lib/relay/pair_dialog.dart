import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/relay/pairing.dart';
import 'package:localsend_app/relay/relay.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:refena_flutter/refena_flutter.dart';

class PairDialog extends StatefulWidget {
  final Device? target;
  const PairDialog({super.key, this.target});
  @override
  State<PairDialog> createState() => _PairDialogState();
}

class _PairDialogState extends State<PairDialog> {
  late final PairSession session;
  Timer? timer;
  Invitation? invite;
  String? status;
  String? digits;
  bool done = false;
  bool scanning = false;
  int left = 120;
  Completer<bool>? decision;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (timer != null) return;
    final ref = context.ref;
    final settings = ref.read(settingsProvider);
    session = PairSession(ref.read(securityProvider), settings.alias, settings.port, (peer) async {
      final existing = ref.read(favoritesProvider).where((d) => d.fingerprint == peer.fingerprint).firstOrNull;
      if (existing == null) {
        final relay = ref.notifier(relayProvider);
        final old = ref.read(favoritesProvider).firstOrNull;
        if (old != null) relay.cancelTransfers();
        await relay.save(ref.read(relayProvider).update(remove: old?.id, photo: '', defaultId: peer.id));
        if (ref.read(relayProvider).primary != peer.id) throw StateError('无法保存配对');
        await ref.redux(favoritesProvider).dispatchAsync(AddFavoriteAction(peer));
      } else {
        final FavoriteDevice updated = existing.copyWith(ip: peer.ip, port: peer.port);
        await ref.redux(favoritesProvider).dispatchAsync(UpdateFavoriteAction(updated));
      }
    });
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (DateTime.now().isAfter(session.deadline)) {
        finish('配对已过期，请重新打开二维码');
      } else {
        setState(() => left = session.deadline.difference(DateTime.now()).inSeconds + 1);
      }
    });
    final d = widget.target;
    if (d != null) {
      unawaited(request(Invitation([d.ip!], d.port + 1, d.fingerprint)));
    } else if (Platform.isAndroid) {
      scanning = true;
    } else {
      unawaited(offer());
    }
  }

  Future<void> offer() async {
    try {
      final ips = context.read(localIpProvider).localIps;
      final code = await session.offer(ips, (name, code) {
        if (!mounted || done) return Future.value(false);
        final answer = Completer<bool>();
        setState(() {
          decision = answer;
          status = '$name 请求绑定，请核对两端数字';
          digits = code;
          invite = null;
        });
        return answer.future;
      }, finish);
      if (mounted && !done) setState(() => invite = code);
    } catch (_) {
      finish('无法开启配对，请检查网络和端口占用');
    }
  }

  Future<void> request(Invitation code) async {
    setState(() {
      scanning = false;
      status = '正在验证设备身份…';
    });
    try {
      finish(
        await session.request(code, (name, value) {
          if (mounted && !done) {
            setState(() {
              digits = value;
              status = '等待 $name 同意绑定';
            });
          }
        }),
      );
    } catch (_) {
      finish(digits == null ? '无法配对，请确认双方已更新、在同一局域网，且对方打开了二维码。' : '连接中断，请检查两端设备列表后重试。');
    }
  }

  void finish(String message) {
    if (!mounted || done) return;
    timer?.cancel();
    session.close();
    if (decision?.isCompleted == false) decision!.complete(false);
    setState(() {
      done = true;
      scanning = false;
      invite = null;
      digits = null;
      status = message;
      decision = null;
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    if (decision?.isCompleted == false) decision!.complete(false);
    session.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canApprove = decision?.isCompleted == false;
    return AlertDialog(
      scrollable: true,
      title: Text(
        scanning
            ? '扫描电脑上的二维码'
            : invite != null
            ? '用手机扫码绑定'
            : '设备配对',
      ),
      content: SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (scanning)
              SizedBox(
                width: 260,
                height: 260,
                child: MobileScanner(
                  errorBuilder: (_, _) => const Center(child: Text('相机不可用，请允许相机权限后重新扫码。')),
                  onDetect: (capture) {
                    if (!scanning) return;
                    final raw = capture.barcodes.firstOrNull?.rawValue;
                    if (raw == null) return;
                    try {
                      unawaited(request(Invitation.parse(raw)));
                    } on FormatException {
                      finish('二维码无效或已过期，请重新扫码');
                    }
                  },
                ),
              )
            else if (invite != null && invite!.addresses.isNotEmpty)
              Container(
                width: 264,
                height: 264,
                color: Colors.white,
                padding: const EdgeInsets.all(20),
                child: PrettyQrView.data(data: invite!.encode()),
              )
            else if (invite != null)
              const Text('未找到局域网地址，请连接网络后重新打开')
            else if (status == null)
              const CircularProgressIndicator()
            else
              Text(status!, textAlign: TextAlign.center),
            if (digits != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(digits!, style: Theme.of(context).textTheme.headlineMedium?.copyWith(letterSpacing: 4)),
              ),
            if (!done)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text('剩余 $left 秒', style: Theme.of(context).textTheme.bodySmall),
              ),
          ],
        ),
      ),
      actions: [
        if (canApprove) ...[
          for (final yes in [false, true])
            TextButton(
              onPressed: () => setState(() {
                decision!.complete(yes);
                status = '正在确认…';
              }),
              child: Text(yes ? '同意绑定' : '拒绝'),
            ),
        ] else
          TextButton(onPressed: () => Navigator.pop(context), child: Text(done ? '完成' : '取消')),
      ],
    );
  }
}
