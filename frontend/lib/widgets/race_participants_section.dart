import 'package:flutter/material.dart';

import '../api_service.dart';
import '../theme/app_semantic_colors.dart';
import 'app_feedback.dart';
import 'app_state_views.dart';

/// «المشاركون» in the race's settings (ADR-113; the owner, 7 Dec 2026): each active employee is in the race
/// visible -- everyone who sees the race sees them -- hidden -- ranked, shown only to the users chosen, to themselves
/// and to who manages the race -- or out of it, never ranked. Their sales count in the team summary whatever the
/// place. Hidden asks who sees them; each choice is saved as it is made. What is shown to whom is the server's.
class RaceParticipantsSection extends StatefulWidget {
  const RaceParticipantsSection({super.key, this.api});

  final ApiService? api;

  @override
  State<RaceParticipantsSection> createState() => _RaceParticipantsSectionState();
}

class _RaceParticipantsSectionState extends State<RaceParticipantsSection> {
  late final ApiService _api = widget.api ?? ApiService();
  List<Map<String, dynamic>> _participants = [];
  Map<int, String> _users = {};
  bool _loading = true;
  String? _error;
  int? _saving;

  static const _modes = [('visible', 'ظاهر'), ('hidden', 'مخفي'), ('out', 'خارج السباق')];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _api.getRaceParticipants();
      if (!mounted) return;
      setState(() {
        _participants = [for (final p in (data['participants'] as List? ?? const [])) Map<String, dynamic>.from(p)];
        _users = {
          for (final u in (data['users'] as List? ?? const []))
            (u['id'] as num).toInt(): '${u['name'] ?? u['username'] ?? ''}'
        };
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'تعذّر تحميل المشاركين في السباق');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<int> _viewersOf(Map<String, dynamic> p) => [for (final v in (p['viewers'] as List? ?? const [])) (v as num).toInt()];

  Future<void> _choose(Map<String, dynamic> p, String mode) async {
    var viewers = const <int>[];
    if (mode == 'hidden') {
      final picked = await _pickViewers(p);
      if (picked == null) return;   // cancelled: nothing saved
      viewers = picked;
    }
    final id = (p['employee_id'] as num).toInt();
    setState(() => _saving = id);
    try {
      final saved = await _api.saveRaceParticipant(id, mode: mode, viewers: viewers);
      if (!mounted) return;
      setState(() {
        p['mode'] = saved['mode'] ?? mode;
        p['viewers'] = saved['viewers'] ?? viewers;
      });
    } on ApiException catch (e) {
      if (mounted) AppFeedback.error(context, e);
    } finally {
      if (mounted) setState(() => _saving = null);
    }
  }

  /// The users chosen to see a hidden employee; null when cancelled.
  Future<List<int>?> _pickViewers(Map<String, dynamic> p) {
    final chosen = {..._viewersOf(p)};
    return showDialog<List<int>>(
      context: context,
      builder: (dialog) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (dialog, setInner) => AlertDialog(
            title: Text('من يرى ${p['name']}؟'),
            content: SizedBox(
              width: 360,
              child: ListView(shrinkWrap: true, children: [
                for (final entry in _users.entries)
                  CheckboxListTile(
                    key: Key('race-viewer-${entry.key}'),
                    value: chosen.contains(entry.key),
                    title: Text(entry.value),
                    onChanged: (on) => setInner(() => on == true ? chosen.add(entry.key) : chosen.remove(entry.key)),
                  ),
              ]),
            ),
            actions: [
              TextButton(
                key: const Key('race-viewers-cancel'),
                onPressed: () => Navigator.of(dialog).pop(),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                key: const Key('race-viewers-save'),
                onPressed: () => Navigator.of(dialog).pop(chosen.toList()..sort()),
                child: const Text('احفظ'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _seenBy(Map<String, dynamic> p) {
    final names = [for (final id in _viewersOf(p)) _users[id]].whereType<String>().toList();
    return names.isEmpty ? 'لم يُختر أحد: لا يراه إلا هو ومن يدير السباق' : 'يراه: ${names.join('، ')}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    if (_loading) return const AppLoadingView(summaryBlocks: 0, rows: 3);
    if (_error != null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_error!, style: theme.textTheme.bodyMedium?.copyWith(color: tones.blocked.fg)),
        TextButton(onPressed: _load, child: const Text('إعادة المحاولة')),
      ]);
    }
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('المشاركون', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'الظاهر يراه كل من يرى السباق، والمخفي لا يراه إلا من تختارهم ومن يدير السباق، '
          'والخارج عن السباق لا يُرتَّب. ومبيعات الجميع تُحسب في ملخص الفريق.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        for (final p in _participants)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('${p['name']}', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  segments: [
                    for (final (mode, words) in _modes)
                      ButtonSegment(value: mode, label: Text(words, key: Key('race-mode-${p['employee_id']}-$mode'))),
                  ],
                  selected: {'${p['mode'] ?? 'visible'}'},
                  onSelectionChanged: _saving == (p['employee_id'] as num).toInt()
                      ? null
                      : (v) => _choose(p, v.first),
                ),
                if (p['mode'] == 'hidden') ...[
                  const SizedBox(height: 6),
                  Row(children: [
                    Expanded(child: Text(_seenBy(p), style: theme.textTheme.bodySmall)),
                    TextButton(
                      key: Key('race-viewers-change-${p['employee_id']}'),
                      onPressed: () => _choose(p, 'hidden'),
                      child: const Text('غيّر'),
                    ),
                  ]),
                ],
              ]),
            ),
          ),
      ]),
    );
  }
}
