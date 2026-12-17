import 'package:flutter/material.dart';

import '../../api_service.dart';
import '../../models/report_contract.dart';
import '../../theme/app_breakpoints.dart';
import '../../theme/app_semantic_colors.dart';
import '../../theme/app_tokens.dart';
import '../../utils/bidi.dart';
import '../../utils/currency_utils.dart';
import '../../utils/display_date.dart';
import '../../widgets/app_state_views.dart';
import '../../widgets/report_shell.dart';
import '../pieces_screen.dart';
import 'category_weight_audit_report_screen.dart';
import 'model_movement_report_screen.dart';
import 'model_reorder_report_screen.dart';
import 'sales_analysis_report_screen.dart';
import 'slow_pieces_report_screen.dart';

/// «تحليل القطع والمخزون» (the owner, 18 Dec 2026, approving the design): the
/// showroom's categories at a glance -- pieces, grams, sales, how long each
/// lasts, what sits -- each figure opening the report that explains it, on
/// the row's category; the gold with no piece, in its parts; the reports it
/// leads to. The reports stay in their sections of the centre: this is the
/// one door to them. Every figure is the server's (reports/pieces-summary,
/// reports/uncoded-gold): nothing is reckoned here.
class PiecesSummaryScreen extends StatefulWidget {
  const PiecesSummaryScreen({super.key, required this.api, this.now});

  final ApiService api;

  /// Today, for tests.
  final DateTime Function()? now;

  @override
  State<PiecesSummaryScreen> createState() => _PiecesSummaryScreenState();
}

class _PiecesSummaryScreenState extends State<PiecesSummaryScreen> {
  static const _paces = [30, 60, 90];
  static const _slowDays = 90;

