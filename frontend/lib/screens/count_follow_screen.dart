import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:provider/provider.dart';

import '../api_service.dart';
import '../providers/auth_provider.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_tokens.dart';
import '../utils/bidi.dart';
import '../utils/display_date.dart';
import '../widgets/app_state_views.dart';
import 'piece_scan_screen.dart';
import 'pieces_screen.dart';

/// «متابعة الجرد» (ADR-115 م1ب; the owner, 15 Dec 2026: «اعتمد»): where the next count is needed -- the pieces
/// in stock by place and category, each group with its pieces, its last count, how many no count has seen and
/// how many its last count said missing, the neediest first as the server orders them. A summary that leads:
/// its figures open the one pieces list filtered to those pieces, and «ابدأ جرده» the count by scan on that
/// place and category. Nothing here is judged on the screen -- every figure the server's.
class CountFollowScreen extends StatefulWidget {
  const CountFollowScreen({super.key, required this.api});

  final ApiService api;

  @override
  State<CountFollowScreen> createState() => _CountFollowScreenState();
}

class _CountFollowScreenState extends State<CountFollowScreen> {
  Map<String, dynamic>? _data;
  Object? _error;
  int? _placeId;
  String? _karat;
  int? _sectionId;
  final _number = NumberFormat('#,##0', 'en');
  final _grams = NumberFormat('#,##0.00', 'en');

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final data = await widget.api.getCountOverview();
      if (mounted) setState(() => _data = data);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  List<Map<String, dynamic>> get _groups =>
      ((_data?['groups'] as List?) ?? const []).cast<Map<String, dynamic>>();

  /// The groups the filters keep, in the server's order.
  List<Map<String, dynamic>> get _shown => [
        for (final g in _groups)
          if ((_placeId == null || (g['place'] as Map)['id'] == _placeId) &&
              (_karat == null || '${(g['category'] as Map)['karat']}' == _karat) &&
              (_sectionId == null || ((g['category'] as Map)['section'] as Map?)?['id'] == _sectionId))
            g,
      ];

  bool get _canCount => context.read<AuthProvider>().hasPermission('inventory.count');

