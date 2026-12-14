import 'package:flutter/material.dart';

import '../services/inventory_service.dart';
import '../services/scale/scale_field.dart';
import '../services/scale/scale_service.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_tokens.dart';
import '../utils.dart' show NormalizeNumberFormatter, normalizeNumber;
import '../utils/bidi.dart';
import '../utils/currency_utils.dart' show formatGrams;
import 'app_feedback.dart';
import 'app_state_views.dart';
import 'reader_capture.dart';
import 'scale_strip.dart';
import 'scan_field.dart';

/// A count by the stands (ADR-114 س4; the owner, 14 Dec 2026: «٤ استندات حلق صغير»): each stand
/// weighed as it is, its empty weight off; what is off the stands one weight more; the line their
/// sum -- the server's. A stand chosen by its label read or by a touch, its weight from the scale
/// once stable or typed, «سجّل» keeps it, and the next stand unread is chosen.
///
/// Opened with [sessionId], the line's place and category; closed with true when anything was kept.
class StandsCountDialog extends StatefulWidget {
  const StandsCountDialog({
    super.key,
    required this.service,
    required this.sessionId,
    required this.safeBoxId,
    required this.categoryId,
    required this.title,
    this.scale,
    this.settings = const {},
  });

  final InventoryService service;
  final int sessionId;
  final int safeBoxId;
  final int categoryId;
  final String title;
  final ScaleService? scale;
  final Map<String, dynamic> settings;

  @override
  State<StandsCountDialog> createState() => _StandsCountDialogState();
}

/// What is off the stands: chosen as a stand is, its id none.
const _off = -1;

class _StandsCountDialogState extends State<StandsCountDialog> {
  Map<String, dynamic>? _view;
  Object? _error;
  int? _chosen;
  bool _saving = false;
  bool _kept = false;
  final _gross = TextEditingController();
  late final ScaleField _field;

  List<Map<String, dynamic>> get _stands =>
      ((_view?['stands'] as List?) ?? const []).whereType<Map>().map((s) => s.cast<String, dynamic>()).toList();

  @override
  void initState() {
    super.initState();
    // listening from the window's opening -- a late field first touched by a tap heard nothing before it
    _field = ScaleField(scale: widget.scale, controller: _gross, onTaken: () => setState(() {}))
      ..accepts = (() => mounted && !_saving && _chosen != null)
      ..start();
    _load();
  }

