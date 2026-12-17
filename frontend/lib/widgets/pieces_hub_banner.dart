import 'package:flutter/material.dart';

import '../api_service.dart';
import '../models/report_contract.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_tokens.dart';
import '../utils/bidi.dart';
import '../utils/currency_utils.dart';
import 'summary_figure.dart';

/// «تحليل القطع والمخزون» أول مركز التقارير، كما اعتمده المالك في التصوّر
/// (18 ديسمبر 2026): عنوان وسطر يقول ما فيه، وزرّ «افتح التحليل»، وأربعة
/// أرقام من الملخّص نفسه (reports/pieces-summary) -- القطع، والمبيع في 30
/// يومًا، والقليل، وما يكفي أكثر من سنة. الأرقام تُقرأ وحدها بعد أن يظهر
/// المركز؛ وإن تعذّرت قيل ذلك، والزرّ يعمل في كل حال (لا طريق مسدود).
class PiecesHubBanner extends StatefulWidget {
  const PiecesHubBanner({super.key, required this.api, required this.onOpen});

  final ApiService api;
  final VoidCallback onOpen;

  @override
  State<PiecesHubBanner> createState() => _PiecesHubBannerState();
}

class _PiecesHubBannerState extends State<PiecesHubBanner> {
  late Future<ReportData> _future = _read();

  Future<ReportData> _read() async => ReportData.fromJson(await widget.api.getPiecesSummary());

  void _retry() {
    setState(() {
      _future = _read();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    return Card(
      key: const ValueKey('pieces-hub'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpace.lg,
              runSpacing: AppSpace.md,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.insights, color: theme.colorScheme.primary),
                          const SizedBox(width: AppSpace.sm),
                          Flexible(
                            child: Text('تحليل القطع والمخزون',
                                style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpace.xs),
                      Text(
                        'ملخّص واحد لكل تصنيف: ما في المخزون، وما بِيع، وكم يكفي، وما ركد. '
                        'كل رقم يفتح تقريره المتخصص على التصنيف نفسه.',
                        style: text.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                FilledButton.icon(
                  key: const ValueKey('pieces-hub-open'),
                  onPressed: widget.onOpen,
                  icon: const Icon(Icons.chevron_left),
                  label: const Text('افتح التحليل'),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.lg),
            FutureBuilder<ReportData>(
              future: _future,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const LinearProgressIndicator(key: ValueKey('pieces-hub-loading'));
                }
                if (snap.hasError) {
                  return Row(
                    key: const ValueKey('pieces-hub-error'),
                    children: [
                      Icon(Icons.error_outline, color: theme.colorScheme.error),
                      const SizedBox(width: AppSpace.sm),
                      const Expanded(child: Text('تعذّر قراءة أرقام التحليل')),
                      TextButton(onPressed: _retry, child: const Text('إعادة المحاولة')),
                    ],
                  );
                }
                return _figures(context, snap.data!);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _figures(BuildContext context, ReportData summary) {
    final tones = AppSemanticColors.of(context);
    final t = summary.totals;
    num n(Object? v) => (v as num?) ?? 0;
    final short = [for (final r in summary.rows) if (r['state'] == 'قليل') r];
    final first = short.isEmpty ? null : short.first;
    return Wrap(
      spacing: AppSpace.md,
      runSpacing: AppSpace.md,
      children: [
        SummaryFigure(
          key: const ValueKey('pieces-hub-pieces'),
          label: 'قطع في المخزون',
          value: formatAmount(n(t['pieces']), decimals: 0),
          note: '${ltrIsolate(formatGrams(n(t['weight']), decimals: 2))} جم',
        ),
        SummaryFigure(
          key: const ValueKey('pieces-hub-sold'),
          label: 'بِيع في 30 يومًا',
          value: formatGrams(n(t['sold_30']), decimals: 2),
          note: 'جم، كل التصنيفات',
        ),
        SummaryFigure(
          key: const ValueKey('pieces-hub-short'),
          label: 'مخزون قليل',
          tone: short.isEmpty ? null : tones.warning,
          value: formatAmount(n(t['short']), decimals: 0),
          note: first == null
              ? 'لا تصنيف قليل'
              : '${first['category']} — يكفي '
                  '${ltrIsolate(formatAmount(n(first['cover']), decimals: 0))} يومًا'
                  '${short.length > 1 ? '، و${ltrIsolate('${short.length - 1}')} غيره' : ''}',
        ),
        SummaryFigure(
          key: const ValueKey('pieces-hub-a-year'),
          label: 'يكفي أكثر من سنة',
          tone: tones.info,
          value: formatAmount(n(t['a_year']), decimals: 0),
          note: 'تصنيفًا',
        ),
      ],
    );
  }
}
