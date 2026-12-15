import 'package:flutter/material.dart';

import '../api_service.dart' show PiecesMoreFilters;
import '../theme/app_tokens.dart';
import '../utils/display_date.dart';

/// The origins the server says (services/pieces.PIECE_ORIGINS), in the screen's words.
const pieceOriginLabels = <String, String>{'receipt': 'استلام من مورد', 'coding': 'ترميز', 'split': 'تفكيك'};

/// «فلاتر أخرى» (ADR-115 م3): the pieces' origin and supplier, the days they were received and the days they
/// left -- behind a button, so the list's row stays short on a phone. Returns the filters chosen, or null.
class PiecesMoreFiltersDialog extends StatefulWidget {
  const PiecesMoreFiltersDialog({super.key, required this.filters, required this.suppliers});

  final PiecesMoreFilters filters;
  final List<Map<String, dynamic>> suppliers;

  @override
  State<PiecesMoreFiltersDialog> createState() => _PiecesMoreFiltersDialogState();
}

class _PiecesMoreFiltersDialogState extends State<PiecesMoreFiltersDialog> {
  late PiecesMoreFilters _f = widget.filters;

  Future<DateTime?> _pick(DateTime? initial, String help) => showDatePicker(
        context: context,
        initialDate: initial ?? DateTime.now(),
        firstDate: DateTime(2026),
        lastDate: DateTime(2035),
        helpText: help,
      );

  Widget _day(String key, String label, DateTime? value, ValueChanged<DateTime?> set) => InputDecorator(
        decoration: InputDecoration(labelText: label, isDense: true),
        child: Row(children: [
          Expanded(
            child: InkWell(
              key: Key('more-$key'),
              onTap: () async {
                final picked = await _pick(value, label);
                if (picked != null) setState(() => set(picked));
              },
              child: Text(value == null ? 'أي يوم' : displayDate(value), key: Key('more-$key-day')),
            ),
          ),
          if (value != null)
            InkWell(key: Key('more-$key-clear'), onTap: () => setState(() => set(null)), child: const Icon(Icons.close, size: 18)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final supplierIds = {for (final s in widget.suppliers) s['id']};
    return AlertDialog(
      key: const Key('pieces-more-dialog'),
      scrollable: true,
      title: const Text('فلاتر أخرى'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          DropdownButtonFormField<String?>(
            key: const Key('more-origin'),
            initialValue: _f.origin,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'المصدر', isDense: true),
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('الكل')),
              for (final e in pieceOriginLabels.entries) DropdownMenuItem<String?>(value: e.key, child: Text(e.value)),
            ],
            onChanged: (v) => setState(() => _f = _f.copyWith(origin: v)),
          ),
          const SizedBox(height: AppSpace.md),
          DropdownButtonFormField<int?>(
            key: const Key('more-supplier'),
            initialValue: supplierIds.contains(_f.supplierId) ? _f.supplierId : null,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'المورد', isDense: true),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('الكل')),
              for (final s in widget.suppliers)
                DropdownMenuItem<int?>(
                    value: s['id'] as int?, child: Text('${s['name'] ?? ''}', overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => setState(() => _f = _f.copyWith(supplierId: v)),
          ),
          const SizedBox(height: AppSpace.md),
          Row(children: [
            Expanded(child: _day('received-from', 'استُلمت من', _f.receivedFrom, (d) => _f = _f.copyWith(receivedFrom: d))),
            const SizedBox(width: AppSpace.sm),
            Expanded(child: _day('received-to', 'إلى', _f.receivedTo, (d) => _f = _f.copyWith(receivedTo: d))),
          ]),
          const SizedBox(height: AppSpace.md),
          Row(children: [
            Expanded(child: _day('left-from', 'خرجت من', _f.leftFrom, (d) => _f = _f.copyWith(leftFrom: d))),
            const SizedBox(width: AppSpace.sm),
            Expanded(child: _day('left-to', 'إلى', _f.leftTo, (d) => _f = _f.copyWith(leftTo: d))),
          ]),
          const SizedBox(height: AppSpace.xs),
          Text('«خرجت» للقطع المباعة أو المردودة: اختر الحالة معها.', style: Theme.of(context).textTheme.bodySmall),
        ]),
      ),
      actions: [
        TextButton(
          key: const Key('more-clear'),
          onPressed: () => Navigator.of(context).pop(widget.filters.copyWith(
              origin: null, supplierId: null, receivedFrom: null, receivedTo: null, leftFrom: null, leftTo: null)),
          child: const Text('مسح'),
        ),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('رجوع')),
        FilledButton(key: const Key('more-apply'), onPressed: () => Navigator.of(context).pop(_f), child: const Text('تطبيق')),
      ],
    );
  }
}