  @override
  void dispose() {
    _field.dispose();
    _gross.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final view = await widget.service.countStands(widget.sessionId,
          safeBoxId: widget.safeBoxId, categoryId: widget.categoryId);
      if (!mounted) return;
      setState(() {
        _view = view;
        _chosen ??= _nextUnread();
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  int? _nextUnread() {
    for (final s in _stands) {
      if (s['reading'] == null) return s['id'] as int;
    }
    return null;
  }

  void _choose(int id) {
    setState(() {
      _chosen = id;
      _gross.clear();
      _field.restart();                     // the next weight only after the pan was seen empty
    });
  }

  /// A label read: its stand chosen -- one of this line's, or said why not.
  Future<ScanSaid?> _read(String value, {required bool typed}) async {
    if (!ReaderCapture.isStandCode(value)) return (ok: false, words: 'ليس رمز ستاند');
    final code = ReaderCapture.keysOf(value.trim()).toUpperCase();
    final stand = _stands.where((s) => s['code'] == code).firstOrNull;
    if (stand == null) return (ok: false, words: '$code ليس من ستاندات «${widget.title}» هنا');
    _choose(stand['id'] as int);
    return (ok: true, words: '${stand['name']}: ضعه على الميزان');
  }

  double? get _grams => double.tryParse(normalizeNumber(_gross.text).trim());

  Future<void> _keep() async {
    final grams = _grams;
    final chosen = _chosen;
    if (grams == null || chosen == null) return;
    setState(() => _saving = true);
    try {
      final view = await widget.service.readCountStand(widget.sessionId,
          safeBoxId: widget.safeBoxId,
          categoryId: widget.categoryId,
          standId: chosen == _off ? null : chosen,
          grossGrams: double.parse(grams.toStringAsFixed(2)),
          weightSource: _field.sent);
      if (!mounted) return;
      setState(() {
        _view = view;
        _kept = true;
        _gross.clear();
        _field.saved();
        _chosen = _nextUnread();
      });
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _net(Map? reading) => reading == null
      ? 'لم يُوزن'
      : 'صافي ${ltrIsolate(formatGrams((reading['net_grams'] as num?) ?? 0, decimals: 2))} جم '
          '(${reading['source'] == 'scale' ? 'من الميزان' : 'مكتوب'})';

  Widget _row(BuildContext context, {required int id, required String name, String? sub, Map? reading}) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final chosen = _chosen == id;
    return ListTile(
      key: Key('stand-count-row-$id'),
      dense: true,
      selected: chosen,
      selectedTileColor: theme.colorScheme.primary.withValues(alpha: 0.08),
      leading: Icon(reading != null ? Icons.check_circle : Icons.radio_button_unchecked,
          color: reading != null ? tones.ready.fg : theme.colorScheme.outline),
      title: Text(name),
      subtitle: Text([if (sub != null) sub, _net(reading)].join(' · ')),
      onTap: _saving ? null : () => _choose(id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final line = (_view?['line'] as Map?)?.cast<String, dynamic>();
    final total = (line?['counted_weight'] as num?)?.toDouble();
    final chosenName = _chosen == null
        ? null
        : _chosen == _off
            ? 'خارج الستاندات'
            : _stands.where((s) => s['id'] == _chosen).firstOrNull?['name'];
    return AlertDialog(
      title: Text('${widget.title} · بالستاندات'),
      content: SizedBox(
        width: 480,
        child: _view == null
            ? (_error != null
                ? Text('تعذّر تحميل الستاندات: $_error')
                : const SizedBox(height: 200, child: AppLoadingView(summaryBlocks: 0, rows: 3)))
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'المعدود ${total == null ? '—' : '${ltrIsolate(formatGrams(total, decimals: 2))} جم'}',
                      key: const Key('stand-count-total'),
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: AppSpace.sm),
                    ScanField(
                      keyBase: 'stand-count-scan',
                      label: 'امسح بطاقة الستاند',
                      hint: 'أو اختره من القائمة',
                      onValue: _read,
                      holdsFocus: false,
                    ),
                    const SizedBox(height: AppSpace.sm),
                    Card(
                      margin: EdgeInsets.zero,
                      child: Column(children: [
                        for (final s in _stands)
                          _row(context,
                              id: s['id'] as int,
                              name: '${s['name']}',
                              sub: 'فارغًا ${ltrIsolate(formatGrams((s['tare_grams'] as num?) ?? 0, decimals: 2))} جم',
                              reading: s['reading'] as Map?),
                        _row(context, id: _off, name: 'خارج الستاندات', reading: _view?['loose'] as Map?),
                      ]),
                    ),
                    const SizedBox(height: AppSpace.md),
                    if (chosenName != null) ...[
                      Text(_chosen == _off ? 'زِن ما خارج الستاندات' : 'زِن $chosenName كما هو، بالحلق عليه',
                          style: theme.textTheme.bodyMedium),
                      const SizedBox(height: AppSpace.xs),
                      TextField(
                        key: const Key('stand-count-gross'),
                        controller: _gross,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [NormalizeNumberFormatter()],
                        textDirection: TextDirection.ltr,
                        onChanged: (text) => setState(() => _field.typed(text)),
                        onSubmitted: (_) => _keep(),
                        decoration: InputDecoration(
                          labelText: _chosen == _off ? 'الوزن' : 'الوزن القائم (الستاند بما عليه)',
                          suffixText: 'جم',
                          isDense: true,
                        ),
                      ),
                      if (widget.scale != null) ...[
                        const SizedBox(height: AppSpace.sm),
                        ScaleStrip(
                          scale: widget.scale!,
                          settings: widget.settings,
                          keyPrefix: 'stand-count',
                          canTake: !_saving,
                          onTake: (grams) => setState(() => _field.take(grams)),
                        ),
                      ],
                    ] else
                      Text('وُزنت الستاندات كلها', style: theme.textTheme.bodyMedium),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          key: const Key('stand-count-done'),
          onPressed: _saving ? null : () => Navigator.pop(context, _kept),
          child: const Text('تم'),
        ),
        FilledButton(
          key: const Key('stand-count-keep'),
          onPressed: _saving || _chosen == null || (_grams ?? -1) < 0 || _gross.text.trim().isEmpty ? null : _keep,
          child: const Text('سجّل'),
        ),
      ],
    );
  }
}
