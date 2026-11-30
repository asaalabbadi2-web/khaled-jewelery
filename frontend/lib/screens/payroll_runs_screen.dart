import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import 'package:printing/printing.dart';

import '../models/payroll_run_models.dart';
import '../pdf/payslip_pdf_builder.dart';
import '../services/payroll_service.dart';
import 'contribution_schemes_screen.dart';
import 'payroll_policy_screen.dart';
import 'prepare_run_screen.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_tokens.dart';
import '../utils.dart' show normalizeNumber;
import '../utils/arabic_number_formatter.dart';
import '../utils/bidi.dart';
import '../utils/month_names.dart';
import '../utils/payslip_words.dart';
import '../utils/currency_utils.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_leave_guard.dart';
import '../widgets/app_state_views.dart';
import '../widgets/employee_advances_panel.dart';
import '../widgets/employee_overview.dart' show goldCustodyText;
import '../widgets/employee_salary_panel.dart';

/// A month's payroll as one document (PAYROLL-2, ADR-068): drafted from the
/// salary structures, reviewed, approved with one accrual, paid in a batch.
/// The server says every figure and every refusal; the screen shows them.

String _runStatusWord(String status, bool isAr) => switch (status) {
  'draft' => isAr ? 'مسودة' : 'Draft',
  'approved' => isAr ? 'معتمد' : 'Approved',
  // «مصروف» reads as an expense in the books (29 Nov 2026, item 14)
  'paid' => isAr ? 'صُرف' : 'Paid',
  'cancelled' => isAr ? 'ملغى' : 'Cancelled',
  _ => status,
};

SemanticTone _runTone(BuildContext context, String status) {
  final tones = AppSemanticColors.of(context);
  return switch (status) {
    'paid' => tones.ready,
    'approved' => tones.info,
    'cancelled' => tones.blocked,
    _ => tones.warning,
  };
}

/// Why one is left out of a run, or would stop its pay -- said (PAYROLL-2).
String leftOutWord(String reason, bool isAr) => switch (reason) {
  'no_structure' => isAr ? 'لا هيكل راتب له' : 'No salary structure',
  'has_an_entry' =>
    isAr ? 'له سجل راتب لهذا الشهر خارج المسير' : 'Has an entry of his own',
  'not_employed' => isAr ? 'لم يعمل في الشهر' : 'Not employed this month',
  'removed' => isAr ? 'أُزيل من المسودة' : 'Removed from the draft',
  'no_payment_method' =>
    isAr
        ? 'لا طريقة صرف له، والصرف للجميع معًا أو لا يتم'
        : 'No way to be paid: the batch pay is all or none',
  _ => reason,
};

/// His advance as a draft line says it -- the card's, the table's, the
/// preview's (29 Nov 2026: it showed nowhere until the pay dialog).
String advanceWords(PayrollAdvanceSaid a, bool isAr) {
  final owed = ltrIsolate(formatAmount(a.balance));
  final free = ltrIsolate(formatAmount(a.unplanned));
  return isAr
      ? (a.unplanned == a.balance
            ? 'عليه سلفة $owed'
            : 'عليه سلفة $owed، غير المجدول منها $free')
      : (a.unplanned == a.balance
            ? 'Owes an advance of $owed'
            : 'Owes an advance of $owed, $free not planned');
}

/// A deduction with its kind -- the kind left out where its label says it
/// already («خصم من السلف (قسط سلفة)», 29 Nov 2026, item 10).
String deductionWords(PayrollLabelledAmount d, bool isAr) {
  final kind = _deductionWord(d.kind, isAr);
  final noun = switch (d.kind) {
    'advance' || 'advance_keyed' => 'سلف',
    'penalty' => 'جزاء',
    'contribution' => 'اشتراك',
    _ => 'غياب',
  };
  final days = d.days == null
      ? ''
      : isAr
      ? '، ${ltrIsolate(_Row._plain(d.days!))} يوم'
      : ', ${_Row._plain(d.days!)} days';
  if (isAr && d.label.contains(noun)) {
    return days.isEmpty ? d.label : '${d.label} (${days.substring(2)})';
  }
  return '${d.label} ($kind$days)';
}

/// A deduction's kind, said (PAYROLL-3).
String _deductionWord(String? kind, bool isAr) => switch (kind) {
  'penalty' => isAr ? 'جزاء' : 'Penalty',
  'contribution' => isAr ? 'اشتراك' : 'Contribution',
  'advance' => isAr ? 'قسط سلفة' : 'Advance installment',
  'advance_keyed' => isAr ? 'سلفة' : 'Advance',
  _ => isAr ? 'غياب' : 'Absence',
};

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.status, this.isAr);
  final String status;
  final bool isAr;

  @override
  Widget build(BuildContext context) {
    final tone = _runTone(context, status);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xs,
      ),
      decoration: BoxDecoration(
        color: tone.container,
        borderRadius: BorderRadius.circular(AppRadius.chip),
      ),
      child: Text(
        _runStatusWord(status, isAr),
        style: Theme.of(
          context,
        ).textTheme.labelMedium?.copyWith(color: tone.onContainer),
      ),
    );
  }
}

// ── the runs ────────────────────────────────────────────────────────────────

class PayrollRunsScreen extends StatefulWidget {
  const PayrollRunsScreen({
    super.key,
    required this.api,
    this.isArabic = true,
    this.embedded = false,
    this.service,
  });
  final ApiService api;
  final bool isArabic;

  /// The hub's own, or a test's.
  final PayrollService? service;

  /// Inside the HR hub's «الرواتب» tab (HR-UX ر1): no bar of its own -- the
  /// policy and the schemes are the hub's «الإعدادات».
  final bool embedded;

  @override
  State<PayrollRunsScreen> createState() => _PayrollRunsScreenState();
}

class _PayrollRunsScreenState extends State<PayrollRunsScreen> {
  late final PayrollService _service =
      widget.service ?? PayrollService(widget.api);
  List<PayrollRunSummary>? _runs;
  Object? _error;

  bool get _isAr => widget.isArabic;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final runs = await _service.listRuns();
      if (mounted) setState(() => _runs = runs);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// HR-UX ط4: the month by its name, its run seen before it is made.
  Future<void> _newRun() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PrepareRunScreen(
          api: widget.api,
          isArabic: _isAr,
          service: widget.service,
        ),
      ),
    );
    _load();
  }

  Future<void> _open(int runId) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            PayrollRunScreen(api: widget.api, runId: runId, isArabic: _isAr),
      ),
    );
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final isAr = _isAr;
    final runs = _runs;
    Widget body;
    if (_error != null && runs == null) {
      body = AppErrorView(
        title: isAr ? 'تعذّر تحميل المسيرات' : 'Could not load the runs',
        error: _error!,
        onRetry: _load,
      );
    } else if (runs == null) {
      body = const AppLoadingView(summaryBlocks: 0, rows: 5);
    } else if (runs.isEmpty) {
      body = AppEmptyView(
        title: isAr ? 'لا مسيرات بعد' : 'No runs yet',
        hint: isAr
            ? 'المسير يُنشأ من هياكل رواتب الموظفين لشهر واحد'
            : 'A run is drafted from the salary structures for one month',
        actionLabel: isAr ? 'مسير جديد' : 'New run',
        actionIcon: Icons.add,
        onAction: _newRun,
      );
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        child: ListView.separated(
          padding: const EdgeInsets.all(AppSpace.lg),
          itemCount: runs.length,
          separatorBuilder: (_, _) => const SizedBox(height: AppSpace.sm),
          itemBuilder: (_, i) {
            final run = runs[i];
            final cancelled = run.status == 'cancelled';
            // the month by its name, its net and how many it pays; a
            // cancelled one quieter (29 Nov 2026, items 12, 18)
            return Opacity(
              opacity: cancelled ? 0.6 : 1,
              child: Card(
                child: ListTile(
                  key: ValueKey('payroll-run-${run.id}'),
                  leading: const Icon(Icons.event_note_outlined),
                  title: Text(
                    '${monthName(run.month, isAr: isAr)} ${ltrIsolate('${run.year}')}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  subtitle: cancelled || run.netSalary == null
                      ? null
                      : Text(
                          isAr
                              ? 'الصافي ${ltrIsolate(formatAmount(run.netSalary!))} · الموظفون ${ltrIsolate('${run.lineCount ?? 0}')}'
                              : 'Net ${formatAmount(run.netSalary!)} · ${run.lineCount ?? 0} employees',
                        ),
                  trailing: _StatusChip(run.status, isAr),
                  onTap: () => _open(run.id),
                ),
              ),
            );
          },
        ),
      );
    }
    return Scaffold(
      appBar: widget.embedded
          ? null
          : AppBar(
              title: Text(isAr ? 'مسيرات الرواتب' : 'Payroll runs'),
              actions: [
                IconButton(
                  key: const ValueKey('payroll-open-schemes'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ContributionSchemesScreen(
                        api: widget.api,
                        isArabic: isAr,
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.health_and_safety_outlined),
                  tooltip: isAr
                      ? 'خطط الاشتراك (التأمينات)'
                      : 'Contribution schemes',
                ),
                IconButton(
                  key: const ValueKey('payroll-open-policy'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          PayrollPolicyScreen(api: widget.api, isArabic: isAr),
                    ),
                  ),
                  icon: const Icon(Icons.tune),
                  tooltip: isAr ? 'سياسة الرواتب' : 'Payroll policy',
                ),
                IconButton(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh),
                  tooltip: isAr ? 'تحديث' : 'Refresh',
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('payroll-run-new'),
        onPressed: _newRun,
        icon: const Icon(Icons.add),
        label: Text(isAr ? 'مسير جديد' : 'New run'),
      ),
      body: body,
    );
  }
}

// ── one run ─────────────────────────────────────────────────────────────────

