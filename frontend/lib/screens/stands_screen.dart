import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api_service.dart';
import '../models/safe_box_model.dart';
import '../providers/settings_provider.dart';
import '../services/scale/scale_field.dart';
import '../services/scale/scale_link.dart';
import '../services/scale/scale_service.dart';
import '../theme/app_tokens.dart';
import '../utils.dart' show NormalizeNumberFormatter, normalizeNumber;
import '../utils/arabic_search.dart';
import '../utils/bidi.dart';
import '../utils/currency_utils.dart' show formatGrams;
import '../widgets/app_feedback.dart';
import '../widgets/app_shortcuts.dart';
import '../widgets/app_state_views.dart';
import '../widgets/scale_strip.dart';

/// «الستاندات» (ADR-114 س2; the owner, 14 Dec 2026: «عندي مثلا ٤ استندات حلق
/// صغير»): a stand of a weight-tracked category is a label and its empty
/// weight -- its gold is its category's in its place. Set up here, its empty
/// weight from the scale, its label printed; the laws are the server's: this
/// screen sends and says.
class StandsScreen extends StatefulWidget {
  const StandsScreen({super.key, required this.api, this.scale});

  final ApiService api;

  /// The app's scale, or the provider's; none: the empty weight is typed.
  final ScaleService? scale;

  @override
  State<StandsScreen> createState() => _StandsScreenState();
}

/// Where worked gold is held (ADR-107 §3) -- where a stand may stand.
const _workedPlaces = {'showroom', 'workshop', 'transit'};

class _StandsScreenState extends State<StandsScreen> {
  List<Map<String, dynamic>>? _stands;
  List<Map<String, dynamic>> _categories = const [];
  List<SafeBoxModel> _places = const [];
  Object? _error;
  bool _busy = false;
  bool _showStopped = false;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  ScaleService? _scale;

  Map<String, dynamic> get _settings =>
      Provider.of<SettingsProvider?>(context, listen: false)?.settings ?? const {};

