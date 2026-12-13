import 'package:flutter/material.dart';
import '../widgets/deposit_confirm_dialog.dart';
import 'commission_tax_invoices_screen.dart';
import '../api_service.dart';
import '../models/safe_box_model.dart';
import 'package:provider/provider.dart';
import '../providers/settings_provider.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_theme.dart' as theme;
import '../utils/arabic_search.dart';
import '../utils/bidi.dart';
import 'clearing_settlement_screen.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_shortcuts.dart';
import '../widgets/app_state_views.dart';
import '../widgets/confirm_financial_action.dart';
import '../utils/currency_utils.dart' as cu;

/// شاشة مراقبة تسوية المقاصة
/// تعرض لكل خزينة clearing: الرصيد المعلّق، دفعات الفواتير غير المُسوّاة،
/// وتتيح تشغيل التسوية يدوياً أو الانتقال لشاشة الإنشاء.
class ClearingMonitorScreen extends StatefulWidget {
  const ClearingMonitorScreen({super.key});

  @override
  State<ClearingMonitorScreen> createState() => _ClearingMonitorScreenState();
}

class _ClearingMonitorScreenState extends State<ClearingMonitorScreen> {
  final ApiService _api = ApiService();

  bool _loading = true;
  bool _runningAutoSettle = false;
  Object? _error;

  /// The boxes whose pending payments did not load: shown as not loaded, never
  /// as «لا شيء معلّق» -- a failed load read as nothing pending, in green.
  final Set<int> _failedBoxes = {};

  /// The payment methods did not load: whether a box settles itself is not
  /// known, and is said so, not shown as «not automatic».
  bool _methodsFailed = false;

  /// The box chosen in the wide table, and its payments' search.
  int? _selectedBoxId;
  final _paySearch = TextEditingController();
  final _paySearchFocus = FocusNode();

  @override
  void dispose() {
    _paySearch.dispose();
    _paySearchFocus.dispose();
    super.dispose();
  }

  List<SafeBoxModel> _clearingSafes = [];
  // safe_box_id -> pending transactions list
  final Map<int, List<Map<String, dynamic>>> _pendingByBox = {};
  // safe_box_id -> due_amount from API (payments - settled)
  final Map<int, double> _dueAmountByBox = {};
  // safe_box_id -> expanded state
  final Map<int, bool> _expandedBox = {};
  // safe_box_id -> loading more
  final Map<int, bool> _loadingBox = {};
  // safe_box_id -> set of selected invoice_payment_ids
  final Map<int, Set<int>> _selectedByBox = {};

  List<Map<String, dynamic>> _paymentMethods = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final allBoxes = await _api.getPaymentSafeBoxes();
      final clearingBoxes = allBoxes
          .where((sb) => sb.safeType.trim().toLowerCase() == 'clearing')
          .toList();

      var pms = <Map<String, dynamic>>[];
      var methodsFailed = false;
      try {
        final raw = await _api.getActivePaymentMethods();
        pms = raw.whereType<Map<String, dynamic>>().toList();
      } catch (_) {
        methodsFailed = true;
      }

      if (!mounted) return;
      setState(() {
        _clearingSafes = clearingBoxes;
        _paymentMethods = pms;
        _methodsFailed = methodsFailed;
        _pendingByBox.clear();
        _dueAmountByBox.clear();
        _failedBoxes.clear();
      });
      // Each box's pending payments and due amount, in parallel.
      await Future.wait([
        for (final sb in clearingBoxes)
          if (sb.id != null) _loadBox(sb.id!),
      ]);
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  /// One box's pending payments and due amount, from the server; a failure
  /// marks the box as not loaded.
  Future<void> _loadBox(int id) async {
    try {
      final res = await _api.getPendingSettlementTransactions(
        clearingSafeBoxId: id,
      );
      if (!mounted) return;
      setState(() {
        _pendingByBox[id] =
            (res['transactions'] as List?)
                ?.whereType<Map<String, dynamic>>()
                .toList() ??
            [];
        final da = (res['due_amount'] as num?)?.toDouble();
        if (da != null) {
          _dueAmountByBox[id] = da;
        } else {
          _dueAmountByBox.remove(id);
        }
        _failedBoxes.remove(id);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _pendingByBox.remove(id);
        _dueAmountByBox.remove(id);
        _failedBoxes.add(id);
      });
    }
  }

  Map<String, dynamic>? _matchedPm(SafeBoxModel sb) {
    if (sb.id == null) return null;
    try {
      return _paymentMethods.firstWhere((pm) {
        final raw = pm['default_safe_box_id'];
        final id = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
        return id != null && id == sb.id;
      });
    } catch (_) {
      return null;
    }
  }