class PayrollRunScreen extends StatefulWidget {
  const PayrollRunScreen({
    super.key,
    required this.api,
    required this.runId,
    this.isArabic = true,
    this.service,
    this.embedded = false,
    this.onChanged,
    this.reads = 0,
    this.printer,
  });
  final ApiService api;
  final int runId;

  /// Inside «الرواتب»: its reads of the runs -- a new one, and the run is
  /// read again (29 Nov 2026: it kept «مسودة» for a run approved elsewhere).
  final int reads;

  /// Where a PDF goes: the print dialog; tests pass their own.
  final Future<void> Function(String name, Future<Uint8List> Function() pdf)?
  printer;
  final bool isArabic;

  /// For tests: a service that answers without a server.
  final PayrollService? service;

  /// HR-UX ط6 (board 3): the month's run inside «الرواتب» -- its own head
  /// (the month by its name, its state, its actions) and no bar of its own.
  final bool embedded;

  /// Told after an action, for the tab holding it to read again.
  final VoidCallback? onChanged;

  @override
  State<PayrollRunScreen> createState() => _PayrollRunScreenState();
}

class _PayrollRunScreenState extends State<PayrollRunScreen> {
  late final PayrollService _service =
      widget.service ?? PayrollService(widget.api);
  PayrollRun? _run;
  Object? _error;
  bool _busy = false;

  /// The run as last read, for a line's sheet open over the table: it shows
  /// what was just saved on the line, not what it was opened with (29 Nov
  /// 2026: the sheet kept 7,500 while the table behind it said 7,250).
  final _live = ValueNotifier<PayrollRun?>(null);

  bool get _isAr => widget.isArabic;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PayrollRunScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reads != widget.reads) _load();
  }

  @override
  void dispose() {
    _live.dispose();
    super.dispose();
  }

  void _show(PayrollRun run) {
    setState(() => _run = run);
    _live.value = run;
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final run = await _service.getRun(widget.runId);
      if (mounted) _show(run);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// The action, its run shown as the server returns it -- or its refusal said.
  Future<void> _act(Future<PayrollRun> Function() action, String done) async {
    setState(() => _busy = true);
    try {
      final run = await action();
      if (!mounted) return;
      _show(run);
      widget.onChanged?.call();
      AppFeedback.success(context, done);
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String body, {String? confirm}) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_isAr ? 'رجوع' : 'Back'),
            ),
            FilledButton(
              key: const ValueKey('payroll-run-confirm'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(confirm ?? (_isAr ? 'تأكيد' : 'Confirm')),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _approve(PayrollRun run) async {
    final net = formatAmount(run.totals['net_salary'] ?? 0);
    if (!await _confirm(
      _isAr ? 'اعتماد المسير' : 'Approve the run',
      _isAr
          ? 'يُكتب قيد استحقاق واحد بصافي $net ر.س، ولا يُعدَّل المسير بعده.'
          : 'One accrual of $net is written; the run is not edited after.',
      // the button says what it does (29 Nov 2026, item 16)
      confirm: _isAr ? 'اعتمد واكتب القيد' : 'Approve and book',
    )) {
      return;
    }
    await _act(
      () => _service.approve(run.summary.id),
      _isAr ? 'اعتُمد المسير' : 'Approved',
    );
  }

  Future<void> _cancel(PayrollRun run) async {
    if (!await _confirm(
      _isAr ? 'إلغاء المسير' : 'Cancel the run',
      run.summary.status == 'draft'
          ? (_isAr
                ? 'تُحذف أسطر المسودة، ويمكن إنشاء مسير الشهر من جديد.'
                : 'The draft lines are removed.')
          : (_isAr
                ? 'يُعكس قيد استحقاقه، ويمكن إنشاء مسير الشهر من جديد.'
                : 'Its accrual is reversed.'),
    )) {
      return;
    }
    await _act(
      () => _service.cancel(run.summary.id),
      _isAr ? 'أُلغي المسير' : 'Cancelled',
    );
  }

  Future<void> _pay(PayrollRun run) async {
    final plan = await showDialog<_PayPlan>(
      context: context,
      builder: (_) =>
          _PayDialog(service: _service, lines: run.lines, isAr: _isAr),
    );
    if (plan == null) return;
    await _act(
      () => _service.pay(
        run.summary.id,
        bankAccountId: plan.bank,
        cashAccountId: plan.cash,
        amountsByLine: plan.amounts,
        goldByLine: plan.gold,
        paidDate: plan.day,
      ),
      _isAr ? 'صُرف المسير' : 'Paid',
    );
  }

  /// The dialog closes only once the server has taken the line; refused, it
  /// stays with what was typed, the refusal said in it (29 Nov 2026: it
  /// closed first, and a refusal lost every line typed).
  Future<void> _editLine(PayrollRun run, PayrollRunLine line) async {
    final saved = await showDialog<PayrollRun>(
      context: context,
      builder: (_) => _LineDialog(
        line: line,
        isAr: _isAr,
        save: (additions, deductions, kept) => _service.editLine(
          run.summary.id,
          line.id,
          additions: additions,
          deductions: deductions,
          keptBonuses: line.bonuses.isEmpty ? null : kept,
          notes: line.notes,
        ),
      ),
    );
    if (saved == null || !mounted) return;
    _show(saved);
    widget.onChanged?.call();
    AppFeedback.success(context, _isAr ? 'حُفظ السطر' : 'Saved');
  }

  Future<void> _removeLine(PayrollRun run, PayrollRunLine line) async {
    if (!await _confirm(
      _isAr ? 'إزالة من المسودة' : 'Remove from the draft',
      line.employeeName,
    )) {
      return;
    }
    await _act(
      () => _service.removeLine(run.summary.id, line.id),
      _isAr ? 'أُزيل السطر' : 'Removed',
    );
  }

  Future<void> _employeeData(int employeeId, String name) async {
    await showDialog<void>(
      context: context,
      builder: (_) => EmployeePayrollDialog(
        service: _service,
        employeeId: employeeId,
        name: name,
        isAr: _isAr,
      ),
    );
    await _load();
  }

  /// HR-UX ط1: one put right is added to the draft; the others stay reviewed.
  Future<void> _addLine(PayrollRun run, int employeeId) => _act(
    () => _service.addLine(run.summary.id, employeeId),
    _isAr ? 'أُضيف إلى المسودة' : 'Added to the draft',
  );

  /// What may be done with the run in its state -- the bottom bar's on its
  /// own page, its head's inside «الرواتب».
  List<Widget> _actions(PayrollRun run) {
    final isAr = _isAr;
    final status = run.summary.status;
    if (status == 'cancelled') return const [];
    if (status == 'paid') {
      return [
        if (run.lines.isNotEmpty)
          OutlinedButton.icon(
            key: const ValueKey('payroll-print-all'),
            onPressed: _busy ? null : () => _printAll(run),
            icon: const Icon(Icons.print_outlined),
            label: Text(isAr ? 'طباعة كل القسائم' : 'Print all payslips'),
          ),
      ];
    }
    return [
      if (status == 'draft')
        FilledButton.icon(
          key: const ValueKey('payroll-run-approve'),
          onPressed: _busy || run.lines.isEmpty ? null : () => _approve(run),
          icon: const Icon(Icons.verified_outlined),
          label: Text(isAr ? 'اعتماد المسير' : 'Approve'),
        ),
      if (status == 'approved')
        FilledButton.icon(
          key: const ValueKey('payroll-run-pay'),
          onPressed: _busy ? null : () => _pay(run),
          icon: const Icon(Icons.payments_outlined),
          label: Text(isAr ? 'صرف' : 'Pay'),
        ),
    ];
  }

  /// «طباعة كل القسائم» (the owner, 29 Nov 2026): each line's payslip, as
  /// the server says it, one PDF, a page each.
  Future<void> _printAll(PayrollRun run) async {
    setState(() => _busy = true);
    try {
      final slips = [
        for (final line in run.lines) await _service.payslip(line.id),
      ];
      final name =
          'payslips-${run.summary.year}-${'${run.summary.month}'.padLeft(2, '0')}';
      Future<Uint8List> pdf() => buildPayslipsPdf(slips);
      final printer = widget.printer;
      if (printer != null) {
        await printer(name, pdf);
      } else {
        await Printing.layoutPdf(name: name, onLayout: (_) => pdf());
      }
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Cancelling, kept in a menu -- not a button the size of approving or
  /// paying, beside it (29 Nov 2026, item 21); null when it may not be.
  Widget? _more(PayrollRun run) {
    final isAr = _isAr;
    final status = run.summary.status;
    if (status != 'draft' && status != 'approved') return null;
    return PopupMenuButton<String>(
      key: const ValueKey('payroll-run-more'),
      enabled: !_busy,
      tooltip: isAr ? 'المزيد' : 'More',
      icon: const Icon(Icons.more_vert),
      onSelected: (_) => _cancel(run),
      itemBuilder: (_) => [
        PopupMenuItem(
          key: const ValueKey('payroll-run-cancel'),
          value: 'cancel',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.block),
            title: Text(
              status == 'draft'
                  ? (isAr ? 'إلغاء المسودة' : 'Cancel the draft')
                  : (isAr ? 'إلغاء المسير' : 'Cancel run'),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAr = _isAr;
    final run = _run;
    Widget body;
    if (_error != null && run == null) {
      body = AppErrorView(
        title: isAr ? 'تعذّر تحميل المسير' : 'Could not load the run',
        error: _error!,
        onRetry: _load,
      );
    } else if (run == null) {
      body = const AppLoadingView(summaryBlocks: 4, rows: 5);
    } else {
      final status = run.summary.status;
      // [leave]: the sheet it sits in, closed before what opens over the page
      // (29 Nov 2026, item 11: the payslip opened over the sheet over the page)
      Widget card(PayrollRunLine line, {VoidCallback? leave}) => _LineCard(
        line: line,
        isAr: isAr,
        onEdit: status == 'draft' ? () => _editLine(run, line) : null,
        onRemove: status == 'draft'
            ? () {
                leave?.call();
                _removeLine(run, line);
              }
            : null,
        onEmployee: () => _employeeData(line.employeeId, line.employeeName),
        onPayslip: () {
          leave?.call();
          showDialog<void>(
            context: context,
            builder: (_) =>
                _PayslipDialog(service: _service, lineId: line.id, isAr: isAr),
          );
        },
      );
      body = ListView(
        padding: const EdgeInsets.all(AppSpace.lg),
        children: [
          if (widget.embedded) ...[
            _EmbeddedHead(
              run: run,
              isAr: isAr,
              actions: [..._actions(run), ?_more(run)],
            ),
            const SizedBox(height: AppSpace.md),
          ],
          _Stages(status: status, isAr: isAr),
          const SizedBox(height: AppSpace.md),
          _Totals(run: run, isAr: isAr),
          if (_EosNote.of(run, isAr) case final note?) ...[
            const SizedBox(height: AppSpace.md),
            note,
          ],
          if (run.leftOut.isNotEmpty) ...[
            const SizedBox(height: AppSpace.md),
            _LeftOut(
              run: run,
              isAr: isAr,
              onAddStructure: status == 'draft' ? _employeeData : null,
              onAddLine: status == 'draft' && !_busy
                  ? (employeeId) => _addLine(run, employeeId)
                  : null,
            ),
          ],
          const SizedBox(height: AppSpace.md),
          // HR-UX ر3: a table on a wide screen, a line's details in its sheet;
          // cards on a narrow one
          if (run.lines.isNotEmpty)
            LayoutBuilder(
              builder: (context, box) => box.maxWidth >= 900
                  ? _LinesTable(
                      lines: run.lines,
                      totals: run.totals,
                      isAr: isAr,
                      onEdit: status == 'draft'
                          ? (line) => _editLine(run, line)
                          : null,
                      onRemove: status == 'draft'
                          ? (line) => _removeLine(run, line)
                          : null,
                      onOpen: (opened) => showDialog<void>(
                        context: context,
                        builder: (sheet) => Dialog(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 560),
                            child: ValueListenableBuilder<PayrollRun?>(
                              valueListenable: _live,
                              builder: (_, live, _) {
                                final line =
                                    live?.lines
                                        .where((l) => l.id == opened.id)
                                        .firstOrNull ??
                                    opened;
                                return SingleChildScrollView(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      // its own way out (29 Nov 2026, item 10)
                                      Align(
                                        alignment:
                                            AlignmentDirectional.centerEnd,
                                        child: IconButton(
                                          key: const ValueKey(
                                            'payroll-sheet-close',
                                          ),
                                          onPressed: () =>
                                              Navigator.of(sheet).pop(),
                                          icon: const Icon(Icons.close),
                                          tooltip: isAr ? 'إغلاق' : 'Close',
                                        ),
                                      ),
                                      card(
                                        line,
                                        leave: () => Navigator.of(sheet).pop(),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    )
                  : Column(
                      children: [
                        for (final line in run.lines)
                          Padding(
                            padding: const EdgeInsets.only(bottom: AppSpace.sm),
                            child: card(line),
                          ),
                      ],
                    ),
            ),
          if (run.lines.isEmpty)
            AppEmptyView(
              title: isAr ? 'المسير بلا أسطر' : 'The run has no lines',
              hint: isAr
                  ? 'أضف هيكل راتب كل موظف من «خارج المسير»، ثم «أضف إلى المسودة»'
                  : 'Add each one\'s structure from «Left out», then add him to the draft',
            ),
        ],
      );
    }
    final status = run?.summary.status;
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          run == null
              ? (isAr ? 'المسير' : 'Run')
              : '${isAr ? 'مسير' : 'Run'} ${monthName(run.summary.month, isAr: isAr)} ${ltrIsolate('${run.summary.year}')}',
        ),
        actions: [
          if (status != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: AppSpace.sm),
              child: Center(child: _StatusChip(status, isAr)),
            ),
          if (run != null) ?_more(run),
        ],
      ),
      body: body,
      // the one step forward, a reading width on a wide screen (item 27)
      bottomNavigationBar: run == null || _actions(run).isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.md),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: SizedBox(
                      width: double.infinity,
                      child: _actions(run).first,
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// Board 3's head of the month's run, inside «الرواتب»: «مسير الشهر», the
/// month by its name, its state, and its actions beside them.
class _EmbeddedHead extends StatelessWidget {
  const _EmbeddedHead({
    required this.run,
    required this.isAr,
    required this.actions,
  });
  final PayrollRun run;
  final bool isAr;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      key: const ValueKey('payroll-run-head'),
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppSpace.md,
      runSpacing: AppSpace.sm,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              isAr ? 'مسير الشهر' : 'The month\'s run',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${monthName(run.summary.month, isAr: isAr)} ${ltrIsolate('${run.summary.year}')}',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                _StatusChip(run.summary.status, isAr),
              ],
            ),
          ],
        ),
        Wrap(spacing: AppSpace.sm, runSpacing: AppSpace.sm, children: actions),
      ],
    );
  }
}

/// Why no end-of-service provision is booked, said once for the run: the
/// policy not set, or who has no hire date (29 Nov 2026, item 17: the same
/// warning stood under every line of every run).
class _EosNote extends StatelessWidget {
  const _EosNote._(this.words);
  final String words;

  static Widget? of(PayrollRun run, bool isAr) {
    if (run.lines.any((l) => l.eosPolicyNotSet)) {
      return _EosNote._(
        isAr
            ? 'سياسة نهاية الخدمة غير مضبوطة: لا يُحسب مخصصها في هذا المسير'
            : 'End-of-service policy not set: no provision in this run',
      );
    }
    final names = [
      for (final l in run.lines)
        if (l.eosWithoutHireDate) l.employeeName,
    ];
    if (names.isEmpty) return null;
    return _EosNote._(
      isAr
          ? 'لا تاريخ تعيين لـ ${names.join('، ')}: لا يُحسب مخصص نهاية الخدمة لهم حتى يُكتب في ملفاتهم'
          : 'No hire date for ${names.join(', ')}: no end-of-service provision for them',
    );
  }

  @override
  Widget build(BuildContext context) {
    final tone = AppSemanticColors.of(context).warning;
    return Card(
      key: const ValueKey('payroll-run-eos-note'),
      color: tone.container,
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Text(
          words,
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: tone.onContainer),
        ),
      ),
    );
  }
}

class _Totals extends StatelessWidget {
  const _Totals({required this.run, required this.isAr});
  final PayrollRun run;
  final bool isAr;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget tile(String label, String key, {bool strong = false}) => Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: strong ? scheme.inverseSurface : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.control),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: strong ? scheme.onInverseSurface : null,
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            formatAmount(run.totals[key] ?? 0),
            textDirection: TextDirection.ltr,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w800,
              color: strong ? scheme.onInverseSurface : null,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
    final tiles = [
      tile(isAr ? 'الأساسي' : 'Basic', 'basic_salary'),
      tile(isAr ? 'البدلات والمكافآت' : 'Allowances & bonuses', 'allowances'),
      tile(isAr ? 'الخصومات' : 'Deductions', 'deductions'),
      // paid, it says what was paid (29 Nov 2026, item 13)
      run.summary.status == 'paid'
          ? tile(
              isAr ? 'الصافي المصروف' : 'Net paid',
              'net_salary',
              strong: true,
            )
          : tile(
              isAr ? 'الصافي للصرف' : 'Net to pay',
              'net_salary',
              strong: true,
            ),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final columns = box.maxWidth >= 700 ? 4 : 2;
        final width = (box.maxWidth - AppSpace.sm * (columns - 1)) / columns;
        return Wrap(
          key: const ValueKey('payroll-run-totals'),
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [for (final t in tiles) SizedBox(width: width, child: t)],
        );
      },
    );
  }
}

