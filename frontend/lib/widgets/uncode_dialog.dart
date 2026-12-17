import 'package:flutter/material.dart';

import '../utils/bidi.dart';
import '../utils/currency_utils.dart' show formatGrams;

/// What «إلغاء الترميز» was answered: its reason, and whether its gold goes to the place's «بلا تصنيف».
class UncodeChoice {
  const UncodeChoice(this.reason, {this.toUnclassified = false});
  final String reason;
  final bool toUnclassified;
}

/// «إلغاء الترميز»'s question -- the station's (one piece, or several chosen) and «القطع»'s: what it does,
/// where the gold goes, and its reason.
///
/// The owner, 17 Dec 2026: sets coded as necklaces were undone, their gold left on «عقد ذهب 21» without a
/// word, and the sets coded again took the same gold from «بلا تصنيف 21» until it ran out. Now the dialog
/// always says where the gold goes ([toCategory]); and an open batch's piece ([mayUnclassified]) may send it
/// to the place's «بلا تصنيف» instead, the category the mistake -- its reason «تصنيف خطأ» written for it.
/// The default is its category, as ever. Keys under [keyPrefix]: -reason, -sure, -to-category,
/// -to-unclassified.
class UncodeDialog extends StatefulWidget {
  const UncodeDialog({
    super.key,
    required this.title,
    required this.body,
    required this.grams,
    required this.toCategory,
    required this.mayUnclassified,
    required this.action,
    required this.keyPrefix,
    this.karat,
    this.placeName,
  });

  final String title;

  /// What else it does -- its chip, its number, its label.
  final String body;
  final double grams;

  /// Where its gold goes by default, in words: «عقد ذهب 21» في «الذهب المعروض», or the line's rest.
  final String toCategory;
  final bool mayUnclassified;
  final String action;
  final String keyPrefix;
  final int? karat;
  final String? placeName;

  static const wrongCategory = 'تصنيف خطأ';

  @override
  State<UncodeDialog> createState() => _UncodeDialogState();
}

class _UncodeDialogState extends State<UncodeDialog> {
  final _reason = TextEditingController();
  bool _toUnclassified = false;

  @override
  void initState() {
    super.initState();
    _reason.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  String get _grams => ltrIsolate(formatGrams(widget.grams, decimals: 2));

  String get _unclassified {
    final karat = widget.karat == null ? '' : ' عيار ${widget.karat}';
    final place = widget.placeName == null ? '' : ' في «${widget.placeName}»';
    return '«بلا تصنيف»$karat$place';
  }

  void _choose(bool toUnclassified) => setState(() {
        _toUnclassified = toUnclassified;
        if (toUnclassified && _reason.text.trim().isEmpty) _reason.text = UncodeDialog.wrongCategory;
      });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = widget.keyPrefix;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text(widget.title),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(widget.body),
            const SizedBox(height: 12),
            if (widget.mayUnclassified) ...[
              Text('أين يعود وزنها؟', style: theme.textTheme.titleSmall),
              const SizedBox(height: 6),
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment(value: false, label: Text('تصنيفها', key: Key('$p-to-category'))),
                  ButtonSegment(value: true, label: Text('بلا تصنيف', key: Key('$p-to-unclassified'))),
                ],
                selected: {_toUnclassified},
                onSelectionChanged: (s) => _choose(s.first),
              ),
              const SizedBox(height: 8),
            ],
            // where the gold goes, said whatever is chosen (the owner, 17 Dec 2026: nothing said it)
            Text(
              _toUnclassified
                  ? 'يعود وزنها ($_grams جم) إلى $_unclassified، لا إلى ${widget.toCategory}.'
                  : 'يعود وزنها ($_grams جم) إلى ${widget.toCategory}.',
              key: Key('$p-grams-to'),
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.bold),
            ),
            if (_toUnclassified)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('فقط إن كان التصنيف نفسه خطأ: تُرمَّز بعدها في تصنيفها الصحيح من «بلا تصنيف».',
                    style: theme.textTheme.bodySmall),
              ),
            const SizedBox(height: 12),
            TextField(
              key: Key('$p-reason'),
              controller: _reason,
              maxLength: 200,
              decoration: const InputDecoration(labelText: 'السبب'),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('رجوع')),
          FilledButton(
            key: Key('$p-sure'),
            // no reason, no press: never a dialog that closes and does nothing (FC-4)
            onPressed: _reason.text.trim().isEmpty
                ? null
                : () => Navigator.of(context).pop(UncodeChoice(_reason.text.trim(), toUnclassified: _toUnclassified)),
            child: Text(widget.action),
          ),
        ],
      ),
    );
  }
}
