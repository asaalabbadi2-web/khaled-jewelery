import 'package:flutter/material.dart';

import '../theme/app_semantic_colors.dart';
import '../utils/bidi.dart';
import '../utils/currency_utils.dart' show formatGrams;
import '../utils/display_date.dart';

/// A piece a count is looking for, said so it can be found (the owner, 18 Dec
/// 2026: «معلومات اكثر حول القطع الناقصه»): its number, what it is and its
/// size, its weight; its karat, category and section; the last count that saw
/// it, when and where; the day it came; and, with no tag of ours on it, its
/// label's state. All the server's (piece_scan._piece_facts). A tap opens its
/// record.
class ScanPieceTile extends StatelessWidget {
  const ScanPieceTile({
    super.key,
    required this.piece,
    this.onTap,
    this.leading,
    this.verdict,
  });

  final Map<String, dynamic> piece;
  final VoidCallback? onTap;
  final Widget? leading;

  /// The verdict's words, on a finished count's piece.
  final String? verdict;

  /// A piece without a tag of ours: why, and since when -- its label waiting,
  /// failed, or never asked.
  static String labelWords(Map<String, dynamic> piece) {
    final since = piece['label_since'] == null
        ? ''
        : ' منذ ${displayDate(piece['label_since'])}';
    return switch (piece['label_status'] as String?) {
      null => 'لم تُطلب بطاقتها',
      'pending' => 'بطاقتها منتظرة$since — اطبعها',
      'failed' || 'needs_attention' => 'فشلت طباعة بطاقتها$since — أعدها',
      'completed' => 'طُبعت بطاقتها ولم تُعتمد رقاقتها',
      _ => 'بطاقتها تُطبع',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = piece;
    final name = p['model'] ?? p['piece_name'];
    final title = [
      '${p['item_code']}',
      if (name != null) '$name',
      if (p['size'] != null) 'مقاس ${p['size']}',
      '${formatGrams((p['weight'] as num? ?? 0).toDouble(), decimals: 2)} جم',
    ].join(' · ');
    final what = [
      if (p['karat'] != null) 'عيار ${p['karat']}',
      if (p['category'] != null) '${p['category']}',
      if (p['section'] != null) '${p['section']}',
    ].join(' · ');
    final seen = p['last_seen'] as Map?;
    final when = [
      seen == null
          ? 'لم يرها جرد قبل'
          : 'آخر رؤية ${displayDate(seen['date'])}${seen['place'] == null ? '' : ' في ${seen['place']}'}',
      if (p['born'] != null) 'دخلت ${displayDate(p['born'])}',
    ].join(' · ');
    return ListTile(
      key: Key('scan-piece-tile-${p['item_id']}'),
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: leading,
      onTap: onTap,
      title: Text(
        isolateLatin(title),
        style: theme.textTheme.bodyMedium?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (verdict != null) Text(verdict!),
          if (what.isNotEmpty) Text(isolateLatin(what)),
          Text(isolateLatin(when)),
          if (p['tagged'] == false)
            Text(
              labelWords(p),
              key: Key('scan-piece-label-${p['item_id']}'),
              style: TextStyle(color: AppSemanticColors.of(context).warning.fg),
            ),
        ],
      ),
      trailing: onTap == null ? null : const Icon(Icons.chevron_left),
    );
  }
}

/// A count's alerts by their kind (the owner, 18 Dec 2026: «قطع التنبيهات تاخذ مساحه كبيره… خاصه ان
/// كانت هناك بطائق ملغاه كثيره»): one line a kind with its number, opened to its reads. What asks for a
/// deed is open -- a piece sold read here, one from elsewhere, an attempt to adopt, a code not ours; the
/// stopped labels closed, «أتلفها» their one deed.
class ScanAlertGroups extends StatelessWidget {
  const ScanAlertGroups({
    super.key,
    required this.alerts,
    required this.tile,
    this.after,
  });

  final List<Map<String, dynamic>> alerts;
  final Widget Function(Map<String, dynamic> read) tile;

  /// What follows a kind's reads (the transfer vouchers under «في غير موقعها»).
  final List<Widget> Function(String verdict)? after;

  static const order = [
    'out',
    'elsewhere',
    'unconfirmed',
    'unknown',
    'moved',
    'stopped',
  ];
  static const closed = {'stopped'};
  static const hints = {
    'stopped': 'بطاقات أُلغيت ولا قطعة لها في المخزون: أخرجها من العرض وأتلفها',
    'out': 'قطع خرجت من المخزون وقُرئت هنا: تحقّق منها',
    'elsewhere': 'قطع في مكان آخر في الدفاتر: انقلها بسند',
  };

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final r in alerts) {
      groups.putIfAbsent('${r['verdict']}', () => []).add(r);
    }
    final kinds = [
      ...order.where(groups.containsKey),
      ...groups.keys.where((k) => !order.contains(k)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final k in kinds)
          ExpansionTile(
            key: Key('scan-alerts-$k'),
            initiallyExpanded: !closed.contains(k),
            tilePadding: EdgeInsets.zero,
            title: Text(
              '${groups[k]!.first['verdict_words'] ?? k} (${groups[k]!.length})',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            subtitle: hints[k] == null ? null : Text(hints[k]!),
            children: [
              for (final r in groups[k]!) tile(r),
              if (after != null) ...after!(k),
            ],
          ),
      ],
    );
  }
}