/// The run's four stages: drafted, reviewed, approved (one accrual), paid.
class _Stages extends StatelessWidget {
  const _Stages({required this.status, required this.isAr});
  final String status;
  final bool isAr;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final reached = switch (status) {
      'draft' => 1,
      'approved' => 3,
      'paid' => 4,
      _ => -1,
    };
    final stages = [
      (
        isAr ? 'أُنشئت المسودة' : 'Drafted',
        isAr ? 'من هياكل الرواتب' : 'from the structures',
      ),
      (
        isAr ? 'المراجعة' : 'Review',
        isAr ? 'إضافات وخصومات' : 'additions, deductions',
      ),
      (
        isAr ? 'الاعتماد' : 'Approval',
        isAr ? 'قيد استحقاق واحد' : 'one accrual',
      ),
      (isAr ? 'الصرف' : 'Payment', isAr ? 'تحويل ونقد معًا' : 'bank and cash'),
    ];
    if (reached < 0) {
      return Card(
        color: tones.blocked.container,
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Text(
            isAr ? 'المسير ملغى' : 'The run is cancelled',
            style: theme.textTheme.titleSmall?.copyWith(
              color: tones.blocked.onContainer,
            ),
          ),
        ),
      );
    }
    Widget stage(int index) {
      final done = index < reached;
      final current = index == reached;
      final tone = done ? tones.ready : (current ? tones.gold : null);
      return Container(
        key: ValueKey('payroll-stage-$index'),
        padding: const EdgeInsets.all(AppSpace.sm),
        decoration: BoxDecoration(
          color: tone?.container ?? theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppRadius.control),
          border: current ? Border.all(color: tones.gold.fg, width: 2) : null,
        ),
        child: Row(
          children: [
            CircleAvatar(
              radius: 14,
              backgroundColor: tone?.fg ?? theme.colorScheme.outlineVariant,
              foregroundColor: theme.colorScheme.surface,
              child: done
                  ? const Icon(Icons.check, size: 16)
                  : Text(ltrIsolate('${index + 1}')),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    stages[index].$1,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: tone?.onContainer,
                    ),
                  ),
                  Text(
                    stages[index].$2,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: tone?.onContainer,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    // on a phone the four in one row, their names only: two rows of cards
    // took half the screen before the first employee (29 Nov 2026, item 20)
    Widget compact(int index) {
      final done = index < reached;
      final current = index == reached;
      final tone = done ? tones.ready : (current ? tones.gold : null);
      return Column(
        key: ValueKey('payroll-stage-$index'),
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 12,
            backgroundColor: tone?.fg ?? theme.colorScheme.outlineVariant,
            foregroundColor: theme.colorScheme.surface,
            child: done
                ? const Icon(Icons.check, size: 14)
                : Text(ltrIsolate('${index + 1}')),
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            // its short name: «أُنشئت المسودة» was cut on a phone
            index == 0 ? (isAr ? 'المسودة' : 'Draft') : stages[index].$1,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: current ? FontWeight.w800 : null,
            ),
          ),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < 700) {
          return Row(
            children: [
              for (var i = 0; i < stages.length; i++)
                Expanded(child: compact(i)),
            ],
          );
        }
        final width = (box.maxWidth - AppSpace.sm * 3) / 4;
        return Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            for (var i = 0; i < stages.length; i++)
              SizedBox(width: width, child: stage(i)),
          ],
        );
      },
    );
  }
}

