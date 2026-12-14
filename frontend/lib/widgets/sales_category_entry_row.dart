import 'package:flutter/material.dart';

import '../services/scale/scale_field.dart';
import '../services/scale/scale_service.dart';
import 'inline_number_cell.dart';
import 'scale_strip.dart';
import '../utils/arabic_search.dart';

/// One category line of a sale, as the entry row hands it back.
class SalesCategoryEntry {
  final Map<String, dynamic> category;
  final int karat;
  final double weight;
  final double wage;
  final int count;

  /// The line's total with VAT when the seller fixed it, else null.
  final double? amount;

  /// Where its weight came from (ADR-106): 'scale' or 'typed'.
  final String weightSource;

  const SalesCategoryEntry({
    required this.category,
    required this.karat,
    required this.weight,
    required this.wage,
    required this.count,
    this.amount,
    this.weightSource = 'typed',
  });
}

const _sellableKarats = [18, 21, 22, 24];

int? _categoryKarat(Map<String, dynamic> category) {
  final k = int.tryParse('${category['karat'] ?? ''}');
  return _sellableKarats.contains(k) ? k : null;
}

double? _categoryWage(Map<String, dynamic> category) {
  final raw = category['default_wage'];
  final w = raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
  return (w != null && w > 0) ? w : null;
}

/// A sale's lines typed in one row (SALES-UX-3): the category, its weight,
/// Enter to the amount, Enter. The category's karat and wage hold when it has them; the weight is
/// the line's, the count a note. 2,549 of the 2,576 lines on the 6 Oct copy
/// are category lines, and a dialog opened for each.
class SalesCategoryEntryRow extends StatefulWidget {
  final List<Map<String, dynamic>> categories;
  final int mainKarat;
  final ValueChanged<SalesCategoryEntry> onAdd;

  /// The wage is the pool's cost, the server's (ADR-096 ت2): no field to
  /// type, no category's wage -- the screen asks the server for the line.
  final bool wageFromPool;

  /// The app's scale (ADR-106; the owner, 14 Dec 2026: «الميزان في فاتورة البيع»): the weight on the pan
  /// written once stable while a category is chosen, the strip under the row -- where a scale is.
  final ScaleService? scale;
  final Map<String, dynamic> settings;

  const SalesCategoryEntryRow({
    super.key,
    required this.categories,
    required this.mainKarat,
    required this.onAdd,
    this.wageFromPool = false,
    this.scale,
    this.settings = const {},
  });

  @override
  State<SalesCategoryEntryRow> createState() => SalesCategoryEntryRowState();
}

class SalesCategoryEntryRowState extends State<SalesCategoryEntryRow> {
  final _weight = TextEditingController();
  final _wage = TextEditingController(text: '0');
  final _count = TextEditingController(text: '1');
  final _amount = TextEditingController();
  final _categoryFocus = FocusNode();
  final _weightFocus = FocusNode();
  final _wageFocus = FocusNode();
  final _amountFocus = FocusNode();
  TextEditingController? _categoryText;

  Map<String, dynamic>? _category;
  late int _karat = widget.mainKarat;
  String? _error;

  /// The scale writes the weight (ADR-106): only while a category is chosen; a weight typed never
  /// overwritten; the next line's only after the pan was seen empty.
  late final ScaleField _scaleField;

  @override
  void initState() {
    super.initState();
    _scaleField = ScaleField(scale: widget.scale, controller: _weight, onTaken: _scaleTook)
      ..accepts = (() => mounted && _category != null)
      ..start();
  }

  void _scaleTook() {
    if (!mounted) return;
    setState(() {});
    _weightFocus.requestFocus();
    _weight.selection = TextSelection(baseOffset: 0, extentOffset: _weight.text.length);
  }

  int? get _lockedKarat =>
      _category == null ? null : _categoryKarat(_category!);
  double? get _lockedWage => widget.wageFromPool
      ? 0.0
      : (_category == null ? null : _categoryWage(_category!));

