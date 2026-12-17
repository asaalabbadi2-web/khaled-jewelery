import 'package:flutter/material.dart';

import '../api_service.dart';
import '../models/report_contract.dart';
import '../screens/reports/pieces_summary_screen.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_tokens.dart';
import '../utils/bidi.dart';
import '../utils/currency_utils.dart';

/// «تحليل القطع والمخزون» في لوحة المدير (المالك، 18 ديسمبر 2026): بطاقة تنبيه
/// لا تظهر إلا حين يستحق شيء الانتباه -- تصنيف مخزونه قليل بإيقاع البيع، أو
/// تصنيفات تكفي أكثر من سنة -- وتفتح الملخّص في مركز التقارير. تقرأ ما يقرؤه
/// الملخّص نفسه (reports/pieces-summary): الحال حكم الخادم، والبطاقة ترسم.
/// تُحمَّل وحدها بعد أن تظهر اللوحة، فلا تبطئها.
class PiecesAlertCard extends StatefulWidget {
  const PiecesAlertCard({super.key, required this.api});

  final ApiService api;

  @override
  State<PiecesAlertCard> createState() => _PiecesAlertCardState();
}

class _PiecesAlertCardState extends State<PiecesAlertCard> {
  late Future<ReportData> _future = _read();

  Future<ReportData> _read() async => ReportData.fromJson(await widget.api.getPiecesSummary());

  void _retry() {
    setState(() {
      _future = _read();
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ReportData>(
      future: _future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) return const SizedBox.shrink();
        if (snap.hasError) {
          return Card(
            key: const ValueKey('pieces-alert-error'),
            child: ListTile(
              leading: Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
              title: const Text('تعذّر تحميل تنبيه القطع والمخزون'),
              trailing: TextButton(onPressed: _retry, child: const Text('إعادة المحاولة')),
            ),
          );
        }
        final summary = snap.data!;
        final short = [for (final r in summary.rows) if (r['state'] == 'قليل') r];
        final aYear = (summary.totals['a_year'] as num?)?.toInt() ?? 0;
        if (short.isEmpty && aYear == 0) return const SizedBox.shrink();
        return _card(context, short, aYear);
      },
    );
  }

  Widget _card(BuildContext context, List<ReportRow> short, int aYear) {
    final tones = AppSemanticColors.of(context);
    final text = Theme.of(context).textTheme;
    final tone = short.isNotEmpty ? tones.warning : tones.info;
    return Card(
      key: const ValueKey('pieces-alert'),
      color: tone.container,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.card),
        onTap: () => Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => PiecesSummaryScreen(api: widget.api))),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.lg),
          child: Row(
            children: [
              Icon(Icons.inventory_2_outlined, color: tone.onContainer),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('القطع والمخزون',
                        style: text.titleSmall?.copyWith(color: tone.onContainer, fontWeight: FontWeight.w700)),
                    for (final r in short.take(3))
                      Text(
                        'مخزون قليل: ${r['category']} يكفي '
                        '${ltrIsolate(formatAmount((r['cover'] as num?) ?? 0, decimals: 0))} يومًا',
                        key: ValueKey('pieces-alert-short-${r['category_id']}'),
                        style: text.bodyMedium?.copyWith(color: tone.onContainer),
                      ),
                    if (short.length > 3)
                      Text('و${ltrIsolate('${short.length - 3}')} تصنيفات أخرى قليلة',
                          style: text.bodySmall?.copyWith(color: tone.onContainer)),
                    if (aYear > 0)
                      Text('${ltrIsolate('$aYear')} تصنيفًا تكفي أكثر من سنة',
                          key: const ValueKey('pieces-alert-a-year'),
                          style: text.bodyMedium?.copyWith(color: tone.onContainer)),
                  ],
                ),
              ),
              Icon(Icons.chevron_left, color: tone.onContainer),
            ],
          ),
        ),
      ),
    );
  }
}