  int _pace = 90;
  ReportData? _summary;
  ReportData? _uncoded;
  Object? _error;
  int _ask = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ask = ++_ask;
    setState(() => _error = null);
    try {
      final read = await Future.wait([
        widget.api.getPiecesSummary(pace: _pace, slowDays: _slowDays),
        widget.api.getUncodedGold(),
      ]);
      if (!mounted || ask != _ask) return;
      setState(() {
        _summary = ReportData.fromJson(read[0]);
        _uncoded = ReportData.fromJson(read[1]);
      });
    } catch (e) {
      if (!mounted || ask != _ask) return;
      setState(() => _error = e);
    }
  }

  DateTime _day(String key) => DateTime.parse('${_summary!.totals[key]}');

  DateTimeRange get _range30 =>
      DateTimeRange(start: _day('from_30'), end: _summary!.end!);
  DateTimeRange get _rangePace =>
      DateTimeRange(start: _day('from_pace'), end: _summary!.end!);
  DateTimeRange get _today =>
      DateTimeRange(start: _summary!.end!, end: _summary!.end!);

  void _open(Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));

  /// What a row's figure opens, on its category.
  void _drill(String figure, ReportRow row) {
    final id = row['category_id'] as int;
    final filters = [ReportFilter.category(id, '${row['category']}')];
    final api = widget.api;
    _open(switch (figure) {
      'pieces' => PiecesScreen(api: api, initialCategoryId: id),
      'weight' => CategoryWeightAuditReportScreen(api: api, isArabic: true),
      'sold_30' => SalesAnalysisReportScreen(
        api: api,
        now: widget.now,
        filters: filters,
        initialChoices: const {'by': 'model'},
        initialRange: _range30,
      ),
      'sold_pace' => SalesAnalysisReportScreen(
        api: api,
        now: widget.now,
        filters: filters,
        initialChoices: const {'by': 'model'},
        initialRange: _rangePace,
      ),
      'cover' || 'state' => ModelReorderReportScreen(
        api: api,
        now: widget.now,
        filters: filters,
        initialChoices: {'days': '$_pace'},
        initialRange: _today,
      ),
      'slow' => SlowPiecesReportScreen(
        api: api,
        now: widget.now,
        filters: filters,
        initialChoices: const {'min_days': '$_slowDays'},
        initialRange: _today,
      ),
      _ => ModelMovementReportScreen(
        api: api,
        now: widget.now,
        filters: filters,
        initialRange: _rangePace,
      ),
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('تحليل القطع والمخزون')),
      body: _body(context),
    );
  }

  Widget _body(BuildContext context) {
    if (_error != null && _summary == null) {
      return AppErrorView(
        title: 'تعذّر تحميل تحليل القطع والمخزون',
        error: _error,
        onRetry: _load,
      );
    }
    final summary = _summary, uncoded = _uncoded;
    if (summary == null || uncoded == null) return const AppLoadingView();
    final wide = MediaQuery.sizeOf(context).width >= AppBreakpoints.wide;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(AppSpace.lg),
        children: [
          _when(context, summary),
          const SizedBox(height: AppSpace.md),
          _paceChoice(),
          const SizedBox(height: AppSpace.lg),
          _figures(context, summary, uncoded),
          const SizedBox(height: AppSpace.xl),
          Text('حسب التصنيف', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpace.xs),
          Text(
            'الأرقام الملوّنة تفتح تقريرها على التصنيف نفسه',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: AppSpace.sm),
          if (summary.rows.isEmpty)
            const Padding(
              padding: EdgeInsets.all(AppSpace.lg),
              child: Text(
                'لا تصنيفات في المعروض بعد: لا مخزون عليها ولا بيع في الإيقاع المختار',
              ),
            )
          else if (wide)
            _table(context, summary)
          else
            ..._cards(context, summary),
          const SizedBox(height: AppSpace.xl),
          _uncodedSection(context, uncoded),
          const SizedBox(height: AppSpace.xl),
          _reports(context),
        ],
      ),
    );
  }

  /// The days the figures read: the stock today, the 30 days and the pace's.
  Widget _when(BuildContext context, ReportData summary) {
    final style = Theme.of(context).textTheme.bodyMedium;
    return Wrap(
      key: const ValueKey('pieces-summary-when'),
      spacing: AppSpace.lg,
      runSpacing: AppSpace.xs,
      children: [
        Text(
          'المخزون: الآن، ${ltrIsolate(displayDate(summary.end))}',
          style: style,
        ),
        Text(
          '30 يومًا: ${ltrIsolate(displayDate(_day('from_30')))} – ${ltrIsolate(displayDate(summary.end))}',
          style: style,
        ),
        Text(
          '$_pace يومًا: ${ltrIsolate(displayDate(_day('from_pace')))} – ${ltrIsolate(displayDate(summary.end))}',
          style: style,
        ),
        if (summary.readAt != null)
          Text(
            'قُرئ ${ltrIsolate(displayDateTime(summary.readAt))}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
  }

  Widget _paceChoice() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: SegmentedButton<int>(
      key: const ValueKey('pieces-summary-pace'),
      showSelectedIcon: false,
      segments: [
        for (final p in _paces)
          ButtonSegment(value: p, label: Text('إيقاع $p يومًا')),
      ],
      selected: {_pace},
      onSelectionChanged: (s) {
        setState(() => _pace = s.first);
        _load();
      },
    ),
  );

  Widget _figures(
    BuildContext context,
    ReportData summary,
    ReportData uncoded,
  ) {
    final tones = AppSemanticColors.of(context);
    final t = summary.totals;
    num n(Object? v) => (v as num?) ?? 0;
    return Wrap(
      spacing: AppSpace.md,
      runSpacing: AppSpace.md,
      children: [
        _Figure(
          label: 'قطع مرمّزة في المخزون',
          value: formatAmount(n(t['pieces']), decimals: 0),
          note:
              '${ltrIsolate(formatGrams(n(t['weight']), decimals: 2))} جم في المعروض',
        ),
        _Figure(
          label: 'بِيع في 30 يومًا',
          value: formatGrams(n(t['sold_30']), decimals: 2),
          note: 'جم',
        ),
        _Figure(
          key: const ValueKey('pieces-summary-short'),
          label: 'مخزون قليل',
          tone: tones.warning,
          value: formatAmount(n(t['short']), decimals: 0),
          note: 'يكفي أقل من $_pace يومًا',
        ),
        _Figure(
          label: 'يكفي أكثر من سنة',
          tone: tones.info,
          value: formatAmount(n(t['a_year']), decimals: 0),
          note: 'تصنيفًا بإيقاع $_pace يومًا',
        ),
        _Figure(
          label: 'راكدة أكثر من $_slowDays يومًا',
          value: formatAmount(n(t['slow']), decimals: 0),
          note: 'قطعة',
        ),
        _Figure(
          label: 'ذهب المعروض بلا رقم قطعة',
          value: formatGrams(n(uncoded.totals['uncoded']), decimals: 2),
          note: 'جم = الدفاتر − القطع المرمّزة',
        ),
      ],
    );
  }

  /// A row's figure: the colour of a link, and its report a tap away.
  Widget _link(
    BuildContext context,
    String figure,
    ReportRow row,
    String text,
  ) {
    final color = Theme.of(context).colorScheme.primary;
    return InkWell(
      key: ValueKey('pieces-summary-${row['category_id']}-$figure'),
      borderRadius: BorderRadius.circular(AppRadius.chip),
      onTap: () => _drill(figure, row),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xs,
          vertical: AppSpace.sm,
        ),
        child: Text(
          text,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w600,
            decoration: TextDecoration.underline,
            decorationStyle: TextDecorationStyle.dotted,
            decorationColor: color,
          ),
        ),
      ),
    );
  }

  String _cell(ReportRow row, String key) {
    final v = row[key];
    if (v == null) return '—';
    return switch (key) {
      'weight' ||
      'sold_30' ||
      'sold_pace' => ltrIsolate(formatGrams(v as num, decimals: 2)),
      'last' => ltrIsolate(displayDate(v)),
      'pieces' ||
      'cover' ||
      'slow' => ltrIsolate(formatAmount(v as num, decimals: 0)),
      _ => '$v',
    };
  }

  Widget _state(BuildContext context, String state) {
    final tones = AppSemanticColors.of(context);
    final tone = switch (state) {
      'قليل' || 'نفد' => tones.warning,
      'أكثر من سنة' => tones.info,
      _ => null,
    };
    return Chip(
      label: Text(state),
      visualDensity: VisualDensity.compact,
      backgroundColor: tone?.container,
      labelStyle: TextStyle(color: tone?.onContainer),
    );
  }

  static const _linked = {
    'pieces',
    'weight',
    'sold_30',
    'sold_pace',
    'cover',
    'slow',
  };

  Widget _table(BuildContext context, ReportData summary) {
    final columns = summary.columns;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        key: const ValueKey('pieces-summary-table'),
        columns: [
          for (final c in columns)
            DataColumn(label: Text(c.label), numeric: c.isFigure),
        ],
        rows: [
          for (final row in summary.rows)
            DataRow(
              cells: [
                for (final c in columns)
                  DataCell(switch (c.key) {
                    'category' => _link(
                      context,
                      'category',
                      row,
                      '${row['category']}',
                    ),
                    'state' => InkWell(
                      onTap: () => _drill('state', row),
                      child: _state(context, '${row['state']}'),
                    ),
                    final k
                        when _linked.contains(k) &&
                            row[k] != null &&
                            row[k] != 0 =>
                      _link(context, k, row, _cell(row, k)),
                    final k => Text(_cell(row, k)),
                  }),
              ],
            ),
        ],
      ),
    );
  }

  /// On a phone the table is cards: a category, its state, four figures each a button.
  List<Widget> _cards(BuildContext context, ReportData summary) => [
    for (final row in summary.rows)
      Card(
        key: ValueKey('pieces-summary-card-${row['category_id']}'),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _link(
                      context,
                      'category',
                      row,
                      '${row['category']}',
                    ),
                  ),
                  _state(context, '${row['state']}'),
                ],
              ),
              Wrap(
                spacing: AppSpace.sm,
                children: [
                  for (final (k, label) in [
                    ('pieces', 'القطع'),
                    ('weight', 'الوزن (جم)'),
                    ('sold_pace', 'بِيع $_pace يومًا (جم)'),
                    ('cover', 'يكفي (يوم)'),
                  ])
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 140,
                        minHeight: 48,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          row[k] == null || row[k] == 0
                              ? Padding(
                                  padding: const EdgeInsets.all(AppSpace.xs),
                                  child: Text(_cell(row, k)),
                                )
                              : _link(context, k, row, _cell(row, k)),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
  ];

  Widget _uncodedSection(BuildContext context, ReportData uncoded) {
    final text = Theme.of(context).textTheme;
    return Column(
      key: const ValueKey('pieces-summary-uncoded'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('ممَّ يتكوّن ذهب المعروض بلا رقم قطعة', style: text.titleMedium),
        const SizedBox(height: AppSpace.xs),
        Text(
          'بلا رقم = ما في الدفاتر ولم يُرمَّز قطعًا. منه ما لا تصنيف له، ومنه ما على تصنيف ولا قطعة له، '
          'ومنه السالب: تصنيف خرج منه أكثر مما دخله، ويصحّحه الجرد. لا يشمل الكسر والعُهد.',
          style: text.bodySmall,
        ),
        const SizedBox(height: AppSpace.sm),
        if (uncoded.rows.isEmpty || uncoded.columns.isEmpty)
          const Text('لا ذهب في المعروض بلا رقم قطعة')
        else
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              columns: [
                for (final c in uncoded.columns)
                  DataColumn(label: Text(c.label), numeric: c.isFigure),
              ],
              rows: [
                for (final row in uncoded.rows)
                  DataRow(
                    cells: [
                      for (final c in uncoded.columns)
                        DataCell(
                          Text(
                            c.key == 'place'
                                ? '${row[c.key]}'
                                : c.key == 'karat'
                                ? ltrIsolate('${row[c.key]}')
                                : ltrIsolate(
                                    formatGrams(
                                      (row[c.key] as num?) ?? 0,
                                      decimals: 2,
                                    ),
                                  ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        for (final row in uncoded.rows)
          for (final (key, words) in [
            ('on_category_by', 'على تصنيف بلا قطعة'),
            ('below_zero_by', 'سالب'),
          ])
            if ((row[key] as List? ?? const []).isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.xs),
                child: Text(
                  '${row['place']} عيار ${ltrIsolate('${row['karat']}')} — $words: ${[for (final c in (row[key] as List).take(3)) '«${(c as Map)['category']}» ${ltrIsolate(formatGrams(c['grams'] as num, decimals: 2))}'].join('، ')}',
                  style: text.bodySmall,
                ),
              ),
      ],
    );
  }

  Widget _reports(BuildContext context) {
    final api = widget.api;
    final entries = <(String, String, Widget Function())>[
      (
        'القطع',
        'العمل اليومي على القطع: البحث والفلاتر وسجلّ كل قطعة',
        () => PiecesScreen(api: api),
      ),
      (
        'تحليل المبيعات',
        'الأكثر مبيعًا حسب التصنيف والموديل والمقاس — في «كيف كان أداؤنا؟»',
        () => SalesAnalysisReportScreen(api: api, now: widget.now),
      ),
      (
        'حركة الموديلات',
        'ما دخل وما خرج وما عاد لكل موديل — في «كيف كان أداؤنا؟»',
        () => ModelMovementReportScreen(api: api, now: widget.now),
      ),
      (
        'القطع الراكدة',
        'كم بقيت كل قطعة، ومن أين جاءت — في «أين نقف اليوم؟»',
        () => SlowPiecesReportScreen(api: api, now: widget.now),
      ),
      (
        'ما يُطلب من المورد',
        'الموديلات والمقاسات التي نفدت أو قاربت — في «أين نقف اليوم؟»',
        () => ModelReorderReportScreen(api: api, now: widget.now),
      ),
      (
        'جرد الأوزان حسب التصنيف',
        'وزن كل تصنيف في الدفاتر مقابل قطعه — في «هل الدفاتر سليمة؟»',
        () => CategoryWeightAuditReportScreen(api: api, isArabic: true),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'التقارير المتخصصة',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        for (final (title, words, screen) in entries)
          ListTile(
            key: ValueKey('pieces-summary-report-$title'),
            title: Text(title),
            subtitle: Text(words),
            trailing: const Icon(Icons.chevron_left),
            onTap: () => _open(screen()),
          ),
      ],
    );
  }
}

class _Figure extends StatelessWidget {
  const _Figure({
    super.key,
    required this.label,
    required this.value,
    required this.note,
    this.tone,
  });

  final String label;
  final String value;
  final String note;
  final SemanticTone? tone;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final fg = tone?.onContainer;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 280),
      child: Card(
        color: tone?.container,
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: text.bodySmall?.copyWith(color: fg)),
              Text(
                ltrIsolate(value),
                style: text.headlineSmall?.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(note, style: text.bodySmall?.copyWith(color: fg)),
            ],
          ),
        ),
      ),
    );
  }
}