  @override
  void dispose() {
    _scaleField.dispose();
    _weight.dispose();
    _wage.dispose();
    _count.dispose();
    _amount.dispose();
    _categoryFocus.dispose();
    _weightFocus.dispose();
    _wageFocus.dispose();
    _amountFocus.dispose();
    super.dispose();
  }

  void _choose(Map<String, dynamic> category) {
    setState(() {
      _category = category;
      _error = null;
      final k = _categoryKarat(category);
      if (k != null) _karat = k;
      final w = widget.wageFromPool ? null : _categoryWage(category);
      _wage.text = widget.wageFromPool
          ? ''
          : w == null
          ? '0'
          : w.toStringAsFixed(w.truncateToDouble() == w ? 0 : 2);
    });
    _weightFocus.requestFocus();
  }

  /// A category chosen from outside the row -- a stand's label read (ADR-114 س3): its name in the
  /// field, its karat and wage as when picked, the cursor in the weight. False when the row does not
  /// offer it (one by the piece, or not loaded).
  bool chooseCategoryId(int id) {
    final category = widget.categories.where((c) => c['id'] == id).firstOrNull;
    if (category == null) return false;
    _categoryText?.text = '${category['name'] ?? ''}';
    _choose(category);
    return true;
  }

  void _add() {
    final category = _category;
    final weight = readTypedNumber(_weight.text) ?? 0;
    if (category == null) {
      setState(() => _error = 'اختر التصنيف');
      _categoryFocus.requestFocus();
      return;
    }
    if (weight <= 0) {
      setState(() => _error = 'أدخل الوزن');
      _weightFocus.requestFocus();
      return;
    }
    final amount = readTypedNumber(_amount.text);
    widget.onAdd(
      SalesCategoryEntry(
        category: category,
        karat: _lockedKarat ?? _karat,
        weight: weight,
        wage: _lockedWage ?? readTypedNumber(_wage.text) ?? 0,
        count:
            int.tryParse(
              readTypedNumber(_count.text)?.toInt().toString() ?? '',
            ) ??
            1,
        amount: (amount != null && amount > 0) ? amount : null,
        weightSource: _scaleField.sent,
      ),
    );
    _scaleField.saved();
    // Every field starts over for the next category (the owner, 25 Oct
    // 2026): the line was added, and the row held its category, wage and
    // count for a repeat that seldom came.
    setState(() {
      _error = null;
      _category = null;
      _karat = widget.mainKarat;
    });
    _categoryText?.clear();
    _weight.clear();
    _amount.clear();
    _wage.text = '0';
    _count.text = '1';
    _categoryFocus.requestFocus();
  }

