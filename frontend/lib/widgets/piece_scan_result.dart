import 'package:flutter/material.dart';

import '../theme/app_semantic_colors.dart';
import '../utils/currency_utils.dart' show formatGrams;
import '../utils/display_date.dart';
import '../utils/bidi.dart';
import 'scan_piece_tile.dart';

/// A count by scan's result, frozen at its finish (ADR-085 ت2) -- one view for
/// the reader's screen and the computer's log: its place, kind and scope, how
/// it ended (complete, early with its reason, left), who began and ended it
/// and when, its counts by verdict, each piece not found with its weight and
/// verdict and what moved, and the reads that are alerts -- all the server's.
/// «قطعة واحدة», «قطعتان», «5 قطع», «40 قطعة».
String piecesWord(int n) => switch (n) {
      1 => 'قطعة واحدة',
      2 => 'قطعتان',
      >= 3 && <= 10 => '$n قطع',
      _ => '$n قطعة',
    };

class PieceScanResult extends StatelessWidget {
  const PieceScanResult(
      {super.key, required this.scan, this.trailing, this.onTransfer, this.onCheckAgain, this.onPiece});
  final Map<String, dynamic> scan;

  /// What follows it on its screen («جرد جديد» on the reader).
  final Widget? trailing;

  /// What follows its alerts on the reader (the owner, 27 Nov 2026: «اكمل») -- none in the log: the
  /// transfer voucher from where the books hold pieces read here (its source's id, and the pieces), and
  /// another check of the same place and scope. The count itself moves nothing.
  final void Function(int fromId, List<String> pieces)? onTransfer;
  final VoidCallback? onCheckAgain;

  /// A piece not found, tapped: its record.
  final void Function(Map<String, dynamic> piece)? onPiece;

  static const verdicts = {
    'found': 'موجودة', 'missing': 'ناقصة', 'unread': 'لم تُقرأ', 'untagged': 'بلا رقاقة معتمدة',
    'moved': 'تحرّكت أثناء الجرد',
  };

  static IconData _pieceIcon(String verdict) => switch (verdict) {
        'missing' => Icons.report_outlined,
        'unread' => Icons.visibility_off_outlined,
        'untagged' => Icons.label_off_outlined,
        'moved' => Icons.swap_horiz,
        _ => Icons.help_outline,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final pieces = (scan['expected_pieces'] as List? ?? []).cast<Map<String, dynamic>>();
    final counts = (scan['expected_counts'] as Map?)?.cast<String, dynamic>() ?? const {};
    final reads = (scan['reads'] as List? ?? []).cast<Map<String, dynamic>>();
    final alerts = reads.where((r) => r['verdict'] != 'found' && r['verdict'] != 'other_scope').toList();
    final abandoned = scan['status'] == 'abandoned';
    final notFound = pieces.where((p) => p['verdict'] != 'found').toList();
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text(isolateLatin('${scan['safe_name']} — ${scan['kind_words']} — ${scan['scope_words']}'),
          style: theme.textTheme.titleSmall),
      Text(
        isolateLatin('بدأه ${scan['started_by_name'] ?? scan['started_by'] ?? '—'} ${displayDateTime(scan['started_at'])}'
            '${scan['finished_at'] == null ? '' : ' · ${abandoned ? 'تركه' : 'أنهاه'} ${scan['finished_by_name'] ?? scan['finished_by'] ?? '—'} ${displayDateTime(scan['finished_at'])}'}'),
        key: const Key('scan-result-who'),
        style: theme.textTheme.bodySmall,
      ),
      const SizedBox(height: 8),
      Text(
        scan['status'] == 'open'
            ? 'الجرد مفتوح: موجودة ${scan['found']} من ${scan['expected']} حتى الآن، ويُكمَل من القارئ'
            : abandoned
            ? 'تُرك الجرد: لا حكم فيه'
            : scan['complete'] == true
                ? 'انتهى الجرد ومسحه مكتمل'
                : 'انتهى قبل اكتمال المسح: ${scan['early_reason'] ?? ''}',
        key: const Key('scan-result-state'),
        style: theme.textTheme.titleMedium?.copyWith(
            color: abandoned || scan['complete'] != true ? tones.warning.fg : tones.ready.fg),
      ),
      if (!abandoned && scan['status'] != 'open') ...[
        // its figures as the scanning screen's tiles (the owner, 22 Nov 2026), the missing in the warning
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: ScanFigure(figureKey: 'scan-count-found', name: verdicts['found']!,
              value: '${counts['found'] ?? 0}', of: 'من ${scan['expected']}', tone: tones.ready)),
          const SizedBox(width: 12),
          Expanded(child: ScanFigure(figureKey: 'scan-count-missing', name: verdicts['missing']!,
              value: '${counts['missing'] ?? 0}', tone: (counts['missing'] as num? ?? 0) > 0 ? tones.warning : null)),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 16, runSpacing: 8, children: [
          for (final e in verdicts.entries)
            if (e.key != 'found' && e.key != 'missing' && (counts[e.key] as num? ?? 0) > 0)
              Text('${e.value}: ${counts[e.key]}', key: Key('scan-count-${e.key}'), style: theme.textTheme.titleSmall),
        ]),
        const SizedBox(height: 8),
        ScanKaratGrams(scan: scan),
        if (notFound.isNotEmpty) ...[
          const SizedBox(height: 16),
          // what a count is for: the missing first, then the rest not found
          Text(
            'الناقصة (${notFound.where((p) => p['verdict'] == 'missing').length})',
            key: const Key('scan-missing-title'),
            style: theme.textTheme.titleSmall?.copyWith(color: tones.warning.fg, fontWeight: FontWeight.w800),
          ),
          // the missing first, the heaviest first; then the rest not found -- each said so it can be
          // looked for (the owner, 18 Dec 2026: «معلومات اكثر حول القطع الناقصه»)
          for (final p in [
            ...(notFound.where((p) => p['verdict'] == 'missing').toList()
              ..sort((a, b) => ((b['weight'] as num?) ?? 0).compareTo((a['weight'] as num?) ?? 0))),
            ...notFound.where((p) => p['verdict'] != 'missing'),
          ])
            ScanPieceTile(
              key: Key('scan-piece-${p['item_id']}'),
              piece: p,
              verdict: p['verdict'] == 'missing'
                  ? null
                  : isolateLatin([
                      '${p['verdict_words']}',
                      if (p['moved'] != null) '${p['moved']}',
                    ].join(' — ')),
              leading: Icon(_pieceIcon('${p['verdict']}'),
                  color: p['verdict'] == 'missing' ? tones.warning.fg : theme.colorScheme.onSurfaceVariant),
              onTap: onPiece == null || p['item_id'] == null ? null : () => onPiece!(p),
            ),
        ],
        if (alerts.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('تنبيهات القراءة (${alerts.length})', style: theme.textTheme.titleSmall),
          // by their kind, the stopped labels closed; the vouchers that correct the pieces elsewhere
          // right under them (the shots, 27 Nov 2026)
          ScanAlertGroups(
            alerts: alerts,
            tile: (r) => ListTile(
              key: Key('scan-read-${r['value']}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(isolateLatin([
                '${r['words'] ?? r['value']}',
                if (r['weight'] != null)
                  '${r['piece_name'] ?? ''} ${formatGrams((r['weight'] as num).toDouble(), decimals: 2)} جم'.trim(),
              ].join(' — '))),
              subtitle: r['moved'] == null && r['resolved_by'] == null
                  ? null
                  : Text(isolateLatin([
                      if (r['moved'] != null) '${r['moved']}',
                      if (r['resolved_by'] != null) 'اعتمدها ${r['resolved_by_name'] ?? r['resolved_by']}',
                    ].join(' — '))),
            ),
            after: (verdict) => verdict == 'elsewhere' ? _vouchers(alerts) : const [],
          ),
        ],
      ],
      ..._again(abandoned),
      if (trailing != null) ...[const SizedBox(height: 24), trailing!],
    ]);
  }
}

