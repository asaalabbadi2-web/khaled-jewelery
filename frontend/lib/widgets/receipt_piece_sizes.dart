import 'package:flutter/material.dart';

import '../utils/currency_utils.dart' show formatGrams;
import 'inline_number_cell.dart';

/// One line of a receipt being completed, by the sizes of its pieces.
class ReceiptLineSizes {
  const ReceiptLineSizes({
    required this.index,
    required this.lineId,
    required this.name,
    required this.weights,
    required this.rest,
    required this.wagePerGram,
  });

  /// Its place among the invoice's lines, and the receipt's line it is.
  final int index;
  final int lineId;
  final String name;

  /// Its pieces' weights, and what of it is not coded.
  final List<double> weights;
  final double rest;
  final double wagePerGram;

  /// {a weight: how many pieces of it}, the largest first.
  Map<double, int> get sizes {
    final out = <double, int>{};
    for (final w in weights) {
      final key = (w * 1000).round() / 1000;
      out[key] = (out[key] ?? 0) + 1;
    }
    return Map.fromEntries(out.entries.toList()..sort((a, b) => b.key.compareTo(a.key)));
  }

  bool get _whole => weights.isNotEmpty && rest <= 0.0005;

  /// All its pieces of one size: its wage written for one piece.
  bool get oneSize => _whole && sizes.length == 1;

  /// Pieces of a few sizes, some repeated -- bars, not bangles each its own weight: its split offered.
  bool get splittable => _whole && sizes.length >= 2 && sizes.length <= 8 && sizes.values.any((n) => n > 1);
}

/// A size as it is said: «5», «31.1», «2.5» -- the grams' own figure, its trailing zeros dropped.
String _g(double w) => formatGrams(w).replaceFirst(RegExp(r'\.?0+$'), '');

/// «أحجام القطع» while a receipt's invoice is completed (the owner, 8 Dec 2026: «سبايك مختلف اوزانها واجورها» --
/// «مبلغ ثابت لكل سبيكة حسب حجمها»). The wage is per gram, always (9 Nov 2026), one line per bar size: a line of
/// bars of several sizes is offered its split by the server; a line of one size takes the wage of one piece,
/// its wage a gram worked out here. Lines of pieces each its own weight -- bangles -- are not shown.
class ReceiptPieceSizesPanel extends StatelessWidget {
  const ReceiptPieceSizesPanel({super.key, required this.lines, required this.onSplit, required this.onWagePerGram});

  final List<ReceiptLineSizes> lines;
  final Future<void> Function(int lineId) onSplit;
  final void Function(int index, double wagePerGram) onWagePerGram;

  @override
  Widget build(BuildContext context) {
    final shown = [for (final l in lines) if (l.splittable || l.oneSize && l.weights.length > 1) l];
    if (shown.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Card(
      key: const Key('receipt-piece-sizes'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('أحجام القطع', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'السطر الذي قطعه بأحجام مختلفة يُقسَّم سطرًا لكل حجم، ثم يُكتب أجر القطعة الواحدة لكل حجم.',
              style: theme.textTheme.bodySmall,
            ),
            for (final l in shown) ...[
              const Divider(),
              Text(
                '${l.name}: ${[for (final e in l.sizes.entries) '${_g(e.key)} × ${e.value}'].join('، ')}',
                textDirection: TextDirection.rtl,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 6),
              if (l.splittable)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FilledButton.tonalIcon(
                    key: Key('receipt-split-${l.lineId}'),
                    onPressed: () => onSplit(l.lineId),
                    icon: const Icon(Icons.call_split),
                    label: const Text('قسّمه حسب الأحجام'),
                  ),
                )
              else
                Builder(builder: (context) {
                  final size = l.sizes.keys.single;
                  return SizedBox(
                    width: 260,
                    child: InlineNumberCell(
                      key: ValueKey('piece-wage-${l.lineId}'),
                      value: l.wagePerGram * size,
                      fractionDigits: 2,
                      label: 'أجر القطعة الواحدة (${_g(size)} جم)',
                      onChanged: (v) => onWagePerGram(l.index, v / size),
                    ),
                  );
                }),
            ],
          ],
        ),
      ),
    );
  }
}