/// The lines as a table: a wide screen's (HR-UX ر3). A row opens its line;
/// a draft's row has its own buttons, the table its total, and the voucher
/// column comes with the vouchers (29 Nov 2026: the review had no door, and
/// a draft showed an empty «السند» column).
class _LinesTable extends StatelessWidget {
  const _LinesTable({
    required this.lines,
    required this.totals,
    required this.isAr,
    required this.onOpen,
    this.onEdit,
    this.onRemove,
  });
  final List<PayrollRunLine> lines;

  /// The run's totals, the server's: basic_salary, allowances, deductions,
  /// net_salary.
  final Map<String, double> totals;
  final bool isAr;
  final void Function(PayrollRunLine line) onOpen;

  /// A draft's: its additions and deductions, and its removal.
  final void Function(PayrollRunLine line)? onEdit;
  final void Function(PayrollRunLine line)? onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final tabular = theme.textTheme.bodyMedium?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // A figure keeps to its column's right edge, its title above it: the
    // decimals line up (2 Nov 2026: a number read left-to-right filled its
    // cell from the left, under the next column's title).
    Widget figure(Widget child) =>
        Align(alignment: Alignment.centerRight, child: child);
    Widget money(double v, String? key, {bool strong = false}) => figure(
      Text(
        formatAmount(v),
        key: key == null ? null : ValueKey(key),
        textDirection: TextDirection.ltr,
        style: strong
            ? tabular?.copyWith(fontWeight: FontWeight.w800)
            : tabular,
      ),
    );
    const figures = {'basic', 'allowances', 'deductions', 'net'};
    String? note(PayrollRunLine l) {
      if (l.bonusesHeld != null) {
        return isAr ? 'مكافآت محجوزة: الدفاتر تقول أقل' : 'bonuses held';
      }
      if (l.bonusBooksCap != null) {
        return isAr ? 'مكافأته بما تقوله الدفاتر' : 'bonus at the books';
      }
      if (!l.wholeMonth) {
        return isAr
            ? '${ltrIsolate('${l.days}')} يومًا من الشهر'
            : '${l.days} days';
      }
      return null;
    }

    final vouchers = lines.any((l) => l.voucherNumber != null);
    final actions = onEdit != null || onRemove != null;
    final heads = [
      ('employee', isAr ? 'الموظف' : 'Employee'),
      ('basic', isAr ? 'الأساسي' : 'Basic'),
      ('allowances', isAr ? 'البدلات والمكافآت' : 'Allowances'),
      ('deductions', isAr ? 'الخصومات' : 'Deductions'),
      ('net', isAr ? 'الصافي' : 'Net'),
      if (vouchers) ('voucher', isAr ? 'السند' : 'Voucher'),
      if (actions) ('actions', ''),
    ];
    Widget cell(Widget child) =>
        Padding(padding: const EdgeInsets.all(AppSpace.md), child: child);
    final border = BoxDecoration(
      border: Border(top: BorderSide(color: theme.colorScheme.outlineVariant)),
    );

    return Card(
      key: const ValueKey('payroll-lines-table'),
      clipBehavior: Clip.antiAlias,
      child: Table(
        columnWidths: {
          0: const FlexColumnWidth(2.4),
          if (actions) heads.length - 1: const IntrinsicColumnWidth(),
        },
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: [
          TableRow(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLow,
            ),
            children: [
              for (final (key, h) in heads)
                cell(
                  Align(
                    alignment: figures.contains(key)
                        ? Alignment.centerRight
                        : AlignmentDirectional.centerStart,
                    child: Text(
                      h,
                      key: ValueKey('payroll-head-$key'),
                      style: theme.textTheme.labelMedium,
                    ),
                  ),
                ),
            ],
          ),
          for (final l in lines)
            TableRow(
              key: ValueKey('payroll-row-${l.employeeId}'),
              decoration: border,
              children: [
                for (final c in [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.employeeName, style: theme.textTheme.titleSmall),
                      if (note(l) case final String n)
                        Text(
                          n,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: l.bonusesHeld != null
                                ? tones.warning.fg
                                : null,
                          ),
                        ),
                      if (l.advance case final advance?)
                        Text(
                          advanceWords(advance, isAr),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: tones.warning.fg,
                          ),
                        ),
                    ],
                  ),
                  money(l.basic, 'payroll-cell-${l.employeeId}-basic'),
                  money(
                    l.allowances,
                    'payroll-cell-${l.employeeId}-allowances',
                  ),
                  l.deductions > 0
                      ? money(
                          l.deductions,
                          'payroll-cell-${l.employeeId}-deductions',
                        )
                      : figure(const Text('—')),
                  money(
                    l.net,
                    'payroll-cell-${l.employeeId}-net',
                    strong: true,
                  ),
                  if (vouchers)
                    Text(
                      l.voucherNumber == null
                          ? '—'
                          : ltrIsolate(l.voucherNumber!),
                      style: theme.textTheme.bodySmall,
                    ),
                ])
                  TableRowInkWell(onTap: () => onOpen(l), child: cell(c)),
                if (actions)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (onEdit case final edit?)
                        IconButton(
                          key: ValueKey('payroll-row-edit-${l.employeeId}'),
                          onPressed: () => edit(l),
                          icon: const Icon(Icons.edit_outlined),
                          tooltip: isAr ? 'إضافة وخصم' : 'Adjust',
                        ),
                      if (onRemove case final remove?)
                        IconButton(
                          key: ValueKey('payroll-row-remove-${l.employeeId}'),
                          onPressed: () => remove(l),
                          icon: const Icon(Icons.remove_circle_outline),
                          tooltip: isAr ? 'إزالة من المسودة' : 'Remove',
                        ),
                    ],
                  ),
              ],
            ),
          TableRow(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLow,
              border: Border(top: BorderSide(color: theme.colorScheme.outline)),
            ),
            children: [
              cell(
                Text(
                  isAr ? 'المجموع' : 'Total',
                  style: theme.textTheme.titleSmall,
                ),
              ),
              cell(money(totals['basic_salary'] ?? 0, null, strong: true)),
              cell(money(totals['allowances'] ?? 0, null, strong: true)),
              cell(money(totals['deductions'] ?? 0, null, strong: true)),
              cell(
                money(
                  totals['net_salary'] ?? 0,
                  'payroll-total-net',
                  strong: true,
                ),
              ),
              if (vouchers) const SizedBox.shrink(),
              if (actions) const SizedBox.shrink(),
            ],
          ),
        ],
      ),
    );
  }
}

class _LeftOut extends StatelessWidget {
  const _LeftOut({
    required this.run,
    required this.isAr,
    required this.onAddStructure,
    required this.onAddLine,
  });
  final PayrollRun run;
  final bool isAr;
  final Future<void> Function(int employeeId, String name)? onAddStructure;

  /// A draft's: the server drafts him in, or says why not.
  final void Function(int employeeId)? onAddLine;

