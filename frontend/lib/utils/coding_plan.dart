import 'dart:convert';

/// «العدد المسبق» of a line at the station (the owner, 7 Dec 2026: «ما رأيك ان يكون هناك عدد للموديل وعدد لكل
/// مقاس؟» -- «اختياري» -- «يرفض»): before coding, the pieces sorted into piles and counted by eye -- how many of
/// each model and size. A piece past its count, or of a model and size not counted, is refused; what is left
/// of each is said. What was coded is the server's: the line's pieces, never a count kept here -- so a screen
/// opened again, or another device, reads the same. The count itself is the coder's, kept on this device.
class CodingPlan {
  CodingPlan([Map<String, PlanEntry>? entries]) : entries = entries ?? {};

  final Map<String, PlanEntry> entries;

  bool get active => entries.isNotEmpty;

  static String keyOf(int? modelId, int? sizeId) => '${modelId ?? 0}:${sizeId ?? 0}';

  /// The line's pieces of this model and size -- an uncoded one is not a piece.
  static int coded(List<Map<String, dynamic>> pieces, int? modelId, int? sizeId) => pieces
      .where((p) =>
          p['uncoded_at'] == null &&
          ((p['model'] as Map?)?['id'] as num?)?.toInt() == modelId &&
          ((p['size'] as Map?)?['id'] as num?)?.toInt() == sizeId)
      .length;

  /// A piece of [modelId] and [sizeId] next: allowed, or why not.
  PlanCheck check(List<Map<String, dynamic>> pieces, int? modelId, int? sizeId, {required String words}) {
    if (!active) return const PlanCheck.free();
    final entry = entries[keyOf(modelId, sizeId)];
    if (entry == null) return PlanCheck.notCounted(words);
    final done = coded(pieces, modelId, sizeId);
    if (done >= entry.count) return PlanCheck.full(entry, done);
    return PlanCheck.left(entry, entry.count - done);
  }

  /// The counts not reached: each with what is left.
  List<(PlanEntry, int)> unfinished(List<Map<String, dynamic>> pieces) => [
        for (final e in entries.values)
          if (coded(pieces, e.modelId, e.sizeId) < e.count) (e, e.count - coded(pieces, e.modelId, e.sizeId)),
      ];

  /// Each model counted -- its sizes' sum -- with what of it is coded: (its name, coded, count).
  List<(String, int, int)> byModel(List<Map<String, dynamic>> pieces) {
    final out = <int?, (String, int, int)>{};
    for (final e in entries.values) {
      final (name, done, count) = out[e.modelId] ?? (e.modelName, 0, 0);
      out[e.modelId] = (name, done + coded(pieces, e.modelId, e.sizeId).clamp(0, e.count), count + e.count);
    }
    return out.values.toList();
  }

  void put(PlanEntry entry) {
    final key = keyOf(entry.modelId, entry.sizeId);
    if (entry.count <= 0) {
      entries.remove(key);
    } else {
      entries[key] = entry;
    }
  }

  void raise(int? modelId, int? sizeId, {required String modelName, String? sizeLabel}) {
    final e = entries[keyOf(modelId, sizeId)];
    put(PlanEntry(
        modelId: modelId, modelName: modelName, sizeId: sizeId, sizeLabel: sizeLabel, count: (e?.count ?? 0) + 1));
  }

  String encode() => jsonEncode([for (final e in entries.values) e.toJson()]);

  static CodingPlan decode(String? raw) {
    final plan = CodingPlan();
    if (raw == null || raw.trim().isEmpty) return plan;
    try {
      for (final e in jsonDecode(raw) as List) {
        plan.put(PlanEntry.fromJson(Map<String, dynamic>.from(e as Map)));
      }
    } catch (_) {
      // a count unreadable is no count: the station codes as it did
    }
    return plan;
  }
}

/// One pile: a model (none: «بلا موديل») and a size (none: «بلا مقاس»), and how many.
class PlanEntry {
  const PlanEntry({required this.modelId, required this.modelName, required this.sizeId, this.sizeLabel,
      required this.count});

  final int? modelId;
  final String modelName;
  final int? sizeId;
  final String? sizeLabel;
  final int count;

  String get words => '$modelName${sizeLabel == null ? '' : ' مقاس $sizeLabel'}';

  Map<String, dynamic> toJson() =>
      {'model_id': modelId, 'model_name': modelName, 'size_id': sizeId, 'size_label': sizeLabel, 'count': count};

  factory PlanEntry.fromJson(Map<String, dynamic> j) => PlanEntry(
        modelId: (j['model_id'] as num?)?.toInt(),
        modelName: '${j['model_name'] ?? ''}',
        sizeId: (j['size_id'] as num?)?.toInt(),
        sizeLabel: j['size_label'] as String?,
        count: (j['count'] as num? ?? 0).toInt(),
      );
}

/// What the count says of the next piece.
class PlanCheck {
  const PlanCheck.free()
      : allowed = true,
        entry = null,
        left = null,
        done = null,
        notCountedWords = null;
  const PlanCheck.left(PlanEntry this.entry, int this.left)
      : allowed = true,
        done = null,
        notCountedWords = null;
  const PlanCheck.full(PlanEntry this.entry, int this.done)
      : allowed = false,
        left = 0,
        notCountedWords = null;
  const PlanCheck.notCounted(String this.notCountedWords)
      : allowed = false,
        entry = null,
        left = null,
        done = null;

  final bool allowed;
  final PlanEntry? entry;
  final int? left;
  final int? done;
  final String? notCountedWords;
}