  @override
  void initState() {
    super.initState();
    _scale = widget.scale ?? Provider.of<ScaleService?>(context, listen: false);
    _scale?.autoConnect(ScalePortSettings.fromSettings(_settings));
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final results = await Future.wait([
        widget.api.getStands(withStopped: true),
        widget.api.getCategories(),
        widget.api.getSafeBoxes(),
      ]);
      if (!mounted) return;
      setState(() {
        _stands = results[0].cast<Map<String, dynamic>>();
        _categories = results[1]
            .whereType<Map>()
            .map((c) => c.cast<String, dynamic>())
            .where((c) => c['tracking'] == 'weight' && c['is_scrap'] != true && c['is_active'] != false)
            .toList();
        _places = (results[2] as List<SafeBoxModel>)
            .where((s) => _workedPlaces.contains(s.stockLocation) && s.isActive)
            .toList();
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  List<Map<String, dynamic>> get _shown => (_stands ?? const [])
      .where((s) => _showStopped || s['is_active'] == true)
      .where((s) => searchMatches(_search.text, [s['code'], s['name'], (s['category'] as Map?)?['name']]))
      .toList();

  /// One write: the list read again; a refusal said in the server's words.
  Future<Map<String, dynamic>?> _write(Future<Map<String, dynamic>> Function() send, {String? done}) async {
    setState(() => _busy = true);
    try {
      final body = await send();
      if (!mounted) return null;
      await _load();
      if (mounted && done != null) AppFeedback.success(context, done);
      return body;
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _add() async {
    if (_categories.isEmpty || _places.isEmpty) {
      AppFeedback.error(context, _categories.isEmpty
          ? 'لا تصنيف يُتابَع بالوزن: الستاند لتصنيف بالوزن'
          : 'لا خزينة ذهب مشغول: الستاند يقف في المعروض');
      return;
    }
    final made = await showDialog<_NewStand>(
      context: context,
      builder: (_) => _StandDialog(
        categories: _categories,
        places: _places,
        stands: _stands ?? const [],
        scale: _scale,
        settings: _settings,
      ),
    );
    if (made == null || !mounted) return;
    final body = await _write(() => widget.api.createStand(
          categoryId: made.categoryId,
          safeBoxId: made.safeBoxId,
          name: made.name,
          tareGrams: made.tare,
          tareSource: made.source,
        ));
    final stand = (body?['stand'] as Map?)?.cast<String, dynamic>();
    if (stand == null || !mounted) return;
    final print = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('أُضيف ${stand['name']} (${ltrIsolate('${stand['code']}')})'),
        content: const Text('اطبع بطاقته الآن؟ تُعلَّق على الستاند وتُمسح عند البيع والجرد.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('لاحقًا')),
          FilledButton(
            key: const Key('stand-print-now'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('اطبع'),
          ),
        ],
      ),
    );
    if (print == true) await _print(stand);
  }

  Future<void> _print(Map<String, dynamic> stand) async {
    final body = await _write(() => widget.api.printStandLabel(stand['id'] as int));
    if (body != null && mounted) AppFeedback.success(context, '${body['message'] ?? 'طُبعت البطاقة'}');
  }

  Future<void> _rename(Map<String, dynamic> stand) async {
    final name = TextEditingController(text: '${stand['name']}');
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('اسم الستاند'),
        content: TextField(key: const Key('stand-rename-field'), controller: name, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('رجوع')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('حفظ')),
        ],
      ),
    );
    if (sure == true) {
      await _write(() => widget.api.updateStand(stand['id'] as int, {'name': name.text}), done: 'حُفظ الاسم');
    }
    name.dispose();
  }

  Future<void> _tare(Map<String, dynamic> stand) async {
    final changed = await showDialog<_NewTare>(
      context: context,
      builder: (_) => _TareDialog(stand: stand, scale: _scale, settings: _settings),
    );
    if (changed == null) return;
    await _write(
      () => widget.api.setStandTare(stand['id'] as int,
          grams: changed.tare, source: changed.source, reason: changed.reason),
      done: 'حُفظ وزن ${stand['name']} فارغًا',
    );
  }

  Future<void> _setActive(Map<String, dynamic> stand, bool active) => _write(
        () => widget.api.updateStand(stand['id'] as int, {'is_active': active}),
        done: active ? 'أُعيد ${stand['name']} إلى العمل' : 'أُوقف ${stand['name']}',
      );

  @override
  Widget build(BuildContext context) => AppListShortcuts(
        searchFocus: _searchFocus,
        onRefresh: _load,
        child: Scaffold(
          appBar: AppBar(title: const Text('الستاندات')),
          floatingActionButton: FloatingActionButton.extended(
            key: const Key('stand-add'),
            onPressed: _busy || _stands == null ? null : _add,
            icon: const Icon(Icons.add),
            label: const Text('ستاند جديد'),
          ),
          body: _body(context),
        ),
      );

  Widget _body(BuildContext context) {
    if (_stands == null && _error != null) {
      return AppErrorView(title: 'تعذّر تحميل الستاندات', error: _error!, onRetry: _load);
    }
    if (_stands == null) return const AppLoadingView(summaryBlocks: 0);
    if (_stands!.isEmpty) {
      return const AppEmptyView(
        icon: Icons.view_week_outlined,
        title: 'لا ستاندات بعد',
        hint: 'الستاند لتصنيف يُتابَع بالوزن -- الحلق الصغير مثلًا: بطاقة تُمسح عند البيع والجرد، '
            'ووزنه فارغًا يُطرح حين يُوزن بما عليه.',
      );
    }
    final theme = Theme.of(context);
    final shown = _shown;
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final s in shown) {
      final key = '${(s['category'] as Map?)?['name'] ?? ''} · ${(s['safe_box'] as Map?)?['name'] ?? ''}';
      groups.putIfAbsent(key, () => []).add(s);
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.lg, AppSpace.lg, 96),
      children: [
        AppReloadBar(loading: _busy, height: 2),
        Wrap(
          spacing: AppSpace.md,
          runSpacing: AppSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 320,
              child: TextField(
                key: const Key('stands-search'),
                controller: _search,
                focusNode: _searchFocus,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'بحث',
                  hintText: 'رمز الستاند أو اسمه أو تصنيفه',
                  prefixIcon: Icon(Icons.search),
                  isDense: true,
                ),
              ),
            ),
            FilterChip(
              key: const Key('stands-show-stopped'),
              label: const Text('إظهار الموقوفة'),
              selected: _showStopped,
              onSelected: (on) => setState(() => _showStopped = on),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        if (shown.isEmpty) Text('لا ستاند يطابق البحث', style: theme.textTheme.bodyMedium),
        for (final entry in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.md, bottom: AppSpace.xs),
            child: Text(entry.key, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          ),
          Card(
            margin: EdgeInsets.zero,
            child: Column(children: [for (final s in entry.value) _row(context, s)]),
          ),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, Map<String, dynamic> s) {
    final theme = Theme.of(context);
    final active = s['is_active'] == true;
    final tare = (s['tare_grams'] as num?)?.toDouble() ?? 0;
    final from = s['tare_source'] == 'scale' ? 'من الميزان' : 'مكتوب';
    return ListTile(
      key: Key('stand-row-${s['code']}'),
      leading: Icon(Icons.view_week_outlined, color: active ? theme.colorScheme.primary : theme.disabledColor),
      title: Text('${s['name']}${active ? '' : ' (موقوف)'}'),
      subtitle: Text('${ltrIsolate('${s['code']}')} · فارغًا ${ltrIsolate(formatGrams(tare, decimals: 2))} جم ($from)'),
      trailing: PopupMenuButton<String>(
        key: Key('stand-actions-${s['code']}'),
        enabled: !_busy,
        onSelected: (what) => switch (what) {
          'print' => _print(s),
          'tare' => _tare(s),
          'rename' => _rename(s),
          'stop' => _setActive(s, false),
          _ => _setActive(s, true),
        },
        itemBuilder: (_) => [
          if (active) const PopupMenuItem(value: 'print', child: Text('طباعة البطاقة')),
          if (active) const PopupMenuItem(value: 'tare', child: Text('تغيير الوزن فارغًا')),
          if (active) const PopupMenuItem(value: 'rename', child: Text('إعادة التسمية')),
          if (active)
            const PopupMenuItem(value: 'stop', child: Text('إيقاف'))
          else
            const PopupMenuItem(value: 'start', child: Text('إعادة إلى العمل')),
        ],
      ),
    );
  }
}

/// A weight field fed by the scale, the strip under it (ADR-106) -- the
/// stand's empty weight, the stand alone on the pan.
class _TareField extends StatelessWidget {
  const _TareField({required this.controller, required this.field, required this.settings, required this.onTyped});

