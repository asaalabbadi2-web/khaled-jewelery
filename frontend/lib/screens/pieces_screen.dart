import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';

import '../api_service.dart';
import '../models/permissions_model.dart' show PermissionCodes;
import '../models/safe_box_model.dart';
import '../providers/auth_provider.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_tokens.dart';
import '../utils/bidi.dart';
import '../utils/display_date.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_state_views.dart';
import '../widgets/label_preview.dart';
import '../widgets/piece_edit_dialog.dart';
import '../widgets/piece_history_view.dart';
import '../widgets/piece_label_actions.dart';
import '../widgets/piece_split_dialog.dart';
import '../widgets/pieces_more_filters_dialog.dart';
import '../models/report_contract.dart';
import '../utils/report_export.dart';
import 'items_screen_enhanced.dart' show showCategoriesManagement;
import 'piece_models_screen.dart';
import 'piece_splits_screen.dart';
import 'size_systems_screen.dart';
import 'stands_screen.dart';
import '../widgets/app_shortcuts.dart';

/// The piece states the server says (services/pieces.PIECE_STATES), in the
/// screen's words -- it adds none of its own.
const pieceStateLabels = <String, String>{
  'in_stock': 'في المخزون',
  'sold': 'بيعت',
  'returned_to_supplier': 'رُدّت إلى المورد',
  'split': 'فُكِّكت',
  'uncoded': 'أُلغي ترميزها',
  'bought_as_scrap': 'اشتُريت كسرًا', // a piece we sold, bought back as scrap (ADR-107 §4)
  'out': 'خرجت من المخزون',
};

/// The count record's filters, as the server names them (services/piece_counts.COUNT_FILTERS; ADR-115 م1) --
/// the screen adds none of its own.
const pieceCountFilters = <String, String>{
  'never_counted': 'لم يشملها جرد',
  'never_seen': 'لم تُرَ في أي جرد',
  'missing': 'آخر جرد: ناقصة',
  'unread': 'آخر جرد: لم تُقرأ',
  'untagged': 'آخر جرد: بلا رقاقة',
};

/// The weight's sources as the server names them (services/pieces.PIECE_WEIGHT_SOURCES).
const pieceWeightSourceLabels = <String, String>{'scale': 'الميزان', 'typed': 'مكتوب باليد', 'none': 'غير مذكور'};

/// The karats the books hold (18, 21, 22, 24): a piece of another is not one.
const _karats = [18, 21, 22, 24];

/// Below this width the list is cards; above it, a table.
const double piecesTableFrom = 900;

/// «القطع» (the owner, 16 Nov 2026; ADR-087): each piece by its number, from
/// its receiving to its sale -- its place and state the books', searched,
/// filtered, sorted and paged by the server. A piece's weight, karat,
/// category, stones and wage are its receiving's facts; only its name and
/// description are edited.
class PiecesScreen extends StatefulWidget {
  const PiecesScreen(
      {super.key,
      required this.api,
      this.initialCategoryId,
      this.initialSafeBoxId,
      this.initialCount,
      this.saveFile});

  final ApiService api;

  /// Where an exported workbook goes -- the platform's own unless given (a test's).
  final Future<void> Function(String name, List<int> bytes)? saveFile;

  /// Opened from «متابعة الجرد» (ADR-115 م1ب): a place and category, and the count record asked -- the one list,
  /// filtered, not a second.
  final int? initialCategoryId;
  final int? initialSafeBoxId;
  final String? initialCount;

  @override
  State<PiecesScreen> createState() => _PiecesScreenState();
}