extension on PieceScanResult {
  /// The pieces read here that the books hold elsewhere, by where they hold them now: a voucher each.
  List<Widget> _vouchers(List<Map<String, dynamic>> alerts) {
    if (onTransfer == null || scan['status'] == 'open') return const [];
    final from = <int, ({String name, List<String> codes})>{};
    for (final r in alerts) {
      final place = r['place_now'] as Map?;
      if (r['verdict'] != 'elsewhere' || place == null || r['item_code'] == null) continue;
      final at = from[place['id'] as int] ?? (name: '${place['name']}', codes: <String>[]);
      at.codes.add('${r['item_code']}');
      from[place['id'] as int] = at;
    }
    return [
      for (final e in from.entries)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: OutlinedButton.icon(
            key: Key('scan-transfer-${e.key}'),
            onPressed: () => onTransfer!(e.key, e.value.codes),
            icon: const Icon(Icons.swap_horiz),
            label: Text(isolateLatin('سند نقل من «${e.value.name}» إلى هنا (${piecesWord(e.value.codes.length)})')),
          ),
        ),
    ];
  }

  /// Another check of the same place and scope, once finished.
  List<Widget> _again(bool abandoned) {
    if (abandoned || scan['status'] == 'open') return const [];
    return [
      if (onCheckAgain != null) ...[
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('scan-check-again'),
          onPressed: onCheckAgain,
          icon: const Icon(Icons.manage_search),
          label: const Text('جرد تحقّق آخر لنفس النطاق'),
        ),
      ],
    ];
  }
}

/// A count's grams by karat, the server's figures (the owner, 27 Nov 2026: «اكمل»): each karat's grams
/// found of expected, and what is not found -- «بقي» while scanning, «لم يوجد» once finished.
class ScanKaratGrams extends StatelessWidget {
  const ScanKaratGrams({super.key, required this.scan});

  final Map<String, dynamic> scan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final open = scan['status'] == 'open';
    final rows = (scan['by_karat'] as List? ?? const []).whereType<Map>();
    String g(Object? v) => formatGrams((v as num? ?? 0).toDouble(), decimals: 2);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final k in rows)
        Text(
          isolateLatin('${k['karat']}K · موجود ${g(k['found_grams'])} من ${g(k['expected_grams'])} جم'
              '${(k['not_found_grams'] as num? ?? 0) > 0 ? ' · ${open ? 'بقي' : 'لم يوجد'} ${g(k['not_found_grams'])} جم' : ''}'),
          key: Key('scan-karat-${k['karat']}'),
          style: theme.textTheme.bodyMedium,
        ),
    ]);
  }
}

/// A count's figure -- its name and its number in a tile, coloured by its
/// tone: the scanning screen's and the result's alike (one tile).
class ScanFigure extends StatelessWidget {
  const ScanFigure(
      {super.key, required this.figureKey, required this.name, required this.value, this.of, this.tone});
  final String figureKey;
  final String name;
  final String value;

  /// What the value is of, small under it -- «من 122»: the figure on one line on a reader.
  final String? of;
  final SemanticTone? tone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tone?.container ?? theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(name, style: theme.textTheme.bodySmall?.copyWith(color: tone?.onContainer)),
        Text(isolateLatin(value), key: Key(figureKey),
            style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: tone?.onContainer)),
        if (of != null)
          Text(isolateLatin(of!), key: Key('$figureKey-of'),
              style: theme.textTheme.bodySmall?.copyWith(color: tone?.onContainer)),
      ]),
    );
  }
}

