import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:localsend_app/model/persistence/receive_history_entry.dart';
import 'package:localsend_app/relay/relay.dart';
import 'package:localsend_isolates/util/file_size_helper.dart';
import 'package:refena_flutter/refena_flutter.dart';

class TransferHistory extends StatelessWidget {
  final List<String> sent;
  final List<ReceiveHistoryEntry> received;
  const TransferHistory({super.key, required this.sent, required this.received});

  @override
  Widget build(BuildContext context) {
    final rows = <Map<String, dynamic>>[
      for (final entry in received)
        {
          'at': entry.timestamp.toIso8601String(),
          'id': entry.id,
          'summary': '已保存',
          'incoming': true,
          'peer': entry.senderAlias,
          'items': {'0/${entry.fileName}': entry.fileSize},
          'details': [entry.fileName],
        },
    ];
    for (final entry in sent) {
      try {
        final data = jsonDecode(entry);
        if (data is Map<String, dynamic> && data['summary'] is String && data['at'] is String && DateTime.tryParse(data['at'] as String) != null) {
          rows.add(data);
        }
      } on FormatException {
        continue;
      }
    }
    DateTime time(Map<String, dynamic> r) => DateTime.parse(r['at'] as String).toLocal();
    rows.sort((a, b) => time(b).compareTo(time(a)));
    final now = DateTime.now();
    final today = DateUtils.dateOnly(now);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        ValueListenableBuilder(
          valueListenable: packingName,
          builder: (context, name, _) {
            if (name != null) {
              return ListTile(
                title: Text(name, overflow: TextOverflow.ellipsis),
                subtitle: const Text('正在打包'),
                trailing: TextButton(onPressed: () => context.ref.notifier(relayProvider).cancelSending(), child: const Text('取消')),
              );
            }
            if (rows.isEmpty) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 60),
                child: Center(child: Text('暂无传输记录')),
              );
            }
            return const SizedBox.shrink();
          },
        ),
        for (final (i, row) in rows.indexed) ...[
          if (i == 0 || !DateUtils.isSameDay(time(rows[i - 1]), time(row)))
            Padding(
              padding: const EdgeInsets.only(top: 22, bottom: 6),
              child: Text(switch (DateUtils.dateOnly(time(row))) {
                final date when date == today => '今天',
                final date when date == yesterday => '昨天',
                final date => '${date.year}年${date.month}月${date.day}日',
              }, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ),
          _Record(key: ValueKey(row['id'] ?? row['at']), row: row, time: time(row)),
          const Divider(height: 1),
        ],
      ],
    );
  }
}

class _Record extends StatelessWidget {
  final Map<String, dynamic> row;
  final DateTime time;
  const _Record({super.key, required this.row, required this.time});
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = (row['items'] as Map?) ?? {};
    final first = items.keys.firstOrNull?.toString();
    final title = first?.substring(first.indexOf('/') + 1);
    final summary = (row['summary'] as String).split('\n').first;
    final success = summary.startsWith('发送成功') || summary == '已保存';
    final partial = summary.startsWith('部分成功');
    final color = success
        ? scheme.primary
        : partial
        ? (scheme.brightness == Brightness.dark ? const Color(0xffffc56c) : const Color(0xff925000))
        : scheme.error;
    final state = summary.startsWith('发送成功') ? '已发送' : summary.replaceAll(' · ', ' ').replaceAll(' 台', '');
    final peer = row['peer'];
    final clock = time.toString().substring(11, 16);
    final metadata = [
      clock,
      if (peer != null) '${row['incoming'] == true ? '来自' : '发给'}$peer',
      if (items.isNotEmpty) items.values.cast<int>().fold<int>(0, (a, b) => a + b).asReadableFileSize,
    ].join(' · ');
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.all(14),
      expandedAlignment: Alignment.centerLeft,
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      backgroundColor: scheme.surfaceContainer,
      shape: const Border(),
      collapsedShape: const Border(),
      title: Text(
        title == null ? summary : '$title${items.length > 1 ? ' 等 ${items.length} 个文件' : ''}',
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Wrap(
        spacing: 12,
        runSpacing: 4,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Text(metadata, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          if (peer != null)
            Text(
              state,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color),
            ),
        ],
      ),
      children: [
        for (final detail in (row['details'] as List?) ?? [])
          Padding(padding: const EdgeInsets.only(bottom: 6), child: SelectableText(detail.toString())),
        if (!success && row['incoming'] != true) const Text('如需补发，请从原应用重新分享。'),
      ],
    );
  }
}
