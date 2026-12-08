import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_service.dart';
import '../utils/scan_feedback.dart';
import '../models/category_model.dart';
import '../models/gold_prices.dart';
import '../utils/invoice_draft_autosave.dart';
import '../utils/local_draft_store.dart';
import '../utils/live_gold_prices.dart';
import '../widgets/card_header_row.dart';
import '../widgets/type_to_pick_field.dart';
import '../widgets/invoice_bar_actions.dart';
import '../widgets/invoice_price_strip.dart';
import '../models/safe_box_model.dart';
import '../providers/auth_provider.dart';
import '../providers/settings_provider.dart';
import '../theme/app_breakpoints.dart';
import '../theme/app_theme.dart';
import '../widgets/invoice_review_dialog.dart';
import '../widgets/invoice_saved_dialog.dart';
import 'invoices_list_screen.dart';
import '../widgets/invoice_settings_sheet.dart';
import '../widgets/original_invoice_selector.dart';
import '../widgets/inline_number_cell.dart';
import '../widgets/party_picker_dialog.dart';
import '../widgets/purchase_item_entry_row.dart';
import '../widgets/searchable_picker_field.dart';
import '../utils/invoice_direct_print.dart';
import '../utils/purchase_readiness.dart';
import '../utils/supplier_position.dart';
import '../utils/wage_treatment.dart';
import 'add_supplier_screen.dart';
import '../utils.dart';
import '../utils/currency_utils.dart';
import '../utils/invoice_saved_facts.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_shortcuts.dart';
import '../widgets/reader_capture.dart';
import '../widgets/receipt_piece_sizes.dart';
import '../widgets/scan_field.dart';

enum _PurchaseSettlementMode { credit, barter, partial }

class _GoldSettlementLine {
  int? safeBoxId;
  int? karat;
  final TextEditingController weightController;
  double commissionPerGram = 0;
  String commissionDirection = ''; // '' = بدون | 'earn' = عمولة | 'pay' = رسوم
  final TextEditingController commissionController;

  _GoldSettlementLine({this.safeBoxId, this.karat, String initialWeight = ''})
    : weightController = TextEditingController(text: initialWeight),
      commissionController = TextEditingController();

  double commissionTotal(double weight) => weight * commissionPerGram;

  void dispose() {
    weightController.dispose();
    commissionController.dispose();
  }
}

class _CommissionToggleButton extends StatelessWidget {
  final String label;
  final bool selected;
  final Color? color;
  final VoidCallback onTap;

  const _CommissionToggleButton({
    required this.label,
    required this.selected,
    required this.onTap,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final effectiveColor = color ?? theme.colorScheme.onSurfaceVariant;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? effectiveColor.withOpacity(0.15)
              : Colors.transparent,
          border: Border.all(
            color: selected ? effectiveColor : theme.colorScheme.outlineVariant,
            width: selected ? 1.5 : 1,
          ),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(fontWeight: selected ? FontWeight.bold : FontWeight.normal, color: selected
                ? effectiveColor
                : theme.colorScheme.onSurfaceVariant,),
        ),
      ),
    );
  }
}

class PurchaseInvoiceScreen extends StatefulWidget {
  final int? supplierId;
  final bool supplierReturnMode;
  final int? originalInvoiceId;
  final int? editInvoiceId;
  final Map<String, dynamic>? editInvoiceData;

  /// A receipt's invoice completed here (ADR-087 R2): its lines are the
  /// receipt's -- their weights read, not edited, none added or removed; its
  /// wage, VAT, payment and the supplier's number written; saved, its cash
  /// is posted on the receipt itself.
  final int? completeReceiptId;
  final Map<String, dynamic>? completeReceiptData;

  /// The server; tests pass a fake.
  final ApiService? apiService;

  const PurchaseInvoiceScreen({
    super.key,
    this.apiService,
    this.supplierId,
    this.supplierReturnMode = false,
    this.originalInvoiceId,
    this.editInvoiceId,
    this.editInvoiceData,
    this.completeReceiptId,
    this.completeReceiptData,
  });

  @override
  State<PurchaseInvoiceScreen> createState() => _PurchaseInvoiceScreenState();
}