class _PiecesScreenState extends State<PiecesScreen> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();   // Ctrl+F (UI-6)
  Timer? _searchPause;

  String _state = 'in_stock';
  int? _categoryId;
  int? _karat;
  int? _safeBoxId;
  // a model's or a size's id, or «none» for the pieces without (ADR-093 §4)
  String? _model;
  String? _size;
  // The labels waiting (ADR-097 ط4): the pieces with no adopted tag, chosen
  // and printed through the station's one engine -- «اطبع المحدد».
  bool _untagged = false;
  // the count record (ADR-115 م1; the owner, 15 Dec 2026: «أولوية قصوى لدقة سجل الجرد»)
  String? _countFilter;
  DateTime? _seenBefore;
  // the other filters (ADR-115 م3): weight from and to, section, the weight's source, and «فلاتر أخرى»
  PiecesMoreFilters _more = const PiecesMoreFilters();
  final _weightMin = TextEditingController();
  final _weightMax = TextEditingController();
  List<Map<String, dynamic>> _sections = const [];
  List<Map<String, dynamic>> _suppliers = const [];
  bool _exporting = false;
  final Set<int> _selected = {};
  final Set<int> _busy = {};
  String? _batch;
  late final PieceLabelActions _labels = PieceLabelActions(
    api: widget.api,
    onLabel: _setLabel,
    onBusy: (id, busy) {
      if (mounted) setState(() => busy ? _busy.add(id) : _busy.remove(id));
    },
  );
  String _sort = 'number';
  bool _ascending = false;
  int _page = 1;
  static const _perPage = 25;

  Map<String, dynamic>? _data;
  // whether _data answered a filter: its summary then says what it matched (the owner, 13 Dec 2026)
  bool _dataFiltered = false;
  Object? _error;
  bool _loading = false;
  ApiCancelToken? _request;

  List<Map<String, dynamic>> _categories = const [];
  List<SafeBoxModel> _places = const [];
  List<Map<String, dynamic>> _models = const [];
  List<Map<String, dynamic>> _systems = const [];

  final _grams = NumberFormat('#,##0.00', 'en');
  final _money = NumberFormat('#,##0.##', 'en');
  final _count = NumberFormat('#,##0', 'en');

  @override
  void initState() {
    super.initState();
    _categoryId = widget.initialCategoryId;
    _safeBoxId = widget.initialSafeBoxId;
    _countFilter = pieceCountFilters.containsKey(widget.initialCount) ? widget.initialCount : null;
    _load();
    _loadChoices();
  }

  @override
  void dispose() {
    _searchPause?.cancel();
    _request?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _weightMin.dispose();
    _weightMax.dispose();
    super.dispose();
  }

  Future<void> _loadChoices() async {
    try {
      final categories = await widget.api.getCategories();
      final safes = await widget.api.getSafeBoxes(safeType: 'gold', isActive: true);
      if (!mounted) return;
      setState(() {
        _categories = categories
            .whereType<Map>()
            .map((c) => Map<String, dynamic>.from(c))
            .where((c) => c['tracking'] == 'piece')
            .toList();
        _places = safes.where((s) => (s.stockLocation ?? '').isNotEmpty).toList();
      });
    } catch (_) {
      // The filters stay at «الكل»; the list itself says if it cannot load.
    }
    try {
      final sections = await widget.api.itemSections();
      final suppliers = await widget.api.getSuppliers();
      if (!mounted) return;
      setState(() {
        _sections = ((sections['sections'] as List?) ?? const [])
            .cast<Map<String, dynamic>>()
            .where((s) => s['is_active'] != false)
            .toList();
        _suppliers = suppliers.whereType<Map>().map((s) => Map<String, dynamic>.from(s)).toList();
      });
    } catch (_) {
      // without them, the section and supplier filters offer none
    }
    try {
      final models = await widget.api.getPieceModels(includeInactive: true);
      final systems = await widget.api.getSizeSystems();
      if (!mounted) return;
      setState(() {
        _models = models;
        _systems = systems;
      });
    } catch (_) {
      // without them, no model or size filter is offered
    }
  }

  Map<String, dynamic>? _categoryOf(int? id) =>
      id == null ? null : _categories.where((c) => c['id'] == id).firstOrNull;

  /// The sizes of a category's size system.
  List<Map<String, dynamic>> _sizesOf(int? categoryId) {
    final systemId = _categoryOf(categoryId)?['size_system_id'];
    final system = systemId == null ? null : _systems.where((s) => s['id'] == systemId).firstOrNull;
    return [for (final s in (system?['sizes'] as List? ?? const [])) Map<String, dynamic>.from(s as Map)];
  }

  String _modelOf(Map<String, dynamic> p) => (p['model'] as Map?)?['name']?.toString() ?? '—';

  String _sizeOf(Map<String, dynamic> p) => (p['size'] as Map?)?['label']?.toString() ?? '—';

  /// Reads the page asked: a new reading ends the last at once.
  /// A filter or a search asked: anything but the shop's pieces in stock.
  bool get _filtered =>
      _search.text.trim().isNotEmpty ||
      _state != 'in_stock' ||
      _categoryId != null ||
      _karat != null ||
      _safeBoxId != null ||
      _model != null ||
      _size != null ||
      _untagged ||
      _countFilter != null ||
      _seenBefore != null ||
      _more.query.isNotEmpty;

  Future<void> _load() async {
    _request?.cancel();
    final request = ApiCancelToken();
    _request = request;
    final filtered = _filtered;
    setState(() => _loading = true);
    try {
      final data = await widget.api.getPieces(
        q: _search.text,
        categoryId: _categoryId,
        karat: _karat,
        safeBoxId: _safeBoxId,
        modelId: _model,
        sizeId: _size,
        state: _state,
        untagged: _untagged,
        count: _countFilter,
        seenBefore: _seenBefore == null ? null : _isoDay(_seenBefore!),
        more: _more,
        sort: _sort,
        ascending: _ascending,
        page: _page,
        perPage: _perPage,
        cancel: request,
      );
      if (mounted && identical(request, _request)) {
        setState(() {
          _data = data;
          _dataFiltered = filtered;
          _error = null;
        });
      }
    } catch (error) {
      if (request.isCancelled || !mounted) return;
      if (_data == null) {
        setState(() => _error = error);
      } else {
        AppFeedback.error(context, error, title: 'تعذّر تحديث القطع');
      }
    } finally {
      if (identical(request, _request)) {
        _request = null;
        request.cancel();
        if (mounted) setState(() => _loading = false);
      }
    }
  }

  void _filter(void Function() change) {
    setState(() {
      change();
      _page = 1;
      _selected.clear();
    });
    _load();
  }

  void _setLabel(int pieceId, Map<String, dynamic> label) {
    final rows = (_data?['pieces'] as List?) ?? const [];
    setState(() {
      for (final row in rows) {
        if (row is Map && row['id'] == pieceId) {
          row['label'] = label;
          if (label['status'] == 'completed') row['tag'] = 'printed';
        }
      }
    });
  }

  void _onSearch(String _) {
    _searchPause?.cancel();
    _searchPause = Timer(const Duration(milliseconds: 350), () => _filter(() {}));
  }

  /// The weight from and to, asked once the typing pauses, as the search is.
  void _onWeight(String _) {
    _searchPause?.cancel();
    _searchPause = Timer(const Duration(milliseconds: 350),
        () => _filter(() => _more = _more.copyWith(weightMin: _weightMin.text, weightMax: _weightMax.text)));
  }

  Future<void> _moreFilters() async {
    final chosen = await showDialog<PiecesMoreFilters>(
      context: context,
      builder: (_) => PiecesMoreFiltersDialog(filters: _more, suppliers: _suppliers),
    );
    if (chosen != null) _filter(() => _more = chosen);
  }

  /// «تصدير Excel» (ADR-115 م3): every piece the filters choose -- the list's own query, no page -- written as a
  /// report's workbook is.
  Future<void> _export() async {
    setState(() => _exporting = true);
    try {
      final query = ApiService.piecesQuery(
        q: _search.text, categoryId: _categoryId, karat: _karat, safeBoxId: _safeBoxId, modelId: _model,
        sizeId: _size, state: _state, untagged: _untagged, count: _countFilter,
        seenBefore: _seenBefore == null ? null : _isoDay(_seenBefore!), more: _more, sort: _sort,
        ascending: _ascending,
      );
      final report = ReportData.fromJson(await widget.api.exportPieces(query));
      final bytes = reportXlsx(report);
      final name = 'pieces_${_isoDay(report.readAt ?? DateTime.now()).replaceAll('-', '')}.xlsx';
      await (widget.saveFile ?? (n, b) => saveReportFile(n, b, xlsxMime))(name, bytes);
      if (mounted) AppFeedback.success(context, 'صُدِّرت ${_count.format(report.rows.length)} قطعة');
    } catch (e) {
      if (mounted) AppFeedback.error(context, e, title: 'لم يُصدَّر');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _sortBy(String key) {
    _filter(() {
      if (_sort == key) {
        _ascending = !_ascending;
      } else {
        _sort = key;
        _ascending = key == 'name';
      }
    });
  }

  List<Map<String, dynamic>> get _pieces =>
      ((_data?['pieces'] as List?) ?? const []).whereType<Map>().map((p) => Map<String, dynamic>.from(p)).toList();

  // ── words and figures ────────────────────────────────────────────────────

  String _weight(Object? v) => _grams.format((v as num?) ?? 0);

  String? _wage(Map<String, dynamic> p) {
    final wage = p['wage'];
    return wage is num ? _money.format(wage) : null;
  }

  String? _perGram(Map<String, dynamic> p) {
    final wage = p['wage'];
    final weight = (p['weight'] as num?)?.toDouble() ?? 0;
    return wage is num && weight > 0 ? _grams.format(wage / weight) : null;
  }

  /// Its stones: within its weight, or «+» added to it when priced apart --
  /// its weight is what is sold as gold either way (the owner, 20 Nov 2026).
  String _stones(Map<String, dynamic> p) => p['stones_kind'] == 'priced'
      ? '+${_weight(p['stones_weight'])} جم'
      : '${_weight(p['stones_weight'])} جم';

  String _date(Object? iso) => displayDate(iso);

  String _receivedFrom(Map<String, dynamic> p) {
    final received = p['received'] as Map?;
    if (received == null) return '—';
    if (received['kind'] == 'coding') return 'ترميز من «${received['safe_name'] ?? 'المخزون'}»';
    if (received['kind'] == 'split') return 'تفكيك ${received['document'] ?? 'قطعة'}';
    return '${received['supplier_name'] ?? 'مورد'}';
  }

  Widget _ltr(String text, {TextStyle? style}) => Text(text, textDirection: TextDirection.ltr, style: style);

  Widget _stateChip(String state) {
    final tones = AppSemanticColors.of(context);
    final tone = state == 'in_stock' ? tones.ready : (state == 'out' ? tones.warning : tones.info);
    final scheme = Theme.of(context).colorScheme;
    final inStock = state == 'in_stock';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm + 2, vertical: 2),
      decoration: BoxDecoration(
        color: inStock ? tone.container : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        pieceStateLabels[state] ?? state,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w700,
          color: inStock ? tone.fg : scheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _karatChip(Object? karat) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 1),
      decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(AppRadius.chip)),
      child: _ltr(
        '${karat ?? ''}',
        style: Theme.of(
          context,
        ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800, color: scheme.onPrimaryContainer),
      ),
    );
  }

  // ── actions ──────────────────────────────────────────────────────────────

  /// One piece's label through the engine (ADR-097): printed, run, tried
  /// again -- a printed one reprinted with its reason, an unknown one settled.
  void _print(Map<String, dynamic> p) {
    final label = p['label'] as Map<String, dynamic>?;
    switch (label?['status'] as String?) {
      case 'completed':
        _labels.reprint(context, p);
      case 'needs_attention':
        _labels.resolve(context, p['id'] as int, '${p['item_code']}', label!['attempt_id'] as int);
      case 'pending':
      case 'printing':
      case 'verifying':
      case 'failed':
        _labels.retry(context, p['id'] as int, label!['job_id'] as int);
      default:
        // a tag adopted before ADR-097 (generation 0): printed -- reprinted with a reason
        p['tag'] != null ? _labels.reprint(context, p) : _labels.print(context, p);
    }
  }

  /// «اطبع المحدد»: one after another through the same engine; stopped at
  /// the first stop of the printer itself -- its labels, its ribbon, its
  /// cover -- that would fail the rest too; printed ones and unknown ones left.
  Future<void> _printSelected() async {
    final chosen = [for (final p in _pieces) if (_selected.contains(p['id'])) p];
    var printed = 0, skipped = 0;
    String? stopped;
    for (var i = 0; i < chosen.length; i++) {
      if (!mounted) return;
      setState(() => _batch = 'تُطبع ${i + 1} من ${chosen.length}…');
      final label = await _labels.advance(context, chosen[i]);
      if (label == null) {
        skipped++;
        continue;
      }
      if (label['status'] == 'completed') printed++;
      if (label['printer_ready'] == false) {
        stopped = '${label['printer_message'] ?? 'الطابعة غير جاهزة'}';
        break;
      }
      if (label['status'] == 'failed' && PieceLabelActions.printerStops.contains(label['error_code'])) {
        stopped = '${label['message'] ?? 'توقّفت الطابعة'}';
        break;
      }
    }
    if (!mounted) return;
    setState(() {
      _batch = null;
      _selected.clear();
    });
    final done = 'طُبعت $printed من ${chosen.length}${skipped > 0 ? ' · تُركت $skipped (مطبوعة أو تحتاج حسمًا)' : ''}';
    if (stopped != null) {
      AppFeedback.warning(context, 'توقّفت الطباعة: $stopped. $done');
    } else {
      AppFeedback.success(context, done);
    }
    _load();
  }

  /// The labels' line above the list: «بلا بطاقة», all chosen, and «اطبع المحدد».
  Widget _labelsBar() {
    final ids = [for (final p in _pieces) p['id'] as int];
    final all = ids.isNotEmpty && ids.every(_selected.contains);
    return Wrap(
      spacing: AppSpace.sm,
      runSpacing: AppSpace.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilterChip(
          key: const Key('pieces-untagged'),
          label: const Text('بلا بطاقة'),
          selected: _untagged,
          onSelected: (on) => _filter(() => _untagged = on),
        ),
        if (ids.isNotEmpty)
          TextButton.icon(
            key: const Key('pieces-select-all'),
            onPressed: _batch != null
                ? null
                : () => setState(() => all ? _selected.removeAll(ids) : _selected.addAll(ids)),
            icon: Icon(all ? Icons.check_box : Icons.check_box_outline_blank),
            label: Text(all ? 'إلغاء التحديد' : 'تحديد الصفحة'),
          ),
        if (_selected.isNotEmpty)
          FilledButton.icon(
            key: const Key('pieces-print-selected'),
            onPressed: _batch != null ? null : _printSelected,
            icon: const Icon(Icons.print),
            label: Text('اطبع المحدد (${_selected.length})'),
          ),
        if (_batch != null) Text(_batch!, key: const Key('pieces-print-progress')),
      ],
    );
  }

  Widget _choose(Map<String, dynamic> p) => Checkbox(
    key: Key('piece-select-${p['item_code']}'),
    value: _selected.contains(p['id']),
    onChanged: _batch != null
        ? null
        : (on) => setState(() => on == true ? _selected.add(p['id'] as int) : _selected.remove(p['id'])),
  );

  /// A piece's words (ADR-093 §5) -- one edit with the station's (widgets/piece_edit_dialog.dart): its
  /// reprint offered when its label says the old model or size.
  Future<void> _editText(Map<String, dynamic> p) async {
    final models = [
      for (final m in _models)
        if ((m['category'] as Map?)?['id'] == p['category_id'] && (m['is_active'] != false || m['id'] == (p['model'] as Map?)?['id'])) m,
    ];
    final after = await editPieceWords(
      context,
      api: widget.api,
      labels: _labels,
      piece: p,
      models: models,
      sizesFor: (model) {
        final named = [for (final s in (model?['sizes'] as List? ?? const [])) Map<String, dynamic>.from(s as Map)];
        return named.isNotEmpty ? named : _sizesOf(p['category_id'] as int?);
      },
    );
    if (after != null && mounted) _load();
  }

  bool get _canEdit => context.read<AuthProvider>().hasPermission('items.edit');

  /// «تفكيك قطعة» (ADR-099): the manager's, and whoever is given it -- a piece in the stock.
  bool _canSplit(Map<String, dynamic> p) =>
      p['state'] == 'in_stock' && context.read<AuthProvider>().hasPermission('items.split');

  Future<void> _split(Map<String, dynamic> p) async {
    List<Map<String, dynamic>> categories;
    try {
      categories = (await widget.api.getCategories()).cast<Map<String, dynamic>>();
    } catch (e) {
      if (mounted) AppFeedback.error(context, AppFeedback.messageOf(e));
      return;
    }
    if (!mounted) return;
    final done = await PieceSplitDialog.show(
      context,
      api: widget.api,
      pieceId: p['id'] as int,
      code: '${p['item_code']}',
      grams: (p['weight'] as num).toDouble(),
      karat: int.tryParse('${p['karat']}') ?? 0,
      categories: categories,
    );
    if (done == null || !mounted) return;
    AppFeedback.success(context, 'فُكِّكت ${p['item_code']} — القيد ${done.split['entry_number'] ?? ''}');
    _load();
  }

  /// «إلغاء الترميز» (the owner, 28 Nov 2026): a held piece of a stock batch or a receipt -- not a
  /// split's part -- for whoever holds «إلغاء ترميز قطعة» (30 Nov 2026). The server says the rest.
  bool _canUncode(Map<String, dynamic> p) =>
      p['state'] == 'in_stock' &&
      p['split_part_id'] == null &&
      context.read<AuthProvider>().hasPermission(PermissionCodes.itemsUncode);

  Future<void> _uncode(Map<String, dynamic> p) async {
    final reason = await showDialog<String>(context: context, builder: (_) => _UncodeDialog(code: '${p['item_code']}'));
    if (reason == null || reason.trim().isEmpty || !mounted) return;
    try {
      await widget.api.uncodePiece(p['id'] as int, reason.trim());
      if (!mounted) return;
      AppFeedback.success(context, 'أُلغي ترميز ${p['item_code']}: ذهبها لتصنيفها، ورقاقتها أُلغيت');
      _load();
    } catch (e) {
      if (mounted) AppFeedback.error(context, e, title: 'لم يُلغَ الترميز');
    }
  }

  Widget _actions(Map<String, dynamic> p) => PopupMenuButton<String>(
    key: Key('piece-actions-${p['item_code']}'),
    tooltip: 'إجراءات القطعة ${p['item_code']}',
    icon: const Icon(Icons.more_horiz),
    onSelected: (choice) => switch (choice) {
      'print' => _print(p),
      'history' => _history(p, wide: true),
      'split' => _split(p),
      'uncode' => _uncode(p),
      _ => _editText(p),
    },
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'print', child: Text('طباعة البطاقة')),
      const PopupMenuItem(value: 'history', child: Text('سجل الحركة')),
      if (_canEdit) const PopupMenuItem(value: 'edit', child: Text('تعديل الوصف والموديل والمقاس')),
      if (_canSplit(p)) const PopupMenuItem(value: 'split', child: Text('تفكيك القطعة')),
      if (_canUncode(p)) const PopupMenuItem(value: 'uncode', child: Text('إلغاء الترميز')),
    ],
  );

  /// «سجل الحركة» (ADR-115 م2): everything the piece went through.
  void _history(Map<String, dynamic> p, {required bool wide}) => showPieceHistory(context,
      api: widget.api, pieceId: p['id'] as int, code: '${p['item_code']}', wide: wide);

  /// A piece's card: its facts, and what may be done with it.
  void _open(Map<String, dynamic> p, {required bool wide}) {
    final body = _PieceCard(
      piece: p,
      preview: PieceLabelPreview(api: widget.api, pieceId: p['id'] as int),
      state: _stateChip('${p['state']}'),
      karat: _karatChip(p['karat']),
      weight: _weight(p['weight']),
      facts: [
        ('الموديل', p['model'] == null ? 'بلا موديل' : _modelOf(p)),
        ('المقاس', p['size'] == null ? 'بلا مقاس' : _sizeOf(p)),
        ('الأحجار', (p['stones_weight'] as num? ?? 0) > 0 ? _stones(p) : 'بلا أحجار'),
        ('المصنعية', _wage(p) == null ? 'بانتظار الفاتورة' : '${_wage(p)} ر.س · ${_perGram(p)} للجرام'),
        (
          'المكان',
          (p['location'] as Map?)?['name']?.toString() ??
              '${pieceStateLabels[p['state']] ?? ''} ${_date(p['left_at'])}',
        ),
        ('الرقاقة', p['tag'] != null ? 'مربوطة' : 'بلا رقاقة'),
        ('مصدر الوزن', pieceWeightSourceLabels[p['weight_source'] ?? 'none'] ?? '${p['weight_source']}'),
        ('الاستلام', '${_date((p['received'] as Map?)?['date'])} · ${_receivedFrom(p)}'),
        if (p['left_document'] != null) ('مستند الخروج', isolateLatin(leftDocumentLine(p['left_document'] as Map))),
        // the count record (ADR-115 م1): the last count that counted it, the last that saw it
        ('آخر جرد', isolateLatin(countLine(p['last_counted'] as Map<String, dynamic>?))),
        ('آخر رؤية', isolateLatin(seenLine(p['last_seen'] as Map<String, dynamic>?))),
        if ((p['received'] as Map?)?['document'] != null) ('مستند الاستلام', '${(p['received'] as Map)['document']}'),
      ],
      onPrint: () {
        Navigator.pop(context);
        _print(p);
      },
      onHistory: () {
        Navigator.pop(context);
        _history(p, wide: wide);
      },
      onEdit: _canEdit
          ? () {
              Navigator.pop(context);
              _editText(p);
            }
          : null,
    );
    if (wide) {
      showDialog<void>(
        context: context,
        builder: (_) => Dialog(child: SizedBox(width: 460, child: body)),
      );
    } else {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => body,
      );
    }
  }

  // ── the page ─────────────────────────────────────────────────────────────

  // the app's keys (UI-6; the owner, 10 Dec 2026: «الا يجب ان تكون شاملة»): Ctrl+F searches, F5 loads again
  @override
  Widget build(BuildContext context) =>
      AppListShortcuts(searchFocus: _searchFocus, onRefresh: _load, child: _buildScreen(context));

  Widget _buildScreen(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('القطع'),
        actions: [
          IconButton(
            key: const Key('pieces-splits'),
            tooltip: 'سجلّ التفكيك',
            icon: const Icon(Icons.call_split),
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => PieceSplitsScreen(api: widget.api))),
          ),
          IconButton(
            key: const Key('pieces-models'),
            tooltip: 'الموديلات',
            icon: const Icon(Icons.style_outlined),
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => PieceModelsScreen(api: widget.api)))
                .then((_) => _loadChoices()),
          ),
          IconButton(
            key: const Key('pieces-size-systems'),
            tooltip: 'أنظمة المقاسات',
            icon: const Icon(Icons.straighten),
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => SizeSystemsScreen(api: widget.api)))
                .then((_) => _loadChoices()),
          ),
          IconButton(
            key: const Key('pieces-stands'),
            tooltip: 'الستاندات',
            icon: const Icon(Icons.view_week_outlined),
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => StandsScreen(api: widget.api))),
          ),
          IconButton(
            key: const Key('pieces-categories'),
            tooltip: 'إدارة التصنيفات',
            icon: const Icon(Icons.category_outlined),
            onPressed: () => showCategoriesManagement(context, widget.api, onChanged: _loadChoices),
          ),
        ],
      ),
      body: _data == null && _error != null
          ? AppErrorView(title: 'تعذّر تحميل القطع', error: _error!, onRetry: _load)
          : _data == null
          ? const AppLoadingView()
          : LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth >= piecesTableFrom;
                return RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(AppSpace.lg),
                    children: [
                      AppReloadBar(loading: _loading, height: 2),
                      _summary(),
                      const SizedBox(height: AppSpace.md),
                      _filters(wide, box.maxWidth - 2 * AppSpace.lg),
                      const SizedBox(height: AppSpace.sm),
                      _labelsBar(),
                      const SizedBox(height: AppSpace.md),
                      if (_pieces.isEmpty) _empty() else if (wide) _table() else ..._pieces.map(_cardRow),
                      if (_pieces.isNotEmpty) _pager(),
                    ],
                  ),
                );
              },
            ),
    );
  }

  /// The shop's summary; once a filter is asked, its first and last blocks say
  /// what it matched -- every page of it -- the shop's under them (the owner,
  /// 13 Dec 2026: «اليس من الافضل عند فلترة القطع ان يتغير الوزن والعدد وغيرها
  /// ديناميكيا»). «بيعت هذا الشهر» stays the shop's: it is no filter's.
  Widget _summary() {
    final summary = Map<String, dynamic>.from((_data?['summary'] as Map?) ?? const {});
    final matched = _dataFiltered ? (_data?['matched'] as Map?) : null;
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    Widget block(String key, String label, String value,
            {String? unit, String? more, bool warn = false, String? under}) => Container(
      key: Key('pieces-summary-$key'),
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
      decoration: BoxDecoration(
        color: warn ? tones.warning.container : theme.colorScheme.surfaceContainerLowest,
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(AppRadius.control),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.end,
            spacing: AppSpace.sm,
            children: [
              Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: warn ? tones.warning.fg : null)),
              _ltr(
                value,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: warn ? tones.warning.fg : null,
                ),
              ),
              if (unit != null) Text(unit, style: theme.textTheme.bodyMedium),
              if (more != null)
                _ltr(more, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              if (more != null) Text('جم', style: theme.textTheme.bodyMedium),
            ],
          ),
          if (under != null) Text(under, key: Key('pieces-summary-$key-shop'), style: muted),
        ],
      ),
    );
    num n(Map? from, String key) => (from?[key] as num?) ?? 0;
    final shopCount = _count.format(n(summary, 'in_stock_count'));
    final shopWeight = _weight(summary['in_stock_weight']);
    final shopUntagged = n(summary, 'in_stock_untagged');
    return Wrap(
      spacing: AppSpace.md,
      runSpacing: AppSpace.sm,
      children: [
        if (matched != null)
          block(
            'matched',
            'المطابق',
            _count.format(n(matched, 'count')),
            unit: 'قطعة ·',
            more: _weight(matched['weight']),
            under: 'من $shopCount قطعة · $shopWeight جم في المخزون',
          )
        else
          block('in-stock', 'في المخزون', shopCount, unit: 'قطعة ·', more: shopWeight),
        block('sold', 'بيعت هذا الشهر', _count.format(n(summary, 'sold_this_month'))),
        if (matched != null)
          block(
            'untagged',
            'بلا رقاقة',
            _count.format(n(matched, 'untagged')),
            warn: n(matched, 'untagged') > 0,
            under: 'من ${_count.format(shopUntagged)} في المخزون',
          )
        else
          block('untagged', 'بلا رقاقة', _count.format(shopUntagged), warn: shopUntagged > 0),
      ],
    );
  }

  Widget _filters(bool wide, double room) {
    InputDecoration box(String label) => InputDecoration(labelText: label, isDense: true);
    // A computer: each its width; a phone: the search across, the rest two a line.
    Widget sized(double width, Widget child, {bool half = true}) =>
        SizedBox(width: wide ? width : (half ? (room - AppSpace.md) / 2 : room), child: child);
    return Wrap(
      spacing: AppSpace.md,
      runSpacing: AppSpace.sm,
      children: [
        sized(
          360,
          half: false,
          TextField(
            key: const Key('pieces-search'),
            controller: _search,
            focusNode: _searchFocus,
            onChanged: _onSearch,
            textInputAction: TextInputAction.search,
            decoration: box(
              'بحث',
            ).copyWith(hintText: 'رقم القطعة أو اسمها، أو امسح رقاقتها', prefixIcon: const Icon(Icons.search)),
          ),
        ),
        sized(
          190,
          DropdownButtonFormField<int?>(
            key: const Key('pieces-category'),
            initialValue: _categoryId,
            isExpanded: true,
            decoration: box('التصنيف'),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('الكل')),
              // a category chosen before the choices came (opened from «متابعة الجرد»): itself, until they do
              if (_categoryId != null && _categoryOf(_categoryId) == null)
                DropdownMenuItem<int?>(value: _categoryId, child: const Text('التصنيف المختار')),
              for (final c in _categories)
                DropdownMenuItem<int?>(
                  value: c['id'] as int?,
                  child: Text('${c['name']}', overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => _filter(() {
              _categoryId = v;
              _size = null; // a size is its category's system's
            }),
          ),
        ),
        if (_models.isNotEmpty)
          sized(
            190,
            DropdownButtonFormField<String?>(
              key: const Key('pieces-model'),
              initialValue: _model,
              isExpanded: true,
              decoration: box('الموديل'),
              items: [
                const DropdownMenuItem<String?>(value: null, child: Text('الكل')),
                const DropdownMenuItem<String?>(value: 'none', child: Text('بلا موديل')),
                for (final m in _models)
                  if (_categoryId == null || (m['category'] as Map?)?['id'] == _categoryId)
                    DropdownMenuItem<String?>(
                      value: '${m['id']}',
                      child: Text('${m['name']}', overflow: TextOverflow.ellipsis),
                    ),
              ],
              onChanged: (v) => _filter(() => _model = v),
            ),
          ),
        if (_sizesOf(_categoryId).isNotEmpty)
          sized(
            120,
            DropdownButtonFormField<String?>(
              key: const Key('pieces-size'),
              initialValue: _size,
              isExpanded: true,
              decoration: box('المقاس'),
              items: [
                const DropdownMenuItem<String?>(value: null, child: Text('الكل')),
                const DropdownMenuItem<String?>(value: 'none', child: Text('بلا مقاس')),
                for (final s in _sizesOf(_categoryId))
                  DropdownMenuItem<String?>(value: '${s['id']}', child: Text('${s['label']}')),
              ],
              onChanged: (v) => _filter(() => _size = v),
            ),
          ),
        sized(
          120,
          DropdownButtonFormField<int?>(
            key: const Key('pieces-karat'),
            isExpanded: true,
            initialValue: _karat,
            decoration: box('العيار'),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('الكل')),
              for (final k in _karats) DropdownMenuItem<int?>(value: k, child: Text('$k')),
            ],
            onChanged: (v) => _filter(() => _karat = v),
          ),
        ),
        sized(
          190,
          DropdownButtonFormField<int?>(
            key: const Key('pieces-place'),
            initialValue: _safeBoxId,
            isExpanded: true,
            decoration: box('المكان'),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('الكل')),
              if (_safeBoxId != null && !_places.any((s) => s.id == _safeBoxId))
                DropdownMenuItem<int?>(value: _safeBoxId, child: const Text('المكان المختار')),
              for (final s in _places)
                DropdownMenuItem<int?>(
                  value: s.id,
                  child: Text(s.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => _filter(() => _safeBoxId = v),
          ),
        ),
        sized(
          190,
          DropdownButtonFormField<String>(
            key: const Key('pieces-state'),
            isExpanded: true,
            initialValue: _state,
            decoration: box('الحالة'),
            items: [
              for (final e in pieceStateLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
              const DropdownMenuItem(value: 'all', child: Text('الكل')),
            ],
            onChanged: (v) => _filter(() => _state = v ?? 'in_stock'),
          ),
        ),
        sized(
          190,
          DropdownButtonFormField<String?>(
            key: const Key('pieces-count'),
            isExpanded: true,
            initialValue: _countFilter,
            decoration: box('الجرد'),
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('الكل')),
              for (final e in pieceCountFilters.entries)
                DropdownMenuItem<String?>(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => _filter(() => _countFilter = v),
          ),
        ),
        sized(
          190,
          InputDecorator(
            decoration: box('لم تُرَ منذ'),
            child: Row(children: [
              Expanded(
                child: InkWell(
                  key: const Key('pieces-seen-before'),
                  onTap: _pickSeenBefore,
                  child: Text(_seenBefore == null ? 'أي يوم' : displayDate(_seenBefore!),
                      key: const Key('pieces-seen-before-day')),
                ),
              ),
              if (_seenBefore != null)
                InkWell(
                  key: const Key('pieces-seen-before-clear'),
                  onTap: () => _filter(() => _seenBefore = null),
                  child: const Icon(Icons.close, size: 18),
                ),
            ]),
          ),
        ),
        // the other filters (ADR-115 م3)
        sized(
          190,
          DropdownButtonFormField<int?>(
            key: const Key('pieces-section'),
            isExpanded: true,
            initialValue: _sections.any((x) => x['id'] == _more.sectionId) ? _more.sectionId : null,
            decoration: box('القسم'),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('الكل')),
              for (final x in _sections)
                DropdownMenuItem<int?>(
                    value: x['id'] as int?, child: Text('${x['name']}', overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => _filter(() => _more = _more.copyWith(sectionId: v)),
          ),
        ),
        sized(
          90,
          TextField(
            key: const Key('pieces-weight-min'),
            controller: _weightMin,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textDirection: TextDirection.ltr,
            onChanged: _onWeight,
            decoration: box('الوزن من'),
          ),
        ),
        sized(
          90,
          TextField(
            key: const Key('pieces-weight-max'),
            controller: _weightMax,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textDirection: TextDirection.ltr,
            onChanged: _onWeight,
            decoration: box('إلى'),
          ),
        ),
        sized(
          190,
          DropdownButtonFormField<String?>(
            key: const Key('pieces-weight-source'),
            isExpanded: true,
            initialValue: _more.weightSource,
            decoration: box('مصدر الوزن'),
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('الكل')),
              for (final e in pieceWeightSourceLabels.entries)
                DropdownMenuItem<String?>(value: e.key, child: Text(e.value)),
            ],
            onChanged: (v) => _filter(() => _more = _more.copyWith(weightSource: v)),
          ),
        ),
        sized(
          190,
          OutlinedButton.icon(
            key: const Key('pieces-more'),
            onPressed: _moreFilters,
            icon: const Icon(Icons.tune),
            label: Text(_more.behind == 0 ? 'فلاتر أخرى' : 'فلاتر أخرى (${_more.behind})'),
          ),
        ),
        // what the filters show, every page of it -- beside them, not in the bar: a phone's bar keeps its title
        sized(
          190,
          OutlinedButton.icon(
            key: const Key('pieces-export'),
            onPressed: _exporting ? null : _export,
            icon: _exporting
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.file_download_outlined),
            label: const Text('تصدير Excel'),
          ),
        ),
      ],
    );
  }

  static String _isoDay(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// «لم تُرَ منذ»: the pieces no finished count has read on that day or since.
  Future<void> _pickSeenBefore() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _seenBefore ?? DateTime.now(),
      firstDate: DateTime(2026),
      lastDate: DateTime(2035),
      helpText: 'القطع التي لم تُرَ في جرد منذ',
    );
    if (picked == null) return;
    _filter(() => _seenBefore = picked);
  }

  /// A piece's exit by an invoice, in a line: «SELL-2026-2194 — عميل نقدي».
  static String leftDocumentLine(Map document) =>
      [document['number'], document['party']].where((v) => v != null && '$v'.isNotEmpty).join(' — ');

  /// A piece's last count, in a line: «2026-12-15 · موجودة», or none.
  static String countLine(Map<String, dynamic>? record) =>
      record == null ? 'لم يشملها جرد' : '${_day(record['date'])} · ${record['verdict_words'] ?? ''}';

  /// A piece's last sighting, in a line: «2026-12-15 · الذهب المعروض», or none.
  static String seenLine(Map<String, dynamic>? record) => record == null
      ? 'لم تُرَ في أي جرد'
      : '${_day(record['date'])} · ${(record['place'] as Map?)?['name'] ?? ''}'
          '${record['verdict'] == 'elsewhere' ? ' (في غير موقعها)' : ''}';

  static String _day(Object? iso) => displayDate(iso, empty: '');

  Widget _empty() {
    final none = ((_data?['summary'] as Map?)?['in_stock_count'] as num? ?? 0) == 0 && _state == 'in_stock';
    return AppEmptyView(
      title: none && _search.text.isEmpty ? 'لا قطع في المخزون بعد' : 'لا قطع بهذا البحث',
      hint: none ? 'القطعة تولد عند الاستلام، في «محطة ترميز القطع».' : 'غيّر البحث أو التصفية.',
      icon: Icons.diamond_outlined,
    );
  }

  Widget _table() {
    final theme = Theme.of(context);
    final columns = <(String, String?)>[
      ('رقم القطعة', 'number'),
      ('الاسم', 'name'),
      ('الموديل', null),
      ('المقاس', null),
      ('التصنيف', null),
      ('العيار', null),
      ('الوزن', 'weight'),
      ('الأحجار', null),
      ('المصنعية', null),
      ('المكان وآخر جرد', null),
      ('الحالة', null),
      ('الاستلام', null),
      ('البطاقة', null),
      ('', null),
    ];
    final sortIndex = columns.indexWhere((c) => c.$2 == _sort);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: box.maxWidth),
            child: DataTable(
              key: const Key('pieces-table'),
              sortColumnIndex: sortIndex < 0 ? null : sortIndex,
              sortAscending: _ascending,
              showCheckboxColumn: false,
              columnSpacing: AppSpace.lg, // 16 not 24: room for the count record without a wider table
              dataRowMaxHeight: 72, // its place and its count record, three short lines
              horizontalMargin: AppSpace.lg,
              headingRowColor: WidgetStatePropertyAll(theme.colorScheme.surfaceContainerHigh),
              columns: [
                for (final (label, key) in columns)
                  DataColumn(
                    label: Text(label, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
                    onSort: key == null ? null : (_, _) => _sortBy(key),
                  ),
              ],
              rows: [
                for (final p in _pieces)
                  DataRow(
                    key: ValueKey('piece-row-${p['item_code']}'),
                    onSelectChanged: (_) => _open(p, wide: true),
                    cells: [
                      DataCell(
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          _choose(p),
                          _ltr(
                            '${p['item_code']}',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ]),
                      ),
                      DataCell(Text('${p['name'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w700))),
                      DataCell(Text(_modelOf(p))),
                      DataCell(_ltr(_sizeOf(p))),
                      DataCell(Text('${p['category_name'] ?? '—'}')),
                      DataCell(_karatChip(p['karat'])),
                      DataCell(Text('${_weight(p['weight'])} جم', style: const TextStyle(fontWeight: FontWeight.w800))),
                      DataCell(Text((p['stones_weight'] as num? ?? 0) > 0 ? _stones(p) : '—')),
                      DataCell(
                        _wage(p) == null
                            ? Text('بانتظار الفاتورة', style: theme.textTheme.bodySmall)
                            : Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('${_wage(p)} ر.س', style: const TextStyle(fontWeight: FontWeight.w700)),
                                  Text('${_perGram(p)} للجرام', style: theme.textTheme.bodySmall),
                                ],
                              ),
                      ),
                      // its place, and under it its count record (ADR-115 م1): the table no wider
                      DataCell(
                        SizedBox(
                          width: 140, // the table no wider than it was: a long line ends in «…», the card says it whole
                          child: Column(
                            key: Key('piece-count-${p['id']}'),
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // out by an invoice: its number and customer where its place was
                              Text(
                                  p['left_document'] != null
                                      ? isolateLatin(leftDocumentLine(p['left_document'] as Map))
                                      : (p['location'] as Map?)?['name']?.toString() ?? '—',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                              Text(isolateLatin(countLine(p['last_counted'] as Map<String, dynamic>?)),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700)),
                              Text(
                                  isolateLatin(p['last_seen'] == null
                                      ? seenLine(null)
                                      : 'رُئيت ${seenLine(p['last_seen'] as Map<String, dynamic>?)}'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall),
                            ],
                          ),
                        ),
                      ),
                      DataCell(_stateChip('${p['state']}')),
                      DataCell(
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _ltr(_date((p['received'] as Map?)?['date']), style: theme.textTheme.bodySmall),
                            Text(_receivedFrom(p), style: theme.textTheme.bodySmall),
                          ],
                        ),
                      ),
                      DataCell(PieceLabelCell(piece: p, busy: _busy.contains(p['id']), actions: _labels, compact: true)),
                      DataCell(_actions(p)),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _cardRow(Map<String, dynamic> p) {
    final theme = Theme.of(context);
    return Card(
      key: ValueKey('piece-card-${p['item_code']}'),
      margin: const EdgeInsets.only(bottom: AppSpace.sm),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.card),
        onTap: () => _open(p, wide: false),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpace.md, AppSpace.md, AppSpace.xs, AppSpace.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${p['name'] ?? ''}',
                            maxLines: 2,
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                          ),
                        ),
                        const SizedBox(width: AppSpace.sm),
                        _stateChip('${p['state']}'),
                      ],
                    ),
                    const SizedBox(height: AppSpace.xs),
                    Wrap(
                      spacing: AppSpace.xs,
                      children: [
                        _ltr(
                          '${p['item_code']}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        Text('· ${p['category_name'] ?? ''}', style: theme.textTheme.bodySmall),
                        if (p['size'] != null) Text('· مقاس ${_sizeOf(p)}', style: theme.textTheme.bodySmall),
                      ],
                    ),
                    const SizedBox(height: AppSpace.xs),
                    Wrap(
                      spacing: AppSpace.md,
                      runSpacing: AppSpace.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '${_weight(p['weight'])} جم',
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        _karatChip(p['karat']),
                        Text(
                          _wage(p) == null ? 'المصنعية بانتظار الفاتورة' : 'مصنعية ${_wage(p)} ر.س',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.xs),
                    Text((p['location'] as Map?)?['name']?.toString() ?? '—', style: theme.textTheme.bodySmall),
                    PieceLabelCell(piece: p, busy: _busy.contains(p['id']), actions: _labels),
                  ],
                ),
              ),
              Column(mainAxisSize: MainAxisSize.min, children: [_actions(p), _choose(p)]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pager() {
    final total = (_data?['total'] as num?)?.toInt() ?? 0;
    final from = (_page - 1) * _perPage + 1;
    final to = (from + _pieces.length - 1).clamp(from, total);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.md),
      child: Row(
        children: [
          Expanded(child: Text('$from–$to من ${_count.format(total)} قطعة', key: const Key('pieces-pager'))),
          OutlinedButton(
            onPressed: _page > 1
                ? () {
                    setState(() => _page--);
                    _load();
                  }
                : null,
            child: const Text('السابق'),
          ),
          const SizedBox(width: AppSpace.sm),
          FilledButton(
            onPressed: to < total
                ? () {
                    setState(() => _page++);
                    _load();
                  }
                : null,
            child: const Text('التالي'),
          ),
        ],
      ),
    );
  }
}

