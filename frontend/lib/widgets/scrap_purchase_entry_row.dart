import 'package:flutter/material.dart';

import '../services/scale/scale_field.dart';
import '../services/scale/scale_link.dart';
import '../services/scale/scale_service.dart';
import 'inline_number_cell.dart';
import 'scale_strip.dart';
import '../utils/arabic_search.dart';

/// One line of a scrap purchase, as the entry row hands it back.
class ScrapPurchaseEntry {
  final Map<String, dynamic> category;
  final int karat;
  final double standing;
  final double stones;

  /// What is paid for the line, or 0 to price it by its weight.
  final double amount;

  /// Where its standing weight came from (ADR-106): 'scale' or 'typed'; null with no weight.
  final String? weightSource;

  /// What was bought, said beside its scrap category (ADR-107 §5); empty, none.
  final String description;

  const ScrapPurchaseEntry({
    required this.category,
    required this.karat,
    required this.standing,
    required this.stones,
    required this.amount,
    this.weightSource,
    this.description = '',
  });
}

const _buyableKarats = [18, 21, 22, 24];

int? _categoryKarat(Map<String, dynamic> category) {
  final k = int.tryParse('${category['karat'] ?? ''}');
  return _buyableKarats.contains(k) ? k : null;
}

/// A scrap purchase's lines typed in one row (SALES-UX-9): the scrap category
/// (its kind, ADR-107 §5 -- the screen hands the scrap ones alone) and what was
/// bought in a description beside it (the owner, 1 Dec 2026), then
/// its karat, the standing weight, the stones and the amount paid; Enter adds
/// the line and returns to the standing weight. 610 of the 776 scrap
/// purchases on the 6 Oct copy are of one line, and a dialog opened for each.
/// The dialog stays for the rare fields (wage, count).
class ScrapPurchaseEntryRow extends StatefulWidget {
  final List<Map<String, dynamic>> categories;
  final int mainKarat;
  final ValueChanged<ScrapPurchaseEntry> onAdd;

  /// The app's scale (ADR-106): the gold on the pan written as the standing weight once stable.
  final ScaleService? scale;

  /// The system's settings: the scale's port is opened with theirs.
  final Map<String, dynamic> settings;

  const ScrapPurchaseEntryRow({
    super.key,
    required this.categories,
    required this.mainKarat,
    required this.onAdd,
    this.scale,
    this.settings = const {},
  });

  @override
  State<ScrapPurchaseEntryRow> createState() => _ScrapPurchaseEntryRowState();
}

class _ScrapPurchaseEntryRowState extends State<ScrapPurchaseEntryRow> {
  final _standing = TextEditingController();
  final _stones = TextEditingController();
  final _amount = TextEditingController();
  final _categoryText = TextEditingController();
  final _description = TextEditingController();
  final _categoryFocus = FocusNode();
  final _standingFocus = FocusNode();
  final _stonesFocus = FocusNode();
  final _amountFocus = FocusNode();

  Map<String, dynamic>? _category;
  late int _karat = _startKarat;

  /// The karat a line starts from: the settings' main karat -- never a fixed
  /// one (the owner, 20 Oct 2026); the settings hold it among the buyable.
  int get _startKarat => widget.mainKarat;
  String? _error;

  int? get _lockedKarat =>
      _category == null ? null : _categoryKarat(_category!);

  late final ScaleField _scaleField = ScaleField(
    scale: widget.scale,
    controller: _standing,
    onTaken: () {
      if (!mounted) return;
      setState(() => _error = null);
      _standingFocus.requestFocus();
    },
  );

  @override
  void initState() {
    super.initState();
    _scaleField
      ..accepts = (() => mounted)
      ..start();
    widget.scale?.autoConnect(ScalePortSettings.fromSettings(widget.settings));
  }

  @override
  void dispose() {
    _scaleField.dispose();
    _standing.dispose();
    _stones.dispose();
    _amount.dispose();
    _categoryText.dispose();
    _description.dispose();
    _categoryFocus.dispose();
    _standingFocus.dispose();
    _stonesFocus.dispose();
    _amountFocus.dispose();
    super.dispose();
  }

  void _choose(Map<String, dynamic> category) {
    setState(() {
      _category = category;
      _error = null;
      final k = _categoryKarat(category);
      if (k != null) _karat = k;
    });
    _standingFocus.requestFocus();
  }

