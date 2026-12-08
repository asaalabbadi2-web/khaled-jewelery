import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_tokens.dart';
import 'app_feedback.dart';
import 'piece_label_actions.dart';

/// A piece's words (ADR-093 §5): its name, description, model and size -- descriptions, recorded by the server;
/// its book facts stay. One edit, from «القطع» and from the coding station (the owner, 8 Dec 2026: «وجدت فيما
/// بعد انه يمكننا تعديل المقاس وغيره في القطع» -- 17 pieces undone that day, most of them for their size, a
/// number and a label destroyed for a word).
///
/// Its label carries its model -- else its category -- and its size (services/label_printing.label_facts):
/// either edited on a label printed, the label says the old, and its reprint is offered, its reason the edit
/// itself as the server says it changed.
///
/// [models]: the piece's category's; [sizesFor]: the sizes a model offers -- its own, else its category's.
/// Returns the piece as the server has it after, or null.
Future<Map<String, dynamic>?> editPieceWords(
  BuildContext context, {
  required ApiService api,
  required PieceLabelActions labels,
  required Map<String, dynamic> piece,
  required List<Map<String, dynamic>> models,
  required List<Map<String, dynamic>> Function(Map<String, dynamic>? model) sizesFor,
}) async {
  final name = TextEditingController(text: '${piece['name'] ?? ''}');
  final description = TextEditingController(text: '${piece['description'] ?? ''}');
  int? modelId = (piece['model'] as Map?)?['id'] as int?;
  int? sizeId = (piece['size'] as Map?)?['id'] as int?;
  List<Map<String, dynamic>> offered() => sizesFor(models.where((m) => m['id'] == modelId).firstOrNull);

  final saved = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialog) => AlertDialog(
        title: Text('تعديل ${piece['item_code']}'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: const Key('piece-edit-name'),
                  controller: name,
                  decoration: const InputDecoration(labelText: 'الاسم'),
                ),
                const SizedBox(height: AppSpace.md),
                TextField(
                  key: const Key('piece-edit-description'),
                  controller: description,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: 'الوصف'),
                ),
                const SizedBox(height: AppSpace.md),
                DropdownButtonFormField<int?>(
                  key: const Key('piece-edit-model'),
                  initialValue: modelId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'الموديل'),
                  items: [
                    const DropdownMenuItem<int?>(value: null, child: Text('بلا موديل')),
                    for (final m in models)
                      DropdownMenuItem<int?>(value: m['id'] as int, child: Text('${m['name']}')),
                  ],
                  onChanged: (v) => setDialog(() {
                    modelId = v;
                    if (!offered().any((s) => s['id'] == sizeId)) sizeId = null;
                  }),
                ),
                if (offered().isNotEmpty) ...[
                  const SizedBox(height: AppSpace.md),
                  DropdownButtonFormField<int?>(
                    key: ValueKey('piece-edit-size-$modelId'),
                    initialValue: sizeId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'المقاس'),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('بلا مقاس')),
                      for (final s in offered())
                        DropdownMenuItem<int?>(value: s['id'] as int, child: Text('${s['label']}')),
                    ],
                    onChanged: (v) => setDialog(() => sizeId = v),
                  ),
                ],
                const SizedBox(height: AppSpace.md),
                Text(
                  'الوزن والعيار والتصنيف والأحجار والمصنعية حقائق استلامها، فلا تُعدَّل. '
                  'الاسم والوصف والموديل والمقاس أوصاف، ويُسجَّل كل تعديل لها.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
          FilledButton(
            key: const Key('piece-edit-save'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('حفظ'),
          ),
        ],
      ),
    ),
  );
  if (saved != true || !context.mounted) return null;
  if (name.text.trim().isEmpty) {
    AppFeedback.warning(context, 'اسم القطعة لا يكون فارغًا');
    return null;
  }
  final Map<String, dynamic> body;
  try {
    body = await api.updatePiece(piece['id'] as int, {
      'name': name.text.trim(),
      'description': description.text.trim(),
      'model_id': modelId,
      'size_id': sizeId,
    });
  } catch (error) {
    if (context.mounted) AppFeedback.error(context, error, title: 'لم يُحفظ التعديل');
    return null;
  }
  if (!context.mounted) return null;
  AppFeedback.success(context, 'حُفظ تعديل القطعة ${piece['item_code']}');
  final after = Map<String, dynamic>.from(body['piece'] as Map? ?? const {});
  final changed = Map<String, dynamic>.from(body['changed'] as Map? ?? const {});
  final onLabel = [
    for (final (key, words) in const [('model', 'الموديل'), ('size', 'المقاس')])
      if (changed[key] is List) '$words ${(changed[key] as List)[0] ?? 'بلا'} ← ${(changed[key] as List)[1] ?? 'بلا'}',
  ];
  final label = piece['label'] as Map?;
  final printed = label == null ? piece['tag'] != null : label['status'] == 'completed';
  if (onLabel.isNotEmpty && printed) {
    final now = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        key: const Key('piece-reprint-offer'),
        title: const Text('البطاقة المطبوعة تحمل الوصف القديم'),
        content: Text('${onLabel.join('، ')}.\nأعد طباعة بطاقة ${piece['item_code']} وأتلف القديمة.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: const Text('لاحقًا')),
          FilledButton(
            key: const Key('piece-reprint-now'),
            onPressed: () => Navigator.of(dialog).pop(true),
            child: const Text('أعد طباعتها'),
          ),
        ],
      ),
    );
    if (now == true && context.mounted) {
      await labels.print(context, {...piece, ...after}, kind: 'reprint', reason: 'تعديل ${onLabel.join('، ')}');
    }
  }
  return after;
}