  Future<void> _runAutoSettle() async {
    // It posts a settlement voucher for every box due today: asked first
    // (ADR-050, خ١) -- it was one tap of an icon.
    final go = await confirmFinancialAction(
      context,
      title: 'تشغيل التسوية التلقائية الآن؟',
      effect:
          'تُنشأ الآن سندات تسوية معتمدة ومرحَّلة لوسائل الدفع المفعَّلة للتسوية التلقائية التي حلّ موعد مستحقاتها، كما يفعل الجدول.',
      confirmLabel: 'تشغيل التسوية',
      facts: [
        (
          'وسائل مفعَّلة للتسوية التلقائية',
          _methodsFailed
              ? 'غير معروف'
              : '${_paymentMethods.where((pm) => pm['auto_settlement_enabled'] == true).length}',
        ),
      ],
      destructive: false,
    );
    if (go == null || !mounted) return;
    setState(() => _runningAutoSettle = true);
    try {
      final res = await _api.runAutoClearingSettlementsNow();
      if (!mounted) return;
      final msg = res['message']?.toString() ?? 'تمت التسوية التلقائية';
      final skipped = res['skipped'] as List? ?? [];
      final hasSkipped = skipped.isNotEmpty;
      // Build a short reason summary for skipped items
      String detail = msg;
      if (hasSkipped) {
        final reasons = skipped
            .take(3)
            .map((s) => '${s['name']}: ${s['reason']}')
            .join(' — ');
        detail =
            '$msg\nتجاوز: $reasons${skipped.length > 3 ? ' (و${skipped.length - 3} أخرى)' : ''}';
      }
      // Skipped methods are a thing to heed, not a failure.
      (hasSkipped ? AppFeedback.warning : AppFeedback.success)(context, detail);
      await _loadData();
    } catch (e) {
      if (!mounted) return;
      AppFeedback.error(context, e, title: 'لم تُشغَّل التسوية التلقائية');
    } finally {
      if (mounted) setState(() => _runningAutoSettle = false);
    }
  }

  // ── Selection helpers ────────────────────────────────────────────────────

  Set<int> _selectionFor(int safeId) =>
      _selectedByBox.putIfAbsent(safeId, () => {});

  void _toggleTx(int safeId, int txId) {
    setState(() {
      final sel = _selectionFor(safeId);
      if (sel.contains(txId)) {
        sel.remove(txId);
      } else {
        sel.add(txId);
      }
    });
  }

  void _toggleSelectAll(int safeId) {
    final txs = _pendingByBox[safeId] ?? [];
    final allIds = txs
        .map((t) => t['invoice_payment_id'] as int?)
        .whereType<int>()
        .toSet();
    setState(() {
      final sel = _selectionFor(safeId);
      if (sel.containsAll(allIds) && allIds.isNotEmpty) {
        sel.clear(); // إلغاء تحديد الكل
      } else {
        sel.addAll(allIds); // تحديد الكل
      }
    });
  }

  double _selectedAmount(int safeId) {
    final sel = _selectionFor(safeId);
    final txs = _pendingByBox[safeId] ?? [];
    return txs
        .where((t) => sel.contains(t['invoice_payment_id'] as int?))
        .fold(0.0, (sum, t) => sum + ((t['amount'] as num?)?.toDouble() ?? 0));
  }

  // ── Open settlement screen with optional selected IDs ────────────────────