  void _add() {
    final category = _category;
    final standing = readTypedNumber(_standing.text) ?? 0;
    final stones = readTypedNumber(_stones.text) ?? 0;
    final amount = readTypedNumber(_amount.text) ?? 0;
    String? error;
    FocusNode? focus;
    if (category == null) {
      error = 'اختر التصنيف';
      focus = _categoryFocus;
    } else if (standing <= 0 && amount <= 0) {
      error = 'أدخل الوزن القائم أو المبلغ';
      focus = _standingFocus;
    } else if (stones > 0 && stones >= standing) {
      // A line of stones alone has no gold to buy.
      error = 'الأحجار أثقل من الوزن القائم';
      focus = _stonesFocus;
    }
    if (error != null) {
      setState(() => _error = error);
      focus?.requestFocus();
      return;
    }
    widget.onAdd(
      ScrapPurchaseEntry(
        category: category!,
        karat: _lockedKarat ?? _karat,
        standing: standing,
        stones: stones,
        amount: amount,
        weightSource: standing > 0 ? _scaleField.sent : null,
        description: _description.text,
      ),
    );
    _scaleField.saved();
    // Every field starts over for the next category (the owner, 25 Oct
    // 2026): the row held its category for a repeat that seldom came.
    setState(() {
      _error = null;
      _category = null;
      _karat = _startKarat;
    });
    _categoryText.clear();
    _description.clear();
    _standing.clear();
    _stones.clear();
    _amount.clear();
    _categoryFocus.requestFocus();
  }

  InputDecoration _decoration(String label) => InputDecoration(
    labelText: label,
    border: const OutlineInputBorder(),
    isDense: true,
  );

  Widget _number({
    required String keyName,
    required TextEditingController controller,
    required FocusNode focus,
    required String label,
    required double width,
    required VoidCallback onSubmitted,
    bool last = false,
    ValueChanged<String>? onChanged,
    Widget? suffix,
  }) => SizedBox(
    width: width,
    child: TextField(
      key: Key('scrap-entry-$keyName'),
      controller: controller,
      focusNode: focus,
      decoration: _decoration(label).copyWith(suffixIcon: suffix),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: typedNumberFormatters(),
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      onChanged: onChanged,
      onSubmitted: (_) => onSubmitted(),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lockedKarat = _lockedKarat;

    final category = RawAutocomplete<Map<String, dynamic>>(
      focusNode: _categoryFocus,
      textEditingController: _categoryText,
      displayStringForOption: (c) => '${c['name'] ?? ''}',
      optionsBuilder: (value) {
        if (value.text.trim().isEmpty) return widget.categories.take(8);
        // its letters read as one (the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف»)
        return widget.categories.where((c) => searchMatches(value.text, [c['name']])).take(8);
      },
      onSelected: _choose,
      fieldViewBuilder: (context, controller, focus, onSubmit) => TextField(
        key: const Key('scrap-entry-category'),
        controller: controller,
        focusNode: focus,
        // a scrap purchase starts at its category (the owner, 4 Dec 2026): the quick
        // field above it is the rare piece of ours bought back
        autofocus: true,
        decoration: _decoration('التصنيف'),
        textInputAction: TextInputAction.next,
        onChanged: (_) {
          if (_category != null) setState(() => _category = null);
        },
        onSubmitted: (_) {
          // Enter on a typed name takes the first match.
          final q = controller.text.trim();
          final matches = widget.categories.where((c) => searchMatches(q, [c['name']]));
          if (_category == null && q.isNotEmpty && matches.isNotEmpty) {
            controller.text = '${matches.first['name']}';
            _choose(matches.first);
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
              for (final k in _buyableKarats)
                ButtonSegment(value: k, label: Text('$k')),
            ],
            selected: {_karat},
            showSelectedIcon: false,
            onSelectionChanged: (s) => setState(() => _karat = s.first),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(width: 200, child: category),
            karat,
            // optional, so Enter on the category goes on to the weight; a tap reaches it
            SizedBox(
              width: 180,
              child: TextField(
                key: const Key('scrap-entry-description'),
                controller: _description,
                decoration: _decoration('الوصف (اختياري)'),
                textInputAction: TextInputAction.next,
                onSubmitted: (_) => _standingFocus.requestFocus(),
              ),
            ),
            _number(
              keyName: 'standing',
              controller: _standing,
              focus: _standingFocus,
              label: 'الوزن القائم (جم)',
              width: 150,
              onSubmitted: () => _stonesFocus.requestFocus(),
              // typed by hand -- or the scale's figure edited: the hand's (ADR-106)
              onChanged: (text) => setState(() => _scaleField.typed(text)),
              suffix: _scaleField.source == 'scale'
                  ? const Tooltip(message: 'من الميزان', child: Icon(Icons.scale, size: 18))
                  : null,
            ),
            _number(
              keyName: 'stones',
              controller: _stones,
              focus: _stonesFocus,
              label: 'الأحجار (جم)',
              width: 120,
              onSubmitted: () => _amountFocus.requestFocus(),
            ),
            _number(
              keyName: 'amount',
              controller: _amount,
              focus: _amountFocus,
              label: 'المبلغ',
              width: 140,
              onSubmitted: _add,
              last: true,
            ),
            FilledButton.icon(
              key: const Key('scrap-entry-add'),
              onPressed: _add,
              icon: const Icon(Icons.keyboard_return),
              label: const Text('إضافة'),
            ),
          ],
        ),
        if (widget.scale != null) ...[
          const SizedBox(height: 6),
          ScaleStrip(
            scale: widget.scale!,
            settings: widget.settings,
            keyPrefix: 'scrap',
            onTake: (grams) => setState(() => _scaleField.take(grams)),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 4),
          Text(
            _error!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ],
      ],
    );
  }
}