  @override
  Widget build(BuildContext context) {
    final tone = AppSemanticColors.of(context).warning;
    final theme = Theme.of(context);
    return Card(
      color: tone.container,
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isAr ? 'خارج المسير' : 'Left out',
              style: theme.textTheme.titleSmall?.copyWith(
                color: tone.onContainer,
              ),
            ),
            // the name and why, its buttons wrapping under it on a phone (29
            // Nov 2026: in one row it overflowed a phone by 86 pixels)
            for (final row in run.leftOut)
              Wrap(
                key: ValueKey('payroll-left-out-${row.employeeId}'),
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '${row.name} — ${leftOutWord(row.reason, isAr)}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: tone.onContainer,
                    ),
                  ),
                  if (row.reason == 'no_structure' && onAddStructure != null)
                    TextButton(
                      key: ValueKey(
                        'payroll-left-out-structure-${row.employeeId}',
                      ),
                      onPressed: () =>
                          onAddStructure!(row.employeeId, row.name),
                      child: Text(isAr ? 'هيكل الراتب' : 'Structure'),
                    ),
                  if ((row.reason == 'no_structure' ||
                          row.reason == 'removed') &&
                      onAddLine != null)
                    TextButton(
                      key: ValueKey('payroll-left-out-add-${row.employeeId}'),
                      onPressed: () => onAddLine!(row.employeeId),
                      child: Text(
                        isAr ? 'أضف إلى المسودة' : 'Add to the draft',
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _LineCard extends StatelessWidget {
  const _LineCard({
    required this.line,
    required this.isAr,
    required this.onEdit,
    required this.onRemove,
    required this.onEmployee,
    required this.onPayslip,
  });
  final PayrollRunLine line;
  final bool isAr;
  final VoidCallback? onEdit;
  final VoidCallback? onRemove;
  final VoidCallback onEmployee;
  final VoidCallback onPayslip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tabular = theme.textTheme.bodyMedium?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    String money(double v) => formatAmount(v);
    return Card(
      key: ValueKey('payroll-line-${line.employeeId}'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    line.employeeName,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                Text(
                  money(line.net),
                  textDirection: TextDirection.ltr,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            Wrap(
              spacing: AppSpace.lg,
              children: [
                Text(
                  '${isAr ? 'أساسي' : 'Basic'} ${ltrIsolate(money(line.basic))}',
                  style: tabular,
                ),
                Text(
                  '${isAr ? 'بدلات ومكافآت' : 'Allowances & bonuses'} ${ltrIsolate(money(line.allowances))}',
                  style: tabular,
                ),
                if (line.deductions > 0)
                  Text(
                    '${isAr ? 'خصومات' : 'Deductions'} ${ltrIsolate(money(line.deductions))}',
                    style: tabular,
                  ),
                if (!line.wholeMonth)
                  Text(
                    isAr
                        ? '${ltrIsolate('${line.days}')} يومًا من الشهر'
                        : '${line.days} days',
                    style: tabular,
                  ),
                if (line.voucherNumber != null)
                  Text(ltrIsolate(line.voucherNumber!), style: tabular),
              ],
            ),
            for (final a in line.additions)
              Text(
                '+ ${a.label} ${ltrIsolate(money(a.amount))}',
                style: theme.textTheme.bodySmall,
              ),
            for (final d in line.deductionLines)
              Text(
                '− ${deductionWords(d, isAr)} ${ltrIsolate(money(d.amount))}',
                style: theme.textTheme.bodySmall,
              ),
            for (final b in line.bonuses)
              Text(
                '+ ${bonusWords(b, isAr)} ${ltrIsolate(money(((b['amount'] as num?) ?? 0).toDouble()))}',
                style: theme.textTheme.bodySmall,
              ),
            if (line.advance case final advance?)
              Text(
                advanceWords(advance, isAr),
                key: ValueKey('payroll-line-advance-${line.employeeId}'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppSemanticColors.of(context).warning.fg,
                ),
              ),
            if (line.bonusBooksCap case final cap?)
              Text(
                isAr
                    ? 'المكافأة المعتمدة ${ltrIsolate(money(cap['approved_unpaid'] ?? 0))} تُصرف بما تقوله الدفاتر ${ltrIsolate(money(cap['owed_in_books'] ?? 0))}: صُرف باقيها من قبل'
                    : 'Bonus ${money(cap['approved_unpaid'] ?? 0)} paid at what the books owe, ${money(cap['owed_in_books'] ?? 0)}',
                style: theme.textTheme.bodySmall,
              ),
            if (line.bonusesHeld case final held?)
              Text(
                isAr
                    ? 'مكافآت معتمدة ${ltrIsolate(money(held['approved_unpaid'] ?? 0))} لم تدخل: الدفاتر تقول المستحق ${ltrIsolate(money(held['owed_in_books'] ?? 0))}'
                    : 'Approved bonuses ${money(held['approved_unpaid'] ?? 0)} held: the books owe ${money(held['owed_in_books'] ?? 0)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppSemanticColors.of(context).warning.fg,
                ),
              ),
            // no hire date, or the policy not set: said once for the run
            // (_EosNote), not under each line (29 Nov 2026, item 17)
            if (line.eosProvision != 0)
              Text(
                '${isAr ? 'مخصص نهاية الخدمة للشهر' : 'End-of-service provision'} '
                '${ltrIsolate(money(line.eosProvision))}',
                style: theme.textTheme.bodySmall,
              ),
            if (line.employerContributions > 0)
              Text(
                '${isAr ? 'حصة المنشأة من الاشتراكات' : 'Employer contributions'} '
                '${ltrIsolate(money(line.employerContributions))}',
                style: theme.textTheme.bodySmall,
              ),
            Wrap(
              alignment: WrapAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: onEmployee,
                  icon: const Icon(Icons.badge_outlined),
                  label: Text(isAr ? 'بيانات الراتب' : 'Payroll data'),
                ),
                TextButton.icon(
                  onPressed: onPayslip,
                  icon: const Icon(Icons.receipt_long_outlined),
                  label: Text(isAr ? 'القسيمة' : 'Payslip'),
                ),
                if (onEdit != null)
                  TextButton.icon(
                    key: ValueKey('payroll-line-edit-${line.employeeId}'),
                    onPressed: onEdit,
                    icon: const Icon(Icons.edit_outlined),
                    label: Text(isAr ? 'إضافة وخصم' : 'Adjust'),
                  ),
                if (onRemove != null)
                  TextButton.icon(
                    onPressed: onRemove,
                    icon: const Icon(Icons.remove_circle_outline),
                    label: Text(isAr ? 'إزالة' : 'Remove'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A dialog's margin: a phone's dialogs take its width, less a little (29
/// Nov 2026, items 19, 22: the pay dialog and the deduction's were a third
/// narrower than the screen).
EdgeInsets _dialogInset(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 600
    ? const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.lg)
    : const EdgeInsets.symmetric(horizontal: 40, vertical: 24);

// ── the line's additions and deductions ─────────────────────────────────────

class _Row {
  _Row(
    String label,
    double? amount, {
    this.kind,
    this.consent = false,
    double? days,
    this.inDays = false,
  }) : label = TextEditingController(text: label),
       amount = TextEditingController(
         text: days != null
             ? _plain(days)
             : amount == null
             ? ''
             : formatAmount(amount).replaceAll(',', ''),
       );
  final TextEditingController label;

  /// Its riyals -- or, an absence in days, its days.
  final TextEditingController amount;

  /// An absence keyed in days (the owner, 29 Nov 2026: «بالأيام»); one keyed
  /// in riyals before stays in riyals.
  bool inDays;

  static String _plain(double v) =>
      v == v.roundToDouble() ? '${v.round()}' : '$v';

  /// A deduction's: 'absence', 'penalty' or 'advance_keyed'; an addition
  /// has none.
  String? kind;

  /// An advance's: above the cap with his consent (art. 92).
  bool consent;
}

class _LineDialog extends StatefulWidget {
  const _LineDialog({
    required this.line,
    required this.isAr,
    required this.save,
  });
  final PayrollRunLine line;
  final bool isAr;

  /// The line to the server: its run as the server returns it, or its
  /// refusal thrown.
  final Future<PayrollRun> Function(
    List<PayrollLabelledAmount> additions,
    List<PayrollLabelledAmount> deductions,
    List<int> keptBonuses,
  )
  save;

  @override
  State<_LineDialog> createState() => _LineDialogState();
}

class _LineDialogState extends State<_LineDialog> {
  bool _saving = false;

  /// The server's refusal of the last save, in its words.
  String? _refused;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _refused = null;
    });
    try {
      final run = await widget.save(
        _read(_additions),
        _read(_deductions),
        _kept.toList(),
      );
      if (mounted) Navigator.pop(context, run);
    } catch (e) {
      if (mounted) setState(() => _refused = AppFeedback.messageOf(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// The bonuses kept on the line; one unticked is let go (PAYROLL-4).
  late final Set<int> _kept = {
    for (final b in widget.line.bonuses) b['bonus_id'] as int,
  };

  late final List<_Row> _additions = [
    for (final a in widget.line.additions) _Row(a.label, a.amount),
  ];

  /// The keyed ones -- absence and penalties; the reckoned are the server's.
  late final List<_Row> _deductions = [
    for (final d in widget.line.deductionLines.where((d) => d.isKeyed))
      _Row(
        d.label,
        d.amount,
        kind: d.kind ?? 'absence',
        consent: d.consent,
        days: d.days,
        inDays: d.days != null,
      ),
  ];

  /// A new absence is keyed in days where the line says a day's worth.
  bool get _daysKnown => widget.line.dayValue != null;

  List<PayrollLabelledAmount> _read(List<_Row> rows) => [
    for (final r in rows)
      if (r.label.text.trim().isNotEmpty || r.amount.text.trim().isNotEmpty)
        PayrollLabelledAmount(
          r.label.text.trim(),
          r.inDays ? 0 : double.tryParse(normalizeNumber(r.amount.text)) ?? 0,
          kind: r.kind,
          consent: r.kind == 'advance_keyed' && r.consent,
          days: r.inDays
              ? double.tryParse(normalizeNumber(r.amount.text)) ?? 0
              : null,
        ),
  ];

  /// What of his advance may be keyed: the server's figures, said.
  String _room() {
    final isAr = widget.isAr;
    final a = widget.line.advance;
    if (a == null) {
      return isAr
          ? 'لا سلفة عليه في الدفاتر'
          : 'He owes no advance in the books';
    }
    final free = ltrIsolate(formatAmount(a.unplanned));
    final cap = a.cap;
    if (!isAr) {
      return cap == null
          ? 'Up to $free not planned; the pay cap is not set'
          : 'Up to $free not planned; ${formatAmount(cap)} a month with his installments';
    }
    return cap == null
        ? 'يُخصم من غير المجدول من سلفه حتى $free، وحدّ الخصم من أجره غير مضبوط في السياسة'
        : 'يُخصم من غير المجدول من سلفه حتى $free، وحدّ الخصم من أجره مع أقساطه ${ltrIsolate(formatAmount(cap))}';
  }

  /// One addition or deduction: its kind, its reason, its amount (or days),
  /// its removal -- in one row on a wide dialog; on a narrow one the kind
  /// and the removal above, the reason and the amount below (29 Nov 2026,
  /// item 19: on a phone the amount showed «ال...», the row overflowed).
  Widget _rowFields(
    List<_Row> rows,
    int i,
    String keyPrefix, {
    required bool kinds,
    required bool narrow,
  }) {
    final isAr = widget.isAr;
    final kind = DropdownButton<String>(
      key: ValueKey('$keyPrefix-kind-$i'),
      value: rows[i].kind,
      items: [
        for (final k in const ['absence', 'penalty', 'advance_keyed'])
          DropdownMenuItem(value: k, child: Text(_deductionWord(k, isAr))),
      ],
      onChanged: (v) => setState(() {
        rows[i].kind = v;
        rows[i].inDays = v == 'absence' && _daysKnown;
      }),
    );
    final reason = TextField(
      key: ValueKey('$keyPrefix-label-$i'),
      controller: rows[i].label,
      decoration: InputDecoration(labelText: isAr ? 'السبب' : 'Reason'),
    );
    final amount = TextField(
      key: ValueKey('$keyPrefix-amount-$i'),
      controller: rows[i].amount,
      textDirection: TextDirection.ltr,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [
        ArabicNumberTextInputFormatter(),
        FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
      ],
      decoration: InputDecoration(
        labelText: rows[i].inDays
            ? (isAr ? 'الأيام' : 'Days')
            : (isAr ? 'المبلغ' : 'Amount'),
      ),
    );
    final remove = IconButton(
      onPressed: () => setState(() => rows.removeAt(i)),
      icon: const Icon(Icons.close),
      tooltip: isAr ? 'حذف السطر' : 'Remove the line',
    );
    if (narrow) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [if (kinds) kind, const Spacer(), remove]),
          Row(
            children: [
              Expanded(flex: 3, child: reason),
              const SizedBox(width: AppSpace.sm),
              Expanded(flex: 2, child: amount),
            ],
          ),
        ],
      );
    }
    return Row(
      children: [
        if (kinds) kind,
        if (kinds) const SizedBox(width: AppSpace.sm),
        Expanded(flex: 3, child: reason),
        const SizedBox(width: AppSpace.sm),
        Expanded(flex: 2, child: amount),
        remove,
      ],
    );
  }

  Widget _side(
    String title,
    List<_Row> rows,
    String keyPrefix, {
    bool kinds = false,
  }) {
    final isAr = widget.isAr;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        for (var i = 0; i < rows.length; i++) ...[
          LayoutBuilder(
            builder: (context, box) => _rowFields(
              rows,
              i,
              keyPrefix,
              kinds: kinds,
              narrow: box.maxWidth < 420,
            ),
          ),
          // a day's worth, the server's; the riyals reckoned on saving
          if (rows[i].inDays)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xs),
              child: Text(
                isAr
                    ? 'أجر يومه ${ltrIsolate(formatAmount(widget.line.dayValue ?? 0))} (راتبه الشهري على قاسم السياسة)، ويُحسب المبلغ عند الحفظ'
                    : 'A day is ${formatAmount(widget.line.dayValue ?? 0)}; the riyals are reckoned on saving',
                key: ValueKey('$keyPrefix-day-$i'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          // an advance not planned: from his advance account; above the cap
          // with his consent (art. 92) -- the server holds both, and says
          // what may be taken before it is typed (29 Nov 2026)
          if (rows[i].kind == 'advance_keyed')
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xs),
              child: Text(
                _room(),
                key: ValueKey('$keyPrefix-room-$i'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (rows[i].kind == 'advance_keyed')
            CheckboxListTile(
              key: ValueKey('$keyPrefix-consent-$i'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: rows[i].consent,
              onChanged: (v) => setState(() => rows[i].consent = v ?? false),
              title: Text(
                isAr
                    ? 'يُخصم من حساب سلفه. فوق حد السياسة: بموافقة الموظف (المادة 92)'
                    : 'From his advance account; above the cap with his consent',
              ),
            ),
        ],
        TextButton.icon(
          key: ValueKey('$keyPrefix-add'),
          onPressed: () => setState(
            () => rows.add(
              _Row(
                '',
                null,
                kind: kinds ? 'absence' : null,
                inDays: kinds && _daysKnown,
              ),
            ),
          ),
          icon: const Icon(Icons.add),
          label: Text(isAr ? 'سطر' : 'Line'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAr = widget.isAr;
    return AlertDialog(
      insetPadding: _dialogInset(context),
      title: Text(widget.line.employeeName),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _side(isAr ? 'الإضافات' : 'Additions', _additions, 'addition'),
              for (final b in widget.line.bonuses)
                CheckboxListTile(
                  key: ValueKey('payroll-line-bonus-${b['bonus_id']}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: _kept.contains(b['bonus_id']),
                  onChanged: (v) => setState(
                    () => v == true
                        ? _kept.add(b['bonus_id'] as int)
                        : _kept.remove(b['bonus_id'] as int),
                  ),
                  title: Text(bonusWords(b, isAr)),
                  secondary: Text(
                    formatAmount((b['amount'] as num?) ?? 0),
                    textDirection: TextDirection.ltr,
                  ),
                ),
              const SizedBox(height: AppSpace.md),
              _side(
                isAr ? 'الخصومات' : 'Deductions',
                _deductions,
                'deduction',
                kinds: true,
              ),
              for (final d in widget.line.deductionLines.where(
                (d) => !d.isKeyed,
              ))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${d.label} (${_deductionWord(d.kind, isAr)})'),
                  subtitle: Text(
                    isAr ? 'يحسبه النظام' : 'Reckoned by the system',
                  ),
                  trailing: Text(
                    formatAmount(d.amount),
                    textDirection: TextDirection.ltr,
                  ),
                ),
              if (_refused case final words?)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpace.md),
                  child: Text(
                    words,
                    key: const ValueKey('payroll-line-refused'),
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: AppSemanticColors.of(context).blocked.fg,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(isAr ? 'إلغاء' : 'Cancel'),
        ),
        FilledButton(
          key: const ValueKey('payroll-line-save'),
          onPressed: _saving ? null : _save,
          child: Text(isAr ? 'حفظ' : 'Save'),
        ),
      ],
    );
  }
}

// ── paid in a batch ─────────────────────────────────────────────────────────

/// What the pay dialog returns: each line's bank and cash amounts, the two
/// accounts, and the day.
typedef _PayPlan = ({
  Map<int, ({double bank, double cash})> amounts,
  Map<int, ({int karat, double grams})> gold,
  int? bank,
  int? cash,
  String day,
});

/// One unpaid line in the pay dialog (PAY-SPLIT): by bank, by cash, split, or
/// kept with the shop -- what is not paid stays owed to him.
class _PayRow {
  _PayRow(this.line) {
    final offered = line.offered;
    final bank = offered['bank'] ?? 0;
    final cash = offered['cash'] ?? 0;
    mode = offered.isEmpty
        ? null
        : bank > 0 && cash > 0
        ? 'split'
        : bank > 0
        ? 'bank'
        : cash > 0
        ? 'cash'
        : (line.paymentMethod ?? 'cash');
    this.bank.text = _plainAmount(bank);
    this.cash.text = _plainAmount(cash);
    goldKarat = line.goldAdvance.isEmpty ? null : line.goldAdvance.keys.first;
  }

  final PayrollRunLine line;

  /// PAY-GOLD: grams of his gold advance taken in riyals, of [goldKarat].
  final gold = TextEditingController();
  String? goldKarat;

  double get goldGrams => goldKarat == null ? 0 : _read(gold);
  double get goldOwed => line.goldAdvance[goldKarat] ?? 0;

  /// Grams typed beyond what he owes -- none typed is never beyond it, even
  /// where his gold account is in credit (29 Nov 2026: صالح's −104.900 g with
  /// an empty field read as «beyond», and the whole batch pay stopped).
  bool get goldOver => goldGrams > 0 && goldGrams > goldOwed + 0.0005;

  /// The grams at the server's price per gram, as the server rounds it.
  double get goldAmount =>
      ((goldGrams * (line.goldRates[goldKarat] ?? 0)) * 100).round() / 100;

  /// What is paid now or kept: his net less the gold taken.
  double get payable => ((line.net - goldAmount) * 100).round() / 100;

  /// 'bank', 'cash', 'split', 'keep' -- null: no way said, one must be chosen.
  String? mode;
  final bank = TextEditingController();
  final cash = TextEditingController();

  static String _plainAmount(double v) => formatAmount(v).replaceAll(',', '');

  double _read(TextEditingController c) =>
      double.tryParse(normalizeNumber(c.text)) ?? 0;

  ({double bank, double cash})? get amounts => switch (mode) {
    'bank' => (bank: payable, cash: 0.0),
    'cash' => (bank: 0.0, cash: payable),
    'split' => (bank: _read(bank), cash: _read(cash)),
    'keep' => (bank: 0.0, cash: 0.0),
    _ => null,
  };

  /// What stays owed to him -- his net less the gold taken and what is paid now.
  double get kept {
    final a = amounts;
    return a == null ? 0 : ((payable - a.bank - a.cash) * 100).round() / 100;
  }

  void dispose() {
    bank.dispose();
    cash.dispose();
    gold.dispose();
  }
}

class _PayDialog extends StatefulWidget {
  const _PayDialog({
    required this.service,
    required this.lines,
    required this.isAr,
  });
  final PayrollService service;
  final List<PayrollRunLine> lines;
  final bool isAr;

  @override
  State<_PayDialog> createState() => _PayDialogState();
}

class _PayDialogState extends State<_PayDialog> {
  List<Map<String, dynamic>>? _accounts;
  Object? _error;
  int? _bank;
  int? _cash;
  late final List<_PayRow> _rows = [
    for (final l in widget.lines.where(
      (l) => l.voucherNumber == null && l.keptOwed < l.net,
    ))
      _PayRow(l),
  ];

  @override
  void initState() {
    super.initState();
    _loadAccounts();
  }

  void _loadAccounts() {
    setState(() => _error = null);
    widget.service
        .paymentAccounts()
        .then((a) {
          if (!mounted) return;
          setState(() {
            _accounts = a;
            // each way's default safe, chosen (29 Nov 2026: none was)
            int? byDefault(List<Map<String, dynamic>> safes) => safes
                .where((s) => s['is_default'] == true)
                .map((s) => s['id'] as int)
                .firstOrNull;
            _bank ??= byDefault(_safes(bank: true));
            _cash ??= byDefault(_safes(bank: false));
          });
        })
        .catchError((Object e) {
          if (mounted) setState(() => _error = e);
        });
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.dispose();
    }
    super.dispose();
  }

  /// A way's own safes: the bank's banks (and cheques), the cash's cash
  /// boxes -- one the server does not type is offered to both (29 Nov 2026:
  /// each list offered every safe).
  List<Map<String, dynamic>> _safes({required bool bank}) => [
    for (final a in _accounts ?? const <Map<String, dynamic>>[])
      if (switch (a['type']) {
        null => true,
        'cash' => !bank,
        _ => bank,
      })
        a,
  ];

  /// Why «اصرف» waits -- the first line or account not said; null, nothing.
  String? get _waiting {
    final isAr = widget.isAr;
    var bankNeeded = false;
    var cashNeeded = false;
    for (final r in _rows) {
      final name = r.line.employeeName;
      final a = r.amounts;
      if (a == null) {
        return isAr ? 'اختر طريقة صرف $name' : 'Choose how $name is paid';
      }
      if (r.goldOver) {
        return isAr
            ? 'خصم ذهب $name يزيد على سلفة الذهب عليه'
            : '$name: more gold than he owes';
      }
      if (r.kept < 0 || r.payable < 0) {
        return isAr
            ? 'ما يُصرف لـ $name يزيد على صافيه'
            : '$name: more than his net';
      }
      bankNeeded |= a.bank > 0;
      cashNeeded |= a.cash > 0;
    }
    if (bankNeeded && _bank == null) {
      return isAr ? 'اختر حساب التحويل البنكي' : 'Choose the bank account';
    }
    if (cashNeeded && _cash == null) {
      return isAr ? 'اختر حساب النقد' : 'Choose the cash account';
    }
    return null;
  }

  /// What leaves by each way, what stays owed, and the gold taken -- the
  /// sums of what is about to be sent.
  String _summary() {
    final isAr = widget.isAr;
    double sum(double Function(_PayRow r) of) =>
        _rows.fold(0.0, (s, r) => s + of(r));
    final bank = sum((r) => r.amounts?.bank ?? 0);
    final cash = sum((r) => r.amounts?.cash ?? 0);
    final kept = sum((r) => r.kept);
    final gold = sum((r) => r.goldAmount);
    String money(double v) => ltrIsolate(formatAmount(v));
    return [
      isAr ? 'تحويل ${money(bank)}' : 'Bank ${money(bank)}',
      isAr ? 'نقد ${money(cash)}' : 'Cash ${money(cash)}',
      if (kept > 0)
        isAr ? 'يبقى في ذممهم ${money(kept)}' : 'Kept owed ${money(kept)}',
      if (gold > 0)
        isAr ? 'يُخصم ذهبًا ${money(gold)}' : 'Gold taken ${money(gold)}',
    ].join(' · ');
  }

  /// Every line said, none paid beyond its net, each way paid from its
  /// account -- else nothing is paid (all or none, the server's too).
  _PayPlan? get _plan {
    if (_waiting != null) return null;
    final amounts = <int, ({double bank, double cash})>{};
    final gold = <int, ({int karat, double grams})>{};
    for (final r in _rows) {
      final a = r.amounts!;
      if (r.goldGrams > 0) {
        gold[r.line.id] = (
          karat: int.parse(r.goldKarat!.replaceAll('k', '')),
          grams: r.goldGrams,
        );
      }
      amounts[r.line.id] = a;
    }
    final today = DateTime.now();
    final day =
        '${today.year}-${'${today.month}'.padLeft(2, '0')}-${'${today.day}'.padLeft(2, '0')}';
    return (amounts: amounts, gold: gold, bank: _bank, cash: _cash, day: day);
  }

  Widget _row(_PayRow r) {
    final isAr = widget.isAr;
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final id = r.line.id;
    Widget amount(TextEditingController c, String label, String key) =>
        SizedBox(
          width: 150,
          child: TextField(
            key: ValueKey(key),
            controller: c,
            onChanged: (_) => setState(() {}),
            textDirection: TextDirection.ltr,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              ArabicNumberTextInputFormatter(),
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
            ],
            decoration: InputDecoration(labelText: label),
          ),
        );
    return Padding(
      key: ValueKey('payroll-pay-row-$id'),
      padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  r.line.employeeName,
                  style: theme.textTheme.titleSmall,
                ),
              ),
              Text(
                formatAmount(r.line.net),
                textDirection: TextDirection.ltr,
                style: theme.textTheme.titleSmall,
              ),
            ],
          ),
          const SizedBox(height: AppSpace.xs),
          SegmentedButton<String>(
            key: ValueKey('payroll-pay-method-$id'),
            emptySelectionAllowed: true,
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: 'bank',
                label: Text(isAr ? 'تحويل' : 'Bank'),
              ),
              ButtonSegment(value: 'cash', label: Text(isAr ? 'نقد' : 'Cash')),
              // «مقسّم» broke in two on a phone, «يبقى» said not what stays
              // (29 Nov 2026, item 15)
              ButtonSegment(
                value: 'split',
                label: Text(isAr ? 'تحويل ونقد' : 'Bank + cash'),
              ),
              ButtonSegment(
                value: 'keep',
                label: Text(isAr ? 'يُؤجَّل' : 'Later'),
                tooltip: isAr
                    ? 'يبقى صافيه في ذمّته ويُصرف لاحقًا من صفحته'
                    : 'Kept owed to him, paid later from his page',
              ),
            ],
            selected: {?r.mode},
            onSelectionChanged: (s) =>
                setState(() => r.mode = s.isEmpty ? null : s.first),
          ),
          if (r.line.goldAdvance.isNotEmpty) _goldField(r),
          if (r.mode == 'split') ...[
            const SizedBox(height: AppSpace.sm),
            Wrap(
              spacing: AppSpace.md,
              children: [
                amount(
                  r.bank,
                  isAr ? 'تحويل' : 'Bank',
                  'payroll-pay-bank-amount-$id',
                ),
                amount(
                  r.cash,
                  isAr ? 'نقد' : 'Cash',
                  'payroll-pay-cash-amount-$id',
                ),
              ],
            ),
          ],
          if (r.mode != null && r.kept != 0)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xs),
              child: Text(
                r.kept < 0
                    ? (isAr
                          ? 'يزيد ${ltrIsolate(formatAmount(-r.kept))} على صافيه'
                          : '${formatAmount(-r.kept)} over his net')
                    : (isAr
                          ? 'يبقى في ذمته ${ltrIsolate(formatAmount(r.kept))}: يُصرف لاحقًا من صفحته'
                          : '${formatAmount(r.kept)} kept owed to him'),
                key: ValueKey('payroll-pay-kept-$id'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: r.kept < 0 ? tones.blocked.fg : tones.warning.fg,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// PAY-GOLD: his gold advance, taken in riyals at the closing price.
  Widget _goldField(_PayRow r) {
    final isAr = widget.isAr;
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final id = r.line.id;
    final karat = r.goldKarat!.replaceAll('k', '');
    final rate = r.line.goldRates[r.goldKarat] ?? 0;
    final said = r.goldOver
        ? (isAr
              ? 'يزيد على سلفة الذهب عليه (${goldCustodyText({r.goldKarat!: r.goldOwed})})'
              : 'More than he owes in gold')
        : r.goldGrams > 0
        ? (isAr
              ? 'يُخصم ${ltrIsolate(formatAmount(r.goldAmount))} بسعر التسكير الآن ${ltrIsolate(formatAmount(rate))} للجرام'
              : '${formatAmount(r.goldAmount)} at today\'s closing price ${formatAmount(rate)} a gram')
        : (isAr
              ? 'سلفة ذهب عليه ${goldCustodyText(r.line.goldAdvance)}: تُخصم بالريال، أو يردّها ذهبًا بسند قبض وزني'
              : 'He owes gold: taken in riyals here, or returned by a weight receipt');
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: AppSpace.md,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (r.line.goldAdvance.length > 1)
                SegmentedButton<String>(
                  key: ValueKey('payroll-pay-gold-karat-$id'),
                  showSelectedIcon: false,
                  segments: [
                    for (final k in r.line.goldAdvance.keys)
                      ButtonSegment(
                        value: k,
                        label: Text(k.replaceAll('k', '')),
                      ),
                  ],
                  selected: {r.goldKarat!},
                  onSelectionChanged: (s) =>
                      setState(() => r.goldKarat = s.first),
                ),
              SizedBox(
                width: 260,
                child: TextField(
                  key: ValueKey('payroll-pay-gold-$id'),
                  controller: r.gold,
                  onChanged: (_) => setState(() {}),
                  textDirection: TextDirection.ltr,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    ArabicNumberTextInputFormatter(),
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                  ],
                  decoration: InputDecoration(
                    // the label read whole (item 19: «يُخصم من سلفة الذهب (ج...»)
                    labelText: isAr
                        ? 'يُخصم ذهبًا: جرامات عيار $karat'
                        : 'Gold taken: grams of ${karat}k',
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Text(
              said,
              key: ValueKey('payroll-pay-gold-said-$id'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: r.goldOver ? tones.blocked.fg : theme.hintColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAr = widget.isAr;
    final accounts = _accounts;
    Widget accountField(
      String label,
      int? value,
      ValueChanged<int?> set,
      String key, {
      required bool bank,
    }) => DropdownButtonFormField<int>(
      key: ValueKey(key),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [
        for (final a in _safes(bank: bank))
          DropdownMenuItem(
            value: a['id'] as int,
            child: Text(a['name']?.toString() ?? ''),
          ),
      ],
      onChanged: set,
    );
    final plan = _plan;
    return AlertDialog(
      insetPadding: _dialogInset(context),
      title: Text(isAr ? 'صرف المسير' : 'Pay the run'),
      content: SizedBox(
        width: 560,
        child: _error != null
            ? AppErrorView(
                title: isAr
                    ? 'تعذّر تحميل حسابات الصرف'
                    : 'Could not load the accounts',
                error: _error!,
                onRetry: _loadAccounts,
              )
            : accounts == null
            ? const LinearProgressIndicator()
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          accountField(
                            isAr ? 'حساب التحويل البنكي' : 'Bank account',
                            _bank,
                            (v) => setState(() => _bank = v),
                            'payroll-pay-bank',
                            bank: true,
                          ),
                          const SizedBox(height: AppSpace.sm),
                          accountField(
                            isAr ? 'حساب النقد' : 'Cash account',
                            _cash,
                            (v) => setState(() => _cash = v),
                            'payroll-pay-cash',
                            bank: false,
                          ),
                          const SizedBox(height: AppSpace.md),
                          for (final r in _rows) _row(r),
                        ],
                      ),
                    ),
                  ),
                  // what is about to leave, and why it waits -- kept in
                  // sight under the lines (29 Nov 2026)
                  const Divider(),
                  Text(
                    _summary(),
                    key: const ValueKey('payroll-pay-summary'),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  if (_waiting case final why?)
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpace.xs),
                      child: Text(
                        why,
                        key: const ValueKey('payroll-pay-why'),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppSemanticColors.of(context).warning.fg,
                        ),
                      ),
                    ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(isAr ? 'إلغاء' : 'Cancel'),
        ),
        FilledButton(
          key: const ValueKey('payroll-pay-confirm'),
          onPressed: plan == null ? null : () => Navigator.pop(context, plan),
          child: Text(isAr ? 'اصرف' : 'Pay'),
        ),
      ],
    );
  }
}

// ── the payslip ─────────────────────────────────────────────────────────────

/// A line's payslip, read once -- and again on a failure, said in its words
/// (29 Nov 2026, item 26: a raw error, and no way to try again).
class _PayslipDialog extends StatefulWidget {
  const _PayslipDialog({
    required this.service,
    required this.lineId,
    required this.isAr,
  });
  final PayrollService service;
  final int lineId;
  final bool isAr;

  @override
  State<_PayslipDialog> createState() => _PayslipDialogState();
}

class _PayslipDialogState extends State<_PayslipDialog> {
  Map<String, dynamic>? _slip;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _slip = null;
    });
    try {
      final slip = await widget.service.payslip(widget.lineId);
      if (mounted) setState(() => _slip = slip);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Widget _body(BuildContext context, Map<String, dynamic> slip) {
    final isAr = widget.isAr;
    final theme = Theme.of(context);
    final entry = slip['entry'] as Map<String, dynamic>;
    final employee = slip['employee'] as Map<String, dynamic>;
    final breakdown = slip['breakdown'] as Map<String, dynamic>?;
    final earned = breakdown?['earned'] as Map<String, dynamic>? ?? const {};
    Widget row(String label, Object? value, {bool strong = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(
            formatAmount((value as num?) ?? 0),
            textDirection: TextDirection.ltr,
            style:
                (strong
                        ? theme.textTheme.titleMedium
                        : theme.textTheme.bodyMedium)
                    ?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
          ),
        ],
      ),
    );
    // an allowance none earned is not a line of his payslip (item 11)
    bool some(Object? v) => ((v as num?) ?? 0) != 0;
    List<Map<String, dynamic>> lines(String key) =>
        ((breakdown?[key] as List?) ?? const []).cast<Map<String, dynamic>>();
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            employee['name']?.toString() ?? '',
            style: theme.textTheme.titleMedium,
          ),
          Text(
            '${isAr ? 'شهر' : 'Month'} ${monthName(entry['month'] as int, isAr: isAr)} ${ltrIsolate('${entry['year']}')}',
          ),
          if (breakdown != null && breakdown['whole_month'] == false)
            Text(
              isAr
                  ? '${ltrIsolate('${breakdown['days']}')} يومًا من ${ltrIsolate('${breakdown['divisor']}')}'
                  : '${breakdown['days']} of ${breakdown['divisor']} days',
            ),
          const Divider(),
          row(
            isAr ? 'الأساسي' : 'Basic',
            earned['basic'] ?? entry['basic_salary'],
          ),
          if (earned.isNotEmpty) ...[
            if (some(earned['housing']))
              row(isAr ? 'السكن' : 'Housing', earned['housing']),
            if (some(earned['transport']))
              row(isAr ? 'النقل' : 'Transport', earned['transport']),
            if (some(earned['other_allowances']))
              row(isAr ? 'بدلات أخرى' : 'Other', earned['other_allowances']),
          ] else if (some(entry['allowances']))
            row(isAr ? 'البدلات' : 'Allowances', entry['allowances']),
          for (final a in lines('additions'))
            row('+ ${a['label']}', a['amount']),
          for (final b in lines('bonuses'))
            row('+ ${bonusWords(b, isAr)}', b['amount']),
          for (final d in lines('deductions'))
            row('− ${d['label']}', d['amount']),
          const Divider(),
          row(isAr ? 'الصافي' : 'Net', entry['net_salary'], strong: true),
          // how it was paid (the owner, 29 Nov 2026)
          if (paidWays(breakdown, isAr: isAr) case final ways
              when ways.isNotEmpty)
            Column(
              key: const ValueKey('payslip-paid-by'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: AppSpace.sm),
                Text(
                  isAr ? 'كيف صُرف' : 'How it was paid',
                  style: theme.textTheme.titleSmall,
                ),
                for (final (label, amount) in ways) row(label, amount),
              ],
            ),
          if (entry['voucher'] != null)
            Text(
              '${isAr ? 'سند الصرف' : 'Voucher'} ${ltrIsolate('${(entry['voucher'] as Map)['voucher_number']}')}',
            ),
          if (employee['payment_method'] == 'bank' && employee['iban'] != null)
            Text(ltrIsolate('${employee['iban']}')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAr = widget.isAr;
    final slip = _slip;
    return AlertDialog(
      title: Text(isAr ? 'قسيمة الراتب' : 'Payslip'),
      content: SizedBox(
        width: 420,
        child: _error != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppFeedback.messageOf(_error!),
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: AppSemanticColors.of(context).blocked.fg,
                    ),
                  ),
                  const SizedBox(height: AppSpace.sm),
                  OutlinedButton.icon(
                    key: const ValueKey('payslip-retry'),
                    onPressed: _load,
                    icon: const Icon(Icons.refresh),
                    label: Text(isAr ? 'إعادة المحاولة' : 'Try again'),
                  ),
                ],
              )
            : slip == null
            ? const LinearProgressIndicator()
            : _body(context, slip),
      ),
      actions: [
        // HR-UX ر3: the payslip on paper -- the one read, not read again
        TextButton.icon(
          key: const ValueKey('payslip-print'),
          onPressed: slip == null
              ? null
              : () async {
                  try {
                    await Printing.layoutPdf(
                      name: 'payslip-${widget.lineId}',
                      onLayout: (_) => buildPayslipPdf(slip),
                    );
                  } catch (e) {
                    if (context.mounted) AppFeedback.error(context, e);
                  }
                },
          icon: const Icon(Icons.print_outlined),
          label: Text(isAr ? 'طباعة' : 'Print'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(isAr ? 'إغلاق' : 'Close'),
        ),
      ],
    );
  }
}