  Future<void> _openSettlementScreen(
    SafeBoxModel clearing, {
    List<int>? selectedIds,
  }) async {
    int? bankSafeId;
    final pm = _matchedPm(clearing);
    if (pm != null) {
      final raw = pm['settlement_bank_safe_box_id'];
      bankSafeId = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
    }

    // إذا كانت هناك عمليات محددة، استخدم مجموعها — وإلا استخدم المبلغ الكلي
    final dueAmount =
        (selectedIds != null && selectedIds.isNotEmpty && clearing.id != null)
        ? _selectedAmount(clearing.id!)
        : (clearing.id != null ? _dueAmountByBox[clearing.id!] : null);

    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ClearingSettlementScreen(
          initialClearingSafeBoxId: clearing.id,
          initialBankSafeBoxId: bankSafeId,
          initialDueAmount: dueAmount,
          initialInvoicePaymentIds: selectedIds,
          // عدد العمليات المحددة لحساب عمولة "رسوم ثابتة × عدد"
          initialTxCount: selectedIds?.length,
        ),
      ),
    );
    if (changed == true) {
      // مسح التحديد بعد نجاح التسوية
      if (clearing.id != null) _selectedByBox.remove(clearing.id);
      await _loadData();
    }
  }

  /// Money as the app writes it: thousands, and a minus Arabic keeps whole.
  String _formatAmount(double v) => cu.formatAmount(v);
  String _formatDate(String? iso) {
    if (iso == null) return '—';
    try {
      final dt = DateTime.parse(iso).toLocal();
      return '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')}';
    } catch (_) {
      return iso.substring(0, 10);
    }
  }

  // خ٣ (ADR-050): colours and type from the theme, so the screen reads in
  // both modes -- its background, cards and text were written light.
  ColorScheme get _cs => Theme.of(context).colorScheme;
  TextTheme get _text => Theme.of(context).textTheme;
  AppSemanticColors get _tone => AppSemanticColors.of(context);
  String get _currency => context.read<SettingsProvider>().currencySymbolText;
  bool get _newSar => context.read<SettingsProvider>().currencyIsNewSar;

  /// F5 loads again (ADR-050, خ٤); on the wide screen Ctrl+F searches the
  /// chosen box's payments -- the cards have no search.
  @override
  Widget build(BuildContext context) => AppListShortcuts(
    searchFocus: _wide(context) ? _paySearchFocus : null,
    onRefresh: () {
      if (!_loading) _loadData();
    },
    child: _buildScreen(context),
  );

  Widget _buildScreen(BuildContext context) {
    context.watch<SettingsProvider>();

    // Arabic only, right-to-left in either language of the app.
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('تسوية المقاصة'),
          actions: [
            if (_runningAutoSettle)
              const Padding(
                padding: EdgeInsets.all(theme.AppSpace.md),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                tooltip: 'تشغيل التسوية التلقائية الآن',
                icon: const Icon(Icons.play_circle_outline),
                onPressed: _clearingSafes.isEmpty ? null : _runAutoSettle,
              ),
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: _loading ? null : _loadData,
              tooltip: 'تحديث',
            ),
          ],
        ),
        body: _loading && _clearingSafes.isEmpty
            ? const AppLoadingView()
            : _error != null
            ? AppErrorView(
                title: 'تعذّر تحميل خزائن المقاصة',
                error: _error,
                onRetry: _loadData,
              )
            : _clearingSafes.isEmpty
            ? const AppEmptyView(
                title: 'لا توجد خزائن مستحقات تحصيل',
                hint: 'أضف خزينة من نوع «مقاصة» في إدارة الخزائن.',
              )
            : _wide(context)
            ? _wideBody()
            : RefreshIndicator(
                onRefresh: _loadData,
                child: ListView(
                  padding: const EdgeInsets.all(theme.AppSpace.lg),
                  children: [
                    AppReloadBar(loading: _loading),
                    if (_failedBoxes.isNotEmpty)
                      _notice(
                        key: const Key('clearing-boxes-failed'),
                        text:
                            'تعذّر تحميل المعلّق في ${_failedBoxes.length} من الخزائن — المجاميع أدناه بدونها.',
                      ),
                    if (_methodsFailed)
                      _notice(
                        key: const Key('clearing-methods-failed'),
                        text:
                            'تعذّر تحميل وسائل الدفع — لا يُعرف أيّ الخزائن تُسوّى تلقائيًا.',
                      ),
                    _buildSummaryRow(),
                    const SizedBox(height: theme.AppSpace.lg),
                    ..._clearingSafes.map(_buildClearingCard),
                  ],
                ),
              ),
      ),
    );
  }

  // ── the wide screen: the boxes' table beside the chosen box's payments
  // (ADR-050 خ٥: «جدولًا على الشاشة العريضة بدل البطاقات التي تُفتح واحدة
  // واحدة»). A narrow screen keeps the cards.

  static const double _wideFrom = 1100;
  bool _wide(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= _wideFrom;

  /// The box shown beside the table: the one chosen, else the first owing.
  SafeBoxModel? get _shownBox {
    final boxes = _clearingSafes.where((b) => b.id != null).toList();
    if (boxes.isEmpty) return null;
    for (final b in boxes) {
      if (b.id == _selectedBoxId) return b;
    }
    return boxes.firstWhere(
      (b) => (_dueAmountByBox[b.id!] ?? 0) > 0,
      orElse: () => boxes.first,
    );
  }

  /// What the server's due amount says, in a word and a tone.
  (SemanticTone, String) _statusOf(SafeBoxModel sb) {
    if (_failedBoxes.contains(sb.id)) {
      return (_tone.blocked, 'تعذّر تحميل المعلّق');
    }
    final due = _dueAmountByBox[sb.id] ?? 0.0;
    if (due > 0) return (_tone.warning, 'يحتاج تسوية');
    if (due < 0) return (_tone.blocked, 'تسوية زائدة');
    return (_tone.ready, 'لا شيء معلّق');
  }

  Widget _wideBody() {
    final shown = _shownBox;
    return Padding(
      padding: const EdgeInsets.all(theme.AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppReloadBar(loading: _loading),
          if (_failedBoxes.isNotEmpty)
            _notice(
              key: const Key('clearing-boxes-failed'),
              text:
                  'تعذّر تحميل المعلّق في ${_failedBoxes.length} من الخزائن — المجاميع أدناه بدونها.',
            ),
          if (_methodsFailed)
            _notice(
              key: const Key('clearing-methods-failed'),
              text:
                  'تعذّر تحميل وسائل الدفع — لا يُعرف أيّ الخزائن تُسوّى تلقائيًا.',
            ),
          _buildSummaryRow(),
          const SizedBox(height: theme.AppSpace.lg),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 520, child: _boxesTable(shown)),
                const SizedBox(width: theme.AppSpace.lg),
                Expanded(
                  child: shown == null
                      ? const SizedBox.shrink()
                      : _boxDetail(shown),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  TextStyle? get _head => _text.labelMedium?.copyWith(
    color: _cs.onSurfaceVariant,
    fontWeight: FontWeight.w700,
  );

  TextStyle? get _number => _text.bodyMedium?.copyWith(
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  Widget _boxesTable(SafeBoxModel? shown) {
    final boxes = _clearingSafes.where((b) => b.id != null).toList();
    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: _cs.surfaceContainerHigh,
            padding: const EdgeInsets.symmetric(
              horizontal: theme.AppSpace.md,
              vertical: theme.AppSpace.sm,
            ),
            child: Row(
              children: [
                Expanded(flex: 3, child: Text('الخزينة', style: _head)),
                Expanded(
                  flex: 2,
                  child: Text('المستحق ($_currency)', style: _head),
                ),
                Expanded(child: Text('الدفعات', style: _head)),
                Expanded(flex: 3, child: Text('الحالة', style: _head)),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                for (final b in boxes) _boxRow(b, selected: b.id == shown?.id),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _boxRow(SafeBoxModel sb, {required bool selected}) {
    final failed = _failedBoxes.contains(sb.id);
    final due = _dueAmountByBox[sb.id!] ?? 0.0;
    final count = (_pendingByBox[sb.id!] ?? const []).length;
    final (tone, label) = _statusOf(sb);
    final auto = _matchedPm(sb)?['auto_settlement_enabled'] == true;
    final onRow = selected ? _tone.gold.onContainer : null;
    return Material(
      key: Key('clearing-row-${sb.id}'),
      color: selected ? _tone.gold.container : Colors.transparent,
      child: InkWell(
        onTap: () => setState(() => _selectedBoxId = sb.id),
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: theme.AppSpace.md),
          decoration: BoxDecoration(
            border: BorderDirectional(
              bottom: BorderSide(color: _cs.outlineVariant),
              start: BorderSide(
                color: selected ? _tone.gold.fg : Colors.transparent,
                width: 4,
              ),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        sb.name,
                        overflow: TextOverflow.ellipsis,
                        style: _text.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: onRow,
                        ),
                      ),
                    ),
                    if (auto) ...[
                      const SizedBox(width: theme.AppSpace.xs),
                      Tooltip(
                        message: 'تسوية تلقائية',
                        child: Icon(
                          Icons.autorenew,
                          size: 16,
                          color: _tone.ready.fg,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  failed ? '—' : _formatAmount(due),
                  style: _number?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: failed
                        ? onRow
                        : due > 0
                        ? (selected ? onRow : _tone.warning.fg)
                        : due < 0
                        ? _cs.error
                        : (onRow ?? _cs.onSurfaceVariant),
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  failed ? '—' : '$count',
                  style: _number?.copyWith(color: onRow),
                ),
              ),
              Expanded(
                flex: 3,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _infoTag(label, tone),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The chosen box's pending payments: who, which invoice, when, how much.
  Widget _boxDetail(SafeBoxModel sb) {
    final id = sb.id!;
    final failed = _failedBoxes.contains(id);
    final txs = _pendingByBox[id] ?? const <Map<String, dynamic>>[];
    final q = normalizeForSearch(_paySearch.text);
    final rows = q.isEmpty
        ? txs
        : txs
              .where(
                (t) => normalizeForSearch(
                  '${t['invoice_number'] ?? ''} ${t['customer_name'] ?? ''}',
                ).contains(q),
              )
              .toList();
    final selection = _selectionFor(id);
    final pm = _matchedPm(sb);
    final due = _dueAmountByBox[id] ?? 0.0;
    final allIds = txs
        .map((t) => t['invoice_payment_id'] as int?)
        .whereType<int>()
        .toSet();

    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(theme.AppSpace.lg),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${sb.name} — الدفعات المعلّقة',
                        style: _text.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: theme.AppSpace.xs),
                      Wrap(
                        spacing: theme.AppSpace.xs,
                        runSpacing: theme.AppSpace.xs,
                        children: [
                          if (pm?['auto_settlement_enabled'] == true)
                            _infoTag(
                              'تلقائي: ${(pm?['schedule_summary'] ?? '').toString().isEmpty ? '—' : pm!['schedule_summary']}',
                              _tone.ready,
                            )
                          else if (pm != null)
                            _infoTag('تسوية يدوية', _tone.info),
                          if (pm != null) _infoTag(_commissionSaid(pm), _tone.info),
                          _infoTag(
                            'رصيد الخزينة: ${_formatAmount(sb.cashBalance)} $_currency',
                            _tone.info,
                          ),
                        ],
                      ),
                      if (_methodActions(sb, pm) case final Widget actions) ...[
                        const SizedBox(height: theme.AppSpace.sm),
                        actions,
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: theme.AppSpace.md),
                SizedBox(
                  width: 260,
                  child: TextField(
                    key: const Key('clearing-pay-search'),
                    controller: _paySearch,
                    focusNode: _paySearchFocus,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search),
                      hintText: 'رقم الفاتورة أو العميل',
                      suffixIcon: _paySearch.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'مسح',
                              icon: const Icon(Icons.close),
                              onPressed: () =>
                                  setState(() => _paySearch.clear()),
                            ),
                    ),
                  ),
                ),
                const SizedBox(width: theme.AppSpace.sm),
                IconButton(
                  tooltip: 'تحديث',
                  onPressed: _loadingBox[id] == true
                      ? null
                      : () async {
                          setState(() => _loadingBox[id] = true);
                          await _loadBox(id);
                          if (mounted) {
                            setState(() => _loadingBox[id] = false);
                          }
                        },
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
          Container(
            color: _cs.surfaceContainerHigh,
            padding: const EdgeInsets.symmetric(
              horizontal: theme.AppSpace.sm,
              vertical: theme.AppSpace.xs,
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 40,
                  child: Checkbox(
                    key: const Key('clearing-select-all'),
                    tristate: true,
                    value: allIds.isNotEmpty && selection.containsAll(allIds)
                        ? true
                        : selection.isEmpty
                        ? false
                        : null,
                    onChanged: allIds.isEmpty
                        ? null
                        : (_) => _toggleSelectAll(id),
                  ),
                ),
                Expanded(flex: 3, child: Text('الفاتورة', style: _head)),
                Expanded(flex: 3, child: Text('العميل', style: _head)),
                Expanded(flex: 3, child: Text('التاريخ', style: _head)),
                Expanded(
                  flex: 2,
                  child: Text(
                    'المبلغ ($_currency)',
                    textAlign: TextAlign.end,
                    style: _head,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: failed
                ? AppErrorView(
                    title: 'تعذّر تحميل الدفعات المعلّقة لهذه الخزينة',
                    error: null,
                    onRetry: () => _loadBox(id),
                  )
                : txs.isEmpty
                ? const AppEmptyView(
                    title: 'لا توجد دفعات معلّقة',
                    icon: Icons.check_circle_outline,
                  )
                : rows.isEmpty
                ? const AppEmptyView(
                    title: 'لا دفعات مطابقة',
                    icon: Icons.search_off,
                  )
                : ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, i) =>
                        _payRow(id, rows[i], i, selection),
                  ),
          ),
          Container(
            decoration: BoxDecoration(
              color: _cs.surfaceContainer,
              border: Border(top: BorderSide(color: _cs.outlineVariant)),
            ),
            padding: const EdgeInsets.all(theme.AppSpace.md),
            child: Row(
              children: [
                Expanded(
                  child: cu.SarAwareText(
                    selection.isEmpty
                        ? 'المستحق: ${_formatAmount(due)} $_currency'
                        : 'محدد: ${selection.length} · ${_formatAmount(_selectedAmount(id))} $_currency   من   ${_formatAmount(due)} $_currency',
                    isNewSar: _newSar,
                    key: const Key('clearing-selection-summary'),
                    style: _text.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (txs.isNotEmpty)
                  OutlinedButton.icon(
                    key: const Key('clearing-settle-all'),
                    onPressed: () => _openSettlementScreen(sb),
                    icon: const Icon(Icons.swap_horiz, size: 18),
                    label: const Text('تسوية الكل'),
                  ),
                if (selection.isNotEmpty) ...[
                  const SizedBox(width: theme.AppSpace.sm),
                  FilledButton.icon(
                    key: const Key('clearing-settle-selected'),
                    onPressed: () => _openSettlementScreen(
                      sb,
                      selectedIds: selection.toList(),
                    ),
                    icon: const Icon(Icons.done_all, size: 18),
                    label: Text('تسوية المحددة (${selection.length})'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _payRow(
    int boxId,
    Map<String, dynamic> tx,
    int index,
    Set<int> selection,
  ) {
    final txId = tx['invoice_payment_id'] as int?;
    final picked = txId != null && selection.contains(txId);
    final on = picked ? _tone.gold.onContainer : null;
    final amount = (tx['amount'] as num?)?.toDouble() ?? 0.0;
    return Material(
      key: Key('clearing-pay-${txId ?? index}'),
      color: picked
          ? _tone.gold.container
          : index.isEven
          ? _cs.surfaceContainerLow
          : _cs.surface,
      child: InkWell(
        onTap: txId == null ? null : () => _toggleTx(boxId, txId),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: theme.AppSpace.sm,
            vertical: theme.AppSpace.xs,
          ),
          child: Row(
            children: [
              SizedBox(
                width: 40,
                child: Checkbox(
                  value: picked,
                  onChanged: txId == null
                      ? null
                      : (_) => _toggleTx(boxId, txId),
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  '${tx['invoice_number'] ?? '—'}${refundMark(tx)}',
                  style: _text.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: on,
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  (tx['customer_name'] ?? '—').toString(),
                  overflow: TextOverflow.ellipsis,
                  style: _text.bodyMedium?.copyWith(color: on),
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  _formatDate(tx['date']?.toString()),
                  style: _text.bodySmall?.copyWith(
                    color: on ?? _cs.onSurfaceVariant,
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  _formatAmount(amount),
                  textAlign: TextAlign.end,
                  style: _number?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: on,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// A load that did not complete, said above the totals, with a retry.
  Widget _notice({required Key key, required String text}) {
    return Padding(
      key: key,
      padding: const EdgeInsets.only(bottom: theme.AppSpace.md),
      child: Material(
        color: _cs.errorContainer,
        borderRadius: BorderRadius.circular(theme.AppRadius.control),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: theme.AppSpace.md,
            vertical: theme.AppSpace.sm,
          ),
          child: Row(
            children: [
              Icon(Icons.cloud_off_outlined, color: _cs.onErrorContainer),
              const SizedBox(width: theme.AppSpace.sm),
              Expanded(
                child: Text(
                  text,
                  style: _text.bodyMedium?.copyWith(
                    color: _cs.onErrorContainer,
                  ),
                ),
              ),
              TextButton(
                onPressed: _loading ? null : _loadData,
                style: TextButton.styleFrom(
                  foregroundColor: _cs.onErrorContainer,
                ),
                child: const Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSummaryRow() {
    double totalDue = 0;
    int totalTxCount = 0;
    for (final sb in _clearingSafes) {
      if (sb.id == null) continue;
      // Use the authoritative due_amount from the API
      final due = _dueAmountByBox[sb.id!] ?? 0.0;
      totalDue += due;
      totalTxCount += (_pendingByBox[sb.id!] ?? []).length;
    }

    return Row(
      children: [
        Expanded(
          child: _summaryChip(
            label: 'إجمالي المستحق',
            value: '${_formatAmount(totalDue)} $_currency',
            icon: Icons.pending_actions,
            tone: totalDue > 0 ? _tone.warning : _tone.ready,
          ),
        ),
        const SizedBox(width: theme.AppSpace.md),
        Expanded(
          child: _summaryChip(
            label: 'دفعات غير مُسوّاة',
            value: '$totalTxCount دفعة',
            icon: Icons.receipt_long,
            tone: totalTxCount > 0 ? _tone.info : _tone.ready,
          ),
        ),
        const SizedBox(width: theme.AppSpace.md),
        Expanded(
          child: _summaryChip(
            label: 'خزائن مقاصة',
            value: '${_clearingSafes.length}',
            icon: Icons.account_balance_wallet,
            tone: _tone.gold,
          ),
        ),
      ],
    );
  }

  Widget _summaryChip({
    required String label,
    required String value,
    required IconData icon,
    required SemanticTone tone,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: theme.AppSpace.md,
        vertical: theme.AppSpace.md,
      ),
      decoration: BoxDecoration(
        color: _cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(theme.AppRadius.card),
        border: Border.all(color: _cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: tone.fg),
          const SizedBox(height: theme.AppSpace.xs),
          cu.SarAwareText(
            value,
            isNewSar: _newSar,
            style: _text.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
              color: tone.fg,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          Text(
            label,
            style: _text.labelMedium?.copyWith(color: _cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildClearingCard(SafeBoxModel sb) {
    if (sb.id == null) return const SizedBox.shrink();

    final txs = _pendingByBox[sb.id!] ?? [];
    // Use authoritative due_amount from API
    final dueAmount = _dueAmountByBox[sb.id!] ?? 0.0;
    final isExpanded = _expandedBox[sb.id!] ?? false;
    final pm = _matchedPm(sb);
    final autoEnabled = pm?['auto_settlement_enabled'] == true;
    final liveBalance = sb.cashBalance;

    // The server's due amount, said as it is: owed, over-settled, or nothing.
    // («مبلغ بسيط معلّق» under 100 was a rule of this screen alone; ADR-050.)
    final failed = _failedBoxes.contains(sb.id!);
    final (status, statusLabel) = _statusOf(sb);
    final selection = _selectionFor(sb.id!);

    return Card.outlined(
      margin: const EdgeInsets.only(bottom: theme.AppSpace.md),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          // ─── Header ──────────────────────────────────────────────────────
          InkWell(
            onTap: () => setState(() => _expandedBox[sb.id!] = !(isExpanded)),
            child: Padding(
              padding: const EdgeInsets.all(theme.AppSpace.lg),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: _tone.gold.container,
                      borderRadius: BorderRadius.circular(
                        theme.AppRadius.control,
                      ),
                    ),
                    child: Icon(
                      Icons.account_balance_wallet,
                      color: _tone.gold.onContainer,
                    ),
                  ),
                  const SizedBox(width: theme.AppSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              sb.name,
                              style: _text.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(width: theme.AppSpace.sm),
                            if (autoEnabled) _infoTag('تلقائي', _tone.ready),
                          ],
                        ),
                        const SizedBox(height: theme.AppSpace.xs),
                        Wrap(
                          spacing: theme.AppSpace.xs,
                          runSpacing: theme.AppSpace.xs,
                          children: [
                            _infoTag(
                              'رصيد الخزينة: ${_formatAmount(liveBalance)} $_currency',
                              _tone.info,
                            ),
                            _infoTag(statusLabel, status),
                          ],
                        ),
                      ],
                    ),
                  ),
                  // Due amount badge
                  if (dueAmount != 0)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          _formatAmount(dueAmount.abs()),
                          style: _text.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: dueAmount > 0 ? _tone.warning.fg : _cs.error,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        cu.SarAwareText(
                          '$_currency ${dueAmount > 0 ? 'مستحق' : 'تسوية زائدة'}',
                          isNewSar: _newSar,
                          style: _text.labelSmall?.copyWith(
                            color: _cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(width: theme.AppSpace.sm),
                  Icon(
                    isExpanded ? Icons.expand_less : Icons.expand_more,
                    color: _cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),

          // ─── Expanded Body ────────────────────────────────────────────────
          if (isExpanded) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(theme.AppSpace.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // PM info row
                  if (pm != null) _buildPmInfoRow(pm),
                  if (pm != null) const SizedBox(height: theme.AppSpace.md),

                  // Pending transactions list
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      // عنوان + زر تحديد الكل
                      Row(
                        children: [
                          if (txs.isNotEmpty) ...[
                            SizedBox(
                              width: 24,
                              height: 24,
                              child: Checkbox(
                                value:
                                    selection.length == txs.length &&
                                        txs.isNotEmpty
                                    ? true
                                    : selection.isEmpty
                                    ? false
                                    : null,
                                tristate: true,
                                onChanged: (_) => _toggleSelectAll(sb.id!),
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                              ),
                            ),
                            const SizedBox(width: theme.AppSpace.sm),
                          ],
                          Text(
                            'دفعات غير مُسوّاة (${txs.length})',
                            style: _text.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          setState(() => _loadingBox[sb.id!] = true);
                          await _loadBox(sb.id!);
                          if (mounted) {
                            setState(() => _loadingBox[sb.id!] = false);
                          }
                        },
                        icon: (_loadingBox[sb.id!] == true)
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh, size: 16),
                        label: const Text('تحديث'),
                      ),
                    ],
                  ),
                  const SizedBox(height: theme.AppSpace.sm),

                  if (failed)
                    Padding(
                      key: Key('clearing-box-failed-${sb.id}'),
                      padding: const EdgeInsets.symmetric(
                        vertical: theme.AppSpace.sm,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.cloud_off_outlined,
                            color: _cs.error,
                            size: 18,
                          ),
                          const SizedBox(width: theme.AppSpace.sm),
                          Expanded(
                            child: Text(
                              'تعذّر تحميل الدفعات المعلّقة لهذه الخزينة — اضغط «تحديث»',
                              style: _text.bodyMedium?.copyWith(
                                color: _cs.error,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (txs.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: theme.AppSpace.sm,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.check_circle_outline,
                            color: _tone.ready.fg,
                            size: 18,
                          ),
                          const SizedBox(width: theme.AppSpace.sm),
                          Text(
                            'لا توجد دفعات معلّقة',
                            style: _text.bodyMedium?.copyWith(
                              color: _tone.ready.fg,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Container(
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        border: Border.all(color: _cs.outlineVariant),
                        borderRadius: BorderRadius.circular(
                          theme.AppRadius.control,
                        ),
                      ),
                      child: Column(
                        children: txs.take(20).toList().asMap().entries.map((
                          e,
                        ) {
                          final idx = e.key;
                          final tx = e.value;
                          final amt = (tx['amount'] as num?)?.toDouble() ?? 0.0;
                          final invNum = tx['invoice_number'] ?? '—';
                          final txDate = _formatDate(tx['date']?.toString());
                          final txId = tx['invoice_payment_id'] as int?;
                          final isSelected =
                              txId != null && selection.contains(txId);
                          return Material(
                            color: isSelected
                                ? _tone.gold.container
                                : idx.isEven
                                ? _cs.surfaceContainerLow
                                : _cs.surface,
                            child: InkWell(
                              onTap: txId != null
                                  ? () => _toggleTx(sb.id!, txId)
                                  : null,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: theme.AppSpace.sm,
                                  vertical: theme.AppSpace.sm,
                                ),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: Checkbox(
                                        value: isSelected,
                                        onChanged: txId != null
                                            ? (_) => _toggleTx(sb.id!, txId)
                                            : null,
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                      ),
                                    ),
                                    const SizedBox(width: theme.AppSpace.sm),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            tx['customer_name'] == null
                                                ? 'فاتورة: $invNum${refundMark(tx)}'
                                                : 'فاتورة: $invNum${refundMark(tx)} · ${tx['customer_name']}',
                                            style: _text.bodyMedium?.copyWith(
                                              fontWeight: FontWeight.w600,
                                              color: isSelected
                                                  ? _tone.gold.onContainer
                                                  : null,
                                            ),
                                          ),
                                          Text(
                                            txDate,
                                            style: _text.bodySmall?.copyWith(
                                              color: isSelected
                                                  ? _tone.gold.onContainer
                                                  : _cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    cu.SarAwareText(
                                      '${_formatAmount(amt)} $_currency',
                                      isNewSar: _newSar,
                                      style: _text.bodyMedium?.copyWith(
                                        fontWeight: FontWeight.w700,
                                        color: isSelected
                                            ? _tone.gold.onContainer
                                            : _tone.warning.fg,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),

                  if (txs.length > 20)
                    Padding(
                      padding: const EdgeInsets.only(top: theme.AppSpace.xs),
                      child: Text(
                        'و${txs.length - 20} دفعة أخرى...',
                        style: _text.bodySmall?.copyWith(
                          color: _cs.onSurfaceVariant,
                        ),
                      ),
                    ),

                  // ── شريط ملخص التحديد ──────────────────────────────
                  if (selection.isNotEmpty) ...[
                    const SizedBox(height: theme.AppSpace.md),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: theme.AppSpace.md,
                        vertical: theme.AppSpace.sm,
                      ),
                      decoration: BoxDecoration(
                        color: _tone.gold.container,
                        borderRadius: BorderRadius.circular(
                          theme.AppRadius.control,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.check_circle,
                            color: _tone.gold.onContainer,
                            size: 18,
                          ),
                          const SizedBox(width: theme.AppSpace.sm),
                          Expanded(
                            child: Text(
                              '${selection.length} عملية محددة',
                              style: _text.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: _tone.gold.onContainer,
                              ),
                            ),
                          ),
                          cu.SarAwareText(
                            'الإجمالي: ${_formatAmount(_selectedAmount(sb.id!))} $_currency',
                            isNewSar: _newSar,
                            style: _text.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: _tone.gold.onContainer,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: theme.AppSpace.md),

                  // ── أزرار الإجراءات ─────────────────────────────────
                  if (_methodActions(sb, pm) case final Widget actions) ...[
                    actions,
                    const SizedBox(height: theme.AppSpace.sm),
                  ],
                  Row(
                    children: [
                      if (txs.isNotEmpty)
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _openSettlementScreen(sb),
                            icon: const Icon(Icons.swap_horiz, size: 18),
                            label: const Text('تسوية الكل'),
                          ),
                        ),
                      if (selection.isNotEmpty) ...[
                        const SizedBox(width: theme.AppSpace.sm),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () => _openSettlementScreen(
                              sb,
                              selectedIds: selection.toList(),
                            ),
                            icon: const Icon(Icons.done_all, size: 18),
                            label: Text('تسوية ${selection.length} محددة'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// The method's commission in a word: by its plans when it has them -- it
  /// has no one rate then, saved 0 (594cb4d05) -- else its rate, kept whole,
  /// left-to-right: «0.8%», not «%0.8».
  String _commissionSaid(Map<String, dynamic> pm) {
    final plans = pm['plans'];
    if (plans is List && plans.isNotEmpty) return 'عمولة: بالخطط';
    final rate = (pm['commission_rate'] as num?)?.toDouble() ?? 0.0;
    return 'عمولة: ${ltrIsolate('$rate%')}';
  }

  /// What a method asks of its box, on the card and on the wide screen alike:
  /// a deposit confirmed by what reached the bank (ADR-100), its commissions'
  /// monthly tax invoices (ADR-101). None when it asks neither.
  Widget? _methodActions(SafeBoxModel sb, Map<String, dynamic>? pm) {
    if (pm == null) return null;
    final confirm = pm['deposit_confirmation_required'] == true;
    final invoices = pm['tax_invoice_from'] != null;
    if (!confirm && !invoices) return null;
    return Wrap(spacing: theme.AppSpace.sm, runSpacing: theme.AppSpace.sm, children: [
      if (confirm)
        OutlinedButton.icon(
          key: Key('deposit-confirm-open-${sb.id}'),
          onPressed: () async {
            final done = await showDepositConfirmDialog(context, api: _api, method: pm);
            if (done == true) _loadData();
          },
          icon: const Icon(Icons.fact_check_outlined, size: 18),
          label: const Text('تأكيد إيداع بما وصل البنك'),
        ),
      if (invoices)
        OutlinedButton.icon(
          key: Key('tax-invoices-open-${sb.id}'),
          onPressed: () async {
            await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => CommissionTaxInvoicesScreen(api: _api, method: pm),
            ));
            _loadData();
          },
          icon: const Icon(Icons.receipt_long_outlined, size: 18),
          label: const Text('الفواتير الضريبية للعمولات'),
        ),
    ]);
  }

  Widget _buildPmInfoRow(Map<String, dynamic> pm) {
    final name = pm['name']?.toString() ?? '—';
    final autoEnabled = pm['auto_settlement_enabled'] == true;
    // The schedule as the server reads it (ADR-037) -- not recomputed here.
    final summary = pm['schedule_summary']?.toString() ?? '';
    final scheduleLabel = autoEnabled && summary.isNotEmpty ? summary : '—';

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: theme.AppSpace.md,
        vertical: theme.AppSpace.sm,
      ),
      decoration: BoxDecoration(
        color: _cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(theme.AppRadius.control),
        border: Border.all(color: _cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.credit_card, size: 16, color: _cs.onSurfaceVariant),
              const SizedBox(width: theme.AppSpace.sm),
              Text(
                'وسيلة الدفع: $name',
                style: _text.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: theme.AppSpace.xs),
          Wrap(
            spacing: theme.AppSpace.sm,
            runSpacing: theme.AppSpace.xs,
            children: [
              _infoTag(_commissionSaid(pm), _tone.info),
              if (autoEnabled)
                _infoTag('تلقائي: $scheduleLabel', _tone.ready)
              else
                _infoTag(
                  'تسوية يدوية',
                  SemanticTone(
                    _cs.onSurfaceVariant,
                    _cs.surfaceContainerHighest,
                    _cs.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _infoTag(String text, SemanticTone tone) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: theme.AppSpace.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: tone.container,
        borderRadius: BorderRadius.circular(theme.AppRadius.pill),
      ),
      child: cu.SarAwareText(
        text,
        isNewSar: _newSar,
        style: _text.labelMedium?.copyWith(
          color: tone.onContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