  final TextEditingController controller;
  final ScaleField field;
  final Map<String, dynamic> settings;
  final VoidCallback onTyped;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const Key('stand-tare-field'),
            controller: controller,
            // a fraction's key on a phone (the owner, 13 Dec 2026)
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [NormalizeNumberFormatter()],
            textDirection: TextDirection.ltr,
            onChanged: (text) {
              field.typed(text);
              onTyped();
            },
            decoration: const InputDecoration(
              labelText: 'وزن الستاند فارغًا (جم)',
              helperText: 'ضع الستاند وحده على الميزان، بلا ذهب',
              suffixText: 'جم',
            ),
          ),
          if (field.scale != null) ...[
            const SizedBox(height: AppSpace.sm),
            ScaleStrip(
              scale: field.scale!,
              settings: settings,
              keyPrefix: 'stand',
              onTake: (grams) => field.take(grams),
            ),
          ],
        ],
      );
}

double? _grams(String text) => double.tryParse(normalizeNumber(text).trim());

typedef _NewStand = ({int categoryId, int safeBoxId, String name, double tare, String source});

class _StandDialog extends StatefulWidget {
  const _StandDialog({
    required this.categories,
    required this.places,
    required this.stands,
    required this.scale,
    required this.settings,
  });

  final List<Map<String, dynamic>> categories;
  final List<SafeBoxModel> places;
  final List<Map<String, dynamic>> stands;
  final ScaleService? scale;
  final Map<String, dynamic> settings;

  @override
  State<_StandDialog> createState() => _StandDialogState();
}

class _StandDialogState extends State<_StandDialog> {
  int? _categoryId;
  late int _placeId = widget.places.first.id!;
  final _name = TextEditingController();
  final _tare = TextEditingController();
  late final ScaleField _field = ScaleField(scale: widget.scale, controller: _tare, onTaken: () => setState(() {}))
    ..start();

  @override
  void dispose() {
    _field.dispose();
    _name.dispose();
    _tare.dispose();
    super.dispose();
  }

