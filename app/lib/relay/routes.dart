import 'package:uuid/uuid.dart';

enum ShareAction {
  single('--relay-default', '发送')
  ;

  const ShareAction(this.flag, this.label);
  final String flag;
  final String label;

  static ShareAction? parse(String? value) => values.where((a) => a.flag == value).firstOrNull;
}

class Routes {
  final String? primary;

  final bool copyImage;

  final String? camera;

  const Routes({
    this.camera,
    this.primary,
    this.copyImage = false,
  });

  Routes.fromJson(Map<String, dynamic> data)
    : camera = data['camera'] as String?,
      primary = data['primary'] as String?,

      copyImage = data['copyImage'] == true;

  Map<String, dynamic> toJson() => {
    'camera': camera,
    'primary': primary,

    'copyImage': copyImage,
  };

  Routes update({
    String? photo,
    String? defaultId,
    String? remove,
    bool? copy,
  }) {
    return Routes(
      camera: photo == '' ? null : photo ?? (camera == remove ? null : camera),
      primary: defaultId ?? (primary == remove ? null : primary),

      copyImage: copy ?? copyImage,
    );
  }

  String? selected(Iterable<String> ids) {
    final all = ids.toSet();
    if (all.length == 1) return all.single;
    return all.contains(primary) ? primary : null;
  }
}

enum RetryDecision { acknowledge, upload, reject }

RetryDecision retryDecision({required bool verify, required bool? saved}) {
  if (saved == true) return RetryDecision.acknowledge;
  if (verify && saved == null) return RetryDecision.reject;
  return RetryDecision.upload;
}

// Reuse the receiver's receipt if Android restarts the sender during a burst.
String photoTaskId(String target, String path, int taken) => const Uuid().v5(Namespace.url.value, 'localrelay/$target/$taken/$path');

/// Checks must bracket the shutter time on the same network and paired computer.
class PhotoWindow {
  static const maxGap = 30000;
  static const retryLimit = 300000;
  int since = 0, last = 0;
  int? _deadline;
  final _closed = <(int, int, int)>[];
  final pending = <(String, int)>[];
  final ready = <(String, int?, int)>[];

  bool canSend(int now) => last != 0 && _deadline == null && now >= last && now - last <= 3500;

  void restore(int start, int end, int now) {
    if (start <= 0 || start > end || end > now || now - end > maxGap) return;
    if (last == 0) {
      since = start;
      last = end;
      _interrupt(now);
    } else if (end <= since) {
      since = start;
    }
  }

  void _interrupt(int now) {
    if (_deadline != null || last == 0) return;
    _deadline = now + retryLimit;
    for (var i = 0; i < ready.length; i++) {
      final (path, deadline, taken) = ready[i];
      ready[i] = (path, deadline ?? _deadline, taken);
    }
  }

  void missed(int now) {
    _interrupt(now);
    if (now - last > maxGap || now < last) offline(now);
  }

  void offline(int now) {
    if (last != 0) {
      // MediaStore can finish publishing a confirmed shot after the connection ends.
      _interrupt(now);
      _closed.add((since, last, _deadline!));
    }
    since = last = 0;
    _deadline = null;
    pending.clear();
  }

  void online(int now) {
    if (last == 0 || now < last || now - last > maxGap) {
      offline(now);
      since = now;
    }
    _deadline = null;
    last = now;
    for (final (path, time) in pending) {
      if (time >= since && time <= last) ready.add((path, null, time));
    }
    pending.clear();
    _closed.removeWhere((interval) => now >= interval.$3 || now < interval.$2);
    ready.removeWhere((item) => item.$2 != null && now >= item.$2!);
  }

  bool capture(String path, int time, int now) {
    if (time > now) return false;
    if (since == 0 || time < since) {
      for (final (start, end, deadline) in _closed) {
        if (time >= start && time <= end && now < deadline) {
          ready.add((path, deadline, time));
          return true;
        }
      }
      return false;
    }
    if (time <= last) {
      ready.add((path, _deadline, time));
    } else if (now - last > maxGap) {
      return false;
    } else {
      pending.add((path, time));
    }
    return true;
  }
}

String report(int total, List<String> failures) {
  final count = total - failures.length;
  if (failures.isEmpty) return '发送成功 · $count/$total 台';
  return '${count == 0 ? "发送失败" : "部分成功"} · $count/$total 台\n${failures.join("、")}';
}

bool safeName(String name) => name.trim().isNotEmpty && name != '.' && name != '..' && !RegExp(r'[\\/:\x00-\x1f]').hasMatch(name);

bool fitsStorage(Iterable<int> sizes, int? available) {
  if (available == null) return true;
  var remaining = available;
  for (final size in sizes) {
    if (size < 0 || size > remaining) return false;
    remaining -= size;
  }
  return true;
}