  void _openPieces(Map<String, dynamic> g, {String? count}) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PiecesScreen(
        api: widget.api,
        initialCategoryId: (g['category'] as Map)['id'] as int?,
        initialSafeBoxId: (g['place'] as Map)['id'] as int?,
        initialCount: count,
      ),
    ));
  }

  Future<void> _startCount(Map<String, dynamic> g) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PieceScanScreen(
        api: widget.api,
        initialLocationId: (g['place'] as Map)['id'] as int?,
        initialCategoryId: (g['category'] as Map)['id'] as int?,
      ),
    ));
    if (mounted) _load();
  }

  static String lastCountLine(Map<String, dynamic>? last) {
    if (last == null) return 'لم يُجرد';
    final early = last['complete'] == false ? ' (أُنهي مبكرًا)' : '';
    return isolateLatin('${displayDate(last['date'])} · ${last['kind_words'] ?? ''}$early');
  }

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('متابعة الجرد'),
            actions: [
              IconButton(key: const Key('follow-refresh'), tooltip: 'تحديث', onPressed: _load,
                  icon: const Icon(Icons.refresh)),
            ],
          ),
          body: _body(context),
        ),
      );

  Widget _body(BuildContext context) {
    if (_error != null && _data == null) {
      return AppErrorView(title: 'تعذّر تحميل متابعة الجرد', error: _error, onRetry: _load);
    }
    if (_data == null) return const AppLoadingView();
    if (_groups.isEmpty) {
      return const AppEmptyView(title: 'لا قطع في المخزون', hint: 'متابعة الجرد للقطع المرمّزة في أماكنها.',
          icon: Icons.fact_check_outlined);
    }
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= piecesTableFrom;
      final shown = _shown;
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(AppSpace.lg),
          children: [
            _summary(context),
            const SizedBox(height: AppSpace.md),
            _filters(context, wide, box.maxWidth - 2 * AppSpace.lg),
            const SizedBox(height: AppSpace.md),
            if (shown.isEmpty)
              const Padding(
                padding: EdgeInsets.all(AppSpace.lg),
                child: Text('لا مجموعات بهذه التصفية', textAlign: TextAlign.center),
              )
            else if (wide)
              _table(context, shown)
            else
              for (final g in shown) _card(context, g),
          ],
        ),
      );
    });
  }

  Widget _summary(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final s = Map<String, dynamic>.from(_data!['summary'] as Map);
    Widget figure(String key, String name, Object? value, SemanticTone? tone) => Container(
          key: Key('follow-summary-$key'),
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
          decoration: BoxDecoration(
            color: tone?.container ?? theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(AppRadius.card),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(name, style: theme.textTheme.bodySmall?.copyWith(color: tone?.onContainer)),
            Text(_number.format(value as num? ?? 0),
                key: Key('follow-summary-$key-value'),
                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: tone?.onContainer)),
          ]),
        );
    return Wrap(spacing: AppSpace.md, runSpacing: AppSpace.sm, children: [
      figure('missing', 'ناقصة في آخر جرد', s['missing'], (s['missing'] as num? ?? 0) > 0 ? tones.blocked : null),
      figure('never-seen', 'لم تُرَ في أي جرد', s['never_seen'], (s['never_seen'] as num? ?? 0) > 0 ? tones.warning : null),
      figure('never-counted', 'مجموعات لم تُجرد', s['groups_never_counted'], null),
      figure('pieces', 'القطع في المخزون', s['pieces'], null),
    ]);
  }

  Widget _filters(BuildContext context, bool wide, double room) {
    InputDecoration box(String label) => InputDecoration(labelText: label, isDense: true);
    Widget sized(Widget child) => SizedBox(width: wide ? 200 : (room - AppSpace.md) / 2, child: child);
    final places = <int, String>{
      for (final g in _groups)
        if ((g['place'] as Map)['id'] != null) (g['place'] as Map)['id'] as int: '${(g['place'] as Map)['name']}',
    };
    final karats = {for (final g in _groups) if ((g['category'] as Map)['karat'] != null) '${(g['category'] as Map)['karat']}'}
        .toList()
      ..sort();
    final sections = <int, String>{
      for (final g in _groups)
        if (((g['category'] as Map)['section'] as Map?)?['id'] != null)
          ((g['category'] as Map)['section'] as Map)['id'] as int: '${((g['category'] as Map)['section'] as Map)['name']}',
    };
    return Wrap(spacing: AppSpace.md, runSpacing: AppSpace.sm, children: [
      sized(DropdownButtonFormField<int?>(
        key: const Key('follow-place'),
        isExpanded: true,
        initialValue: _placeId,
        decoration: box('المكان'),
        items: [
          const DropdownMenuItem<int?>(value: null, child: Text('الكل')),
          for (final e in places.entries)
            DropdownMenuItem<int?>(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
        ],
        onChanged: (v) => setState(() => _placeId = v),
      )),
      sized(DropdownButtonFormField<String?>(
        key: const Key('follow-karat'),
        isExpanded: true,
        initialValue: _karat,
        decoration: box('العيار'),
        items: [
          const DropdownMenuItem<String?>(value: null, child: Text('الكل')),
          for (final k in karats) DropdownMenuItem<String?>(value: k, child: Text(k)),
        ],
        onChanged: (v) => setState(() => _karat = v),
      )),
      sized(DropdownButtonFormField<int?>(
        key: const Key('follow-section'),
        isExpanded: true,
        initialValue: _sectionId,
        decoration: box('القسم'),
        items: [
          const DropdownMenuItem<int?>(value: null, child: Text('الكل')),
          for (final e in sections.entries)
            DropdownMenuItem<int?>(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
        ],
        onChanged: (v) => setState(() => _sectionId = v),
      )),
    ]);
  }

  /// A figure that opens its pieces: a number, a link when there are some.
  Widget _link(Map<String, dynamic> g, String key, Object? value, {String? count, SemanticTone? tone}) {
    final n = value as num? ?? 0;
    final text = Text(_number.format(n),
        style: TextStyle(fontWeight: FontWeight.w800, color: n > 0 ? tone?.fg : null));
    if (n == 0) return text;
    return InkWell(
      key: Key('follow-$key-${(g['place'] as Map)['id']}-${(g['category'] as Map)['id']}'),
      onTap: () => _openPieces(g, count: count),
      child: Padding(padding: const EdgeInsets.symmetric(vertical: AppSpace.xs), child: text),
    );
  }

  Widget _startButton(Map<String, dynamic> g) => _canCount && (g['place'] as Map)['id'] != null
      ? OutlinedButton.icon(
          key: Key('follow-start-${(g['place'] as Map)['id']}-${(g['category'] as Map)['id']}'),
          onPressed: () => _startCount(g),
          icon: const Icon(Icons.sensors, size: 18),
          label: const Text('ابدأ جرده'),
        )
      : const SizedBox.shrink();

  Widget _table(BuildContext context, List<Map<String, dynamic>> shown) {
    final tones = AppSemanticColors.of(context);
    final theme = Theme.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        key: const Key('follow-table'),
        columnSpacing: AppSpace.lg,
        columns: [
          for (final name in ['المكان', 'التصنيف', 'القطع', 'آخر جرد', 'لم تُرَ', 'ناقصة', ''])
            DataColumn(label: Text(name, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700))),
        ],
        rows: [
          for (final g in shown)
            DataRow(
              key: ValueKey('follow-row-${(g['place'] as Map)['id']}-${(g['category'] as Map)['id']}'),
              cells: [
                DataCell(Text('${(g['place'] as Map)['name'] ?? ''}')),
                DataCell(Text('${(g['category'] as Map)['name'] ?? ''}',
                    style: const TextStyle(fontWeight: FontWeight.w700))),
                DataCell(Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _link(g, 'pieces', g['pieces']),
                      Text(isolateLatin('${_grams.format(g['grams'] as num? ?? 0)} جم'), style: theme.textTheme.bodySmall),
                    ])),
                DataCell(Text(lastCountLine(g['last_count'] as Map<String, dynamic>?))),
                DataCell(_link(g, 'never-seen', g['never_seen'], count: 'never_seen', tone: tones.warning)),
                DataCell(_link(g, 'missing', g['missing'], count: 'missing', tone: tones.blocked)),
                DataCell(_startButton(g)),
              ],
            ),
        ],
      ),
    );
  }

  Widget _card(BuildContext context, Map<String, dynamic> g) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    return Card(
      key: ValueKey('follow-card-${(g['place'] as Map)['id']}-${(g['category'] as Map)['id']}'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${(g['category'] as Map)['name'] ?? ''}',
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
          Text(isolateLatin('${(g['place'] as Map)['name'] ?? ''} · آخر جرد: '
              '${lastCountLine(g['last_count'] as Map<String, dynamic>?)}'), style: theme.textTheme.bodySmall),
          const SizedBox(height: AppSpace.sm),
          Wrap(spacing: AppSpace.lg, runSpacing: AppSpace.xs, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [const Text('القطع '), _link(g, 'pieces', g['pieces'])]),
            Row(mainAxisSize: MainAxisSize.min,
                children: [const Text('لم تُرَ '), _link(g, 'never-seen', g['never_seen'], count: 'never_seen', tone: tones.warning)]),
            Row(mainAxisSize: MainAxisSize.min,
                children: [const Text('ناقصة '), _link(g, 'missing', g['missing'], count: 'missing', tone: tones.blocked)]),
          ]),
          Align(alignment: AlignmentDirectional.centerEnd, child: _startButton(g)),
        ]),
      ),
    );
  }
}