class _PurchaseInvoiceScreenState extends State<PurchaseInvoiceScreen>
    with LiveGoldPrices<PurchaseInvoiceScreen>, InvoiceDraftAutosave<PurchaseInvoiceScreen> {
  // ADR-049: colors from the theme, so the screen reads in both modes.
  ColorScheme get _cs => Theme.of(context).colorScheme;
  AppSemanticColors get _tone => AppSemanticColors.of(context);

  late final ApiService _api = widget.apiService ?? ApiService();

  // A receipt completed: its lines' ids, in the invoice's order, and each coded line's pieces -- their sizes
  // offered a split, or one piece's wage (the owner, 8 Dec 2026). The receipt as read again after a split.
  List<int?> _receiptLineIds = const [];
  Map<String, dynamic> _codedLines = const {};
  Map<String, dynamic>? _receiptData;

  @override
  Future<Map<String, dynamic>> fetchLiveGoldPrice() => _api.getGoldPrice();

  // What the strip shows: the live price, once it has one (PRICE-LIVE-1); the
  // lines' gold value keeps the screen's own price.
  GoldPrices get _stripPrices => liveSell.known ? liveSell : _goldPrices;

  bool _applyVatOnGold = false;

  /// The company's wage treatment, read from the server (ADR-039); null
  /// until the settings answer. The screen shows it; it does not choose it.
  String? _wageMode;
  bool _isLoadingSuppliers = false;
  bool _isSavingInvoice = false;

  /// Up from the save press until the flow ends -- through the review, which
  /// waits on the supplier's statement -- so a second press opens nothing.
  bool _saveFlowOpen = false;

  bool _uiLockPriceEdits = false;

  /// This invoice's VAT decision (PURCHASE-VAT-1): null follows the supplier
  /// -- with a tax number it starts with VAT, without one it starts without;
  /// true / false is the user's choice for this invoice alone.
  bool? _vatChoice;

  bool get _supplierHasTaxNumber =>
      (_selectedSupplierMap()?['tax_number'] ?? '')
          .toString()
          .trim()
          .isNotEmpty;

  bool get _vatApplied => _vatChoice ?? _supplierHasTaxNumber;
  bool _uiAutoOpenPrintAfterSave = false;
  String _uiPaperSize = 'A4';

  bool _checkedLocalDraft = false;

  // What the server enforces on gold settlements (from /settings and the
  // signed-in employee): employee gold safes, and no gold on unposted invoices.
  bool _employeeGoldSafesEnabled = false;
  int? _employeeGoldSafeId;
  bool _autoPostInvoices = true;

  // Where each readiness reason is fixed, to bring it into view.
  final _supplierSectionKey = GlobalKey();
  final _itemsSectionKey = GlobalKey();
  final _paymentSectionKey = GlobalKey();

  // Supplier return (مرتجع شراء (مورد))
  Map<String, dynamic>? _selectedOriginalInvoice;
  bool _isLoadingOriginalInvoiceDetails = false;
  String? _originalInvoiceDetailsError;

  bool get _isSupplierReturnMode => widget.supplierReturnMode == true;
  bool get _isEditMode => widget.editInvoiceId != null;
  bool get _isCompletion => widget.completeReceiptId != null;

  // Branches (فروع المعرض/المحل)
  bool _isLoadingBranches = false;
  List<Map<String, dynamic>> _branches = [];
  int? _selectedBranchId;
  String? _branchError;

  List<Map<String, dynamic>> _suppliers = [];
  int? _selectedSupplierId;
  String? _supplierError;

  // Payment Methods
  List<Map<String, dynamic>> _paymentMethods = [];
  int? _selectedPaymentMethodId;

  List<SafeBoxModel> _safeBoxes = [];
  int? _selectedSafeBoxId;

  // Settlement
  _PurchaseSettlementMode _settlementMode = _PurchaseSettlementMode.credit;
  final TextEditingController _cashPaidController = TextEditingController();
  // The supplier's own invoice number: optional, one per supplier (8 Nov 2026).
  final TextEditingController _supplierInvoiceNumberController =
      TextEditingController();
  final TextEditingController _goldPaidWeightController =
      TextEditingController();
  List<SafeBoxModel> _goldSafeBoxes = [];
  int? _selectedGoldSafeBoxId;
  int _selectedGoldPaidKarat = 21;

  final List<_GoldSettlementLine> _goldSettlementLines =
      <_GoldSettlementLine>[];

  bool get _isGoldSettlementContext =>
      _settlementMode == _PurchaseSettlementMode.partial ||
      _settlementMode == _PurchaseSettlementMode.barter;

  void _refreshGoldPaidTotalFromLines() {
    if (!_isGoldSettlementContext) {
      _goldPaidWeightController.text = '0.000';
      return;
    }

    final total = _goldSettlementLinesTotalMainEquivalent();
    _goldPaidWeightController.text = total.toStringAsFixed(3);
  }

  int _effectiveGoldSettlementLineKarat(_GoldSettlementLine line) {
    final raw = line.karat ?? _selectedGoldPaidKarat;
    if ({18, 21, 22, 24}.contains(raw)) return raw;
    final main = _mainKaratFromSettings();
    return {18, 21, 22, 24}.contains(main) ? main : 21;
  }

  double _goldSettlementLineWeight(_GoldSettlementLine line) {
    final normalized = normalizeNumber(line.weightController.text).trim();
    return _toDouble(normalized);
  }

  double _goldSettlementLinesTotalMainEquivalent() {
    final mainKarat = _mainKaratFromSettings();
    if (mainKarat <= 0) return 0.0;

    double total = 0.0;
    for (final line in _goldSettlementLines) {
      final weight = _goldSettlementLineWeight(line);
      if (weight <= 0) continue;
      final karat = _effectiveGoldSettlementLineKarat(line);
      total += weight * (karat / mainKarat);
    }
    return _round(total, 3);
  }

  bool _isSettlementLineEffectivelyEmpty(_GoldSettlementLine line) {
    final safeId = line.safeBoxId;
    final raw = normalizeNumber(line.weightController.text).trim();
    final weight = _toDouble(raw);
    return safeId == null && (raw.isEmpty || weight <= 0);
  }

  void _clearGoldSettlementLines() {
    for (final line in _goldSettlementLines) {
      line.dispose();
    }
    _goldSettlementLines.clear();
  }

  SafeBoxModel? _findGoldSafeBoxById(int? safeBoxId) {
    if (safeBoxId == null) return null;
    try {
      return _goldSafeBoxes.firstWhere((b) => b.id == safeBoxId);
    } catch (_) {
      return null;
    }
  }

  SafeBoxModel? _findCashSafeBoxById(int? safeBoxId) {
    if (safeBoxId == null) return null;
    try {
      return _safeBoxes.firstWhere((b) => b.id == safeBoxId);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic>? _selectedSupplierMap() {
    final selectedId = _selectedSupplierId;
    if (selectedId == null) return null;
    try {
      return _suppliers.firstWhere((s) => _parseId(s['id']) == selectedId);
    } catch (_) {
      return null;
    }
  }

  int? _selectedSupplierDefaultSafeBoxId() {
    final supplier = _selectedSupplierMap();
    if (supplier == null) return null;
    return _parseId(supplier['default_safe_box_id']);
  }

  bool _goldSafeIdExists(int? safeBoxId) {
    if (safeBoxId == null) return false;
    return _goldSafeBoxes.any((b) => b.id == safeBoxId);
  }

  int? _preferredGoldSafeIdForNewLine(int defaultKarat) {
    final supplierDefaultId = _selectedSupplierDefaultSafeBoxId();
    if (supplierDefaultId == null) return null;

    final goldSafe = _findGoldSafeBoxById(supplierDefaultId);
    if (goldSafe == null) return null;

    final fixed = goldSafe.karat;
    if (fixed != null && fixed != 0) {
      return supplierDefaultId;
    }

    return _goldSafeAcceptsKarat(goldSafe, defaultKarat)
        ? supplierDefaultId
        : null;
  }

  void _applySupplierDefaultSafeBoxSelections({bool onlyWhenEmpty = true}) {
    if (!mounted) return;
    final supplierDefaultId = _selectedSupplierDefaultSafeBoxId();
    if (supplierDefaultId == null) return;

    bool changed = false;

    // Cash SafeBox preference (for partial cash payments).
    final cashBox = _findCashSafeBoxById(supplierDefaultId);
    final cashType = cashBox?.safeType;
    if (cashBox != null && (cashType == 'cash' || cashType == 'bank')) {
      if (!onlyWhenEmpty || _selectedSafeBoxId == null) {
        _selectedSafeBoxId = cashBox.id;
        changed = true;
      }
    }

    // Gold SafeBox preference (for gold settlements).
    if (_isGoldSettlementContext && _goldSafeIdExists(supplierDefaultId)) {
      if (_goldSettlementLines.isNotEmpty) {
        final first = _goldSettlementLines.first;
        final canOverride =
            !onlyWhenEmpty || _goldSettlementLineWeight(first) <= 0;
        if (canOverride) {
          first.safeBoxId = supplierDefaultId;
          final picked = _findGoldSafeBoxById(supplierDefaultId);
          final fixed = picked?.karat;
          if (fixed != null && {18, 21, 22, 24}.contains(fixed)) {
            first.karat = fixed;
          } else {
            first.karat ??= _selectedGoldPaidKarat;
          }
          _selectedGoldSafeBoxId = supplierDefaultId;
          changed = true;
        }
      }
    }

    if (!changed) return;
    _clearIncompatibleGoldSettlementSafes();
    _refreshGoldPaidTotalFromLines();
    setState(() {});
  }

  bool _goldSafeAcceptsKarat(SafeBoxModel box, int karat) {
    final fixed = box.karat;
    if (fixed == null || fixed == 0) return true;
    return fixed == karat;
  }

  List<SafeBoxModel> _goldSafeBoxesForKarat(int karat) {
    return _goldSafeBoxes
        .where((b) => b.id != null && _goldSafeAcceptsKarat(b, karat))
        .toList();
  }

  int? _defaultGoldSafeIdForKarat(int karat) {
    final candidates = _goldSafeBoxesForKarat(karat);
    if (candidates.isEmpty) return null;

    final def = candidates.firstWhere(
      (b) => b.isDefault == true && b.id != null,
      orElse: () => candidates.first,
    );
    return def.id;
  }

  /// A new gold settlement line at the karat chosen, on the supplier's safe
  /// when it takes it, else the karat's default safe -- the karat a safe is
  /// fixed to winning.
  _GoldSettlementLine _newGoldSettlementLine({String initialWeight = ''}) {
    final defaultKarat = _selectedGoldPaidKarat;
    final defaultSafeId =
        _preferredGoldSafeIdForNewLine(defaultKarat) ??
        _defaultGoldSafeIdForKarat(defaultKarat);
    final fixed = _findGoldSafeBoxById(defaultSafeId)?.karat;
    return _GoldSettlementLine(
      safeBoxId: defaultSafeId,
      karat: (fixed != null && {18, 21, 22, 24}.contains(fixed))
          ? fixed
          : defaultKarat,
      initialWeight: initialWeight,
    );
  }

  /// What [box] holds of [karat], when it is one of our stock safes (ADR-045)
  /// and its balance is the user's to see -- the server sends it then only
  /// (ADR-036). Null otherwise: the server holds it at the save (ADR-062).
  double? _goldSafeHolds(SafeBoxModel? box, int karat) {
    final weight = box?.balance?.weight;
    if (box == null || box.stockLocation == null || weight == null) {
      return null;
    }
    return switch (karat) {
      18 => weight.karat18,
      21 => weight.karat21,
      22 => weight.karat22,
      24 => weight.karat24,
      _ => null,
    };
  }

  String _goldSafeLabel(SafeBoxModel box, {required int karat}) {
    final k = box.karat;
    final name = (k != null && k > 0) ? '${box.name} (عيار $k)' : box.name;
    final holds = _goldSafeHolds(box, karat);
    return holds == null ? name : '$name — متاح ${_formatWeight(holds)}';
  }

  /// Fills what the invoice still leaves owed in gold into the first empty
  /// line (or a new one), at that line's karat -- the server's figure
  /// (its preview's `remaining.gold_at_karat`), not the screen's.
  void _settleGoldLeft() {
    setState(() {
      final line = _goldSettlementLines.firstWhere(
        (l) => _goldSettlementLineWeight(l) <= 0,
        orElse: () {
          final added = _newGoldSettlementLine();
          _goldSettlementLines.add(added);
          return added;
        },
      );
      final left = _previewGoldLeftAt(_effectiveGoldSettlementLineKarat(line));
      if (left == null || left <= 0) return;
      line.weightController.text = left.toStringAsFixed(3);
      _refreshGoldPaidTotalFromLines();
    });
  }

  Widget _buildGoldSettlementsEditor({required bool requiredSettlement}) {
    if (!_isGoldSettlementContext) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final totalLinesMainEquiv = _goldSettlementLinesTotalMainEquivalent();

    if (_goldSafeBoxes.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Text(
          'لا توجد خزائن ذهب متاحة',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.error,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text(
          'توزيع السداد الذهبي على الخزائن',
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        if (_goldSettlementLines.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              requiredSettlement
                  ? 'أضف سطر سداد ذهبي واحد على الأقل.'
                  : 'اختياري: يمكنك إضافة سداد ذهبي وتوزيعه على أكثر من خزينة.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: requiredSettlement
                    ? theme.colorScheme.error
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ...List.generate(_goldSettlementLines.length, (index) {
          final line = _goldSettlementLines[index];
          final lineKarat = _effectiveGoldSettlementLineKarat(line);
          final availableSafes = _goldSafeBoxesForKarat(lineKarat);
          final safeValue =
              (line.safeBoxId != null &&
                  availableSafes.any((b) => b.id == line.safeBoxId))
              ? line.safeBoxId
              : null;

          final lineWeight = _goldSettlementLineWeight(line);
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: DropdownButtonFormField<int>(
                        value: safeValue,
                        decoration: const InputDecoration(
                          labelText: 'خزينة الذهب',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: availableSafes
                            .where((b) => b.id != null)
                            .map(
                              (box) => DropdownMenuItem<int>(
                                value: box.id!,
                                child: Text(
                                  _goldSafeLabel(box, karat: lineKarat),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (value) {
                          setState(() {
                            line.safeBoxId = value;

                            final picked = _findGoldSafeBoxById(value);
                            final fixed = picked?.karat;
                            if (fixed != null &&
                                {18, 21, 22, 24}.contains(fixed)) {
                              line.karat = fixed;
                            } else {
                              line.karat ??= _selectedGoldPaidKarat;
                            }

                            if (index == 0) {
                              _selectedGoldSafeBoxId = value;
                            }

                            _refreshGoldPaidTotalFromLines();
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 110,
                      child: DropdownButtonFormField<int>(
                        value: lineKarat,
                        decoration: const InputDecoration(
                          labelText: 'العيار',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: const [24, 22, 21, 18]
                            .map(
                              (k) => DropdownMenuItem<int>(
                                value: k,
                                child: Text('عيار $k'),
                              ),
                            )
                            .toList(),
                        onChanged: (value) {
                          if (value == null) return;
                          setState(() {
                            line.karat = value;

                            final box = _findGoldSafeBoxById(line.safeBoxId);
                            if (box != null &&
                                !_goldSafeAcceptsKarat(box, value)) {
                              line.safeBoxId = null;
                            }

                            line.safeBoxId ??= _defaultGoldSafeIdForKarat(
                              value,
                            );
                            _refreshGoldPaidTotalFromLines();
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: TextFormField(
                        controller: line.weightController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: [
                          NormalizeNumberFormatter(),
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                        ],
                        decoration: const InputDecoration(
                          labelText: 'وزن',
                          border: OutlineInputBorder(),
                          isDense: true,
                          hintText: '0.000',
                        ),
                        onChanged: (_) {
                          setState(() {
                            _refreshGoldPaidTotalFromLines();
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'حذف',
                      onPressed:
                          (requiredSettlement &&
                              _goldSettlementLines.length <= 1)
                          ? null
                          : () {
                              setState(() {
                                final removed = _goldSettlementLines.removeAt(
                                  index,
                                );
                                removed.dispose();
                                _refreshGoldPaidTotalFromLines();
                              });
                            },
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ),
                // صف العمولة / الرسوم
                if (lineWeight > 0)
                  _buildSettlementLineCommissionRow(line, lineWeight),
              ],
            ),
          );
        }),
        Row(
          children: [
            TextButton.icon(
              onPressed: () {
                setState(() {
                  _goldSettlementLines.add(_newGoldSettlementLine());
                  _refreshGoldPaidTotalFromLines();
                });
              },
              icon: const Icon(Icons.add),
              label: const Text('إضافة خزينة'),
            ),
            if (_canSettleGoldLeft)
              TextButton.icon(
                key: const Key('purchase-settle-gold-left'),
                onPressed: _settleGoldLeft,
                icon: const Icon(Icons.done_all),
                label: const Text('سدّد المتبقي ذهبًا'),
              ),
            const Spacer(),
            Text(
              'الإجمالي (مكافئ): ${_formatWeight(totalLinesMainEquiv)}',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: totalLinesMainEquiv > 0
                    ? theme.colorScheme.tertiary
                    : theme.colorScheme.onSurfaceVariant,
                fontWeight: totalLinesMainEquiv > 0
                    ? FontWeight.w800
                    : FontWeight.normal,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSettlementLineCommissionRow(
    _GoldSettlementLine line,
    double weight,
  ) {
    final theme = Theme.of(context);
    final currency = context.read<SettingsProvider>().currencySymbolText;
    final hasCommission = line.commissionDirection.isNotEmpty;
    final isEarn = line.commissionDirection == 'earn';
    final total = line.commissionTotal(weight);

    return Padding(
      padding: const EdgeInsets.only(top: 6, right: 4),
      child: Row(
        children: [
          // أزرار الاتجاه
          _CommissionToggleButton(
            label: 'بدون',
            selected: !hasCommission,
            onTap: () => setState(() {
              line.commissionDirection = '';
              line.commissionPerGram = 0;
              line.commissionController.clear();
            }),
          ),
          const SizedBox(width: 4),
          _CommissionToggleButton(
            label: 'عمولة',
            selected: line.commissionDirection == 'earn',
            color: theme.colorScheme.tertiary,
            onTap: () => setState(() {
              line.commissionDirection = 'earn';
            }),
          ),
          const SizedBox(width: 4),
          _CommissionToggleButton(
            label: 'رسوم',
            selected: line.commissionDirection == 'pay',
            color: theme.colorScheme.error,
            onTap: () => setState(() {
              line.commissionDirection = 'pay';
            }),
          ),
          if (hasCommission) ...[
            const SizedBox(width: 8),
            SizedBox(
              width: 90,
              child: TextFormField(
                controller: line.commissionController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                // Arabic digits are read, not dropped to 0 (٢٫٥ was 0).
                inputFormatters: [
                  NormalizeNumberFormatter(),
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                ],
                decoration: InputDecoration(
                  labelText: '$currency/جم',
                  border: const OutlineInputBorder(),
                  isDense: true,
                  suffixText: currency,
                  labelStyle: Theme.of(context).textTheme.labelSmall?.copyWith(color: isEarn
                        ? theme.colorScheme.tertiary
                        : theme.colorScheme.error,),
                ),
                onChanged: (v) => setState(() {
                  line.commissionPerGram = _toDouble(normalizeNumber(v));
                }),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '= ${formatAmount(total)} $currency',
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.bold,
                color: isEarn
                    ? theme.colorScheme.tertiary
                    : theme.colorScheme.error,
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _clearIncompatibleGoldSettlementSafes() {
    for (final line in _goldSettlementLines) {
      final karat = _effectiveGoldSettlementLineKarat(line);
      final box = _findGoldSafeBoxById(line.safeBoxId);
      if (box == null) continue;
      if (!_goldSafeAcceptsKarat(box, karat)) {
        line.safeBoxId = null;
      }
    }
  }

  int? _selectedGoldSafeFixedKarat() {
    final safeId = _selectedGoldSafeBoxId;
    if (safeId == null) return null;
    try {
      final match = _goldSafeBoxes.firstWhere((b) => b.id == safeId);
      final k = match.karat;
      if (k == null) return null;
      if (!{18, 21, 22, 24}.contains(k)) return null;
      return k;
    } catch (_) {
      return null;
    }
  }

  List<int> _allowedGoldKaratsForSelectedSafe() {
    final fixed = _selectedGoldSafeFixedKarat();
    if (fixed != null) return [fixed];
    return const [24, 22, 21, 18];
  }

  void _syncGoldPaidKaratWithSafeIfNeeded() {
    final allowed = _allowedGoldKaratsForSelectedSafe();
    if (allowed.isEmpty) return;
    if (!allowed.contains(_selectedGoldPaidKarat)) {
      _selectedGoldPaidKarat = allowed.first;
    }
  }

  List<Category> _categories = [];
  bool _isLoadingCategories = false;
  String? _categoriesError;

  Map<String, dynamic>? _goldPrice;
  // Each karat's price as the server makes it -- the closing office's (OFFICE-PRICE-1).
  GoldPrices _goldPrices = GoldPrices.none;
  // An invoice being edited holds weight lines without items (an office
  // reservation's purchase). The screen neither shows nor sends them, so it
  // does not save it: an edit replaces the invoice with what is sent.
  bool _editsHeldWeightLines = false;
  List<PurchaseInlineItem> _inlineItems = [];

  /// A return's coded pieces still in the stock (the owner, 23 Nov 2026: «يفضل
  /// في المرتجع المسح»): none is on the return until it is scanned -- what goes
  /// back is what was scanned. The server judges each again.
  List<PurchaseInlineItem> _returnablePieces = [];
  /// Its scan's turn: another original, another scan, its words gone with it.
  int _returnScanTurn = 0;

  double _totalWeight = 0;
  double _goldSubtotal = 0;
  double _wageSubtotal = 0;
  double _goldTaxTotal = 0;
  double _wageTaxTotal = 0;
  // Stones priced by the carat and their VAT, as the wages take it (ت4).
  double _stonesSubtotal = 0;
  double _stonesTaxTotal = 0;
  double _subtotal = 0;
  double _taxTotal = 0;
  double _grandTotal = 0;

  void _resetAfterSave() {
    for (final line in _goldSettlementLines) {
      line.dispose();
    }
    _goldSettlementLines.clear();
    _supplierInvoiceNumberController.clear();
    setState(() {
      _selectedSupplierId = null;
      _vatChoice = null;
      _applyVatOnGold = false;
      _inlineItems = [];
      _selectedOriginalInvoice = null;
      _originalInvoiceDetailsError = null;
      _selectedPaymentMethodId = null;
      _selectedSafeBoxId = null;
      _supplierError = null;

      _settlementMode = _PurchaseSettlementMode.credit;
      _cashPaidController.clear();
      _goldPaidWeightController.clear();
      _selectedGoldSafeBoxId = null;
      _selectedGoldPaidKarat = _mainKaratFromSettings();
      _applyTotals(_KaratTotals.zero);
      for (final line in _goldSettlementLines) {
        line.commissionDirection = '';
        line.commissionPerGram = 0;
        line.commissionController.clear();
      }
    });
    // What the safes hold changed with the save (ADR-062: the lines are held to it).
    unawaited(_loadGoldSafeBoxes());
  }

  void _prefillFromEditData() {
    final data = _receiptData ?? widget.editInvoiceData ?? widget.completeReceiptData;
    if (data == null) return;

    double toDouble(dynamic v) {
      if (v is double) return v;
      if (v is int) return v.toDouble();
      if (v is num) return v.toDouble();
      return double.tryParse('${v ?? ''}') ?? 0.0;
    }

    int? toInt(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse('${v ?? ''}');
    }

    _PurchaseSettlementMode modeFromStr(String? s) {
      switch (s) {
        case 'barter':
          return _PurchaseSettlementMode.barter;
        case 'partial':
          return _PurchaseSettlementMode.partial;
        default:
          return _PurchaseSettlementMode.credit;
      }
    }

    final heldWeightLines = (data['karat_lines'] as List?)?.isNotEmpty ?? false;

    final itemsList =
        (data['items'] as List?)?.whereType<Map<String, dynamic>>().toList() ??
        [];
    final restoredInlineItems = itemsList.map((item) {
      final entryType = (item['entry_type']?.toString() == 'category')
          ? PurchaseInlineEntryType.category
          : PurchaseInlineEntryType.item;
      return PurchaseInlineItem(
        name: (item['name'] ?? '').toString(),
        karat: toDouble(item['karat']),
        // A line with priced stones holds its gold in `weight` and the weight
        // entered in `standing_weight` (ت4); the screen edits what was entered.
        weightGrams:
            item['stones_kind'] == 'priced' &&
                toDouble(item['standing_weight']) > 0
            ? toDouble(item['standing_weight'])
            : toDouble(item['weight']),
        wagePerGram: toDouble(
          item['wage_per_gram'] ?? item['manufacturing_wage_per_gram'],
        ),
        description: item['description']?.toString(),
        hasStones:
            item['has_stones'] == true || toDouble(item['stones_weight']) > 0,
        stonesWeight: toDouble(item['stones_weight']),
        stonesValue: toDouble(item['stones_value']),
        stonesKind: item['stones_kind']?.toString(),
        itemCode: item['item_code']?.toString(),
        barcode: item['barcode']?.toString(),
        category: item['category']?.toString(),
        categoryId: toInt(item['category_id']),
        entryType: entryType,
      );
    }).toList();

    _supplierInvoiceNumberController.text =
        data['supplier_invoice_number']?.toString() ?? '';
    setState(() {
      _selectedSupplierId = toInt(data['supplier_id']);
      _selectedBranchId = toInt(data['branch_id']);
      _editsHeldWeightLines = heldWeightLines;
      // Editing keeps the invoice's own decision, else what its tax says.
      final vatApplied = data['vat_applied'];
      _vatChoice = vatApplied is bool
          ? vatApplied
          : toDouble(data['total_tax']) > 0;
      _applyVatOnGold = data['apply_gold_tax'] == true;
      _settlementMode = modeFromStr(data['settlement_method']?.toString());
      _inlineItems = restoredInlineItems;
      if (_isCompletion) _receiptLineIds = [for (final item in itemsList) toInt(item['id'])];
    });
    _applyCombinedTotals();
    if (_isCompletion) unawaited(_loadCodedLines());
  }

  Future<void> _loadCodedLines() async {
    try {
      final body = await _api.getInvoiceCodedLines(widget.completeReceiptId!);
      if (mounted) setState(() => _codedLines = Map<String, dynamic>.from(body['lines'] as Map? ?? const {}));
    } catch (_) {
      // the sizes are a help: without them the lines are completed by their wage a gram, as before
    }
  }

  /// Each receipt line coded into pieces, by its pieces' sizes.
  List<ReceiptLineSizes> get _receiptSizes => [
        for (final (i, item) in _inlineItems.indexed)
          if (i < _receiptLineIds.length && _receiptLineIds[i] != null && _codedLines['${_receiptLineIds[i]}'] is Map)
            ReceiptLineSizes(
              index: i,
              lineId: _receiptLineIds[i]!,
              name: item.name,
              weights: [
                for (final p in ((_codedLines['${_receiptLineIds[i]}'] as Map)['pieces'] as List? ?? const []))
                  ((p as Map)['weight'] as num? ?? 0).toDouble(),
              ],
              rest: (((_codedLines['${_receiptLineIds[i]}'] as Map)['rest']) as num? ?? 0).toDouble(),
              wagePerGram: item.wagePerGram,
            ),
      ];

  /// A line of bars of several sizes split by the server, one line a size; the receipt read again.
  Future<void> _splitReceiptLine(int lineId) async {
    try {
      final done = await _api.splitReceiptLine(lineId);
      final data = await _api.getInvoiceById(widget.completeReceiptId!);
      if (!mounted) return;
      _receiptData = data;
      _prefillFromEditData();
      final count = (done['lines'] as List? ?? const []).length;
      AppFeedback.success(context, count > 0 ? 'قُسّم السطر إلى $count أسطر: سطر لكل حجم' : 'قُسّم السطر: سطر لكل حجم');
    } on ApiException catch (e) {
      if (mounted) AppFeedback.error(context, e);
    }
  }

  String _localDraftKey() => 'yasargold_purchase_invoice_complete_later';

  /// The signed-in user's own draft (lib/utils/local_draft_store.dart, 30 Nov 2026).
  late final LocalDraftStore _drafts = LocalDraftStore.of(context, _localDraftKey());

  Map<String, dynamic> _buildLocalDraftPayload() {
    String modeToString(_PurchaseSettlementMode m) {
      switch (m) {
        case _PurchaseSettlementMode.credit:
          return 'credit';
        case _PurchaseSettlementMode.barter:
          return 'barter';
        case _PurchaseSettlementMode.partial:
          return 'partial';
      }
    }

    return {
      'version': 1,
      'supplier_id': _selectedSupplierId,
      'supplier_invoice_number': _supplierInvoiceNumberController.text.trim(),
      'branch_id': _selectedBranchId,
      'apply_vat_on_gold': _applyVatOnGold,
      'ui_lock_price_edits': _uiLockPriceEdits,
      'vat_choice': _vatChoice,
      'ui_auto_print': _uiAutoOpenPrintAfterSave,
      'ui_paper_size': _uiPaperSize,
      'selected_payment_method_id': _selectedPaymentMethodId,
      'selected_safe_box_id': _selectedSafeBoxId,
      'settlement_mode': modeToString(_settlementMode),
      'cash_paid': _cashPaidController.text,
      'gold_paid_weight': _goldPaidWeightController.text,
      'selected_gold_safe_box_id': _selectedGoldSafeBoxId,
      'selected_gold_paid_karat': _selectedGoldPaidKarat,
      'gold_settlements': _goldSettlementLines
          .map(
            (l) => {
              'safe_box_id': l.safeBoxId,
              'karat': l.karat,
              'weight': l.weightController.text,
            },
          )
          .toList(),
      'inline_items': _inlineItems
          .map(
            (i) => {
              'name': i.name,
              'karat': i.karat,
              'weight_grams': i.weightGrams,
              'wage_per_gram': i.wagePerGram,
              'description': i.description,
              'has_stones': i.hasStones,
              'stones_weight': i.stonesWeight,
              'stones_value': i.stonesValue,
              'stones_kind': i.stonesKind,
              'item_code': i.itemCode,
              'barcode': i.barcode,
              'category': i.category,
              'category_id': i.categoryId,
              'entry_type': i.entryType == PurchaseInlineEntryType.category
                  ? 'category'
                  : 'item',
            },
          )
          .toList(),
    };
  }

  Future<void> _saveLocalDraft({bool showToast = true}) async {
    await _drafts.write(jsonEncode(_buildLocalDraftPayload()));
    if (showToast && mounted) {
      AppFeedback.success(context, 'تم حفظ الفاتورة لإكمالها لاحقاً');
    }
  }

  Future<void> _clearLocalDraft() => forgetDraft();

  // Kept as it is written (lib/utils/invoice_draft_autosave.dart, 9 Nov 2026).
  @override
  LocalDraftStore get draftStore => _drafts;

  @override
  bool get draftKeepable => !_isSupplierReturnMode && !_isEditMode && !_isCompletion && _checkedLocalDraft &&
      !_isSavingInvoice && !_saveFlowOpen && _hasUnsavedWork;

  @override
  Map<String, dynamic> buildDraft() => _buildLocalDraftPayload();

  Future<void> _maybePromptRestoreLocalDraft() async {
    if (!mounted || _checkedLocalDraft) return;
    _checkedLocalDraft = true;

    // If screen is opened to create for a specific supplier, still allow restore.

    final raw = await _drafts.read();
    if (raw == null || raw.trim().isEmpty) return;

    Map<String, dynamic>? decoded;
    try {
      decoded = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      await _clearLocalDraft();
      return;
    }

    final bool? restore = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('فاتورة محفوظة'),
        content: const Text(
          'يوجد نموذج فاتورة شراء محفوظ لإكماله لاحقاً. هل تريد استعادته؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('تجاهل'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('استعادة'),
          ),
        ],
      ),
    );

    if (!mounted) return;
    if (restore != true) {
      await _clearLocalDraft();
      return;
    }

    int? toInt(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v);
      return int.tryParse('${v ?? ''}');
    }

    double toDouble(dynamic v) {
      if (v is double) return v;
      if (v is int) return v.toDouble();
      if (v is num) return v.toDouble();
      return double.tryParse('${v ?? ''}') ?? 0.0;
    }

    _PurchaseSettlementMode modeFromString(String? s) {
      switch (s) {
        case 'barter':
          return _PurchaseSettlementMode.barter;
        case 'partial':
          return _PurchaseSettlementMode.partial;
        case 'credit':
        default:
          return _PurchaseSettlementMode.credit;
      }
    }

    final payload = decoded;

    try {
      final decodedKaratLines =
          (payload['karat_lines'] as List?)?.whereType<Map>().toList() ?? [];
      final decodedInlineItems =
          (payload['inline_items'] as List?)?.whereType<Map>().toList() ?? [];

      final restoredInlineItems = <PurchaseInlineItem>[];
      for (final rawItem in decodedInlineItems) {
        final map = Map<String, dynamic>.from(rawItem);
        // A supplier's purchase line is a category, never an item (8 Nov
        // 2026): a draft kept before comes back a category line, asking its
        // category if it has none -- not an item the server refuses.
        final entryType =
            (map['entry_type']?.toString() == 'category' || !_isSupplierReturnMode)
            ? PurchaseInlineEntryType.category
            : PurchaseInlineEntryType.item;
        restoredInlineItems.add(
          PurchaseInlineItem(
            name: (map['name'] ?? '').toString(),
            karat: toDouble(map['karat']),
            weightGrams: toDouble(map['weight_grams']),
            wagePerGram: toDouble(map['wage_per_gram']),
            description: map['description']?.toString(),
            hasStones: map['has_stones'] == true,
            stonesWeight: toDouble(map['stones_weight']),
            stonesValue: toDouble(map['stones_value']),
            stonesKind: map['stones_kind']?.toString(),
            itemCode: map['item_code']?.toString(),
            barcode: map['barcode']?.toString(),
            category: map['category']?.toString(),
            categoryId: toInt(map['category_id']),
            entryType: entryType,
          ),
        );
      }

      // A draft kept before the manual weights card was removed: its weights
      // come back as items without a stock item, their wages as typed.
      for (final rawLine in decodedKaratLines) {
        final map = Map<String, dynamic>.from(rawLine);
        final weight = toDouble(map['weight_grams']);
        final wageCash = map['wage_cash_override'] == null
            ? null
            : toDouble(map['wage_cash_override']);
        restoredInlineItems.add(
          PurchaseInlineItem(
            name: 'وزن عيار ${toDouble(map['karat']).toStringAsFixed(0)}',
            karat: toDouble(map['karat']),
            weightGrams: weight,
            wagePerGram: wageCash != null && weight > 0
                ? wageCash / weight
                : toDouble(map['wage_per_gram']),
            description: map['description']?.toString(),
            entryType: PurchaseInlineEntryType.category,
          ),
        );
      }

      final restoredGoldSettlements = <_GoldSettlementLine>[];
      try {
        final raw =
            (payload['gold_settlements'] as List?)?.whereType<Map>().toList() ??
            [];
        for (final rawLine in raw) {
          final map = Map<String, dynamic>.from(rawLine);
          restoredGoldSettlements.add(
            _GoldSettlementLine(
              safeBoxId: toInt(map['safe_box_id']),
              karat: toInt(map['karat']),
              initialWeight: (map['weight'] ?? '').toString(),
            ),
          );
        }
      } catch (_) {
        // ignore
      }

      for (final line in _goldSettlementLines) {
        line.dispose();
      }

      setState(() {
        _goldSettlementLines
          ..clear()
          ..addAll(restoredGoldSettlements);
        _selectedSupplierId = toInt(payload['supplier_id']);
        _supplierInvoiceNumberController.text =
            payload['supplier_invoice_number']?.toString() ?? '';
        _selectedBranchId = toInt(payload['branch_id']);
        _applyVatOnGold = payload['apply_vat_on_gold'] == true;
        _uiLockPriceEdits = payload['ui_lock_price_edits'] == true;
        final vatChoice = payload['vat_choice'];
        _vatChoice = vatChoice is bool ? vatChoice : null;
        _uiAutoOpenPrintAfterSave = payload['ui_auto_print'] == true;
        _uiPaperSize = (payload['ui_paper_size'] ?? _uiPaperSize).toString();

        _selectedPaymentMethodId = toInt(payload['selected_payment_method_id']);
        _selectedSafeBoxId = toInt(payload['selected_safe_box_id']);

        _settlementMode = modeFromString(
          payload['settlement_mode']?.toString(),
        );
        _cashPaidController.text = (payload['cash_paid'] ?? '').toString();
        _goldPaidWeightController.text = (payload['gold_paid_weight'] ?? '')
            .toString();
        _selectedGoldSafeBoxId = toInt(payload['selected_gold_safe_box_id']);
        _selectedGoldPaidKarat =
            toInt(payload['selected_gold_paid_karat']) ??
            _selectedGoldPaidKarat;

        _inlineItems = restoredInlineItems;
      });

      _clearIncompatibleGoldSettlementSafes();
      _refreshGoldPaidTotalFromLines();
      _applyCombinedTotals();
    } catch (_) {
      await _clearLocalDraft();
    }
  }

  Future<void> _completeLater() async {
    await _saveLocalDraft(showToast: true);
    if (mounted) Navigator.of(context).pop();
  }

  // The settings' own -- no fixed rate, karat or exempt set stands in for
  // them (the owner, 20 Oct 2026: «يمنع استخدام عيار ثابت»; a 15% rate and
  // {24} were the same kind of guess).
  double _vatRateFromSettings() {
    if (!_vatApplied) return 0.0;
    final settings = context.read<SettingsProvider>();
    return settings.taxEnabled ? settings.taxRate : 0.0;
  }

  int _mainKaratFromSettings() => context.read<SettingsProvider>().mainKarat;

  Set<int> _vatExemptKaratsFromSettings() =>
      context.read<SettingsProvider>().vatExemptKarats.toSet();

  // The wage is cash always (ADR-061): one paid in gold settles a cash debt.
  double _cashDueForSupplier() {
    return _round(
      _wageSubtotal +
          _goldTaxTotal +
          _wageTaxTotal +
          _stonesSubtotal +
          _stonesTaxTotal,
      2,
    );
  }

  double _supplierMainEquivalentWeight() {
    final weightSummary = _aggregateInlineWeightByKarat();
    final mainKarat = _mainKaratFromSettings().toDouble();
    if (mainKarat <= 0) return 0.0;

    double mainEquivalentWeight = 0.0;
    for (final entry in weightSummary.entries) {
      final karat = double.tryParse(entry.key) ?? 0.0;
      final weight = entry.value;
      if (karat <= 0 || weight <= 0) continue;
      mainEquivalentWeight += weight * (karat / mainKarat);
    }

    return _round(mainEquivalentWeight, 3);
  }

  double _cashPaid() {
    final normalized = normalizeNumber(_cashPaidController.text).trim();
    return _round(_toDouble(normalized), 2);
  }

  double _goldPaidWeight() {
    if (_isGoldSettlementContext) {
      return _goldSettlementLinesTotalMainEquivalent();
    }
    final normalized = normalizeNumber(_goldPaidWeightController.text).trim();
    return _round(_toDouble(normalized), 3);
  }

  double _goldPaidMainEquivalent() {
    // When gold settlements are entered as lines, the paid field is already main-equivalent.
    if (_isGoldSettlementContext) {
      return _goldSettlementLinesTotalMainEquivalent();
    }

    final paidWeight = _goldPaidWeight();
    if (paidWeight <= 0) return 0.0;
    final karat = _selectedGoldPaidKarat;
    final mainKarat = _mainKaratFromSettings();
    if (karat <= 0 || mainKarat <= 0) return 0.0;
    return _round(paidWeight * (karat / mainKarat), 3);
  }

  Future<void> _loadGoldSafeBoxes() async {
    try {
      final auth = context.read<AuthProvider>();
      final employeeId = auth.currentUser?.employeeId;
      int? employeeGoldSafeBoxId;
      if (employeeId != null) {
        try {
          final employee = await _api.getEmployee(employeeId);
          employeeGoldSafeBoxId = employee.goldSafeBoxId;
        } catch (_) {
          // Ignore failures; fall back to default safe selection.
        }
      }

      final allBoxes = await _api.getSafeBoxes();
      if (!mounted) return;

      final goldBoxes = allBoxes
          .where((box) => box.safeType == 'gold')
          .toList();
      setState(() {
        _goldSafeBoxes = goldBoxes;
        _employeeGoldSafeId = employeeGoldSafeBoxId;

        final mainKarat = _mainKaratFromSettings();
        if (_selectedGoldPaidKarat <= 0) {
          _selectedGoldPaidKarat = mainKarat;
        }

        final hasSelected =
            _selectedGoldSafeBoxId != null &&
            _goldSafeBoxes.any((b) => b.id == _selectedGoldSafeBoxId);

        // Prefer the employee-linked gold safe (if configured).
        if (!hasSelected && employeeGoldSafeBoxId != null) {
          final match = _goldSafeBoxes
              .where((b) => b.id == employeeGoldSafeBoxId)
              .toList();
          if (match.isNotEmpty) {
            _selectedGoldSafeBoxId = match.first.id;
          }
        }

        // Otherwise fall back to the default/first safe.
        if (_selectedGoldSafeBoxId == null && _goldSafeBoxes.isNotEmpty) {
          final defaultBox = _goldSafeBoxes.firstWhere(
            (box) => box.isDefault == true && box.id != null,
            orElse: () => _goldSafeBoxes.first,
          );
          _selectedGoldSafeBoxId = defaultBox.id;
        }

        _syncGoldPaidKaratWithSafeIfNeeded();

        // Ensure settlement lines get a sensible default safe after loading.
        _clearIncompatibleGoldSettlementSafes();
        for (final line in _goldSettlementLines) {
          line.karat ??= _effectiveGoldSettlementLineKarat(line);
          final k = _effectiveGoldSettlementLineKarat(line);
          line.safeBoxId ??= _defaultGoldSafeIdForKarat(k);
        }

        _refreshGoldPaidTotalFromLines();
      });
    } catch (e) {
      debugPrint('فشل تحميل خزائن الذهب: $e');
    }
  }

  /// Changing how the invoice is settled clears what was entered for the old
  /// way -- the cash typed and the gold lines -- so it asks first.
  Future<void> _requestSettlementMode(_PurchaseSettlementMode mode) async {
    if (mode == _settlementMode) return;
    final cash = _cashPaid();
    final goldLines = _goldSettlementLines
        .where((l) => !_isSettlementLineEffectivelyEmpty(l))
        .length;
    if (cash > 0 || goldLines > 0) {
      final lost = [
        if (cash > 0) 'المدفوع نقدًا ${_formatCurrency(cash)}',
        if (goldLines > 0) 'أسطر سداد الذهب ($goldLines)',
      ].join(' و');
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('تغيير السداد إلى «${_settlementModeLabel(mode)}»'),
          content: Text('سيُمسح ما أُدخل: $lost.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('إبقاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('تغيير ومسح'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    _setSettlementMode(mode);
  }

  void _setSettlementMode(_PurchaseSettlementMode mode) {
    if (mode == _settlementMode) return;

    setState(() {
      _settlementMode = mode;

      final mainKarat = _mainKaratFromSettings();
      _selectedGoldPaidKarat = mainKarat;

      if (mode == _PurchaseSettlementMode.partial) {
        _cashPaidController.text = '0.00';
        _clearGoldSettlementLines();
        _goldPaidWeightController.text = '0.000';
      } else if (mode == _PurchaseSettlementMode.barter) {
        _cashPaidController.text = '0.00';
        _clearGoldSettlementLines();
        _goldSettlementLines.add(
          _newGoldSettlementLine(initialWeight: '0.000'),
        );
        _refreshGoldPaidTotalFromLines();
      } else {
        _cashPaidController.text = '0.00';
        _goldPaidWeightController.text = '0.000';
        _clearGoldSettlementLines();
      }

      _refreshGoldPaidTotalFromLines();
    });

    if (mode != _PurchaseSettlementMode.credit && _goldSafeBoxes.isEmpty) {
      _loadGoldSafeBoxes();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) startLiveGoldPrices();
    });
    _selectedSupplierId = widget.supplierId;
    _cashPaidController.text = '0.00';
    _goldPaidWeightController.text = '0.000';
    _loadInvoiceUiSettingsFromPrefs();
    _loadBranches();
    _loadSuppliers();
    _loadCategories();
    _loadGoldPrice();
    _loadPaymentMethods();
    _loadGoldSafeBoxes();
    _loadSettings();
    _applyTotals(_KaratTotals.zero);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isSupplierReturnMode && !_isEditMode) {
        _maybePromptRestoreLocalDraft();
      }
      if (!_isSupplierReturnMode && !_isEditMode && !_isCompletion) startDraftAutosave();

      final originalId = widget.originalInvoiceId;
      if (_isSupplierReturnMode && originalId != null) {
        _loadOriginalInvoiceDetails(originalId);
      }

      if (_isEditMode || _isCompletion) {
        _prefillFromEditData();
      }
    });
  }

  Future<void> _loadInvoiceUiSettingsFromPrefs() async {
    try {
      final settings = await InvoiceUiSettings.load(InvoiceUiContext.purchase);
      if (!mounted) return;
      setState(() {
        _uiLockPriceEdits = settings.lockPriceEdits;
        _uiAutoOpenPrintAfterSave = settings.autoOpenPrintAfterSave;
        _uiPaperSize = settings.paperSize;
      });

      if (!mounted) return;
      _applyCombinedTotals();
    } catch (_) {
      // ignore
    }
  }

  // ADR-060 ف٣ س٤: what the invoice does to the supplier, as the server works
  // it out while the invoice is written -- its preview of the save's own
  // request, asked a moment after the last change. The screen worked it out
  // itself in four places (the save conditions, the partial settlement table,
  // the barter inputs, the summary card). A supplier return keeps its own
  // reading (ADR-059).
  Map<String, dynamic>? _preview;
  String? _previewError;
  bool _previewPending = false;
  String? _previewAsked;
  int _previewSeq = 0;
  Timer? _previewTimer;
  static const _previewDelay = Duration(milliseconds: 350);

  bool get _previewApplies =>
      !_isSupplierReturnMode &&
      _selectedSupplierId != null &&
      _inlineItems.isNotEmpty;

  /// From build: the request the save would send, without its clock; asked
  /// again only when it changed, a moment after the last change.
  void _keepPreviewCurrent() {
    if (!_previewApplies) {
      _previewTimer?.cancel();
      _previewAsked = null;
      _preview = null;
      _previewError = null;
      _previewPending = false;
      return;
    }
    final asked = jsonEncode(_buildInvoicePayload()..remove('date'));
    if (asked == _previewAsked) return;
    _previewAsked = asked;
    _previewPending = true;
    // A later change makes an earlier answer stale: only the latest counts.
    final seq = ++_previewSeq;
    _previewTimer?.cancel();
    _previewTimer = Timer(_previewDelay, () => _askPreview(seq));
  }

  Future<void> _askPreview(int seq) async {
    try {
      final preview = await _api.previewSupplierPurchase(
        _buildInvoicePayload(),
      );
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _preview = preview;
        _previewError = null;
        _previewPending = false;
      });
    } catch (e) {
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _preview = null;
        _previewError = AppFeedback.messageOf(e);
        _previewPending = false;
      });
    }
  }

  /// One of the preview's figures ('invoice', 'paid', 'remaining', 'now',
  /// 'after'): cash and grams at the main karat -- null until the server said
  /// it for the invoice as it stands.
  ({double cash, double goldMain})? _previewFigure(String key) {
    final preview = _preview;
    if (preview == null) return null;
    final figure = preview[key];
    if (figure is! Map) return null;
    double read(Object? v) => (v as num?)?.toDouble() ?? 0.0;
    return (cash: read(figure['cash']), goldMain: read(figure['gold_main']));
  }

  /// The cash the save takes with the invoice -- the server's payment check
  /// (its preview's `payable`, ADR-062): every cash debt it posts on the
  /// supplier, its priced stones and a karat-difference fee among them.
  double? get _previewPayableCash => _previewFigure('payable')?.cash;

  /// The gold the invoice still leaves owed, said at [karat] (the preview's
  /// `remaining.gold_at_karat`: the server's one conversion).
  double? _previewGoldLeftAt(int karat) {
    final remaining = _preview?['remaining'];
    if (remaining is! Map) return null;
    final at = remaining['gold_at_karat'];
    if (at is! Map) return null;
    return (at['$karat'] as num?)?.toDouble();
  }

  bool get _canSettleGoldLeft =>
      _previewApplies &&
      !_previewPending &&
      (_previewFigure('remaining')?.goldMain ?? 0) > kPurchaseGramTolerance;

  /// What the invoice puts on the supplier, what is paid with it and what it
  /// leaves -- the server's preview for a purchase (its last answer, dimmed
  /// while a newer one is asked), the screen's own reading for a supplier
  /// return (ADR-059). Null when the server has not said it, or could not.
  ({double dueCash, double dueGold, double paidGold, double leftCash, double leftGold})?
  _owed() {
    if (!_previewApplies) {
      final dueCash = _cashDueForSupplier();
      final dueGold = _supplierMainEquivalentWeight();
      final paidGold = _goldPaidMainEquivalent();
      return (
        dueCash: dueCash,
        dueGold: dueGold,
        paidGold: paidGold,
        leftCash: _round(dueCash - _cashPaid(), 2),
        leftGold: _round(dueGold - paidGold, 3),
      );
    }
    final invoice = _previewFigure('invoice');
    final paid = _previewFigure('paid');
    final left = _previewFigure('remaining');
    if (invoice == null || paid == null || left == null) return null;
    return (
      dueCash: invoice.cash,
      dueGold: invoice.goldMain,
      paidGold: paid.goldMain,
      leftCash: left.cash,
      leftGold: left.goldMain,
    );
  }

  /// The figures, dimmed while the server works out a newer answer, with what
  /// is happening said: «يُحدَّث…», or why there are none.
  Widget _owedFigures(Widget figures) {
    if (!_previewApplies) return figures;
    final theme = Theme.of(context);
    // The server's words (AppFeedback.messageOf), not the exception's.
    final refusal = _previewError;
    final note = refusal != null
        ? 'تعذّر حساب أثر الفاتورة على المورد من الخادم: $refusal'
        : (_previewPending ? 'يُحدَّث…' : null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedOpacity(
          opacity: _previewPending ? 0.45 : 1,
          duration: const Duration(milliseconds: 150),
          child: figures,
        ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              note,
              key: const Key('purchase-effect-note'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: refusal != null
                    ? theme.colorScheme.error
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  @override
  void dispose() {
    stopDraftAutosave();
    stopLiveGoldPrices();
    _previewTimer?.cancel();
    _cashPaidController.dispose();
    _supplierInvoiceNumberController.dispose();
    _goldPaidWeightController.dispose();
    for (final line in _goldSettlementLines) {
      line.dispose();
    }
    super.dispose();
  }

  Future<void> _loadBranches() async {
    setState(() {
      _isLoadingBranches = true;
      _branchError = null;
    });

    try {
      final raw = await _api.getBranches(activeOnly: true);
      if (!mounted) return;

      final branches = raw
          .whereType<Map>()
          .map((b) => Map<String, dynamic>.from(b))
          .toList();

      setState(() {
        _branches = branches;
        if (_selectedBranchId == null && _branches.length == 1) {
          final id = _parseId(_branches.first['id']);
          if (id != null) _selectedBranchId = id;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _branchError = e.toString();
      });
    }

    if (!mounted) return;
    setState(() {
      _isLoadingBranches = false;
    });
  }

  Future<void> _loadSettings() async {
    Map<String, dynamic>? settings;

    // 1) Prefer cached settings to avoid permission noise
    try {
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString('app_settings');
      if (cached != null && cached.trim().isNotEmpty) {
        final decoded = jsonDecode(cached);
        if (decoded is Map<String, dynamic>) {
          settings = decoded;
        } else if (decoded is Map) {
          settings = Map<String, dynamic>.from(decoded);
        }
      }
    } catch (_) {
      // ignore cache failures
    }

    // 2) Fetch latest only if the user is allowed to read settings
    try {
      if (!mounted) return;
      final auth = context.read<AuthProvider>();
      if (auth.isAuthenticated) {
        settings = await _api.getSettings();
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('app_settings', jsonEncode(settings));
        } catch (_) {
          // ignore caching failures
        }
      }
    } catch (_) {
      // ignore network/auth failures; fallback to cached/defaults
    }

    if (!mounted || settings == null) return;

    final loaded = settings;
    setState(() {
      _employeeGoldSafesEnabled = loaded['employee_gold_safes_enabled'] == true;
      _autoPostInvoices = loaded['auto_post_invoices'] != false;
    });

    final rawMode = settings['manufacturing_wage_mode']
        ?.toString()
        .toLowerCase()
        .trim();
    setState(() {
      _wageMode = rawMode == kWageModeInventory
          ? kWageModeInventory
          : kWageModeExpense;
    });
  }

  Future<void> _loadSuppliers() async {
    setState(() {
      _isLoadingSuppliers = true;
      _supplierError = null;
    });

    try {
      final response = await _api.getSuppliers();
      if (!mounted) return;

      final suppliers = response
          .whereType<Map<String, dynamic>>()
          .map((supplier) {
            final normalized = Map<String, dynamic>.from(supplier);
            normalized['id'] = _parseId(supplier['id']);
            return normalized;
          })
          .where((supplier) => supplier['id'] != null)
          .toList();

      suppliers.sort(
        (a, b) => ((a['name'] ?? '') as String).compareTo(
          (b['name'] ?? '') as String,
        ),
      );

      final int? initialId = _selectedSupplierId ?? widget.supplierId;
      final bool hasInitial =
          initialId != null &&
          suppliers.any((supplier) => supplier['id'] == initialId);

      final int? resolvedId;
      if (hasInitial) {
        resolvedId = initialId;
      } else if (suppliers.length == 1) {
        resolvedId = suppliers.first['id'] as int?;
      } else {
        resolvedId = null;
      }

      setState(() {
        _suppliers = suppliers;
        _selectedSupplierId = resolvedId;
        // The supplier's tax number is now known: its VAT default may apply.
        _applyCombinedTotals();
      });

      _applySupplierDefaultSafeBoxSelections();
    } catch (e) {
      if (!mounted) return;
      AppFeedback.error(context, e);
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingSuppliers = false;
        });
      }
    }
  }

  Future<void> _loadCategories() async {
    setState(() {
      _isLoadingCategories = true;
      _categoriesError = null;
    });

    try {
      final response = await _api.getCategories();
      if (!mounted) return;

      final categories =
          response
              .whereType<Map<String, dynamic>>()
              .map(Category.fromJson)
              .toList()
            ..sort((a, b) => a.name.compareTo(b.name));

      setState(() {
        _categories = categories;
      });
    } catch (e) {
      if (!mounted) return;
      final message = 'فشل تحميل التصنيفات: ${AppFeedback.messageOf(e)}';
      setState(() {
        _categoriesError = message;
      });
      AppFeedback.error(context, e, title: 'فشل تحميل التصنيفات');
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingCategories = false;
        });
      }
    }
  }

  Future<void> _loadPaymentMethods() async {
    try {
      // The methods set for this invoice type (PAY-TYPES-1).
      final methods = await _api.getActivePaymentMethods(
        invoiceType: _isSupplierReturnMode ? 'مرتجع شراء (مورد)' : 'شراء',
      );
      if (!mounted) return;

      final normalizedMethods = methods
          .whereType<Map<String, dynamic>>()
          .map<Map<String, dynamic>>((method) {
            final map = Map<String, dynamic>.from(method);
            final id = _parseInt(map['id']);
            final commission = _toDouble(map['commission_rate']);
            final settlement = _parseInt(map['settlement_days']) ?? 0;
            final displayOrder = _parseInt(map['display_order']) ?? 999;

            return {
              ...map,
              'id': id,
              'commission_rate': commission,
              'settlement_days': settlement,
              'display_order': displayOrder,
            };
          })
          .where((method) => method['id'] != null)
          .toList();

      normalizedMethods.sort((a, b) {
        final aOrder = a['display_order'] as int;
        final bOrder = b['display_order'] as int;
        return aOrder.compareTo(bOrder);
      });

      setState(() {
        _paymentMethods = normalizedMethods;

        if (_paymentMethods.isNotEmpty) {
          final defaultMethod = _paymentMethods.firstWhere(
            (m) => (m['name'] ?? '').toString().trim() == 'نقداً',
            orElse: () => _paymentMethods.first,
          );
          _selectedPaymentMethodId = defaultMethod['id'] as int?;
        } else {
          _selectedPaymentMethodId = null;
        }

        // قم بإعادة تعيين الخزائن قبل تحميلها من جديد
        _safeBoxes = [];
        _selectedSafeBoxId = null;
      });

      if (_selectedPaymentMethodId != null) {
        await _loadSafeBoxesForPaymentMethod(_selectedPaymentMethodId!);
      } else {
        await _loadDefaultSafeBox();
      }
    } catch (e) {
      debugPrint('فشل تحميل وسائل الدفع: $e');
    }
  }

  Future<void> _loadSafeBoxesForPaymentMethod(int paymentMethodId) async {
    try {
      final method = _paymentMethods.firstWhere(
        (m) => m['id'] == paymentMethodId,
        orElse: () => {},
      );

      if (method.isEmpty) return;

      final paymentType = method['payment_type'] as String?;
      if (paymentType == null) return;

      final allBoxes = await _api.getSafeBoxes();

      // Discard this response if the user has since switched to a different
      // payment method while we were waiting on the network -- otherwise an
      // earlier, slower-to-resolve call can overwrite the safe box chosen for
      // whatever method is now actually selected, routing the GL entry to
      // the wrong account.
      if (!mounted || _selectedPaymentMethodId != paymentMethodId) return;

      List<SafeBoxModel> boxes;

      switch (paymentType) {
        case 'cash':
          boxes = allBoxes.where((box) => box.safeType == 'cash').toList();
          break;
        case 'bank_transfer':
        case 'check':
          boxes = allBoxes.where((box) => box.safeType == 'bank').toList();
          break;
        default:
          boxes = allBoxes
              .where(
                (box) =>
                    box.safeType == 'cash' ||
                    box.safeType == 'bank' ||
                    box.safeType == 'clearing',
              )
              .toList();
      }

      if (!mounted) return;

      if (boxes.isEmpty) {
        await _loadDefaultSafeBox();
        return;
      }

      setState(() {
        _safeBoxes = boxes;
        SafeBoxModel picked;
        final clearingBoxes = _safeBoxes
            .where((box) => (box.safeType).toLowerCase() == 'clearing')
            .toList();
        if (clearingBoxes.isNotEmpty && paymentType != 'cash') {
          picked = clearingBoxes.firstWhere(
            (box) => box.isDefault == true,
            orElse: () => clearingBoxes.first,
          );
        } else {
          picked = _safeBoxes.firstWhere(
            (box) => box.isDefault == true,
            orElse: () => _safeBoxes.first,
          );
        }

        _selectedSafeBoxId = picked.id;
      });
    } catch (e) {
      debugPrint('فشل تحميل الخزائن: $e');
    }
  }

  Future<void> _loadDefaultSafeBox() async {
    try {
      final boxes = await _api.getSafeBoxes();
      final cashBoxes = boxes.where((box) => box.safeType == 'cash').toList();

      if (!mounted) return;

      setState(() {
        _safeBoxes = cashBoxes;
        if (cashBoxes.isNotEmpty) {
          final defaultBox = cashBoxes.firstWhere(
            (box) => box.isDefault == true,
            orElse: () => cashBoxes.first,
          );
          _selectedSafeBoxId = defaultBox.id;
        }
      });
    } catch (e) {
      debugPrint('فشل تحميل الخزائن: $e');
    }
  }

  Future<void> _loadGoldPrice() async {
    try {
      final price = await _api.getGoldPrice();
      if (!mounted) return;

      final enriched = Map<String, dynamic>.from(price);
      final prices = GoldPrices.fromResponse(price);
      for (final k in const [24, 22, 21, 18]) {
        enriched['price_${k}k'] = prices.of(k);
      }

      setState(() {
        _goldPrice = enriched;
        _goldPrices = prices;
        _applyCombinedTotals();
      });
      showLiveGoldPrice(price);
    } catch (e) {
      if (!mounted) return;
      AppFeedback.error(context, e);
    }
  }

  Future<void> _openAddSupplierDialog() async {
    final result = await Navigator.push<bool?>(
      context,
      MaterialPageRoute(
        builder: (_) => AddSupplierScreen(
          api: _api,
          onSupplierSaved: (saved) {
            if (!mounted) return;
            final normalized = Map<String, dynamic>.from(saved);
            normalized['id'] = _parseId(saved['id']);
            final supplierId = normalized['id'] as int?;
            if (supplierId == null) return;

            setState(() {
              _suppliers.removeWhere(
                (supplier) => _parseId(supplier['id']) == supplierId,
              );
              _suppliers.add(normalized);
              _suppliers.sort(
                (a, b) => ((a['name'] ?? '') as String).compareTo(
                  (b['name'] ?? '') as String,
                ),
              );
              _selectedSupplierId = supplierId;
              _supplierError = null;
              _vatChoice = null;
              _applyCombinedTotals();
            });

            _applySupplierDefaultSafeBoxSelections();
          },
        ),
      ),
    );

    if (result == true) {
      debugPrint('Supplier added via AddSupplierScreen (purchase)');
    }
  }

  int? _parseId(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString());
  }

  String? _selectedSupplierName() {
    final selectedId = _selectedSupplierId;
    if (selectedId == null) return null;
    for (final s in _suppliers) {
      if (_parseId(s['id']) == selectedId) {
        final name = (s['name'] ?? '').toString().trim();
        return name.isEmpty ? null : name;
      }
    }
    return null;
  }

  Future<void> _pickSupplier() async {
    if (_isLoadingSuppliers) return;
    // The list as the server has it now: a supplier added on another
    // device is there, with no «تحديث قائمة الموردين» (9 Nov 2026).
    await _loadSuppliers();
    if (!mounted || _suppliers.isEmpty) return;

    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => PartyPickerDialog(
        title: 'اختيار مورد',
        items: _suppliers,
        selectedId: _selectedSupplierId,
        emptyText: 'لا يوجد مورد مطابق',
      ),
    );

    if (selected == null) return;
    final id = _parseId(selected['id']);
    if (id == null) return;

    setState(() {
      _selectedSupplierId = id;
      _supplierError = null;
      // A new supplier: the VAT decision starts again from its tax number.
      _vatChoice = null;
      _applyCombinedTotals();
      // في وضع المرتجع: إعادة تعيين الفاتورة الأصلية عند تغيير المورد
      if (_isSupplierReturnMode) {
        _selectedOriginalInvoice = null;
        _inlineItems = [];
        _applyTotals(_KaratTotals.zero);
      }
    });

    _applySupplierDefaultSafeBoxSelections();
  }

  int? _parseInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString());
  }

  double _toDouble(dynamic value) {
    if (value == null) return 0.0;
    if (value is double) return value;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString()) ?? 0.0;
  }

  double _resolveGoldPrice(double karat) => _goldPrices.of(karat);

  /// A line's VAT: computed, never typed, on the values the line carries --
  /// the manual ones when priced by hand -- as the server checks it
  /// (tax_policy_mismatch). One reading for the line and its dialog.
  ({double goldTax, double wageTax}) _lineVat({
    required double vatRate,
    required bool goldTaxed,
    required double goldValue,
    required double wageCash,
  }) => (
    goldTax: goldTaxed && goldValue > 0 ? goldValue * vatRate : 0.0,
    wageTax: wageCash > 0 ? wageCash * vatRate : 0.0,
  );

  _KaratLineSnapshot _snapshotFor(PurchaseKaratLine line) {
    final pricePerGram = _resolveGoldPrice(line.karat);
    final autoGoldValue = line.weightGrams * pricePerGram;
    final autoWageCash = line.weightGrams * line.wagePerGram;

    final vatRate = _vatRateFromSettings();
    final exemptKarats = _vatExemptKaratsFromSettings();
    final karatInt = line.karat.round();
    final isGoldVatExempt = exemptKarats.contains(karatInt);

    final goldValue = autoGoldValue;
    final wageCash = autoWageCash;
    final vat = _lineVat(
      vatRate: vatRate,
      goldTaxed: _applyVatOnGold && !isGoldVatExempt,
      goldValue: goldValue,
      wageCash: wageCash,
    );
    final goldTax = vat.goldTax;
    final wageTax = vat.wageTax;

    return _KaratLineSnapshot(
      line: line,
      pricePerGram: pricePerGram,
      weight: line.weightGrams,
      goldValue: goldValue,
      wageCash: wageCash,
      goldTax: goldTax,
      wageTax: wageTax,
    );
  }

  _KaratTotals _calculateTotals(List<PurchaseKaratLine> lines) {
    double totalWeight = 0;
    double goldSubtotal = 0;
    double wageSubtotal = 0;
    double goldTaxTotal = 0;
    double wageTaxTotal = 0;

    for (final line in lines) {
      final snapshot = _snapshotFor(line);
      totalWeight += snapshot.weight;
      goldSubtotal += snapshot.goldValue;
      wageSubtotal += snapshot.wageCash;
      goldTaxTotal += snapshot.goldTax;
      wageTaxTotal += snapshot.wageTax;
    }

    return _KaratTotals(
      totalWeight: totalWeight,
      goldSubtotal: goldSubtotal,
      wageSubtotal: wageSubtotal,
      goldTaxTotal: goldTaxTotal,
      wageTaxTotal: wageTaxTotal,
    );
  }

  List<PurchaseKaratLine> _derivedInlineKaratLines(
    List<PurchaseInlineItem>? items,
  ) {
    final source = items ?? _inlineItems;
    return source
        .map(
          // The gold on the line's gold (ت4); the wage as before, on the
          // weight entered -- kept whole over the gold.
          (item) => PurchaseKaratLine(
            karat: item.karat,
            weightGrams: item.goldWeight,
            wagePerGram: item.goldWeight > 0
                ? item.weightGrams * item.wagePerGram / item.goldWeight
                : item.wagePerGram,
          ),
        )
        .toList();
  }

  void _applyCombinedTotals({List<PurchaseInlineItem>? inlineItems}) {
    _applyTotals(_calculateTotals(_derivedInlineKaratLines(inlineItems)));
  }

  void _applyTotals(_KaratTotals totals) {
    _totalWeight = _round(totals.totalWeight, 3);
    _goldSubtotal = _round(totals.goldSubtotal, 2);
    _wageSubtotal = _round(totals.wageSubtotal, 2);
    _goldTaxTotal = _round(totals.goldTaxTotal, 2);
    _wageTaxTotal = _round(totals.wageTaxTotal, 2);
    _stonesSubtotal = _round(
      _inlineItems
          .where((i) => i.pricedStones)
          .fold(0.0, (sum, i) => sum + _round(i.stonesValue, 2)),
      2,
    );
    _stonesTaxTotal = _round(_stonesSubtotal * _vatRateFromSettings(), 2);
    _subtotal = _round(_goldSubtotal + _wageSubtotal + _stonesSubtotal, 2);
    _taxTotal = _round(_goldTaxTotal + _wageTaxTotal + _stonesTaxTotal, 2);
    _grandTotal = _round(_subtotal + _taxTotal, 2);
  }

  void _updateInlineItems(List<PurchaseInlineItem> items) {
    setState(() {
      _inlineItems = items;
      _applyCombinedTotals(inlineItems: items);
    });
  }

  void _addEnteredItem(PurchaseItemEntry entry) {
    _updateInlineItems([
      ..._inlineItems,
      PurchaseInlineItem(
        name: entry.name,
        karat: entry.karat.toDouble(),
        weightGrams: entry.weight,
        wagePerGram: entry.wagePerGram,
        // A category, never an item (8 Nov 2026): the piece on receiving.
        category: entry.categoryName,
        categoryId: entry.categoryId,
        entryType: PurchaseInlineEntryType.category,
      ),
    ]);
  }

  void _setInlineItem(int index, PurchaseInlineItem item) {
    final updated = [..._inlineItems];
    updated[index] = item;
    _updateInlineItems(updated);
  }

  Future<void> _addInlineItemsBulk() async {
    final result = await _showInlineBulkDialog();
    if (result == null || result.weights.isEmpty) return;

    final newItems = result.weights
        .map(
          (weight) => PurchaseInlineItem(
            name: result.name,
            karat: result.karat,
            weightGrams: weight,
            wagePerGram: result.wagePerGram,
            description: result.description,
            itemCode: result.itemCode,
            barcode: result.barcode,
            category: result.category,
            categoryId: result.categoryId,
            entryType: result.entryType,
          ),
        )
        .toList();

    _updateInlineItems([..._inlineItems, ...newItems]);

    if (!mounted) return;
    final totalWeight = newItems.fold<double>(
      0,
      (sum, item) => sum + item.weightGrams,
    );
    AppFeedback.success(context, 'تمت إضافة ${newItems.length} وزناً (${_formatWeight(totalWeight)}) للصنف ${result.name}');
  }

  Future<void> _editInlineItem(int index) async {
    final existing = _inlineItems[index];
    final item = await _showInlineItemDialog(existing: existing);
    if (item == null) return;

    final updated = [..._inlineItems];
    updated[index] = item;
    _updateInlineItems(updated);
  }

  void _removeInlineItem(int index) {
    final removed = _inlineItems[index];
    _updateInlineItems([..._inlineItems]..removeAt(index));
    AppFeedback.info(
      context,
      'حُذف «${removed.name}»',
      action: (
        label: 'تراجع',
        onPressed: () {
            if (!mounted) return;
            final at = math.min(index, _inlineItems.length);
            _updateInlineItems([..._inlineItems]..insert(at, removed));
        },
      ),
    );
  }

  Map<String, double> _aggregateInlineWeightByKarat() {
    final Map<String, double> summary = {};
    for (final item in _inlineItems) {
      final key = _normalizeKaratKey(item.karat);
      summary[key] = (summary[key] ?? 0) + item.goldWeight;
    }
    return summary;
  }

  double get _inlineTotalWeight =>
      _inlineItems.fold(0.0, (sum, item) => sum + item.goldWeight);

  double get _inlineTotalWage => _inlineItems.fold(
    0.0,
    (sum, item) => sum + (item.weightGrams * item.wagePerGram),
  );

  String _normalizeKaratKey(double karat) {
    if (karat.isNaN || !karat.isFinite) return '0';
    final rounded = karat.round();
    if ((karat - rounded).abs() < 0.0001) {
      return rounded.toString();
    }
    return _round(karat, 2).toString();
  }

  double _round(double value, int fractionDigits) {
    final double mod = math.pow(10.0, fractionDigits).toDouble();
    return (value * mod).round() / mod;
  }

  String _formatCurrency(double value) =>
      '${formatAmount(value)} ${context.read<SettingsProvider>().currencySymbolText}';

  String _formatWeight(double value) => '${formatGrams(value)} جم';

  /// The one answer the save button and the status read: ready only when the
  /// server would take the invoice as it stands (utils/purchase_readiness.dart).
  PurchaseReadiness _readiness() {
    final settings = context.read<SettingsProvider>();
    final goldLines = _goldSettlementLines.map((line) {
      final box = _findGoldSafeBoxById(line.safeBoxId);
      final fixed = box?.karat;
      final karat = _effectiveGoldSettlementLineKarat(line);
      return PurchaseGoldLineFacts(
        safeId: line.safeBoxId,
        karat: karat,
        weight: _goldSettlementLineWeight(line),
        safeFixedKarat: (fixed != null && {18, 21, 22, 24}.contains(fixed))
            ? fixed
            : null,
        safeHolds: _goldSafeHolds(box, karat),
      );
    }).toList();

    return purchaseReadiness(
      PurchaseReadinessFacts(
        branchChosen: _selectedBranchId != null,
        supplierChosen: _selectedSupplierId != null,
        goldPriceKnown: _toDouble(_goldPrice?['price_24k']) > 0,
        items: _inlineItems
            .map(
              (item) => PurchaseItemFacts(
                weight: item.weightGrams,
                maxWeight: item.maxWeightGrams,
                // a supplier's purchase line is a category (8 Nov 2026)
                hasCategory: _isSupplierReturnMode || item.categoryId != null,
              ),
            )
            .toList(),
        editsHeldWeightLines: _editsHeldWeightLines,
        settlement: switch (_settlementMode) {
          _PurchaseSettlementMode.credit => PurchaseSettlement.credit,
          _PurchaseSettlementMode.barter => PurchaseSettlement.barter,
          _PurchaseSettlementMode.partial => PurchaseSettlement.partial,
        },
        cashDue: _previewApplies
            ? (_previewPayableCash ?? 0.0)
            : _cashDueForSupplier(),
        cashPaid: _cashPaid(),
        paymentMethodsAvailable: _paymentMethods.isNotEmpty,
        paymentMethodChosen: _selectedPaymentMethodId != null,
        allowPartialPayments: settings.allowPartialInvoicePayments,
        goldLines: goldLines,
        goldSafesAvailable: _goldSafeBoxes.isNotEmpty,
        forcedGoldSafeId: _employeeGoldSafesEnabled
            ? _employeeGoldSafeId
            : null,
        autoPostInvoices: _autoPostInvoices,
        effectPending: _previewApplies && _previewPending,
        cashDueKnown: !_previewApplies || _previewPayableCash != null,
        goldLeftMain: _previewApplies
            ? _previewFigure('remaining')?.goldMain
            : null,
      ),
      formatCash: _formatCurrency,
    );
  }

  /// Marks the field that blocks the save and brings its section into view.
  void _revealProblem(PurchaseReadiness readiness) {
    setState(() {
      if (readiness.target == PurchaseReadinessTarget.branch) {
        _branchError = readiness.message;
      }
      if (readiness.target == PurchaseReadinessTarget.supplier) {
        _supplierError = readiness.message;
      }
    });
    final key = switch (readiness.target) {
      PurchaseReadinessTarget.branch ||
      PurchaseReadinessTarget.supplier => _supplierSectionKey,
      PurchaseReadinessTarget.goldPrice => null, // in the app bar, in view
      PurchaseReadinessTarget.item => _itemsSectionKey,
      PurchaseReadinessTarget.cashPaid ||
      PurchaseReadinessTarget.paymentMethod ||
      PurchaseReadinessTarget.goldLine => _paymentSectionKey,
      PurchaseReadinessTarget.none => null,
    };
    final target = key?.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 250),
        alignment: 0.1,
      );
    }
  }

  Map<String, dynamic> _buildInvoicePayload() {
    final inlineItemsPayload = _inlineItems
        .map((item) => item.toPayload())
        .toList();
    final inlineWeights = _aggregateInlineWeightByKarat();
    final weightByKarat = _aggregateInlineWeightByKarat();
    final supplierGoldLines = weightByKarat.entries
        .map(
          (entry) => {
            'karat': double.tryParse(entry.key) ?? 0,
            'weight': _round(entry.value, 3),
          },
        )
        .toList();

    final paidCash = _settlementMode == _PurchaseSettlementMode.partial
        ? _cashPaid()
        : 0.0;
    final paidGoldWeight = _isGoldSettlementContext
        ? _goldSettlementLinesTotalMainEquivalent()
        : 0.0;

    String settlementMethod;
    if (_settlementMode == _PurchaseSettlementMode.credit) {
      settlementMethod = 'credit';
    } else if (_settlementMode == _PurchaseSettlementMode.barter) {
      settlementMethod = 'barter';
    } else {
      settlementMethod = 'partial';
    }

    final payload = <String, dynamic>{
      'branch_id': _selectedBranchId,
      'supplier_id': _selectedSupplierId,
      if (!_isSupplierReturnMode &&
          _supplierInvoiceNumberController.text.trim().isNotEmpty)
        'supplier_invoice_number': _supplierInvoiceNumberController.text.trim(),
      'invoice_type': _isSupplierReturnMode ? 'مرتجع شراء (مورد)' : 'شراء',
      'date': DateTime.now().toIso8601String(),
      'total': _round(_grandTotal, 2),
      'total_cost': _round(_subtotal, 2),
      'total_tax': _round(_taxTotal, 2),
      'total_weight': _round(_totalWeight, 3),
      'gold_type': 'new',
      'gold_subtotal': _round(_goldSubtotal, 2),
      'wage_subtotal': _round(_wageSubtotal, 2),
      'gold_tax_total': _round(_goldTaxTotal, 2),
      'wage_tax_total': _round(_wageTaxTotal, 2),
      // Only with stones priced by the carat (ت4): a purchase without them
      // sends what it always sent.
      if (_stonesSubtotal > 0) 'stones_subtotal': _round(_stonesSubtotal, 2),
      if (_stonesSubtotal > 0) 'stones_tax_total': _round(_stonesTaxTotal, 2),
      'apply_gold_tax': _vatApplied && _applyVatOnGold,
      'vat_applied': _vatApplied,
      'items': inlineItemsPayload,
      'supplier_gold_lines': supplierGoldLines,
      'supplier_gold_weights': weightByKarat.map(
        (key, value) => MapEntry(key, _round(value, 3)),
      ),
      'manufacturing_wage_cash': _round(_wageSubtotal, 2),
      'wage_cash': _round(_wageSubtotal, 2),
      'valuation_cash_total': _round(_goldSubtotal, 2),
      'gold_tax': _round(_goldTaxTotal, 2),
      'wage_tax': _round(_wageTaxTotal, 2),
      'settlement_method': settlementMethod,
      'valuation': {
        'cash_total': _round(_goldSubtotal, 2),
        'weight_by_karat': weightByKarat.map(
          (key, value) => MapEntry(key, _round(value, 3)),
        ),
        'wage_total': _round(_wageSubtotal, 2),
      },
      if (_inlineItems.isNotEmpty) ...{
        'inline_items_summary': {
          'count': _inlineItems.length,
          'total_weight': _round(_inlineTotalWeight, 3),
          'total_wage_cash': _round(_inlineTotalWage, 2),
        },
        'inline_items_weight_by_karat': inlineWeights.map(
          (key, value) => MapEntry(key, _round(value, 3)),
        ),
      },
    };

    if (_isSupplierReturnMode) {
      final originalId = _parseId(_selectedOriginalInvoice?['id']);
      if (originalId != null) {
        payload['original_invoice_id'] = originalId;
      }
    }

    // Gold settled with items and manual weights together is never sent: the
    // server refuses it (payload_conflict_weight_sources) and readiness says so
    // on the screen. Items are not dropped silently.

    // Invoice drafts are not supported.

    // Cash settlement (جزئي): use payments[] so backend can support partial cash.
    if (_settlementMode == _PurchaseSettlementMode.partial &&
        paidCash > 0 &&
        _selectedPaymentMethodId != null) {
      payload['payments'] = [
        {
          'payment_method_id': _selectedPaymentMethodId,
          'amount': _round(paidCash, 2),
          if (_selectedSafeBoxId != null) 'safe_box_id': _selectedSafeBoxId,
        },
      ];
      payload['amount_paid'] = _round(paidCash, 2);
    } else {
      payload['amount_paid'] = 0.0;
    }

    // Gold settlement (مقايضة/جزئي): post one row per (safe, karat).
    if (paidGoldWeight > 0) {
      final Map<String, double> bySafeAndKarat = {};
      final Map<String, int> safeIdByKey = {};
      final Map<String, int> karatByKey = {};
      for (final line in _goldSettlementLines) {
        final safeId = line.safeBoxId;
        if (safeId == null) continue;
        final karat = _effectiveGoldSettlementLineKarat(line);
        final weight = _toDouble(
          normalizeNumber(line.weightController.text).trim(),
        );
        if (weight <= 0) continue;

        final key = '${safeId}_$karat';
        safeIdByKey[key] = safeId;
        karatByKey[key] = karat;
        bySafeAndKarat[key] = (bySafeAndKarat[key] ?? 0) + weight;
      }

      payload['gold_settlements'] = bySafeAndKarat.entries
          .map((e) {
            final safeId = safeIdByKey[e.key];
            final karat = karatByKey[e.key];
            if (safeId == null || karat == null) return null;
            return {
              'safe_box_id': safeId,
              'karat': karat,
              'weight': _round(e.value, 3),
            };
          })
          .whereType<Map<String, dynamic>>()
          .toList();
    }

    // Invoice-level cash SafeBox preference (fallback server-side).
    // Only attach this when we're actually paying cash.
    if (_settlementMode == _PurchaseSettlementMode.partial &&
        paidCash > 0 &&
        _selectedSafeBoxId != null) {
      payload['safe_box_id'] = _selectedSafeBoxId;
    }

    // عمولة / رسوم فرق العيار — مجمّع من سطور التسوية
    double karatDiffEarnTotal = 0.0;
    double karatDiffPayTotal = 0.0;
    for (final line in _goldSettlementLines) {
      final w = _goldSettlementLineWeight(line);
      if (w <= 0 || line.commissionDirection.isEmpty) continue;
      final amount = _round(w * line.commissionPerGram, 2);
      if (line.commissionDirection == 'earn') karatDiffEarnTotal += amount;
      if (line.commissionDirection == 'pay') karatDiffPayTotal += amount;
    }
    if (karatDiffEarnTotal > 0) {
      payload['karat_diff_earn_total'] = _round(karatDiffEarnTotal, 2);
    }
    if (karatDiffPayTotal > 0) {
      payload['karat_diff_pay_total'] = _round(karatDiffPayTotal, 2);
    }

    return payload;
  }

  /// One save at a time, from the press to the server's answer.
  Future<void> _saveInvoice() async {
    if (_saveFlowOpen) return;
    final readiness = _readiness();
    if (!readiness.isReady) {
      _revealProblem(readiness);
      return;
    }

    setState(() {
      _saveFlowOpen = true;
    });

    try {
      final shouldProceed = await _showPreSaveInvoiceSummary();
      if (!shouldProceed || !mounted) return;

      setState(() {
        _isSavingInvoice = true;
      });

      final payload = _buildInvoicePayload();
      final response = _isCompletion
          ? (await _api.completeReceipt(widget.completeReceiptId!, payload))['invoice']
                    as Map<String, dynamic>? ??
                const {}
          : _isEditMode
          ? await _api.updateUnpostedInvoice(widget.editInvoiceId!, payload)
          : await _api.addInvoice(payload);

      if (!mounted) return;

      final invoiceForPrint = Map<String, dynamic>.from(response);

      try {
        final supplier = _suppliers.firstWhere(
          (s) => s['id'] == _selectedSupplierId,
        );
        invoiceForPrint['supplier_name'] ??=
            supplier['name'] ?? supplier['supplier_name'];
        invoiceForPrint['supplier_phone'] ??=
            supplier['phone'] ?? supplier['supplier_phone'];
      } catch (_) {
        // ignore
      }

      final settingsProvider = Provider.of<SettingsProvider>(
        context,
        listen: false,
      );
      final currency = settingsProvider.currencySymbolText;
      // What the server saved (ADR-060 ف٠): its number, what was paid, and
      // its payment state -- the dialog said the total and the weight alone.
      final facts = InvoiceSavedFacts.of(invoiceForPrint);
      final shouldPrint = _uiAutoOpenPrintAfterSave
          ? 'print'
          : switch (await showInvoiceSaved(
              context,
              InvoiceSaved(
                title: _isSupplierReturnMode
                    ? 'حُفظ مرتجع الشراء'
                    : 'حُفظت فاتورة ${_kind.label}',
                facts: facts,
                currency: currency,
                partyLabel: 'المورد',
                party: '${invoiceForPrint['supplier_name'] ?? ''}'.trim(),
              ),
            )) {
              InvoiceSavedAction.print => 'print',
              InvoiceSavedAction.share => 'share',
              InvoiceSavedAction.view => 'view',
              InvoiceSavedAction.newInvoice => 'new_invoice',
              InvoiceSavedAction.done => 'done',
            };

      if (!mounted) return;
      if (shouldPrint == 'print') {
        try {
          await printInvoiceDirect(
            context: context,
            invoice: invoiceForPrint,
            paperSize: _uiPaperSize,
            isArabic: true,
          );
        } catch (e) {
          if (!mounted) return;
          AppFeedback.error(context, e);
        }
      } else if (shouldPrint == 'share') {
        try {
          await shareInvoicePdf(
            context: context,
            invoice: invoiceForPrint,
            paperSize: _uiPaperSize,
            isArabic: true,
          );
        } catch (e) {
          if (!mounted) return;
          AppFeedback.error(context, e);
        }
      }

      if (!mounted) return;
      if (_isEditMode || _isCompletion) {
        Navigator.pop(context, true);
      } else if (shouldPrint == 'new_invoice') {
        await _clearLocalDraft();
        _resetAfterSave();
      } else if (shouldPrint == 'view' && invoiceForPrint['id'] is int) {
        await _clearLocalDraft();
        // «عرض الفاتورة» (ADR-060 ف٢): its sheet in the invoices list.
        if (mounted) openSavedInvoice(context, invoiceForPrint['id'] as int);
      } else {
        await _clearLocalDraft();
        // 'done' or null → return to home
        if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
      }
    } catch (e) {
      if (!mounted) return;
      AppFeedback.error(context, e);
    } finally {
      if (mounted) {
        setState(() {
          _isSavingInvoice = false;
          _saveFlowOpen = false;
        });
      }
    }
  }

  String _settlementModeLabel(_PurchaseSettlementMode mode) {
    switch (mode) {
      case _PurchaseSettlementMode.credit:
        return 'آجل';
      case _PurchaseSettlementMode.barter:
        return 'سداد ذهب';
      case _PurchaseSettlementMode.partial:
        return 'نقد وذهب';
    }
  }

  String _fmtMoney(double value) => formatAmount(value);

  Future<bool> _showPreSaveInvoiceSummary() async {
    if (!mounted) return false;
    final supplierId = _selectedSupplierId;
    if (supplierId == null) return true;

    // Invoice summary (based on current UI state)
    final totalWeight = _round(_totalWeight, 3);
    final grandTotal = _round(_grandTotal, 2);

    final mainKarat = _mainKaratFromSettings();
    final currency = Provider.of<SettingsProvider>(
      context,
      listen: false,
    ).currencySymbolText;
    String cash(double v) => '${_fmtMoney(v)} $currency';
    // What the user entered as paid now (an input, not a working-out).
    final paidCash = _cashPaid();

    double? currentCashBalance;
    double? currentGoldBalanceMain;
    double? projectedCashBalance;
    double? projectedGoldBalanceMain;
    String? statementError;
    // What the save does to what we owe: said in the supplier's box, not
    // among the warnings (ADR-060 ف١).
    final effectLines = <String>[];

    if (_isSupplierReturnMode) {
      // A supplier return keeps its own entry (ADR-059) and this reading.
      final dueCash = _cashDueForSupplier();
      final netCashDue = _round(dueCash - paidCash, 2);

      final dueGoldMain = _supplierMainEquivalentWeight();
      final paidGoldMain = _goldPaidMainEquivalent();
      final netGoldDueMain = _round(dueGoldMain - paidGoldMain, 3);

      Map<String, dynamic>? supplierStatement;
      try {
        supplierStatement = await _api.getSupplierStatement(supplierId);
      } catch (e) {
        statementError = AppFeedback.messageOf(e);
      }

      if (supplierStatement != null) {
        try {
          currentCashBalance = _toDouble(
            normalizeNumber('${supplierStatement['closing_balance_cash'] ?? 0}'),
          );
          currentGoldBalanceMain = _toDouble(
            normalizeNumber(
              '${supplierStatement['closing_balance_gold_normalized'] ?? 0}',
            ),
          );

          // A return takes from what we owe.
          projectedCashBalance = _round(currentCashBalance + netCashDue, 2);
          projectedGoldBalanceMain = _round(
            currentGoldBalanceMain + netGoldDueMain,
            3,
          );
        } catch (_) {
          // Keep balances null if parsing fails.
        }
      }
      if (netCashDue.abs() > 0.01) {
        effectLines.add(
          supplierCashEffect(netCashDue, isReturn: true, formatCash: cash),
        );
      }
      if (netGoldDueMain.abs() > 0.001) {
        effectLines.add(
          supplierGoldEffect(netGoldDueMain, isReturn: true, mainKarat: mainKarat),
        );
      }
    } else {
      // A purchase: the server's preview -- the save's own request, read as the
      // save reads it (ADR-060 ف٣ س٣). The screen worked it out itself.
      try {
        final preview = await _api.previewSupplierPurchase(
          _buildInvoicePayload(),
        );
        double figure(Object? v) => (v as num?)?.toDouble() ?? 0.0;
        final now = Map<String, dynamic>.from(preview['now'] as Map);
        final after = Map<String, dynamic>.from(preview['after'] as Map);
        currentCashBalance = figure(now['cash']);
        currentGoldBalanceMain = figure(now['gold_main']);
        projectedCashBalance = figure(after['cash']);
        projectedGoldBalanceMain = figure(after['gold_main']);
        // Debit minus credit: a fall is more owed to the supplier, a rise less.
        final cashMoves = _round(projectedCashBalance - currentCashBalance, 2);
        final goldMoves = _round(
          projectedGoldBalanceMain - currentGoldBalanceMain,
          3,
        );
        if (cashMoves.abs() > 0.01) {
          effectLines.add(
            supplierCashEffect(
              cashMoves,
              isReturn: cashMoves > 0,
              formatCash: cash,
            ),
          );
        }
        if (goldMoves.abs() > 0.001) {
          effectLines.add(
            supplierGoldEffect(
              goldMoves,
              isReturn: goldMoves > 0,
              mainKarat: mainKarat,
            ),
          );
        }
      } catch (e) {
        statementError = AppFeedback.messageOf(e);
      }
      if (!mounted) return false;
    }

    String supplierName = '';
    try {
      final supplier = _suppliers.firstWhere((s) => s['id'] == supplierId);
      supplierName = (supplier['name'] ?? supplier['supplier_name'] ?? '')
          .toString();
    } catch (_) {
      supplierName = '';
    }

    final notices = <String>[];
    // An exception to the supplier's usual VAT is seen, not missed (PURCHASE-VAT-1).
    if (!_vatApplied && _supplierHasTaxNumber) {
      notices.add('بلا ضريبة، والمورد له رقم ضريبي');
    } else if (_vatApplied && !_supplierHasTaxNumber) {
      notices.add('بضريبة، والمورد ليس له رقم ضريبي');
    }
    if (statementError != null) {
      notices.add(
        _isSupplierReturnMode
            ? 'تعذر جلب الرصيد الحالي من السيرفر. سيتم المتابعة بدون عرض رصيد تفصيلي.'
            : 'تعذّر حساب أثر الفاتورة على المورد من الخادم: $statementError',
      );
    }
    final gp24k = (_goldPrice?['price_24k'] as num?)?.toDouble() ?? 0.0;
    if (totalWeight > 0 && gp24k > 0 && grandTotal > 0) {
      final pricePerGram = grandTotal / totalWeight;
      if (pricePerGram > gp24k * 2) {
        notices.add(
          '⚠️ سعر الجرام المحسوب ${formatAmount(pricePerGram, decimals: 0)} $currency أعلى بكثير من سعر السوق'
          ' (${formatAmount(gp24k, decimals: 0)} $currency/جم). تأكد من صحة المبلغ والوزن.',
        );
      } else if (pricePerGram < gp24k * 0.15) {
        notices.add(
          '⚠️ سعر الجرام المحسوب ${formatAmount(pricePerGram, decimals: 0)} $currency أقل بكثير من سعر السوق'
          ' (${formatAmount(gp24k, decimals: 0)} $currency/جم). تأكد من صحة المبلغ والوزن.',
        );
      }
    }

    String branch = '';
    for (final b in _branches) {
      if ('${b['id']}' == '$_selectedBranchId') branch = '${b['name'] ?? ''}';
    }
    // ADR-060 ف١: read as a receipt; a supplier's purchase adds what the save
    // does to what we owe them. Its gold is paid in gold: the lines say
    // their wage.
    return showInvoiceReview(
      context,
      InvoiceReview(
        title: 'مراجعة فاتورة ${_kind.label}',
        subtitle: [
          if (supplierName.isNotEmpty) supplierName,
          if (branch.isNotEmpty) branch,
          _vatApplied ? 'بضريبة' : 'بلا ضريبة',
        ].join(' · '),
        icon: Icons.inventory_rounded,
        tone: AppSemanticColors.of(context).invoice(_kind),
        currency: currency,
        amountLabel: 'الأجرة',
        notices: [for (final n in notices) InvoiceReviewNotice(n)],
        lines: [
          for (final item in _inlineItems)
            InvoiceReviewLine(
              name: item.name,
              karat: item.karat.round(),
              weight: item.goldWeight,
              amount: item.weightGrams * item.wagePerGram,
            ),
        ],
        tax: _taxTotal > 0 ? _taxTotal : null,
        total: grandTotal,
        payments: [
          if (_selectedPaymentMethodId != null && paidCash > 0.01)
            InvoiceReviewAmount(
              _paymentMethods
                      .where((m) => m['id'] == _selectedPaymentMethodId)
                      .map<String>((m) => m['name']?.toString() ?? 'مدفوع')
                      .firstOrNull ??
                  'مدفوع',
              paidCash,
            ),
        ],
        facts: [('التسوية', _settlementModeLabel(_settlementMode))],
        effectsTitle: 'ما علينا للمورد',
        effectsSaid: effectLines,
        effects: [
          if (currentCashBalance != null && projectedCashBalance != null)
            InvoiceReviewEffect(
              label: 'نقد',
              now: supplierCashPosition(currentCashBalance, formatCash: cash),
              after: supplierCashPosition(projectedCashBalance, formatCash: cash),
            ),
          if (currentGoldBalanceMain != null && projectedGoldBalanceMain != null)
            InvoiceReviewEffect(
              label: 'ذهب بعيار $mainKarat',
              now: supplierGoldPosition(
                currentGoldBalanceMain,
                mainKarat: mainKarat,
              ),
              after: supplierGoldPosition(
                projectedGoldBalanceMain,
                mainKarat: mainKarat,
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    context.watch<SettingsProvider>();

    final size = MediaQuery.of(context).size;
    final isWideLayout = size.width >= 1100;

    _keepPreviewCurrent();
    final readiness = _readiness();

    final leftColumn = <Widget>[
      KeyedSubtree(key: _supplierSectionKey, child: _buildSupplierSection()),
      if (_isSupplierReturnMode) ...[
        const SizedBox(height: 16),
        _buildOriginalInvoiceSection(),
      ],
      const SizedBox(height: 24),
      KeyedSubtree(key: _itemsSectionKey, child: _buildInlineItemsSection()),
      const SizedBox(height: 24),
      KeyedSubtree(key: _paymentSectionKey, child: _buildPaymentSection()),
    ];

    // The gold price is in the app bar; its card said it a second time.
    final rightColumn = <Widget>[
      _buildSummaryCard(),
      const SizedBox(height: 24),
      _buildWagePostingModeCard(),
    ];

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: AppDocumentShortcuts(
        onSave: _saveInvoice,
        child: _buildScaffold(
          readiness,
          isWideLayout,
          leftColumn,
          rightColumn,
        ),
      ),
    );
  }

  /// What this invoice is: said by the bar's color, the title and the review.
  InvoiceKind get _kind =>
      _isSupplierReturnMode ? InvoiceKind.returned : InvoiceKind.purchase;

  Widget _buildScaffold(
    PurchaseReadiness readiness,
    bool isWideLayout,
    List<Widget> leftColumn,
    List<Widget> rightColumn,
  ) {
    final invoiceBar = AppSemanticColors.invoiceBar(context, _kind);
    return Scaffold(
      bottomNavigationBar: _buildFooter(readiness),
      appBar: AppBar(
        backgroundColor: invoiceBar.background,
        foregroundColor: invoiceBar.foreground,
        iconTheme: IconThemeData(color: invoiceBar.foreground),
        title: Text(
          _isSupplierReturnMode
              ? 'مرتجع شراء (مورد)'
              : (_isCompletion
                    ? 'استكمال فاتورة الاستلام'
                    : _isEditMode
                    ? 'تعديل فاتورة شراء'
                    : 'فاتورة شراء جديدة'),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(26.0),
          child: Builder(
            builder: (context) {
              final mk = _mainKaratFromSettings();
              return InvoicePriceStrip(
                ounce: _stripPrices,
                karats: _stripPrices,
                mainKarat: mk,
                market: liveMarket,
                foreground: invoiceBar.foreground,
                background: _cs.shadow.withValues(alpha: 0.20),
                unit: context.read<SettingsProvider>().buildText(
                  '${context.read<SettingsProvider>().currencySymbolText}/جم',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(color: invoiceBar.foreground.withValues(alpha: 0.7)),
                ),
              );
            },
          ),
        ),
        actions: invoiceBarActions(
          context,
          user: Consumer<AuthProvider>(
            builder: (context, auth, _) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: invoiceBar.foreground.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.person_outline,
                      size: 14,
                      color: invoiceBar.foreground,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      auth.fullName,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: invoiceBar.foreground, fontWeight: FontWeight.w600,),
                    ),
                  ],
                ),
              ),
            ),
          ),
          fold: [
          IconButton(
            tooltip: 'تحديث سعر الذهب',
            icon: const Icon(Icons.refresh),
            onPressed: _loadGoldPrice,
          ),
          IconButton(
            tooltip: 'إعدادات الفاتورة',
            icon: const Icon(Icons.settings),
            onPressed: () async {
              await InvoiceSettingsSheet.show(
                context,
                contextType: InvoiceUiContext.purchase,
                supportsVatToggle: false,
                supportsLockEdits: true,
                supportsAutoOpenPrint: true,
                onChanged: (s) {
                  if (!mounted) return;
                  setState(() {
                    _uiLockPriceEdits = s.lockPriceEdits;
                    _uiAutoOpenPrintAfterSave = s.autoOpenPrintAfterSave;
                    _uiPaperSize = s.paperSize;
                  });
                  _applyCombinedTotals();
                },
              );
            },
          ),
          ],
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isWideLayout)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 7,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: leftColumn,
                      ),
                    ),
                    const SizedBox(width: 24),
                    Expanded(
                      flex: 4,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: rightColumn,
                      ),
                    ),
                  ],
                )
              else ...[
                ...leftColumn,
                const SizedBox(height: 24),
                ...rightColumn,
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSupplierSection() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final hasOriginalInvoice = _selectedOriginalInvoice != null;
    final lockedByReturn = (_isSupplierReturnMode && hasOriginalInvoice) || _isCompletion;
    final helperText = lockedByReturn
        ? 'المورد والفرع يتم تحديدهما تلقائياً من الفاتورة الأصلية.'
        : (_isSupplierReturnMode
              ? 'اختيار الفاتورة الأصلية اختياري. إذا كانت الفاتورة قديمة يمكنك إدخال المورد والفرع يدوياً.'
              : 'اختر المورد أو أضف مورداً جديداً قبل متابعة إدخال الأوزان.');

    return Card(
      elevation: isDark ? 2 : 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      shadowColor: _cs.shadow.withValues(alpha: isDark ? 0.25 : 0.08),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CardHeaderRow(
              crossAxisAlignment: CrossAxisAlignment.start,
              lead: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colorScheme.primary.withValues(
                      alpha: isDark ? 0.18 : 0.12,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.handshake_outlined,
                    color: colorScheme.primary,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'بيانات المورد',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(helperText, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
              ],
              actions: [
                const SizedBox(width: 12),
                if (_isLoadingSuppliers)
                  const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                if (!_isLoadingSuppliers && !lockedByReturn) ...[
                  const SizedBox(width: 12),
                  FilledButton.tonalIcon(
                    onPressed: _openAddSupplierDialog,
                    icon: const Icon(Icons.person_add_alt_1),
                    label: const Text('مورد جديد'),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 20),
            if (_isLoadingBranches)
              const LinearProgressIndicator(minHeight: 2)
            else
              DropdownButtonFormField<int>(
                initialValue: _selectedBranchId,
                items: _branches
                    .map((branch) {
                      final id = _parseId(branch['id']);
                      if (id == null) return null;
                      final name = (branch['name'] ?? 'فرع').toString();
                      return DropdownMenuItem<int>(
                        value: id,
                        child: Text(name),
                      );
                    })
                    .whereType<DropdownMenuItem<int>>()
                    .toList(),
                decoration: InputDecoration(
                  labelText: 'اختر الفرع',
                  border: const OutlineInputBorder(),
                  prefixIcon: Icon(
                    Icons.account_tree,
                    color: colorScheme.primary,
                  ),
                  errorText: _branchError,
                ),
                dropdownColor: theme.cardColor,
                icon: Icon(Icons.arrow_drop_down, color: colorScheme.primary),
                onChanged: lockedByReturn
                    ? null
                    : (value) {
                        setState(() {
                          _selectedBranchId = value;
                          _branchError = null;
                        });
                      },
              ),
            const SizedBox(height: 16),
            SearchablePickerField(
              labelText: 'اختر المورد',
              valueText: _selectedSupplierName(),
              hintText: lockedByReturn
                  ? (hasOriginalInvoice
                        ? 'تم تحديد المورد من الفاتورة الأصلية'
                        : 'اختياري: اختر فاتورة أصلية')
                  : 'اضغط للبحث والاختيار',
              errorText: _supplierError,
              prefixIcon: Icons.store_mall_directory,
              enabled: !lockedByReturn && _suppliers.isNotEmpty,
              onTap: lockedByReturn ? null : _pickSupplier,
            ),
            if (!_isSupplierReturnMode) ...[
              const SizedBox(height: 16),
              TextField(
                key: const Key('purchase-supplier-invoice-number'),
                controller: _supplierInvoiceNumberController,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'رقم فاتورة المورد (اختياري)',
                  helperText: 'لا يتكرّر للمورد نفسه',
                  prefixIcon: Icon(Icons.receipt_long_outlined),
                  border: OutlineInputBorder(),
                ),
              ),
            ],
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildOriginalInvoiceSection() {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'اختياري: اختر الفاتورة الأصلية لربط المرتجع تلقائياً. إذا كانت الفاتورة قديمة يمكنك تركها فارغة.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        OriginalInvoiceSelector(
          api: _api,
          invoiceType: 'شراء',
          supplierId: _selectedSupplierId,
          selectedInvoice: _selectedOriginalInvoice,
          onInvoiceSelected: _onOriginalInvoiceSelected,
        ),
        if (_isLoadingOriginalInvoiceDetails)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        if (_originalInvoiceDetailsError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _originalInvoiceDetailsError!,
              style: theme.textTheme.bodySmall?.copyWith(color: _cs.error),
            ),
          ),
      ],
    );
  }

  void _onOriginalInvoiceSelected(Map<String, dynamic> invoice) {
    final id = _parseId(invoice['id']);
    if (id == null) return;
    setState(() {
      _selectedOriginalInvoice = invoice;
      _originalInvoiceDetailsError = null;
    });
    _loadOriginalInvoiceDetails(id);
  }

  Future<void> _loadOriginalInvoiceDetails(int invoiceId) async {
    if (!_isSupplierReturnMode) return;

    setState(() {
      _isLoadingOriginalInvoiceDetails = true;
      _originalInvoiceDetailsError = null;
      _inlineItems = [];
      _applyTotals(_KaratTotals.zero);
    });

    try {
      final details = await _api.getInvoiceById(invoiceId);
      if (!mounted) return;

      final merged = {...?_selectedOriginalInvoice, ...details};

      final supplierId = _parseId(merged['supplier_id']);
      // Its branch, or the one chosen here when it has none: 41 of 224 supplier
      // purchases on the 22 Nov copy have none, and their returns would not load
      // (the owner, 23 Nov 2026) -- the server never asked for one.
      final branchId = _parseId(merged['branch_id']) ?? _selectedBranchId;
      if (supplierId == null) {
        setState(() {
          _selectedOriginalInvoice = merged;
          _originalInvoiceDetailsError = 'تعذر تحميل بيانات الفاتورة الأصلية: لا مورد لها.';
        });
        return;
      }

      final items = (merged['items'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>()
          .toList();

      final coded = ((await _api.getInvoiceCodedLines(invoiceId))['lines'] as Map?) ?? const {};
      if (!mounted) return;
      final returnable = <PurchaseInlineItem>[];
      final mapped = _mapOriginalInvoiceItemsToReturnInlineItems(
        items,
        coded: {for (final e in coded.entries) '${e.key}': Map<String, dynamic>.from(e.value as Map)},
        piecesOut: returnable,
      );

      setState(() {
        _selectedOriginalInvoice = merged;
        _selectedSupplierId = supplierId;
        _selectedBranchId = branchId;
        // A return mirrors its original's VAT decision.
        final originalVat = merged['vat_applied'];
        _vatChoice = originalVat is bool
            ? originalVat
            : _toDouble(merged['total_tax']) > 0;
        _supplierError = null;
        _branchError = null;
        _inlineItems = mapped;
        _returnablePieces = returnable;
        _returnScanTurn++;
        _applyCombinedTotals(inlineItems: mapped);
      });

      _applySupplierDefaultSafeBoxSelections(onlyWhenEmpty: true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _originalInvoiceDetailsError =
            'خطأ في تحميل تفاصيل الفاتورة: ${AppFeedback.messageOf(e)}';
      });
      AppFeedback.error(context, e);
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingOriginalInvoiceDetails = false;
        });
      }
    }
  }

  List<PurchaseInlineItem> _mapOriginalInvoiceItemsToReturnInlineItems(
    List<Map<String, dynamic>> items, {
    Map<String, Map<String, dynamic>> coded = const {},
    List<PurchaseInlineItem>? piecesOut,
  }) {
    final result = <PurchaseInlineItem>[];

    for (final item in items) {
      final origItemId = _parseId(item['id']);
      if (origItemId == null) continue;

      final rawQty = _parseId(item['quantity']);
      final quantity = (rawQty == null || rawQty <= 0) ? 1 : rawQty;

      final weightPerUnit = _toDouble(
        item['weight'] ?? item['weight_grams'] ?? item['total_weight'],
      );

      final karatRaw = item['karat'] ?? 21;
      final karat = _toDouble(karatRaw);

      // An invoice item's `wage` is the wage a gram, as the server keeps it
      // (weight × wage = the purchase's wages). It was taken as the line's
      // whole wage and divided by its weight: the return's line said the wage
      // a gram as its wage (12.75 for 72.22 g, not 920.81).
      var wagePerGram = _toDouble(
        item['manufacturing_wage_per_gram'] ?? item['wage_per_gram'] ?? item['wage'],
      );
      if (wagePerGram <= 0 && weightPerUnit > 0) {
        final wageTotal = _toDouble(item['wage_total']);
        if (wageTotal > 0) wagePerGram = wageTotal / weightPerUnit;
      }

      final name = (item['name'] ?? item['item_name'] ?? 'صنف').toString();
      final categoryName = (item['category'] ?? item['category_name'])
          ?.toString();
      final categoryId = _parseId(item['category_id']);
      final description = item['description']?.toString();

      final hasStones = item['has_stones'] == true;
      final stonesWeight = _toDouble(item['stones_weight']);
      final stonesValue = _toDouble(item['stones_value']);

      // A coded line goes back by its pieces in the stock, each whole, and its
      // rest under no piece (the owner, 18 Nov 2026; the server's law).
      final pieces = coded['$origItemId'];
      if (pieces != null) {
        final line = PurchaseInlineItem(
          name: name,
          karat: karat <= 0 ? context.read<SettingsProvider>().mainKarat.toDouble() : karat,
          weightGrams: 0,
          wagePerGram: wagePerGram,
          category: categoryName,
          categoryId: categoryId,
          entryType: PurchaseInlineEntryType.item,
          originalInvoiceItemId: origItemId,
        );
        for (final p in (pieces['pieces'] as List? ?? const []).whereType<Map>()) {
          final grams = _toDouble(p['weight']);
          // offered to the scan, not on the return until scanned
          (piecesOut ?? result).add(PurchaseInlineItem(
            name: line.name, karat: line.karat, weightGrams: grams, wagePerGram: wagePerGram,
            category: categoryName, categoryId: categoryId, entryType: PurchaseInlineEntryType.item,
            originalInvoiceItemId: origItemId, maxWeightGrams: grams,
            itemCode: p['item_code']?.toString(), pieceId: _parseId(p['id']),
          ));
        }
        final rest = _toDouble(pieces['rest']);
        if (rest > 0.0005) {
          result.add(line.copyWith(weightGrams: rest, maxWeightGrams: rest));
        }
        continue;
      }

      for (int i = 0; i < quantity; i++) {
        result.add(
          PurchaseInlineItem(
            name: name,
            karat: karat <= 0
                ? context.read<SettingsProvider>().mainKarat.toDouble()
                : karat,
            weightGrams: weightPerUnit,
            wagePerGram: wagePerGram,
            description: (description == null || description.trim().isEmpty)
                ? null
                : description.trim(),
            category: categoryName,
            categoryId: categoryId,
            hasStones: hasStones,
            stonesWeight: hasStones ? stonesWeight : 0,
            stonesValue: hasStones ? stonesValue : 0,
            entryType: PurchaseInlineEntryType.item,
            originalInvoiceItemId: origItemId,
            maxWeightGrams: weightPerUnit > 0 ? weightPerUnit : null,
          ),
        );
      }
    }

    return result;
  }

  Widget _buildPaymentSection() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Card(
      elevation: isDark ? 2 : 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      shadowColor: _cs.shadow.withValues(alpha: isDark ? 0.25 : 0.08),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'الدفع',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'آجل: لا يُدفع شيء الآن. سداد ذهب: ذهب من خزائننا. نقد وذهب: نقد أو ذهب أو كلاهما، كله أو بعضه.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            const Text(
              'طريقة السداد',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),
            ToggleButtons(
              isSelected: [
                _settlementMode == _PurchaseSettlementMode.credit,
                _settlementMode == _PurchaseSettlementMode.barter,
                _settlementMode == _PurchaseSettlementMode.partial,
              ],
              borderRadius: BorderRadius.circular(12),
              onPressed: (index) => _requestSettlementMode(
                const [
                  _PurchaseSettlementMode.credit,
                  _PurchaseSettlementMode.barter,
                  _PurchaseSettlementMode.partial,
                ][index],
              ),
              children: [
                for (final mode in _PurchaseSettlementMode.values)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(_settlementModeLabel(mode)),
                  ),
              ],
            ),

            if (_settlementMode == _PurchaseSettlementMode.partial) ...[
              const SizedBox(height: 16),
              _buildPartialSettlementMiniTable(),
              // How the cash is paid, asked once there is cash to pay.
              if (_cashPaid() > 0 && _paymentMethods.isNotEmpty) ...[
                const SizedBox(height: 16),
                DropdownButtonFormField<int>(
                  initialValue: _selectedPaymentMethodId,
                  decoration: InputDecoration(
                    labelText: 'وسيلة الدفع',
                    border: const OutlineInputBorder(),
                    prefixIcon: Icon(Icons.payment, color: colorScheme.primary),
                  ),
                  dropdownColor: theme.cardColor,
                  icon: Icon(Icons.arrow_drop_down, color: colorScheme.primary),
                  items: _paymentMethods
                      .map(
                        (method) => DropdownMenuItem<int>(
                          value: method['id'] as int,
                          child: Text(method['name']?.toString() ?? 'بدون اسم'),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    setState(() {
                      _selectedPaymentMethodId = value;
                    });
                    if (value != null) {
                      _loadSafeBoxesForPaymentMethod(value);
                    }
                  },
                ),
              ],
            ],

            if (_settlementMode == _PurchaseSettlementMode.barter) ...[
              const SizedBox(height: 16),
              _buildBarterSettlementInputs(),
            ],

            if (_settlementMode == _PurchaseSettlementMode.partial &&
                _safeBoxes.isNotEmpty &&
                _cashPaid() > 0) ...[
              const SizedBox(height: 16),
              Builder(
                builder: (context) {
                  final safeBoxesWithIds = _safeBoxes
                      .where((box) => box.id != null)
                      .toList();
                  final uniqueSafeBoxesWithIds = <SafeBoxModel>[];
                  final seenSafeBoxIds = <int>{};
                  for (final box in safeBoxesWithIds) {
                    final id = box.id;
                    if (id != null && seenSafeBoxIds.add(id)) {
                      uniqueSafeBoxesWithIds.add(box);
                    }
                  }

                  final maxSafeBoxNameWidth =
                      (MediaQuery.sizeOf(context).width * 0.45).clamp(
                        160.0,
                        420.0,
                      );

                  final safeBoxValue =
                      (_selectedSafeBoxId != null &&
                          uniqueSafeBoxesWithIds.any(
                            (box) => box.id == _selectedSafeBoxId,
                          ))
                      ? _selectedSafeBoxId
                      : null;

                  // The method's one safe, already chosen: said, not asked.
                  if (uniqueSafeBoxesWithIds.length == 1 &&
                      safeBoxValue != null) {
                    final only = uniqueSafeBoxesWithIds.single;
                    return Row(
                      key: const Key('purchase-cash-safe-only'),
                      children: [
                        Icon(only.icon, color: only.typeColor, size: 18),
                        const SizedBox(width: 8),
                        Expanded(child: Text('تُدفع من: ${only.name}')),
                      ],
                    );
                  }
                  return DropdownButtonFormField<int>(
                    initialValue: safeBoxValue,
                    decoration: const InputDecoration(
                      labelText: 'الخزينة المستخدمة للدفع',
                      border: OutlineInputBorder(),
                    ),
                    items: uniqueSafeBoxesWithIds
                        .map(
                          (box) => DropdownMenuItem<int>(
                            value: box.id!,
                            child: Row(
                              children: [
                                Icon(box.icon, color: box.typeColor, size: 18),
                                const SizedBox(width: 8),
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: maxSafeBoxNameWidth,
                                  ),
                                  child: Text(
                                    box.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      setState(() {
                        _selectedSafeBoxId = value;
                      });
                    },
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPartialSettlementMiniTable() {
    // The server's (ADR-060 ف٣ س٤); «—» while it has not said it.
    final owed = _owed();
    final paidCash = _cashPaid();
    String money(double? v) => v == null ? '—' : _formatCurrency(v);
    String grams(double? v) => v == null ? '—' : _formatWeight(v);
    final dueCash = owed?.dueCash;
    // The cash the save takes with it (the server's payment check).
    final payable = _previewApplies ? _previewPayableCash : dueCash;
    final dueGoldMain = owed?.dueGold;
    final remainingCash = owed?.leftCash ?? 0.0;
    final remainingGold = owed?.leftGold ?? 0.0;

    final theme = Theme.of(context);
    final paidColor = theme.colorScheme.tertiary;
    final remainingColor = theme.colorScheme.error;

    Widget headerCell(String text) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        child: Text(
          text,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
      );
    }

    Widget valueCell(String text, {Color? color, FontWeight? fontWeight}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        child: context.read<SettingsProvider>().buildText(
          text,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: color,
            fontWeight: fontWeight,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'تفاصيل السداد',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 10),
        _owedFigures(Table(
          columnWidths: const {
            0: FlexColumnWidth(1.2),
            1: FlexColumnWidth(1.0),
            2: FlexColumnWidth(1.6),
            3: FlexColumnWidth(1.0),
          },
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          border: TableBorder.all(
            color: theme.dividerColor.withValues(alpha: 0.6),
          ),
          children: [
            TableRow(
              children: [
                headerCell('البند'),
                headerCell('المستحق'),
                headerCell('المدفوع'),
                headerCell('المتبقي'),
              ],
            ),
            TableRow(
              children: [
                valueCell('نقد'),
                valueCell(money(dueCash)),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 6,
                    horizontal: 6,
                  ),
                  child: TextFormField(
                    controller: _cashPaidController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      NormalizeNumberFormatter(),
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                    ],
                    style: TextStyle(
                      color: paidCash > 0 ? paidColor : null,
                      fontWeight: paidCash > 0 ? FontWeight.w700 : null,
                    ),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                      hintText: '0.00',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                valueCell(
                  money(owed?.leftCash),
                  color: remainingCash.abs() > 0.01 ? remainingColor : null,
                  fontWeight: remainingCash.abs() > 0.01
                      ? FontWeight.w800
                      : null,
                ),
              ],
            ),
            TableRow(
              children: [
                valueCell('ذهب (مكافئ)'),
                valueCell(grams(dueGoldMain)),
                // The lines below, as the server adds them up.
                valueCell(
                  grams(owed?.paidGold),
                  color: (owed?.paidGold ?? 0) > 0 ? paidColor : null,
                  fontWeight: (owed?.paidGold ?? 0) > 0
                      ? FontWeight.w700
                      : null,
                ),
                valueCell(
                  grams(owed?.leftGold),
                  color: remainingGold.abs() > 0.0005 ? remainingColor : null,
                  fontWeight: remainingGold.abs() > 0.0005
                      ? FontWeight.w800
                      : null,
                ),
              ],
            ),
          ],
        )),
        if (payable != null && payable > 0 &&
            (payable - paidCash).abs() > kPurchaseCashTolerance)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const Key('purchase-pay-cash-in-full'),
              onPressed: () => setState(() {
                _cashPaidController.text = payable.toStringAsFixed(2);
              }),
              icon: const Icon(Icons.done_all),
              label: Text('ادفع النقد كاملًا (${_formatCurrency(payable)})'),
            ),
          ),
        _buildGoldSettlementsEditor(requiredSettlement: false),
      ],
    );
  }

  Widget _buildBarterSettlementInputs() {
    // The server's (ADR-060 ف٣ س٤); «—» while it has not said it.
    final owed = _owed();
    String grams(double? v) => v == null ? '—' : _formatWeight(v);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'تفاصيل السداد بالذهب',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        _buildGoldSettlementsEditor(requiredSettlement: true),
        const SizedBox(height: 10),
        _owedFigures(
          Text(
            'المستحق (مكافئ): ${grams(owed?.dueGold)} | المدفوع (مكافئ): ${grams(owed?.paidGold)} | المتبقي: ${grams(owed?.leftGold)}',
            key: const Key('purchase-barter-figures'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }

  /// The one summary (PURCHASE-UX-4): what the invoice puts on what we owe
  /// the supplier -- gold in the main karat and cash, not the invoice total,
  /// whose gold value is settled in gold -- then its VAT decision and how its
  /// value is made. It replaces «ملخص الفاتورة» and «مستحقات المورد», which
  /// said the same twice and computed the dues a second time.
  Widget _buildSummaryCard() {
    final theme = Theme.of(context);
    final mainKarat = _mainKaratFromSettings();
    // The server's (ADR-060 ف٣ س٤); «—» while it has not said it.
    final owed = _owed();
    final byKarat = _aggregateInlineWeightByKarat();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _isSupplierReturnMode
                  ? 'يُخصم مما علينا للمورد بهذا المرتجع'
                  : 'علينا للمورد بهذه الفاتورة',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            _owedFigures(
              Wrap(
                key: const Key('purchase-owed-figures'),
                spacing: 12,
                runSpacing: 12,
                children: [
                  _buildMetricTile(
                    icon: Icons.balance,
                    label: 'ذهب (مكافئ عيار $mainKarat)',
                    value: owed == null ? '—' : _formatWeight(owed.dueGold),
                    iconColor: theme.colorScheme.primary,
                  ),
                  _buildMetricTile(
                    icon: Icons.payments_outlined,
                    label: 'نقد (أجور وضريبة)',
                    value: owed == null ? '—' : _formatCurrency(owed.dueCash),
                    iconColor: theme.colorScheme.tertiary,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _buildVatDecision(),
            const Divider(height: 24),
            _buildSummaryRow('الوزن كما استُلم', _formatWeight(_totalWeight)),
            _buildSummaryRow(
              'قيمة الذهب (قبل الضريبة)',
              _formatCurrency(_goldSubtotal),
            ),
            _buildSummaryRow('أجور المصنعية', _formatCurrency(_wageSubtotal)),
            if (_goldTaxTotal > 0)
              _buildSummaryRow(
                'ضريبة على الذهب',
                _formatCurrency(_goldTaxTotal),
              ),
            _buildSummaryRow(
              'ضريبة على الأجور',
              _formatCurrency(_wageTaxTotal),
            ),
            const Divider(),
            _buildSummaryRow(
              'قيمة الفاتورة (ذهب + أجور + ضريبة)',
              _formatCurrency(_grandTotal),
              highlight: true,
            ),
            if (byKarat.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: byKarat.entries
                    .map(
                      (e) => Chip(
                        label: Text(
                          'عيار ${e.key}: ${_formatWeight(e.value)}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    )
                    .toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The invoice's VAT decision, on its face (PURCHASE-VAT-1): it starts from
  /// the supplier's tax number and is changed for this invoice alone.
  Widget _buildVatDecision() {
    final theme = Theme.of(context);
    final followsSupplier = _vatChoice == null;
    final origin = followsSupplier
        ? (_supplierHasTaxNumber
              ? 'حسب المورد: له رقم ضريبي'
              : 'حسب المورد: ليس له رقم ضريبي')
        : 'غُيِّر لهذه الفاتورة';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: true, label: Text('بضريبة')),
            ButtonSegment(value: false, label: Text('بلا ضريبة')),
          ],
          selected: {_vatApplied},
          onSelectionChanged: _uiLockPriceEdits
              ? null
              : (selection) => setState(() {
                  final choice = selection.first;
                  _vatChoice = choice == _supplierHasTaxNumber ? null : choice;
                  _applyCombinedTotals();
                }),
        ),
        const SizedBox(height: 4),
        Text(origin, style: theme.textTheme.bodySmall),
        if (_vatApplied)
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: _applyVatOnGold,
            title: const Text('الضريبة على قيمة الذهب أيضًا'),
            subtitle: Text(
              _applyVatOnGold
                  ? 'على قيمة الذهب وأجور المصنعية.'
                  : 'على أجور المصنعية فقط.',
            ),
            onChanged: _uiLockPriceEdits
                ? null
                : (value) => setState(() {
                    _applyVatOnGold = value;
                    _applyCombinedTotals();
                  }),
          ),
      ],
    );
  }

  /// What the server does with this invoice's wages -- the company's setting,
  /// shown, not chosen here (ADR-039).
  Widget _buildWagePostingModeCard() {
    final theme = Theme.of(context);
    final mode = _wageMode;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('معالجة أجور المصنعية', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              mode == null ? 'تُقرأ من إعدادات الشركة…' : wageModeLabel(mode),
              style: theme.textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            if (mode != null) ...[
              const SizedBox(height: 4),
              Text(wageModeExplanation(mode), style: theme.textTheme.bodySmall),
              const SizedBox(height: 4),
              Text(
                'حسب إعدادات الشركة، وتُغيَّر من شاشة الإعدادات.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMetricTile({
    required IconData icon,
    required String label,
    required String value,
    Color? iconColor,
  }) {
    final theme = Theme.of(context);
    final Color resolvedIconColor =
        iconColor ?? theme.colorScheme.onSurface.withValues(alpha: 0.65);

    return Container(
      constraints: const BoxConstraints(minWidth: 140),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.7)),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 15,
            backgroundColor: resolvedIconColor.withValues(alpha: 0.12),
            child: Icon(icon, color: resolvedIconColor, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.textTheme.bodySmall?.color?.withValues(
                      alpha: 0.75,
                    ),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                context.read<SettingsProvider>().buildText(
                  value,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryRow(
    String label,
    String value, {
    bool highlight = false,
  }) {
    final theme = Theme.of(context);
    final weight = highlight ? FontWeight.bold : FontWeight.normal;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // The label wraps; the amount keeps its line (an iPhone SE cut it, 9 Nov 2026).
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontWeight: weight,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 8),
          context.read<SettingsProvider>().buildText(
            value,
            style: TextStyle(
              fontWeight: weight,
              color: highlight
                  ? AppSemanticColors.of(context).ready.fg
                  : theme.colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  /// A piece scanned for the return: its tag or its printed number, asked of
  /// the server, then found among the original's pieces still in the stock.
  Future<ScanSaid> _scanReturnPiece(String value, {required bool typed}) async {
    String code;
    try {
      final body = ReaderCapture.isTag(value) ? await _api.pieceByTag(value) : await _api.lookupPiece(value);
      code = '${(body['piece'] as Map?)?['item_code'] ?? ''}';
    } catch (e) {
      ScanFeedback.refused();
      return (ok: false, words: AppFeedback.messageOf(e));
    }
    if (!mounted) return (ok: false, words: '');
    if (_inlineItems.any((i) => i.itemCode == code)) {
      ScanFeedback.refused();
      return (ok: false, words: 'القطعة $code مضافة في المرتجع');
    }
    final piece = _returnablePieces.where((p) => p.itemCode == code).firstOrNull;
    if (piece == null) {
      ScanFeedback.refused();
      return (ok: false, words: 'القطعة $code ليست من قطع هذه الفاتورة الباقية في المخزون');
    }
    setState(() {
      _inlineItems = [..._inlineItems, piece];
      _applyCombinedTotals(inlineItems: _inlineItems);
    });
    ScanFeedback.added();
    return (ok: true, words: 'أُضيفت $code · ${formatGrams(piece.weightGrams, decimals: 2)} جم');
  }

  Widget _returnPieceScan() => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: ScanField(
          key: ValueKey('return-scan-$_returnScanTurn'),
          keyBase: 'return-piece-scan',
          label: 'امسح القطعة المرتجعة',
          hint: 'بالقارئ — ${_returnablePieces.length} قطعة من هذه الفاتورة في المخزون',
          onValue: _scanReturnPiece,
        ),
      );

  Widget _buildInlineItemsSection() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasOriginalInvoice = _selectedOriginalInvoice != null;

    // A receipt completed: its lines are the receipt's (ADR-087 §1أ ٣).
    final lockedByReturn = (_isSupplierReturnMode && hasOriginalInvoice) || _isCompletion;

    return Card(
      elevation: isDark ? 1 : 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CardHeaderRow(
              crossAxisAlignment: CrossAxisAlignment.start,
              lead: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'الأصناف داخل الفاتورة',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold,),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _isCompletion
                            ? 'أسطر الاستلام كما استُلمت: اكتب أجرة الجرام لكل سطر. فرق الوزن يُصحَّح من «تصحيح فاتورة»، لا هنا.'
                            : lockedByReturn
                            ? (_returnablePieces.isEmpty
                                ? 'تم تحميل أصناف الفاتورة الأصلية. عدّل الوزن أو احذف السطر لتحديد الأصناف المُرتجعة.'
                                : 'امسح القطع المرتجعة فتُضاف واحدة واحدة. ووزن ما لم يُرمَّز يُعدَّل أو يُحذف سطره.')
                            : (_isSupplierReturnMode
                                  ? 'يمكنك إدخال المرتجع يدوياً، أو اختيار فاتورة أصلية (اختياري) للربط التلقائي.'
                                  : 'اكتب الصنف وأجرته مرة، ثم أوزانه واحدًا بعد الآخر: Enter يضيف السطر.'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
              actions: [
                const SizedBox(width: 12),
                if (!lockedByReturn)
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _addInlineItemsBulk,
                        icon: const Icon(Icons.playlist_add),
                        label: const Text('إضافة عدة أوزان'),
                      ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (_isSupplierReturnMode && _returnablePieces.isNotEmpty) _returnPieceScan(),
            if (!lockedByReturn) ...[
              PurchaseItemEntryRow(
                karats: const [18, 21, 22, 24],
                categories: _categories
                    .where((c) => c.isActive && !c.isScrap && c.id != null)
                    .toList(),
                initialKarat: _mainKaratFromSettings(),
                onAdd: _addEnteredItem,
              ),
              const SizedBox(height: 12),
            ],
            if (_inlineItems.isEmpty)
              _buildInlineItemsEmptyState()
            else ...[
              _buildInlineItemsMetrics(),
              const SizedBox(height: 12),
              _buildInlineWeightChips(),
              const SizedBox(height: 12),
              _buildInlineItemsTable(),
              if (_isCompletion)
                ReceiptPieceSizesPanel(
                  lines: _receiptSizes,
                  onSplit: _splitReceiptLine,
                  onWagePerGram: (index, perGram) =>
                      _setInlineItem(index, _inlineItems[index].copyWith(wagePerGram: perGram)),
                ),
            ],
          ],
        ),
      ),
    );
  }

  /// Anything typed that leaving would lose.
  bool get _hasUnsavedWork =>
      _inlineItems.isNotEmpty ||
      _cashPaid() > 0 ||
      _goldSettlementLines.any((l) => !_isSettlementLineEffectivelyEmpty(l));

  /// Back, the system gesture, the app bar arrow: leave at once when nothing
  /// was entered, otherwise ask -- the invoice is lost with the screen.
  Future<void> _confirmLeave() async {
    if (_saveFlowOpen) return;
    if (!_hasUnsavedWork) {
      Navigator.of(context).pop();
      return;
    }
    final canKeepForLater = !_isSupplierReturnMode && !_isEditMode;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('فاتورة غير محفوظة'),
        content: const Text(
          'في الفاتورة أصناف أو مبالغ لم تُحفظ. ماذا تريد أن تفعل؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop('stay'),
            child: const Text('متابعة التحرير'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop('discard'),
            child: const Text('خروج دون حفظ'),
          ),
          if (canKeepForLater)
            FilledButton(
              onPressed: () => Navigator.of(context).pop('later'),
              child: const Text('إكمال لاحقاً'),
            ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'later') {
      await _completeLater();
    } else if (choice == 'discard') {
      stopDraftAutosave();           // no tick writes it back before the screen goes
      await _clearLocalDraft();      // what was kept as it was written goes too
      if (!mounted) return;
      Navigator.of(context).pop();
    }
  }

  Widget _buildFooter(PurchaseReadiness readiness) {
    final theme = Theme.of(context);
    final phone = AppBreakpoints.isPhone(context);
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: phone ? 12 : 24, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // On a phone the summary is far above: the invoice's
                    // weight and wages are said where the save is (9 Nov 2026).
                    if (phone && _inlineItems.isNotEmpty)
                      Text(
                        '${_formatWeight(_inlineTotalWeight)} · ${_formatCurrency(_inlineTotalWage)}',
                        key: const Key('footer-total'),
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    _buildStatus(readiness, compact: phone),
                  ],
                ),
              ),
              SizedBox(width: phone ? 8 : 16),
              _buildSaveButton(readiness),
            ],
          ),
        ),
      ),
    );
  }

  /// The one state the user reads: green only when the server would take the
  /// invoice as it stands.
  Widget _buildStatus(PurchaseReadiness readiness, {bool compact = false}) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final (IconData icon, Color color, String text) = switch (readiness.kind) {
      PurchaseReadinessKind.ready => (
        Icons.check_circle,
        tones.ready.fg,
        'جاهز للحفظ',
      ),
      PurchaseReadinessKind.notReady => (
        Icons.error_outline,
        tones.blocked.fg,
        'غير جاهز للحفظ — ${readiness.message}',
      ),
      PurchaseReadinessKind.empty => (
        Icons.edit_note,
        theme.colorScheme.onSurfaceVariant,
        readiness.message,
      ),
    };
    return Row(
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: (compact ? theme.textTheme.bodySmall : theme.textTheme.bodyLarge)?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSaveButton(PurchaseReadiness readiness) {
    final label = _isSupplierReturnMode ? 'حفظ المرتجع' : 'حفظ الفاتورة';
    if (_isSavingInvoice) {
      return const FilledButton(
        onPressed: null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 8),
            Text('جارٍ الحفظ…'),
          ],
        ),
      );
    }
    if (readiness.isReady) {
      return FilledButton.icon(
        onPressed: _saveFlowOpen ? null : _saveInvoice,
        icon: const Icon(Icons.check),
        label: Text(label),
      );
    }
    // Grey, not disabled: a press brings the reason into view.
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: readiness.message,
      child: FilledButton.icon(
        onPressed: _saveInvoice,
        style: FilledButton.styleFrom(
          backgroundColor: scheme.surfaceContainerHighest,
          foregroundColor: scheme.onSurfaceVariant,
        ),
        icon: const Icon(Icons.block, size: 18),
        label: Text(label),
      ),
    );
  }

  Widget _buildInlineItemsMetrics() {
    final entries = <Widget>[
      _buildInlineMetricChip('عدد الأصناف', _inlineItems.length.toString()),
      _buildInlineMetricChip('إجمالي الوزن', _formatWeight(_inlineTotalWeight)),
      _buildInlineMetricChip(
        'أجور المصنعية',
        _formatCurrency(_inlineTotalWage),
      ),
    ];

    return Wrap(spacing: 8, runSpacing: 8, children: entries);
  }

  Widget _buildInlineMetricChip(String label, String value) {
    final theme = Theme.of(context);
    // Compact on a phone: the three in a line or two, not one a line (9 Nov 2026).
    final phone = AppBreakpoints.isPhone(context);
    return Chip(
      backgroundColor: theme.colorScheme.primaryContainer.withValues(
        alpha: 0.35,
      ),
      visualDensity: phone ? VisualDensity.compact : null,
      labelStyle: phone ? theme.textTheme.bodySmall : null,
      label: Text('$label: $value'),
    );
  }

  Widget _buildInlineWeightChips() {
    final summary = _aggregateInlineWeightByKarat();
    if (summary.isEmpty) {
      return const SizedBox.shrink();
    }

    final entries = summary.entries.toList()
      ..sort(
        (a, b) => (double.tryParse(a.key) ?? 0).compareTo(
          double.tryParse(b.key) ?? 0,
        ),
      );

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: entries.map((entry) {
        final tone = AppSemanticColors.of(
          context,
        ).karat(double.tryParse(entry.key)?.round() ?? 0);
        return Chip(
          backgroundColor: tone.container,
          label: Text(
            'عيار ${entry.key}: ${_formatWeight(entry.value)}',
            style: TextStyle(color: tone.onContainer),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildInlineItemsEmptyState() {
    return Column(
      children: [
        const SizedBox(height: 16),
        Icon(
          Icons.inventory_outlined,
          size: 64,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        SizedBox(height: 12),
        Text('لا توجد أصناف بعد. اكتبها في السطر أعلاه، أو ألصق عدة أوزان.'),
      ],
    );
  }

  Widget _buildInlineItemsTable() {
    // On a phone each line is a card: every figure in sight, nothing scrolled
    // sideways off the screen (the owner, 9 Nov 2026). Its cells are the
    // table's own -- the same keys, the same edits.
    if (AppBreakpoints.isPhone(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int index = 0; index < _inlineItems.length; index++)
            _buildInlineItemCard(_inlineItems[index], index),
        ],
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingRowHeight: 44,
        dataRowMinHeight: 56,
        dataRowMaxHeight: 120,
        columnSpacing: 20,
        columns: const [
          DataColumn(label: Text('الصنف')),
          DataColumn(label: Text('العيار')),
          DataColumn(label: Text('الوزن (جم)')),
          DataColumn(label: Text('أجرة/جرام')),
          DataColumn(label: Text('أجور كلية')),
          DataColumn(label: Text('أحجار')),
          DataColumn(label: Text('ملاحظات')),
          DataColumn(label: Text('إجراءات')),
        ],
        rows: [
          for (int index = 0; index < _inlineItems.length; index++)
            _buildInlineItemRow(_inlineItems[index], index),
        ],
      ),
    );
  }

  int? _categoryIdForName(String? name) {
    if (name == null || name.isEmpty) return null;
    try {
      return _categories.firstWhere((category) => category.name == name).id;
    } catch (_) {
      return null;
    }
  }

  List<DropdownMenuItem<String?>> _buildCategoryDropdownItems({
    double? karat,
  }) {
    final items = <DropdownMenuItem<String?>>[
      const DropdownMenuItem<String?>(value: null, child: Text('بدون تصنيف')),
    ];

    for (final category in _categories) {
      // In a purchase: what the server takes -- active, not scrap, of the
      // line's karat (8 Nov 2026).
      if (!_isSupplierReturnMode &&
          (!category.isActive ||
              category.isScrap ||
              (karat != null &&
                  double.tryParse(category.karat ?? '') != null &&
                  double.tryParse(category.karat!) != karat))) {
        continue;
      }
      items.add(
        DropdownMenuItem<String?>(
          value: category.name,
          child: Text(category.name),
        ),
      );
    }

    return items;
  }

  /// A line's category, found by typing (the owner, 9 Nov 2026: «فاتورة شراء
  /// لا تدعم البحث في قائمة التصنيفات مثل فاتورة البيع») -- the dialogs' list
  /// as it was (_buildCategoryDropdownItems: the karat's, active, not scrap),
  /// «بدون تصنيف» first when the category may be left out.
  Widget _categoryPicker({
    required double? karat,
    required String? selectedName,
    required bool required,
    required ValueChanged<String?> onChanged,
  }) {
    final names = [
      for (final item in _buildCategoryDropdownItems(karat: karat))
        if (item.value != null) item.value!,
    ];
    final index = selectedName == null ? -1 : names.indexOf(selectedName);
    return TypeToPickField(
      items: [
        if (!required) {'id': -1, 'name': 'بدون تصنيف'},
        for (var i = 0; i < names.length; i++) {'id': i, 'name': names[i]},
      ],
      selectedId: index >= 0 ? index : (required ? null : -1),
      labelOf: (c) => '${c['name'] ?? ''}',
      labelText: required ? 'التصنيف (مطلوب)' : 'التصنيف (اختياري)',
      hintText: 'اكتب للبحث أو اختر',
      helperText: _categoriesError ??
          (_categories.isEmpty ? 'لا توجد تصنيفات متاحة حالياً.' : null),
      prefixIcon: Icons.category_outlined,
      enabled: !_isLoadingCategories,
      onSelected: (c) => onChanged(c['id'] == -1 ? null : '${c['name']}'),
    );
  }

  Widget _lineTitle(PurchaseInlineItem item) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Text(item.name, style: const TextStyle(fontWeight: FontWeight.bold)),
      if (item.entryType == PurchaseInlineEntryType.category)
        Text('نوع: تصنيف فقط', style: Theme.of(context).textTheme.bodySmall),
      if (item.category?.isNotEmpty ?? false)
        Text('تصنيف: ${item.category}', style: Theme.of(context).textTheme.bodySmall),
      if (item.pieceId != null)
        Text('القطعة ${item.itemCode ?? ''} تُرجَع كاملة', style: Theme.of(context).textTheme.bodySmall)
      else if (item.entryType == PurchaseInlineEntryType.item && (item.itemCode?.isNotEmpty ?? false))
        Text('كود: ${item.itemCode}', style: Theme.of(context).textTheme.bodySmall),
      if (item.entryType == PurchaseInlineEntryType.item && (item.barcode?.isNotEmpty ?? false))
        Text('باركود: ${item.barcode}', style: Theme.of(context).textTheme.bodySmall),
    ],
  );

  Widget _lineWeightCell(PurchaseInlineItem item, int index) => (_isCompletion || item.pieceId != null)
      // the weight received, read: a difference is the receipt's correction
      ? Text(
          formatAmount(item.weightGrams, decimals: 3),
          key: ValueKey('weight-$index'),
          textDirection: TextDirection.ltr,
        )
      : InlineNumberCell(
          key: ValueKey('weight-$index'),
          value: item.weightGrams,
          fractionDigits: 3,
          allowZero: false,
          label: 'الوزن',
          onChanged: (v) => _setInlineItem(index, item.copyWith(weightGrams: v)),
        );

  Widget _lineWageCell(PurchaseInlineItem item, int index) => InlineNumberCell(
    key: ValueKey('wage-$index'),
    value: item.wagePerGram,
    fractionDigits: 2,
    label: 'الأجرة',
    onChanged: (v) => _setInlineItem(index, item.copyWith(wagePerGram: v)),
  );

  // The line's wage, written whole when so given -- bullion's -- is divided
  // by its weight: the wage is per gram, always (the owner, 9 Nov 2026;
  // ADR-087 §6).
  Widget _lineWageTotalCell(PurchaseInlineItem item, int index) => item.weightGrams > 0
      ? InlineNumberCell(
          key: ValueKey('wage-total-$index'),
          value: item.weightGrams * item.wagePerGram,
          fractionDigits: 2,
          label: 'أجرة السطر',
          onChanged: (v) => _setInlineItem(index, item.copyWith(wagePerGram: v / item.weightGrams)),
        )
      : Text(formatAmount((item.weightGrams * item.wagePerGram)));

  Widget _lineActions(int index) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      // A receipt's lines are not edited nor removed while its invoice is
      // completed: a difference is the receipt's correction.
      if (!_isCompletion) ...[
        // a piece goes back whole: removed when it stays, never edited
        if (_inlineItems[index].pieceId == null)
          IconButton(
            icon: const Icon(Icons.tune),
            tooltip: 'تفاصيل',
            onPressed: () => _editInlineItem(index),
          ),
        IconButton(
          icon: Icon(Icons.delete, color: _cs.error),
          tooltip: 'حذف',
          onPressed: () => _removeInlineItem(index),
        ),
      ],
    ],
  );

  DataRow _buildInlineItemRow(PurchaseInlineItem item, int index) {
    return DataRow(
      cells: [
        DataCell(_lineTitle(item)),
        DataCell(Text(formatAmount(item.karat, decimals: 0))),
        DataCell(_lineWeightCell(item, index)),
        DataCell(_lineWageCell(item, index)),
        DataCell(_lineWageTotalCell(item, index)),
        DataCell(Text(item.hasStones ? 'نعم' : '-')),
        DataCell(
          item.description == null || item.description!.isEmpty
              ? const Text('-')
              : Tooltip(
                  message: item.description!,
                  child: Text(
                    item.description!,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  ),
                ),
        ),
        DataCell(_lineActions(index)),
      ],
    );
  }

  /// A line on a phone: what the table's row says, every figure in sight.
  Widget _buildInlineItemCard(PurchaseInlineItem item, int index) {
    final theme = Theme.of(context);
    Widget figure(String label, Widget cell) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          cell,
        ],
      ),
    );
    return Card(
      key: ValueKey('purchase-line-card-$index'),
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _lineTitle(item)),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Chip(
                    label: Text('عيار ${formatAmount(item.karat, decimals: 0)}'),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                _lineActions(index),
              ],
            ),
            if (item.hasStones || (item.description?.isNotEmpty ?? false))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  [
                    if (item.hasStones) 'أحجار',
                    if (item.description?.isNotEmpty ?? false) item.description!,
                  ].join(' · '),
                  style: theme.textTheme.bodySmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            Row(
              children: [
                figure('الوزن (جم)', _lineWeightCell(item, index)),
                figure('أجرة/جرام', _lineWageCell(item, index)),
                figure('أجرة السطر', _lineWageTotalCell(item, index)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<PurchaseInlineItem?> _showInlineItemDialog({
    PurchaseInlineItem? existing,
  }) async {
    final nameController = TextEditingController(text: existing?.name ?? '');
    final weightController = TextEditingController(
      text: existing != null ? existing.weightGrams.toStringAsFixed(3) : '',
    );
    final wageController = TextEditingController(
      text: existing != null ? existing.wagePerGram.toStringAsFixed(2) : '0',
    );
    final wageTotalController = TextEditingController(
      text: existing != null
          ? (existing.weightGrams * existing.wagePerGram).toStringAsFixed(2)
          : '0',
    );
    final descriptionController = TextEditingController(
      text: existing?.description ?? '',
    );
    final itemCodeController = TextEditingController(
      text: existing?.itemCode ?? '',
    );
    final barcodeController = TextEditingController(
      text: existing?.barcode ?? '',
    );
    final stonesWeightController = TextEditingController(
      text: existing != null && existing.stonesWeight > 0
          ? existing.stonesWeight.toStringAsFixed(3)
          : '',
    );
    final stonesValueController = TextEditingController(
      text: existing != null && existing.stonesValue > 0
          ? existing.stonesValue.toStringAsFixed(2)
          : '',
    );
    final weightFocusNode = FocusNode();
    final wageFocusNode = FocusNode();
    final descriptionFocusNode = FocusNode();
    final itemCodeFocusNode = FocusNode();
    final barcodeFocusNode = FocusNode();
    final stonesWeightFocusNode = FocusNode();
    final stonesValueFocusNode = FocusNode();

    nameController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: nameController.text.length,
    );
    weightController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: weightController.text.length,
    );
    wageController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: wageController.text.length,
    );
    wageTotalController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: wageTotalController.text.length,
    );
    descriptionController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: descriptionController.text.length,
    );
    itemCodeController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: itemCodeController.text.length,
    );
    barcodeController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: barcodeController.text.length,
    );
    stonesWeightController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: stonesWeightController.text.length,
    );
    stonesValueController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: stonesValueController.text.length,
    );

    // A new line starts at the settings' main karat, never a fixed one.
    double karat =
        existing?.karat ?? context.read<SettingsProvider>().mainKarat.toDouble();
    const allowedKarats = [18.0, 21.0, 22.0, 24.0];
    final normalizedInitialKarat = allowedKarats.contains(karat)
        ? karat
        : (allowedKarats.contains(karat.roundToDouble())
              ? karat.roundToDouble()
              : 21.0);
    karat = normalizedInitialKarat;
    bool hasStones = existing?.hasStones ?? false;
    // Counted as gold (the shop's practice) or priced by the carat (ت4).
    String stonesKind = existing?.stonesKind ?? 'as_gold';
    bool wageInputIsTotal = false;
    // A supplier's purchase line is a category, never an item (8 Nov 2026).
    var entryType = existing?.entryType ??
        (_isSupplierReturnMode
            ? PurchaseInlineEntryType.item
            : PurchaseInlineEntryType.category);
    String? selectedCategoryName = (existing?.category?.isNotEmpty ?? false)
        ? existing!.category
        : null;

    void focusAndSelect(FocusNode focusNode, TextEditingController controller) {
      focusNode.requestFocus();
      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: controller.text.length,
      );
    }

    final result = await showDialog<PurchaseInlineItem>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            void submit() {
              final name = nameController.text.trim();
              final parsedWeight = double.tryParse(weightController.text) ?? 0;
              final parsedWagePerGram =
                  double.tryParse(wageController.text) ?? 0;
              final parsedWageTotal =
                  double.tryParse(wageTotalController.text) ?? 0;

              final maxWeight = existing?.maxWeightGrams;
              final clampedWeight =
                  (maxWeight != null && maxWeight > 0 && parsedWeight > 0)
                  ? math.min(parsedWeight, maxWeight)
                  : parsedWeight;

              final categoryItems = _buildCategoryDropdownItems(karat: karat);
              final hasCategoryValue = categoryItems.any(
                (item) => item.value == selectedCategoryName,
              );
              final effectiveCategoryName = hasCategoryValue
                  ? selectedCategoryName
                  : null;
              final effectiveCategoryId = _categoryIdForName(
                effectiveCategoryName,
              );

              final stonesWeight =
                  double.tryParse(stonesWeightController.text) ?? 0;
              final stonesValue =
                  double.tryParse(stonesValueController.text) ?? 0;

              final resolvedWagePerGram = wageInputIsTotal
                  ? (clampedWeight > 0
                        ? (parsedWageTotal / clampedWeight)
                        : 0.0)
                  : parsedWagePerGram;

              final isCategoryOnly =
                  entryType == PurchaseInlineEntryType.category;

              if (clampedWeight <= 0) {
                AppFeedback.error(context, 'الوزن مطلوب');
                return;
              }

              // Priced stones leave the gold: their value is owed, and their
              // weight leaves some gold (ت4) -- as the server refuses.
              if (hasStones && stonesKind == 'priced') {
                if (stonesValue <= 0) {
                  AppFeedback.error(context, 'قيمة الأحجار المسعَّرة مطلوبة');
                  return;
                }
                if (stonesWeight >= clampedWeight) {
                  AppFeedback.error(context, 'وزن الأحجار لا يترك ذهبًا من الوزن القائم');
                  return;
                }
              }

              if (!isCategoryOnly && name.isEmpty) {
                AppFeedback.error(context, 'اسم الصنف مطلوب لإضافة صنف');
                return;
              }

              if (isCategoryOnly &&
                  (effectiveCategoryId == null ||
                      effectiveCategoryName == null ||
                      effectiveCategoryName.trim().isEmpty)) {
                AppFeedback.error(context, 'اختر تصنيفاً قبل الحفظ');
                return;
              }

              final resolvedName = isCategoryOnly
                  ? (name.isNotEmpty
                        ? name
                        : (effectiveCategoryName ?? 'تصنيف'))
                  : name;

              Navigator.of(dialogContext).pop(
                PurchaseInlineItem(
                  name: resolvedName,
                  karat: karat,
                  weightGrams: clampedWeight,
                  wagePerGram: resolvedWagePerGram,
                  originalInvoiceItemId: existing?.originalInvoiceItemId,
                  maxWeightGrams: existing?.maxWeightGrams,
                  description: descriptionController.text.trim().isEmpty
                      ? null
                      : descriptionController.text.trim(),
                  itemCode: isCategoryOnly
                      ? null
                      : (itemCodeController.text.trim().isEmpty
                            ? null
                            : itemCodeController.text.trim()),
                  barcode: isCategoryOnly
                      ? null
                      : (barcodeController.text.trim().isEmpty
                            ? null
                            : barcodeController.text.trim()),
                  category: effectiveCategoryName,
                  categoryId: effectiveCategoryId,
                  hasStones: hasStones,
                  stonesWeight: hasStones ? stonesWeight : 0,
                  stonesValue: hasStones && stonesKind == 'priced'
                      ? stonesValue
                      : 0,
                  stonesKind: hasStones ? stonesKind : null,
                  entryType: entryType,
                ),
              );
            }

            final weight = double.tryParse(weightController.text) ?? 0;
            final wagePerGramInput = double.tryParse(wageController.text) ?? 0;
            final wageTotalInput =
                double.tryParse(wageTotalController.text) ?? 0;
            final effectiveWagePerGram = wageInputIsTotal
                ? (weight > 0 ? (wageTotalInput / weight) : 0.0)
                : wagePerGramInput;
            final effectiveWageTotal = weight * effectiveWagePerGram;
            final stonesWeight =
                double.tryParse(stonesWeightController.text) ?? 0;
            final stonesValue =
                double.tryParse(stonesValueController.text) ?? 0;
            // Only stones priced by the carat leave the gold (ت4).
            final resolvedStonesWeight = hasStones && stonesKind == 'priced'
                ? stonesWeight
                : 0.0;
            final netWeight = math.max(0.0, weight - resolvedStonesWeight);
            final categoryItems = _buildCategoryDropdownItems(karat: karat);
            final hasCategoryValue = categoryItems.any(
              (item) => item.value == selectedCategoryName,
            );
            final dropdownCategoryValue = hasCategoryValue
                ? selectedCategoryName
                : null;

            final isCategoryOnly =
                entryType == PurchaseInlineEntryType.category;

            return AlertDialog(
              title: Text(
                existing == null
                    ? (isCategoryOnly ? 'إضافة تصنيف' : 'إضافة صنف')
                    : (isCategoryOnly ? 'تعديل التصنيف' : 'تعديل الصنف'),
              ),
              content: DefaultTabController(
                length: 2,
                child: Builder(
                  builder: (context) {
                    final theme = Theme.of(context);
                    final mediaSize = MediaQuery.sizeOf(context);

                    final maxWidth = mediaSize.width * 0.95;
                    final maxHeight = mediaSize.height * 0.80;

                    final contentWidth = math.max(
                      280.0,
                      math.min(520.0, maxWidth),
                    );
                    final contentHeight = math.max(
                      420.0,
                      math.min(560.0, maxHeight),
                    );

                    final normalizedKarat = karat;

                    return SizedBox(
                      width: contentWidth,
                      height: contentHeight,
                      child: Column(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: const TabBar(
                              tabs: [
                                Tab(text: 'بيانات الأساسية'),
                                Tab(text: 'الأحجار والإضافات'),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          Expanded(
                            child: TabBarView(
                              children: [
                                ListView(
                                  padding: EdgeInsets.zero,
                                  children: [
                                    if (_isSupplierReturnMode)
                                    ToggleButtons(
                                      isSelected: [
                                        entryType ==
                                            PurchaseInlineEntryType.item,
                                        entryType ==
                                            PurchaseInlineEntryType.category,
                                      ],
                                      borderRadius: BorderRadius.circular(12),
                                      onPressed: (index) {
                                        final next = index == 0
                                            ? PurchaseInlineEntryType.item
                                            : PurchaseInlineEntryType.category;
                                        if (next == entryType) return;
                                        setDialogState(() {
                                          entryType = next;
                                        });
                                      },
                                      children: const [
                                        Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 10,
                                          ),
                                          child: Text('تسجيل كصنف'),
                                        ),
                                        Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 10,
                                          ),
                                          child: Text('تسجيل كتصنيف'),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    TextField(
                                      controller: nameController,
                                      textInputAction: TextInputAction.next,
                                      onTap: () => nameController.selection =
                                          TextSelection(
                                            baseOffset: 0,
                                            extentOffset:
                                                nameController.text.length,
                                          ),
                                      onSubmitted: (_) => focusAndSelect(
                                        weightFocusNode,
                                        weightController,
                                      ),
                                      decoration: InputDecoration(
                                        labelText: isCategoryOnly
                                            ? 'اسم/وصف (اختياري)'
                                            : 'اسم الصنف',
                                        border: const OutlineInputBorder(),
                                        prefixIcon: const Icon(Icons.title),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    DropdownButtonFormField<double>(
                                      initialValue: normalizedKarat,
                                      decoration: const InputDecoration(
                                        labelText: 'العيار',
                                        border: OutlineInputBorder(),
                                      ),
                                      items: allowedKarats
                                          .map(
                                            (value) => DropdownMenuItem<double>(
                                              value: value,
                                              child: Text(
                                                formatAmount(value, decimals: 0),
                                              ),
                                            ),
                                          )
                                          .toList(),
                                      onChanged: (value) {
                                        if (value == null) return;
                                        setDialogState(() {
                                          karat = value;
                                        });
                                      },
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: weightController,
                                      focusNode: weightFocusNode,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      textInputAction: TextInputAction.next,
                                      onTap: () => weightController.selection =
                                          TextSelection(
                                            baseOffset: 0,
                                            extentOffset:
                                                weightController.text.length,
                                          ),
                                      inputFormatters: [
                                        NormalizeNumberFormatter(),
                                        FilteringTextInputFormatter.allow(
                                          RegExp(r'^[0-9]*\.?[0-9]*$'),
                                        ),
                                      ],
                                      decoration: const InputDecoration(
                                        labelText: 'الوزن القائم (جرام)',
                                        border: OutlineInputBorder(),
                                        prefixIcon: Icon(Icons.scale),
                                      ),
                                      onSubmitted: (_) => focusAndSelect(
                                        wageFocusNode,
                                        wageInputIsTotal
                                            ? wageTotalController
                                            : wageController,
                                      ),
                                      onChanged: (_) => setDialogState(() {}),
                                    ),
                                    const SizedBox(height: 12),
                                    ToggleButtons(
                                      isSelected: [
                                        !wageInputIsTotal,
                                        wageInputIsTotal,
                                      ],
                                      borderRadius: BorderRadius.circular(12),
                                      onPressed: (index) {
                                        final nextIsTotal = index == 1;
                                        if (nextIsTotal == wageInputIsTotal) {
                                          return;
                                        }
                                        setDialogState(() {
                                          wageInputIsTotal = nextIsTotal;
                                          if (wageInputIsTotal) {
                                            wageTotalController.text =
                                                effectiveWageTotal
                                                    .toStringAsFixed(2);
                                          } else {
                                            wageController.text =
                                                effectiveWagePerGram
                                                    .toStringAsFixed(2);
                                          }
                                        });
                                      },
                                      children: const [
                                        Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 16,
                                          ),
                                          child: Text('ريال/جرام'),
                                        ),
                                        Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 16,
                                          ),
                                          child: Text('إجمالي الأجور'),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: wageInputIsTotal
                                          ? wageTotalController
                                          : wageController,
                                      focusNode: wageFocusNode,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      textInputAction: TextInputAction.next,
                                      onTap: () {
                                        final c = wageInputIsTotal
                                            ? wageTotalController
                                            : wageController;
                                        c.selection = TextSelection(
                                          baseOffset: 0,
                                          extentOffset: c.text.length,
                                        );
                                      },
                                      inputFormatters: [
                                        NormalizeNumberFormatter(),
                                        FilteringTextInputFormatter.allow(
                                          RegExp(r'^[0-9]*\.?[0-9]*$'),
                                        ),
                                      ],
                                      onSubmitted: (_) => focusAndSelect(
                                        descriptionFocusNode,
                                        descriptionController,
                                      ),
                                      decoration: InputDecoration(
                                        labelText: wageInputIsTotal
                                            ? 'إجمالي أجور المصنعية (ريال)'
                                            : 'أجور المصنعية (ريال/جرام)',
                                        border: const OutlineInputBorder(),
                                        prefixIcon: const Icon(
                                          Icons.design_services,
                                        ),
                                      ),
                                      onChanged: (_) => setDialogState(() {}),
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: descriptionController,
                                      focusNode: descriptionFocusNode,
                                      maxLines: 2,
                                      onTap: () =>
                                          descriptionController
                                              .selection = TextSelection(
                                            baseOffset: 0,
                                            extentOffset: descriptionController
                                                .text
                                                .length,
                                          ),
                                      textInputAction: isCategoryOnly
                                          ? TextInputAction.done
                                          : TextInputAction.next,
                                      onSubmitted: (_) {
                                        if (isCategoryOnly) {
                                          submit();
                                          return;
                                        }
                                        focusAndSelect(
                                          itemCodeFocusNode,
                                          itemCodeController,
                                        );
                                      },
                                      decoration: const InputDecoration(
                                        labelText: 'ملاحظات (اختياري)',
                                        border: OutlineInputBorder(),
                                        prefixIcon: Icon(
                                          Icons.sticky_note_2_outlined,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    if (!isCategoryOnly) ...[
                                      TextField(
                                        controller: itemCodeController,
                                        focusNode: itemCodeFocusNode,
                                        textInputAction: TextInputAction.next,
                                        onTap: () =>
                                            itemCodeController
                                                .selection = TextSelection(
                                              baseOffset: 0,
                                              extentOffset: itemCodeController
                                                  .text
                                                  .length,
                                            ),
                                        onSubmitted: (_) => focusAndSelect(
                                          barcodeFocusNode,
                                          barcodeController,
                                        ),
                                        decoration: const InputDecoration(
                                          labelText: 'كود الصنف (اختياري)',
                                          border: OutlineInputBorder(),
                                          prefixIcon: Icon(Icons.tag),
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                    ],
                                    _categoryPicker(
                                      karat: karat,
                                      selectedName: dropdownCategoryValue,
                                      required: isCategoryOnly,
                                      onChanged: (value) => setDialogState(() {
                                        selectedCategoryName = value;
                                      }),
                                    ),
                                    const SizedBox(height: 12),
                                    if (!isCategoryOnly)
                                      TextField(
                                        controller: barcodeController,
                                        focusNode: barcodeFocusNode,
                                        textInputAction: TextInputAction.done,
                                        onTap: () =>
                                            barcodeController
                                                .selection = TextSelection(
                                              baseOffset: 0,
                                              extentOffset:
                                                  barcodeController.text.length,
                                            ),
                                        onSubmitted: (_) => submit(),
                                        decoration: const InputDecoration(
                                          labelText: 'الباركود (اختياري)',
                                          border: OutlineInputBorder(),
                                          prefixIcon: Icon(Icons.qr_code_2),
                                        ),
                                      ),
                                  ],
                                ),
                                ListView(
                                  padding: EdgeInsets.zero,
                                  children: [
                                    SwitchListTile(
                                      title: const Text(
                                        'يتضمن أحجاراً أو إضافات',
                                      ),
                                      contentPadding: EdgeInsets.zero,
                                      value: hasStones,
                                      onChanged: (value) => setDialogState(() {
                                        hasStones = value;
                                      }),
                                    ),
                                    if (hasStones) ...[
                                      TextField(
                                        controller: stonesWeightController,
                                        focusNode: stonesWeightFocusNode,
                                        keyboardType:
                                            const TextInputType.numberWithOptions(
                                              decimal: true,
                                            ),
                                        textInputAction: TextInputAction.next,
                                        onTap: () =>
                                            stonesWeightController.selection =
                                                TextSelection(
                                                  baseOffset: 0,
                                                  extentOffset:
                                                      stonesWeightController
                                                          .text
                                                          .length,
                                                ),
                                        inputFormatters: [
                                          NormalizeNumberFormatter(),
                                          FilteringTextInputFormatter.allow(
                                            RegExp(r'^[0-9]*\.?[0-9]*$'),
                                          ),
                                        ],
                                        onSubmitted: (_) => focusAndSelect(
                                          stonesValueFocusNode,
                                          stonesValueController,
                                        ),
                                        decoration: const InputDecoration(
                                          labelText: 'وزن الأحجار (جم)',
                                          border: OutlineInputBorder(),
                                          prefixIcon: Icon(Icons.diamond),
                                        ),
                                        onChanged: (_) => setDialogState(() {}),
                                      ),
                                      const SizedBox(height: 12),
                                      // How the supplier charges them (ت4).
                                      SegmentedButton<String>(
                                        key: const ValueKey('stones-kind'),
                                        segments: const [
                                          ButtonSegment(
                                            value: 'as_gold',
                                            label: Text('تُحسب ذهبًا'),
                                          ),
                                          ButtonSegment(
                                            value: 'priced',
                                            label: Text('مسعَّرة بالقيراط'),
                                          ),
                                        ],
                                        selected: {stonesKind},
                                        onSelectionChanged: (v) =>
                                            setDialogState(
                                              () => stonesKind = v.first,
                                            ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        stonesKind == 'priced'
                                            ? 'تخرج من الذهب، وقيمتها بالريال للمورد مع ضريبتها كالأجور'
                                            : 'تبقى في الذهب: المورد يحسبها ذهبًا، وتُباع بالوزن القائم',
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                      if (stonesKind == 'priced') ...[
                                      const SizedBox(height: 12),
                                      TextField(
                                        controller: stonesValueController,
                                        focusNode: stonesValueFocusNode,
                                        keyboardType:
                                            const TextInputType.numberWithOptions(
                                              decimal: true,
                                            ),
                                        textInputAction: TextInputAction.done,
                                        onTap: () =>
                                            stonesValueController.selection =
                                                TextSelection(
                                                  baseOffset: 0,
                                                  extentOffset:
                                                      stonesValueController
                                                          .text
                                                          .length,
                                                ),
                                        inputFormatters: [
                                          NormalizeNumberFormatter(),
                                          FilteringTextInputFormatter.allow(
                                            RegExp(r'^[0-9]*\.?[0-9]*$'),
                                          ),
                                        ],
                                        decoration: const InputDecoration(
                                          labelText: 'قيمة الأحجار (ريال)',
                                          border: OutlineInputBorder(),
                                          prefixIcon: Icon(Icons.attach_money),
                                        ),
                                        onChanged: (_) => setDialogState(() {}),
                                        onSubmitted: (_) => submit(),
                                      ),
                                      ],
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'معاينة سريعة',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                _previewRow(
                                  'الوزن القائم',
                                  _formatWeight(weight),
                                ),
                                _previewRow(
                                  'الذهب',
                                  _formatWeight(netWeight),
                                ),
                                _previewRow(
                                  'أجور المصنعية',
                                  _formatCurrency(effectiveWageTotal),
                                ),
                                _previewRow(
                                  'الأجور/جرام',
                                  formatAmount(effectiveWagePerGram),
                                ),
                                if (hasStones)
                                  _previewRow(
                                    'وزن الأحجار',
                                    _formatWeight(stonesWeight),
                                  ),
                                if (hasStones && stonesKind == 'priced')
                                  _previewRow(
                                    'قيمة الأحجار',
                                    _formatCurrency(stonesValue),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('إلغاء'),
                ),
                FilledButton.icon(
                  onPressed: submit,
                  icon: const Icon(Icons.save),
                  label: Text(existing == null ? 'إضافة' : 'تحديث'),
                ),
              ],
            );
          },
        );
      },
    );

    nameController.dispose();
    weightController.dispose();
    wageController.dispose();
    wageTotalController.dispose();
    descriptionController.dispose();
    itemCodeController.dispose();
    barcodeController.dispose();
    stonesWeightController.dispose();
    stonesValueController.dispose();
    weightFocusNode.dispose();
    wageFocusNode.dispose();
    descriptionFocusNode.dispose();
    itemCodeFocusNode.dispose();
    barcodeFocusNode.dispose();
    stonesWeightFocusNode.dispose();
    stonesValueFocusNode.dispose();

    return result;
  }

  Future<_InlineBulkResult?> _showInlineBulkDialog() async {
    final nameController = TextEditingController();
    final weightsController = TextEditingController();
    final wageController = TextEditingController(text: '0');
    final wageTotalController = TextEditingController(text: '0');
    final descriptionController = TextEditingController();
    final itemCodeController = TextEditingController();
    final barcodeController = TextEditingController();
    double karat = 21;
    const allowedKarats = [18.0, 21.0, 22.0, 24.0];
    String? selectedCategoryName;
    final weightsFocusNode = FocusNode();
    int wageModeIndex = 0; // 0: per-gram, 1: total
    var entryType = _isSupplierReturnMode
        ? PurchaseInlineEntryType.item
        : PurchaseInlineEntryType.category;

    wageController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: wageController.text.length,
    );

    wageTotalController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: wageTotalController.text.length,
    );

    List<double> parseWeights(String input) {
      final tokens = input
          .split(RegExp(r'[\s,;،]+'))
          .map((token) => token.trim())
          .where((token) => token.isNotEmpty)
          .toList();

      final values = <double>[];
      for (final token in tokens) {
        final normalized = token.replaceAll(',', '.');
        final parsed = double.tryParse(normalized);
        if (parsed != null && parsed > 0) {
          values.add(parsed);
        }
      }
      return values;
    }

    final parentContext = context;

    final result = await showDialog<_InlineBulkResult>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final parsedWeights = parseWeights(weightsController.text);
            final totalWeight = parsedWeights.fold<double>(
              0,
              (sum, value) => sum + value,
            );

            final wageIsTotal = wageModeIndex == 1;
            final wagePerGramInput = double.tryParse(wageController.text) ?? 0;
            final wageTotalInput =
                double.tryParse(wageTotalController.text) ?? 0;
            final effectiveWagePerGram = wageIsTotal
                ? (totalWeight > 0 ? wageTotalInput / totalWeight : 0.0)
                : wagePerGramInput;
            final computedWageTotal = wageIsTotal
                ? wageTotalInput
                : (wagePerGramInput * totalWeight);
            final categoryItems = _buildCategoryDropdownItems(karat: karat);
            final hasCategoryValue = categoryItems.any(
              (item) => item.value == selectedCategoryName,
            );
            final dropdownCategoryValue = hasCategoryValue
                ? selectedCategoryName
                : null;

            void handleInsertNewline() {
              final selection = weightsController.selection;
              final text = weightsController.text;
              final start = selection.isValid ? selection.start : text.length;
              final end = selection.isValid ? selection.end : text.length;

              final updatedText = text.replaceRange(start, end, '\n');
              final caretOffset = start + 1;

              weightsController.value = TextEditingValue(
                text: updatedText,
                selection: TextSelection.collapsed(offset: caretOffset),
              );

              setDialogState(() {});
              weightsFocusNode.requestFocus();
            }

            final isCategoryOnly =
                entryType == PurchaseInlineEntryType.category;

            return AlertDialog(
              title: Text(
                isCategoryOnly
                    ? 'إضافة عدة أوزان لنفس التصنيف'
                    : 'إضافة عدة أوزان لنفس الصنف',
              ),
              content: DefaultTabController(
                length: 2,
                child: Builder(
                  builder: (context) {
                    final theme = Theme.of(context);
                    final mediaSize = MediaQuery.sizeOf(context);

                    final maxWidth = mediaSize.width * 0.95;
                    final maxHeight = mediaSize.height * 0.80;

                    final contentWidth = math.max(
                      280.0,
                      math.min(520.0, maxWidth),
                    );
                    final contentHeight = math.max(
                      420.0,
                      math.min(620.0, maxHeight),
                    );

                    final normalizedKarat = allowedKarats.contains(karat)
                        ? karat
                        : 21.0;

                    return SizedBox(
                      width: contentWidth,
                      height: contentHeight,
                      child: Column(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: const TabBar(
                              tabs: [
                                Tab(text: 'بيانات الأساسية'),
                                Tab(text: 'تفاصيل إضافية'),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          Expanded(
                            child: TabBarView(
                              children: [
                                ListView(
                                  padding: EdgeInsets.zero,
                                  children: [
                                    if (_isSupplierReturnMode)
                                    ToggleButtons(
                                      isSelected: [
                                        entryType ==
                                            PurchaseInlineEntryType.item,
                                        entryType ==
                                            PurchaseInlineEntryType.category,
                                      ],
                                      borderRadius: BorderRadius.circular(12),
                                      onPressed: (index) {
                                        final next = index == 0
                                            ? PurchaseInlineEntryType.item
                                            : PurchaseInlineEntryType.category;
                                        if (next == entryType) return;
                                        setDialogState(() {
                                          entryType = next;
                                        });
                                      },
                                      children: const [
                                        Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 10,
                                          ),
                                          child: Text('تسجيل كصنف'),
                                        ),
                                        Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 10,
                                          ),
                                          child: Text('تسجيل كتصنيف'),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    TextField(
                                      controller: nameController,
                                      decoration: InputDecoration(
                                        labelText: isCategoryOnly
                                            ? 'اسم/وصف (اختياري)'
                                            : 'اسم الصنف',
                                        border: const OutlineInputBorder(),
                                        prefixIcon: const Icon(
                                          Icons.inventory_2_outlined,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    DropdownButtonFormField<double>(
                                      initialValue: normalizedKarat,
                                      decoration: const InputDecoration(
                                        labelText: 'العيار',
                                        border: OutlineInputBorder(),
                                      ),
                                      items: allowedKarats
                                          .map(
                                            (value) => DropdownMenuItem<double>(
                                              value: value,
                                              child: Text(
                                                formatAmount(value, decimals: 0),
                                              ),
                                            ),
                                          )
                                          .toList(),
                                      onChanged: (value) {
                                        if (value == null) return;
                                        setDialogState(() {
                                          karat = value;
                                        });
                                      },
                                    ),
                                    const SizedBox(height: 12),
                                    _categoryPicker(
                                      karat: karat,
                                      selectedName: dropdownCategoryValue,
                                      required: isCategoryOnly,
                                      onChanged: (value) => setDialogState(() {
                                        selectedCategoryName = value;
                                      }),
                                    ),
                                    const SizedBox(height: 12),
                                    ToggleButtons(
                                      isSelected: [
                                        wageModeIndex == 0,
                                        wageModeIndex == 1,
                                      ],
                                      borderRadius: BorderRadius.circular(12),
                                      onPressed: (index) {
                                        setDialogState(() {
                                          wageModeIndex = index;
                                          if (wageModeIndex == 1) {
                                            wageTotalController.text =
                                                computedWageTotal
                                                    .toStringAsFixed(2);
                                          } else {
                                            wageController.text =
                                                effectiveWagePerGram
                                                    .toStringAsFixed(2);
                                          }
                                        });
                                      },
                                      children: const [
                                        Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 16,
                                          ),
                                          child: Text('ريال/جرام'),
                                        ),
                                        Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 16,
                                          ),
                                          child: Text('إجمالي الأجور'),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: wageIsTotal
                                          ? wageTotalController
                                          : wageController,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      inputFormatters: [
                                        NormalizeNumberFormatter(),
                                        FilteringTextInputFormatter.allow(
                                          RegExp(r'^[0-9]*\.?[0-9]*$'),
                                        ),
                                      ],
                                      decoration: InputDecoration(
                                        labelText: wageIsTotal
                                            ? 'إجمالي الأجور (ريال)'
                                            : 'أجرة المصنعية (ريال/جرام)',
                                        helperText: wageIsTotal
                                            ? (totalWeight > 0
                                                  ? 'سيتم تحويلها إلى ${formatAmount(effectiveWagePerGram)} ${context.read<SettingsProvider>().currencySymbolText}/جرام'
                                                  : 'أدخل الأوزان أولاً لحساب ${context.read<SettingsProvider>().currencySymbolText}/جرام')
                                            : (parsedWeights.isEmpty
                                                  ? null
                                                  : 'إجمالي الأجور: ${formatAmount(computedWageTotal)} ${context.read<SettingsProvider>().currencySymbolText}'),
                                        border: const OutlineInputBorder(),
                                        prefixIcon: const Icon(
                                          Icons.design_services,
                                        ),
                                      ),
                                      onChanged: (_) => setDialogState(() {}),
                                    ),
                                    const SizedBox(height: 12),
                                    Shortcuts(
                                      shortcuts:
                                          const <ShortcutActivator, Intent>{
                                            SingleActivator(
                                              LogicalKeyboardKey.enter,
                                            ): _InsertNewlineIntent(),
                                            SingleActivator(
                                              LogicalKeyboardKey.numpadEnter,
                                            ): _InsertNewlineIntent(),
                                          },
                                      child: Actions(
                                        actions: <Type, Action<Intent>>{
                                          _InsertNewlineIntent:
                                              CallbackAction<
                                                _InsertNewlineIntent
                                              >(
                                                onInvoke: (intent) {
                                                  handleInsertNewline();
                                                  return null;
                                                },
                                              ),
                                        },
                                        child: TextField(
                                          focusNode: weightsFocusNode,
                                          controller: weightsController,
                                          keyboardType:
                                              const TextInputType.numberWithOptions(
                                                decimal: true,
                                              ),
                                          inputFormatters: [
                                            NormalizeNumberFormatter(),
                                            FilteringTextInputFormatter.allow(
                                              RegExp(
                                                '[0-9\u0660-\u0669\u06F0-\u06F9.,،؛;\\s]',
                                              ),
                                            ),
                                          ],
                                          textInputAction:
                                              TextInputAction.newline,
                                          minLines: 4,
                                          maxLines: 8,
                                          decoration: const InputDecoration(
                                            labelText: 'الأوزان المراد إضافتها',
                                            hintText:
                                                'مثال:\n10.500\n9.350\n8.125',
                                            helperText:
                                                'افصل بين الأوزان بسطر جديد أو فاصلة أو مسافة.',
                                            alignLabelWithHint: true,
                                            border: OutlineInputBorder(),
                                          ),
                                          onChanged: (_) =>
                                              setDialogState(() {}),
                                          onEditingComplete:
                                              handleInsertNewline,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      parsedWeights.isEmpty
                                          ? 'لم يتم التعرف على أي وزن بعد.'
                                          : 'سيتم إضافة ${parsedWeights.length} وزنًا بإجمالي ${_formatWeight(totalWeight)}',
                                      style: TextStyle(
                                        color: parsedWeights.isEmpty
                                            ? _cs.error
                                            : _tone.ready.fg,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                                ListView(
                                  padding: EdgeInsets.zero,
                                  children: [
                                    TextField(
                                      controller: descriptionController,
                                      maxLines: 2,
                                      decoration: const InputDecoration(
                                        labelText: 'ملاحظات (اختياري)',
                                        border: OutlineInputBorder(),
                                        prefixIcon: Icon(
                                          Icons.note_alt_outlined,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    if (!isCategoryOnly) ...[
                                      TextField(
                                        controller: itemCodeController,
                                        decoration: const InputDecoration(
                                          labelText: 'كود الصنف (اختياري)',
                                          border: OutlineInputBorder(),
                                          prefixIcon: Icon(Icons.tag),
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                    ],
                                    if (!isCategoryOnly) ...[
                                      const SizedBox(height: 12),
                                      TextField(
                                        controller: barcodeController,
                                        decoration: const InputDecoration(
                                          labelText: 'الباركود (اختياري)',
                                          border: OutlineInputBorder(),
                                          prefixIcon: Icon(Icons.qr_code_2),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'معاينة سريعة',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                _previewRow(
                                  'عدد الأوزان',
                                  parsedWeights.length.toString(),
                                ),
                                _previewRow(
                                  'إجمالي الوزن',
                                  _formatWeight(totalWeight),
                                  highlight: totalWeight > 0,
                                ),
                                _previewRow(
                                  'إجمالي الأجور',
                                  _formatCurrency(computedWageTotal),
                                ),
                                _previewRow(
                                  'الأجور/جرام',
                                  formatAmount(effectiveWagePerGram),
                                ),
                                _previewRow(
                                  'التصنيف',
                                  dropdownCategoryValue ?? 'بدون تصنيف',
                                ),
                                if (!isCategoryOnly &&
                                    itemCodeController.text.trim().isNotEmpty)
                                  _previewRow(
                                    'كود الصنف',
                                    itemCodeController.text.trim(),
                                  ),
                                if (!isCategoryOnly &&
                                    barcodeController.text.trim().isNotEmpty)
                                  _previewRow(
                                    'الباركود',
                                    barcodeController.text.trim(),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('إلغاء'),
                ),
                FilledButton.icon(
                  onPressed: () {
                    final name = nameController.text.trim();
                    final weights = parseWeights(weightsController.text);
                    final wagePerGram = effectiveWagePerGram;
                    final wageTotal = computedWageTotal;

                    final effectiveCategoryName = dropdownCategoryValue;
                    final effectiveCategoryId = _categoryIdForName(
                      effectiveCategoryName,
                    );

                    if (!isCategoryOnly && name.isEmpty) {
                      AppFeedback.error(parentContext, 'اسم الصنف مطلوب');
                      return;
                    }

                    if (isCategoryOnly &&
                        (effectiveCategoryId == null ||
                            effectiveCategoryName == null ||
                            effectiveCategoryName.trim().isEmpty)) {
                      AppFeedback.error(parentContext, 'اختر تصنيفاً قبل الحفظ');
                      return;
                    }

                    if (weights.isEmpty) {
                      AppFeedback.error(parentContext, 'أدخل وزناً واحداً على الأقل');
                      return;
                    }

                    if (wageTotal < 0 || wagePerGram < 0) {
                      AppFeedback.error(parentContext, 'لا يمكن أن تكون أجرة المصنعية سالبة');
                      return;
                    }

                    final resolvedName = isCategoryOnly
                        ? (name.isNotEmpty
                              ? name
                              : (effectiveCategoryName ?? 'تصنيف'))
                        : name;

                    Navigator.of(dialogContext).pop(
                      _InlineBulkResult(
                        name: resolvedName,
                        karat: karat,
                        wagePerGram: wagePerGram,
                        weights: weights,
                        description: descriptionController.text.trim().isEmpty
                            ? null
                            : descriptionController.text.trim(),
                        itemCode: isCategoryOnly
                            ? null
                            : (itemCodeController.text.trim().isEmpty
                                  ? null
                                  : itemCodeController.text.trim()),
                        barcode: isCategoryOnly
                            ? null
                            : (barcodeController.text.trim().isEmpty
                                  ? null
                                  : barcodeController.text.trim()),
                        category: effectiveCategoryName,
                        categoryId: effectiveCategoryId,
                        entryType: entryType,
                      ),
                    );
                  },
                  icon: const Icon(Icons.save_alt),
                  label: const Text('إضافة الأوزان'),
                ),
              ],
            );
          },
        );
      },
    );

    nameController.dispose();
    weightsController.dispose();
    wageController.dispose();
    wageTotalController.dispose();
    descriptionController.dispose();
    itemCodeController.dispose();
    barcodeController.dispose();
    weightsFocusNode.dispose();

    return result;
  }

  Widget _previewRow(String label, String value, {bool highlight = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label),
          Text(
            value,
            style: TextStyle(
              fontWeight: highlight ? FontWeight.bold : FontWeight.normal,
              color: highlight ? _tone.ready.fg : _cs.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

/// One line of the totals: an item's karat, weight and wages.
class PurchaseKaratLine {
  final double karat;
  final double weightGrams;
  final double wagePerGram;

  const PurchaseKaratLine({
    required this.karat,
    required this.weightGrams,
    required this.wagePerGram,
  });
}

class _KaratLineSnapshot {
  final PurchaseKaratLine line;
  final double pricePerGram;
  final double weight;
  final double goldValue;
  final double wageCash;
  final double goldTax;
  final double wageTax;

  _KaratLineSnapshot({
    required this.line,
    required this.pricePerGram,
    required this.weight,
    required this.goldValue,
    required this.wageCash,
    required this.goldTax,
    required this.wageTax,
  });

  double get total => goldValue + wageCash + goldTax + wageTax;
}

class _KaratTotals {
  final double totalWeight;
  final double goldSubtotal;
  final double wageSubtotal;
  final double goldTaxTotal;
  final double wageTaxTotal;

  const _KaratTotals({
    required this.totalWeight,
    required this.goldSubtotal,
    required this.wageSubtotal,
    required this.goldTaxTotal,
    required this.wageTaxTotal,
  });

  static const _KaratTotals zero = _KaratTotals(
    totalWeight: 0,
    goldSubtotal: 0,
    wageSubtotal: 0,
    goldTaxTotal: 0,
    wageTaxTotal: 0,
  );

  double get subtotal => goldSubtotal + wageSubtotal;
  double get taxTotal => goldTaxTotal + wageTaxTotal;
  double get grandTotal => subtotal + taxTotal;
}

class PurchaseInlineItem {
  final String name;
  final double karat;
  final double weightGrams;
  final double wagePerGram;
  final int? originalInvoiceItemId;
  final double? maxWeightGrams;
  final String? description;
  final bool hasStones;
  final double stonesWeight;
  final double stonesValue;

  /// 'as_gold' (the supplier counts them as gold: they stay in the line's
  /// gold) or 'priced' (by the carat: out of the gold, owed in riyals) -- ت4.
  final String? stonesKind;
  final String? itemCode;
  final String? barcode;
  final String? category;
  final int? categoryId;
  final PurchaseInlineEntryType entryType;

  /// A supplier's return of a coded receipt line goes back by its pieces
  /// (the owner, 18 Nov 2026): the piece this line returns, whole -- its
  /// weight not typed, the line not edited, removed when it stays.
  final int? pieceId;

  const PurchaseInlineItem({
    required this.name,
    required this.karat,
    required this.weightGrams,
    required this.wagePerGram,
    this.originalInvoiceItemId,
    this.maxWeightGrams,
    this.description,
    this.hasStones = false,
    this.stonesWeight = 0,
    this.stonesValue = 0,
    this.stonesKind,
    this.itemCode,
    this.barcode,
    this.category,
    this.categoryId,
    this.entryType = PurchaseInlineEntryType.item,
    this.pieceId,
  });

  PurchaseInlineItem copyWith({
    String? name,
    double? karat,
    double? weightGrams,
    double? wagePerGram,
    int? originalInvoiceItemId,
    double? maxWeightGrams,
    String? description,
    bool? hasStones,
    double? stonesWeight,
    double? stonesValue,
    String? stonesKind,
    String? itemCode,
    String? barcode,
    String? category,
    int? categoryId,
    PurchaseInlineEntryType? entryType,
  }) {
    return PurchaseInlineItem(
      name: name ?? this.name,
      karat: karat ?? this.karat,
      weightGrams: weightGrams ?? this.weightGrams,
      wagePerGram: wagePerGram ?? this.wagePerGram,
      originalInvoiceItemId:
          originalInvoiceItemId ?? this.originalInvoiceItemId,
      maxWeightGrams: maxWeightGrams ?? this.maxWeightGrams,
      description: description ?? this.description,
      hasStones: hasStones ?? this.hasStones,
      stonesWeight: stonesWeight ?? this.stonesWeight,
      stonesValue: stonesValue ?? this.stonesValue,
      stonesKind: stonesKind ?? this.stonesKind,
      itemCode: itemCode ?? this.itemCode,
      barcode: barcode ?? this.barcode,
      category: category ?? this.category,
      categoryId: categoryId ?? this.categoryId,
      entryType: entryType ?? this.entryType,
      pieceId: pieceId,
    );
  }

  /// Stones priced by the carat: out of the gold, owed in riyals (ت4).
  bool get pricedStones => hasStones && stonesKind == 'priced' && stonesWeight > 0;

  /// The line's gold: its standing weight less its priced stones (ت4);
  /// stones counted as gold stay in it.
  double get goldWeight =>
      pricedStones ? math.max(0.0, weightGrams - stonesWeight) : weightGrams;

  Map<String, dynamic> toPayload() {
    final payload = {
      'name': name,
      'karat': karat,
      'weight': weightGrams,
      if (originalInvoiceItemId != null)
        'original_invoice_item_id': originalInvoiceItemId,
      if (originalInvoiceItemId != null) 'quantity': 1,
      if (pieceId != null) 'item_id': pieceId,
      'manufacturing_wage_per_gram': wagePerGram,
      'wage_per_gram': wagePerGram,
      'wage_total': weightGrams * wagePerGram,
      'description': description,
      'item_code': itemCode,
      'barcode': barcode,
      'has_stones': hasStones,
      'stones_weight': stonesWeight,
      if (hasStones) 'stones_kind': stonesKind ?? 'as_gold',
      'stones_value': pricedStones ? stonesValue : 0.0,
      'category': category,
      'category_id': categoryId,
    };

    payload.removeWhere((key, value) => value == null);
    return payload;
  }
}

enum PurchaseInlineEntryType { item, category }

class _InlineBulkResult {
  final String name;
  final double karat;
  final double wagePerGram;
  final List<double> weights;
  final String? description;
  final String? itemCode;
  final String? barcode;
  final String? category;
  final int? categoryId;
  final PurchaseInlineEntryType entryType;

  const _InlineBulkResult({
    required this.name,
    required this.karat,
    required this.wagePerGram,
    required this.weights,
    this.description,
    this.itemCode,
    this.barcode,
    this.category,
    this.categoryId,
    this.entryType = PurchaseInlineEntryType.item,
  });
}

class _InsertNewlineIntent extends Intent {
  const _InsertNewlineIntent();
}