// ── an employee's payroll data: structures and how he is paid ───────────────

/// His payroll data from a run (HR-UX ط2): the salary panel and the advances
/// panel, the same the employee page shows -- one implementation. Closing
/// with something typed and not saved asks first (UI-6, `AppLeaveGuard`).
class EmployeePayrollDialog extends StatefulWidget {
  const EmployeePayrollDialog({
    super.key,
    required this.service,
    required this.employeeId,
    required this.name,
    required this.isAr,
  });
  final PayrollService service;
  final int employeeId;
  final String name;
  final bool isAr;

  @override
  State<EmployeePayrollDialog> createState() => _EmployeePayrollDialogState();
}

class _EmployeePayrollDialogState extends State<EmployeePayrollDialog> {
  final _salaryUnsaved = ValueNotifier<List<String>>(const []);
  final _advancesUnsaved = ValueNotifier<List<String>>(const []);

  @override
  void dispose() {
    _salaryUnsaved.dispose();
    _advancesUnsaved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isAr = widget.isAr;
    return AppLeaveGuard(
      controllers: const [],
      isDirty: () =>
          _salaryUnsaved.value.isNotEmpty || _advancesUnsaved.value.isNotEmpty,
      child: AlertDialog(
        title: Text('${isAr ? 'بيانات راتب' : 'Payroll data:'} ${widget.name}'),
        content: SizedBox(
          width: 760,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                EmployeeSalaryPanel(
                  service: widget.service,
                  employeeId: widget.employeeId,
                  isAr: isAr,
                  unsaved: _salaryUnsaved,
                ),
                EmployeeAdvancesPanel(
                  service: widget.service,
                  employeeId: widget.employeeId,
                  isAr: isAr,
                  unsaved: _advancesUnsaved,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('employee-payroll-close'),
            onPressed: () => Navigator.maybePop(context),
            child: Text(isAr ? 'إغلاق' : 'Close'),
          ),
        ],
      ),
    );
  }
}