class _PieceCard extends StatelessWidget {
  const _PieceCard({
    required this.piece,
    required this.state,
    required this.karat,
    required this.weight,
    required this.facts,
    required this.onPrint,
    required this.onHistory,
    this.onEdit,
    this.preview,
  });

  final Map<String, dynamic> piece;
  final Widget state;
  final Widget karat;
  final String weight;
  final List<(String, String)> facts;
  final VoidCallback onPrint;
  final VoidCallback onHistory;
  final VoidCallback? onEdit;

  /// Its label as it prints (ADR-097 ط5).
  final Widget? preview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final description = '${piece['description'] ?? ''}'.trim();
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          key: const Key('piece-card'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${piece['name'] ?? ''}',
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                state,
              ],
            ),
            Text('${piece['item_code']} · ${piece['category_name'] ?? ''}', style: theme.textTheme.bodyMedium),
            const SizedBox(height: AppSpace.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  weight,
                  textDirection: TextDirection.ltr,
                  style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(width: AppSpace.xs),
                Text('جم', style: theme.textTheme.titleMedium),
                const SizedBox(width: AppSpace.sm),
                karat,
              ],
            ),
            if (description.isNotEmpty) ...[
              const SizedBox(height: AppSpace.xs),
              Text(description, style: theme.textTheme.bodyMedium),
            ],
            const SizedBox(height: AppSpace.md),
            for (final (label, value) in facts)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.xs + 2),
                child: Row(
                  children: [
                    Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                    const SizedBox(width: AppSpace.md),
                    Expanded(
                      child: Text(
                        value,
                        textAlign: TextAlign.end,
                        style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              ),
            if (preview != null) ...[
              const SizedBox(height: AppSpace.md),
              Center(child: preview!),
            ],
            const SizedBox(height: AppSpace.sm),
            Text(
              'الوزن والعيار والتصنيف والأحجار والمصنعية حقائق استلامها، فلا تُعدَّل. يُعدَّل الاسم والوصف فقط.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: AppSpace.lg),
            Row(
              children: [
                Expanded(
                  child: FilledButton(onPressed: onPrint, child: const Text('طباعة البطاقة')),
                ),
                if (onEdit != null) ...[
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: OutlinedButton(onPressed: onEdit, child: const Text('تعديل الوصف والموديل والمقاس')),
                  ),
                ],
              ],
            ),
            const SizedBox(height: AppSpace.sm),
            OutlinedButton.icon(
              key: const Key('piece-card-history'),
              onPressed: onHistory,
              icon: const Icon(Icons.history),
              label: const Text('سجل الحركة'),
            ),
          ],
        ),
      ),
    );
  }
}


/// «إلغاء الترميز»'s question (the owner, 28 Nov 2026): what it does, and its reason.
class _UncodeDialog extends StatefulWidget {
  const _UncodeDialog({required this.code});
  final String code;

  @override
  State<_UncodeDialog> createState() => _UncodeDialogState();
}

class _UncodeDialogState extends State<_UncodeDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('إلغاء ترميز ${widget.code}؟'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('يعود ذهبها إلى تصنيفها بلا رقم، وتُلغى رقاقتها، ويبقى رقمها في السجلّ ولا يُستعمل ثانية. '
              'انزع بطاقتها. لا قيد ولا حركة في الأرصدة.'),
          const SizedBox(height: 12),
          TextField(
            key: const Key('piece-uncode-reason'),
            controller: _reason,
            maxLength: 200,
            decoration: const InputDecoration(labelText: 'السبب'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('رجوع')),
          FilledButton(
            key: const Key('piece-uncode-sure'),
            onPressed: () => Navigator.of(context).pop(_reason.text),
            child: const Text('ألغِ الترميز'),
          ),
        ],
      );
}
