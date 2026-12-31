enum ShareAction {
  single('--relay-default', '发给默认设备'),
  group('--relay-group', '发给预发列表')
  ;

  const ShareAction(this.flag, this.label);
  final String flag;
  final String label;

  static ShareAction? parse(String? value) => values.where((a) => a.flag == value).firstOrNull;
}

class Routes {
  final String? primary;
  final Set<String> group;
  final bool copyImage;
  final bool compact;

  const Routes({this.primary, this.group = const {}, this.copyImage = false, this.compact = false});

  Routes.fromJson(Map<String, dynamic> data)
    : primary = data['primary'] as String?,
      group = (data['group'] as List).cast<String>().toSet(),
      copyImage = data['copyImage'] == true,
      compact = data['compact'] == true;

  Map<String, dynamic> toJson() => {'primary': primary, 'group': group.toList(), 'copyImage': copyImage, 'compact': compact};

  Routes update({String? defaultId, String? toggle, String? remove, bool? copy, bool? usePanel}) {
    final next = {...group};
    if (toggle != null && !next.remove(toggle)) next.add(toggle);
    next.remove(remove);
    return Routes(
      primary: defaultId ?? (primary == remove ? null : primary),
      group: next,
      copyImage: copy ?? copyImage,
      compact: usePanel ?? compact,
    );
  }

  List<String> targets(ShareAction action, Iterable<String> bound) {
    final chosen = action == ShareAction.single ? {primary} : group;
    return bound.toSet().where(chosen.contains).toList();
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