  InputDecoration _decoration(String label) => InputDecoration(
    labelText: label,
    border: const OutlineInputBorder(),
    isDense: true,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lockedKarat = _lockedKarat;
    final lockedWage = _lockedWage;

    final category = RawAutocomplete<Map<String, dynamic>>(
      focusNode: _categoryFocus,
      textEditingController: _categoryText ??= TextEditingController(),
      displayStringForOption: (c) => '${c['name'] ?? ''}',
      optionsBuilder: (value) {
        if (value.text.trim().isEmpty) return widget.categories.take(8);
        // its letters read as one (the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف»)
        return widget.categories.where((c) => searchMatches(value.text, [c['name']])).take(8);
      },
      onSelected: _choose,
      fieldViewBuilder: (context, controller, focus, onSubmit) => TextField(
        key: const Key('sales-entry-category'),
        controller: controller,
        focusNode: focus,
        decoration: _decoration('التصنيف'),
        textInputAction: TextInputAction.next,
        onChanged: (_) {
          if (_category != null) setState(() => _category = null);
        },
        onSubmitted: (_) {
          // Enter on a typed name takes the first match.
          final q = controller.text.trim();
          final first = widget.categories.where((c) => searchMatches(q, [c['name']]));
          if (_category == null && q.isNotEmpty && first.isNotEmpty) {
            controller.text = '${first.first['name']}';
            _choose(first.first);
          }
        },
      ),
      optionsViewBuilder: (context, onSelected, options) => Align(
        alignment: AlignmentDirectional.topStart,
        child: Material(
          elevation: 4,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240, maxWidth: 320),
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final option in options)
                  ListTile(
                    dense: true,
                    title: Text('${option['name'] ?? ''}'),
                    trailing: _categoryKarat(option) == null
                        ? null
                        : Text('${_categoryKarat(option)}'),
                    onTap: () => onSelected(option),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    final karat = lockedKarat != null
        ? Chip(label: Text('عيار التصنيف $lockedKarat'))
        : SegmentedButton<int>(
            segments: [
              for (final k in _sellableKarats)
                ButtonSegment(value: k, label: Text('$k')),
            ],
            selected: {_karat},
            showSelectedIcon: false,
            onSelectionChanged: (s) => setState(() => _karat = s.first),
          );

    final wage = SizedBox(
      width: 110,
      child: TextField(
        controller: _wage,
        focusNode: _wageFocus,
        enabled: lockedWage == null,
        decoration: _decoration(
          widget.wageFromPool
              ? 'التكلفة من الوعاء'
              : lockedWage == null ? 'أجرة/جم' : 'الأجرة من التصنيف',
        ),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: typedNumberFormatters(),
        textInputAction: TextInputAction.next,
        onSubmitted: (_) => _weightFocus.requestFocus(),
      ),
    );

    final weight = SizedBox(
      width: 160,
      child: TextField(
        key: const Key('sales-entry-weight'),
        controller: _weight,
        focusNode: _weightFocus,
        decoration: _decoration('الوزن الكلي (جم)').copyWith(
          // from the scale: said beside it (ADR-106)
          prefixIcon: _scaleField.source == 'scale'
              ? const Tooltip(key: Key('sales-entry-weight-from-scale'), message: 'من الميزان', child: Icon(Icons.scale, size: 18))
              : null,
        ),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: typedNumberFormatters(),
        // typed by hand -- or the scale's figure edited: the hand's (ADR-106)
        onChanged: (text) => setState(() => _scaleField.typed(text)),
        // Enter goes on to the amount; the line is added from there (the
        // owner, 25 Oct 2026: Enter on the weight skipped the amount).
        textInputAction: TextInputAction.next,
        onSubmitted: (_) => _amountFocus.requestFocus(),
      ),
    );

    final count = SizedBox(
      width: 90,
      child: TextField(
        key: const Key('sales-entry-count'),
        controller: _count,
        decoration: _decoration('العدد'),
        keyboardType: TextInputType.number,
        inputFormatters: typedNumberFormatters(),
        textInputAction: TextInputAction.next,
        onSubmitted: (_) => _weightFocus.requestFocus(),
      ),
    );

    final amount = SizedBox(
      width: 150,
      child: TextField(
        key: const Key('sales-entry-amount'),
        controller: _amount,
        focusNode: _amountFocus,
        decoration: _decoration('الإجمالي (اختياري)'),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: typedNumberFormatters(),
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _add(),
      ),
    );

    final addButton = FilledButton.icon(
      onPressed: _add,
      icon: const Icon(Icons.keyboard_return),
      label: const Text('إضافة'),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(width: 220, child: category),
            karat,
            wage,
            count,
            weight,
            amount,
            addButton,
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 4),
          Text(
            _error!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ],
        // the scale, where one is (its strip's own rule): the weight sold on its pan
        if (widget.scale != null) ...[
          const SizedBox(height: 8),
          ScaleStrip(
            scale: widget.scale!,
            settings: widget.settings,
            keyPrefix: 'sales-entry',
            canTake: _category != null,
            onTake: (grams) => _scaleField.take(grams),
          ),
        ],
      ],
    );
  }
}