  /// «ستاند N»: the first not taken by a stand at work of the category in the place -- the server's
  /// own rule for a name (a stopped one's is free again).
  void _suggestName() {
    final taken = {
      for (final s in widget.stands)
        if (s['is_active'] == true &&
            (s['category'] as Map?)?['id'] == _categoryId &&
            (s['safe_box'] as Map?)?['id'] == _placeId)
          '${s['name']}'.trim(),
    };
    var n = 1;
    while (taken.contains('ستاند $n')) {
      n++;
    }
    _name.text = 'ستاند $n';
  }

  bool get _ready => _categoryId != null && _name.text.trim().isNotEmpty && (_grams(_tare.text) ?? 0) > 0;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('ستاند جديد'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<int>(
                  key: const Key('stand-category'),
                  initialValue: _categoryId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'التصنيف (بالوزن)'),
                  items: [
                    for (final c in widget.categories)
                      DropdownMenuItem(value: c['id'] as int, child: Text('${c['name']}', overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setState(() {
                    _categoryId = v;
                    _suggestName();
                  }),
                ),
                const SizedBox(height: AppSpace.md),
                DropdownButtonFormField<int>(
                  key: const Key('stand-place'),
                  initialValue: _placeId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'مكانه'),
                  items: [for (final p in widget.places) DropdownMenuItem(value: p.id, child: Text(p.name))],
                  onChanged: (v) => setState(() {
                    _placeId = v ?? _placeId;
                    if (_categoryId != null) _suggestName();
                  }),
                ),
                const SizedBox(height: AppSpace.md),
                TextField(
                  key: const Key('stand-name'),
                  controller: _name,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'اسمه', hintText: 'ستاند 1'),
                ),
                const SizedBox(height: AppSpace.md),
                _TareField(controller: _tare, field: _field, settings: widget.settings, onTyped: () => setState(() {})),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('رجوع')),
          FilledButton(
            key: const Key('stand-save'),
            onPressed: _ready
                ? () => Navigator.pop<_NewStand>(context, (
                      categoryId: _categoryId!,
                      safeBoxId: _placeId,
                      name: _name.text.trim(),
                      tare: _grams(_tare.text)!,
                      source: _field.sent,
                    ))
                : null,
            child: const Text('حفظ'),
          ),
        ],
      );
}

typedef _NewTare = ({double tare, String source, String reason});

class _TareDialog extends StatefulWidget {
  const _TareDialog({required this.stand, required this.scale, required this.settings});

  final Map<String, dynamic> stand;
  final ScaleService? scale;
  final Map<String, dynamic> settings;

  @override
  State<_TareDialog> createState() => _TareDialogState();
}

class _TareDialogState extends State<_TareDialog> {
  final _tare = TextEditingController();
  final _reason = TextEditingController();
  late final ScaleField _field = ScaleField(scale: widget.scale, controller: _tare, onTaken: () => setState(() {}))
    ..start();

  @override
  void dispose() {
    _field.dispose();
    _tare.dispose();
    _reason.dispose();
    super.dispose();
  }

  bool get _ready => (_grams(_tare.text) ?? 0) > 0 && _reason.text.trim().isNotEmpty;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('وزن ${widget.stand['name']} فارغًا'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('الآن ${formatGrams((widget.stand['tare_grams'] as num?) ?? 0, decimals: 2)} جم'),
              const SizedBox(height: AppSpace.md),
              _TareField(controller: _tare, field: _field, settings: widget.settings, onTyped: () => setState(() {})),
              const SizedBox(height: AppSpace.md),
              TextField(
                key: const Key('stand-tare-reason'),
                controller: _reason,
                onChanged: (_) => setState(() {}),
                inputFormatters: [LengthLimitingTextInputFormatter(200)],
                decoration: const InputDecoration(labelText: 'السبب', hintText: 'استُبدلت قاعدته مثلًا'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('رجوع')),
          FilledButton(
            key: const Key('stand-tare-save'),
            onPressed: _ready
                ? () => Navigator.pop<_NewTare>(
                    context, (tare: _grams(_tare.text)!, source: _field.sent, reason: _reason.text.trim()))
                : null,
            child: const Text('حفظ'),
          ),
        ],
      );
}
