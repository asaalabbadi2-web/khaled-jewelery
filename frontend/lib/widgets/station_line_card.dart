import 'package:flutter/material.dart';

import '../theme/app_semantic_colors.dart';
import '../theme/app_tokens.dart';
import '../utils/bidi.dart';
import '../utils/currency_utils.dart' show formatGrams;
import '../utils/display_date.dart';

/// One line of the station's list -- a supplier's receipt line, or a batch of the stock (the owner, 16 Dec 2026:
/// «الأسطر متشابهة ويصعب مسحها بصرياً بسرعة» -- «ابدأ مع شارة البطاقات الفاشلة»): read at a glance -- its karat
/// a coloured mark, its category's name large, its pieces and grams the figures, where it comes from in a small
/// line under them, and its state: not begun, at work, its labels failed. Every figure the server's
/// (services/pieces.pending_lines); the card adds none. The whole card opens the line.
class StationLineCard extends StatelessWidget {
  const StationLineCard({super.key, required this.line, required this.onTap});

  final Map<String, dynamic> line;
  final VoidCallback onTap;

  bool get _stock => line['kind'] == 'stock';
  bool get _open => line['open_batch'] == true;

  static String _g(Object? v) => formatGrams((v as num? ?? 0).toDouble(), decimals: 2);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final pieces = (line['pieces'] as num? ?? 0).toInt();
    final failed = (line['failed_labels'] as num? ?? 0).toInt();
    final weight = (line['weight'] as num? ?? 0).toDouble();
    final coded = (line['pieces_weight'] as num? ?? 0).toDouble();
    final karatTone = tones.karat(int.tryParse('${line['karat'] ?? ''}') ?? 0);
    final figure = theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800);
    final from = _stock
        ? 'من المخزون · ${line['safe_name'] ?? ''}'
        : '${line['supplier_name'] ?? ''} · ${line['invoice_number'] ?? ''}';
    final since = displayDate(line['date'], empty: '');
    Widget chip(String key, String words, SemanticTone tone) => Container(
          key: Key(key),
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 2),
          decoration: BoxDecoration(color: tone.container, borderRadius: BorderRadius.circular(AppRadius.chip)),
          child: Text(words, style: theme.textTheme.labelMedium?.copyWith(color: tone.onContainer, fontWeight: FontWeight.w700)),
        );
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.card),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Container(
                key: const Key('station-card-karat'),
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 2),
                decoration: BoxDecoration(
                  color: karatTone.container,
                  border: Border.all(color: karatTone.fg),
                  borderRadius: BorderRadius.circular(AppRadius.chip),
                ),
                child: Text(isolateLatin('${line['karat'] ?? ''}'),
                    style: theme.textTheme.labelLarge?.copyWith(color: karatTone.onContainer, fontWeight: FontWeight.w800)),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Text('${line['category_name'] ?? '-'}',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              ),
              const Icon(Icons.chevron_left),
            ]),
            const SizedBox(height: AppSpace.sm),
            Wrap(spacing: AppSpace.lg, runSpacing: AppSpace.xs, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(isolateLatin('$pieces قطعة'), key: const Key('station-card-pieces'), style: figure),
              Text(
                isolateLatin(_open ? '${_g(coded)} جم' : '${_g(coded)} من ${_g(weight)} جم'),
                key: const Key('station-card-grams'),
                style: figure,
              ),
            ]),
            if (!_open) ...[
              const SizedBox(height: AppSpace.xs),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(value: weight > 0 ? (coded / weight).clamp(0.0, 1.0) : 0, minHeight: 6),
              ),
              Text(isolateLatin('الباقي ${_g(line['rest'])} جم'), key: const Key('station-card-rest'), style: theme.textTheme.bodySmall),
            ],
            const SizedBox(height: AppSpace.xs),
            Text(
              isolateLatin([from, if (since.isNotEmpty) (_stock ? 'بدأت $since' : since)].join(' · ')),
              key: const Key('station-card-from'),
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: AppSpace.sm),
            Wrap(spacing: AppSpace.sm, runSpacing: AppSpace.xs, children: [
              pieces == 0
                  ? chip('station-card-state', 'لم تبدأ', tones.info)
                  : chip('station-card-state', 'جارية', tones.ready),
              if (failed > 0) chip('station-card-failed', isolateLatin('بطاقات فاشلة $failed'), tones.blocked),
            ]),
          ]),
        ),
      ),
    );
  }
}
