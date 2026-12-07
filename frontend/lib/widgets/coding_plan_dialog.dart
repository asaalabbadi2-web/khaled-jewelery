import 'package:flutter/material.dart';

import 'inline_number_cell.dart' show readTypedNumber;

/// «العدد المسبق» of one model (the owner, 7 Dec 2026): how many of each of its sizes were counted in the piles
/// -- one number when the model has no sizes. Empty or zero: that size not counted. A count below what is
/// coded of it already is refused here, saying how many are. Returns {size id (null: none): count}, or null.
class CodingPlanDialog extends StatefulWidget {
  const CodingPlanDialog({
    super.key,
    required this.modelName,
    required this.sizes,
    required this.counts,
    required this.coded,
  });

  final String modelName;

  /// The sizes offered for it: {id, label}; none, one count for the model.
  final List<Map<String, dynamic>> sizes;
  final Map<int?, int> counts;
  final Map<int?, int> coded;

  @override
  State<CodingPlanDialog> createState() => _CodingPlanDialogState();
}

class _CodingPlanDialogState extends State<CodingPlanDialog> {
  late final List<(int?, String)> _rows = widget.sizes.isEmpty
      ? const [(null, 'العدد')]
      : [for (final s in widget.sizes) ((s['id'] as num).toInt(), 'مقاس ${s['label']}')];
  late final Map<int?, TextEditingController> _fields = {
    for (final (id, _) in _rows)
      id: TextEditingController(text: widget.counts[id] == null ? '' : '${widget.counts[id]}'),
  };
  final Map<int?, String> _refused = {};

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  int _count(int? id) => (readTypedNumber(_fields[id]!.text) ?? 0).floor();

  void _save() {
    final refused = <int?, String>{};
    for (final (id, _) in _rows) {
      final done = widget.coded[id] ?? 0;
      final count = _count(id);
      if (count > 0 && count < done) refused[id] = 'رُمّز منه $done: العدد $done أو أكثر';
    }
    setState(() => _refused
      ..clear()
      ..addAll(refused));
    if (refused.isNotEmpty) return;
    Navigator.of(context).pop({for (final (id, _) in _rows) id: _count(id)});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text('العدد المسبق — ${widget.modelName}'),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('اكتب عدد القطع في كل كومة كما عددتموها. الفارغ لا يُعدّ.', style: theme.textTheme.bodySmall),
                const SizedBox(height: 8),
                for (final (id, words) in _rows)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: TextField(
                      key: Key('plan-count-${id ?? 0}'),
                      controller: _fields[id],
                      keyboardType: TextInputType.number,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: words,
                        helperText: (widget.coded[id] ?? 0) > 0 ? 'رُمّز منه ${widget.coded[id]}' : null,
                        errorText: _refused[id],
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                // the model's count: its sizes' sum, to be held against the pieces on the table
                if (_rows.length > 1)
                  Text(
                    'المجموع: ${_rows.fold<int>(0, (sum, row) => sum + _count(row.$1))}',
                    key: const Key('plan-total'),
                    style: theme.textTheme.titleSmall,
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('إلغاء')),
          FilledButton(key: const Key('plan-save'), onPressed: _save, child: const Text('احفظ العدد')),
        ],
      ),
    );
  }
}
