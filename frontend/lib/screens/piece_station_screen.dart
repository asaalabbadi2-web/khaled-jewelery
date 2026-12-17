import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import 'package:provider/provider.dart';

import '../api_service.dart';
import '../providers/auth_provider.dart';
import '../models/category_model.dart';
import '../models/permissions_model.dart' show PermissionCodes;
import '../models/safe_box_model.dart';
import '../providers/settings_provider.dart';
import '../services/scale/scale_field.dart';
import '../services/scale/scale_link.dart';
import '../services/scale/scale_service.dart';
import '../theme/app_breakpoints.dart';
import '../theme/app_semantic_colors.dart';
import '../utils/arabic_search.dart';
import '../utils/bidi.dart' show ltrIsolate;
import '../utils/coding_plan.dart';
import '../utils/local_draft_store.dart';
import '../utils/currency_utils.dart' show formatAmount, formatGrams;
import '../widgets/app_feedback.dart';
import '../widgets/app_state_views.dart';
import '../widgets/station_line_card.dart';
import '../widgets/coding_plan_dialog.dart';
import '../widgets/inline_number_cell.dart' show readTypedNumber;
import '../widgets/label_preview.dart';
import '../widgets/piece_edit_dialog.dart';
import '../widgets/piece_label_actions.dart';
import 'label_printers_screen.dart';
import '../widgets/scale_strip.dart';
import '../widgets/uncode_dialog.dart';
import 'piece_model_form_screen.dart' show ModelImage, PhotoPicker, pickModelPhoto, sendModelPhoto;
import '../widgets/app_shortcuts.dart';
import 'package:flutter/services.dart';

/// «محطة ترميز القطع» (ADR-087 R3.4): the pieces of a received line, one by
/// one -- each weighed (typed until the scale is linked, R5), numbered by the
/// server «KJ-», its wage read from its line or awaiting the invoice. The
/// pieces of a line weigh no more than it; the rest stays weight in its
/// category. A batch of the stock a location already holds is coded the same
/// way (R3.5), and takes no wage: each of its pieces is written its own, per
/// gram or the piece's whole (ADR-096 §4; the owner, 19 Nov 2026). The laws
/// are the server's: this screen sends and says.
class PieceStationScreen extends StatefulWidget {
  const PieceStationScreen({super.key, this.api, this.scale, this.pickPhoto = pickModelPhoto});
  final ApiService? api;

  /// A model's photo chosen, when one is added here (tests give bytes).
  final PhotoPicker pickPhoto;

  /// The app's one scale (ADR-106); none given, the app's own, if any.
  final ScaleService? scale;

  @override
  State<PieceStationScreen> createState() => _PieceStationScreenState();
}

class _PieceStationScreenState extends State<PieceStationScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  List<Map<String, dynamic>>? _pending;
  Object? _error;

  Map<String, dynamic>? _line;

  /// The pieces shown in full -- the newest; [_more] older ones not loaded yet (the owner, 9 Dec 2026: a
  /// batch of 871 sent whole at each opening, above 3 seconds on the shop's device).
  List<Map<String, dynamic>> _pieces = const [];
  int _more = 0;
  bool _loadingOlder = false;

  /// Every piece's mark -- its model's and size's ids and its weights: what the count and the weight's
  /// check read, the shown or not (services/pieces.station_pieces).
  List<Map<String, dynamic>> _marks = const [];
  Map<String, dynamic>? _last;
  bool _saving = false;
  String? _requestKey;

  // Its label (ADR-097): printed at once by default, «تسجيل فقط» leaves it
  // waiting; the piece is saved either way, its label a job of its own. The
  // printer's state and the labels waiting are read again after each.
  bool _autoPrint = true;
  int? _printerId;
  Map<String, dynamic>? _printerState;
  Map<String, dynamic> _queueCounts = const {};
  List<Map<String, dynamic>> _openJobs = const [];
  final Set<int> _printing = {};

  /// The printer's state read again by itself while the station is open (the
  /// owner, 20 Nov 2026, after ط6): back from a cut cable, it says «جاهزة»
  /// with no press.
  static const printerEvery = Duration(seconds: 15);
  Timer? _printerTimer;
  late final PieceLabelActions _labels = PieceLabelActions(
    api: _api,
    onLabel: _setLabel,
    onBusy: (id, busy) {
      if (mounted) setState(() => busy ? _printing.add(id) : _printing.remove(id));
    },
    afterEach: () {
      _refreshQueue();
      _loadPrinterState();
    },
  );

  final _weight = TextEditingController();
  final _stones = TextEditingController();
  final _stonesFocus = FocusNode();
  bool _stonesOpen = false;

  /// The piece as the server reads it while its weight is typed (the owner,
  /// 20 Nov 2026): its net, its stones, the rest after it -- or the refusal
  /// its registration would meet. The screen subtracts nothing.
  Map<String, dynamic>? _weighed;
  /// The weight and stones [_weighed] answers: a refusal holds the press for
  /// those figures alone, never for a weight typed after it.
  (double, double)? _weighedFor;
  Timer? _weighTimer;
  int _weighAsked = 0;
  static const weighAfter = Duration(milliseconds: 300);
  final _weightFocus = FocusNode();
  // A batch's piece: its own wage, per gram or its whole -- the way kept for
  // the next piece, the figure not.
  final _wage = TextEditingController();
  final _wageFocus = FocusNode();
  bool _wageWhole = false;

  // Its wage filled for it (the owner, 30 Nov 2026: «من الموديل وإلا الأخيرة»): the model's expected
  // a gram when one is chosen and has it, else the last written in this batch, as written. Said where
  // it came from; a figure typed is the piece's. A new batch starts with none.
  String? _lastWage;
  bool _lastWhole = false;
  String? _wageFrom; // 'model', 'last', or null -- typed or none

  void _fillWage() {
    final line = _line;
    if (line == null || !_wageByPiece(line)) return;
    final expected = _model == null ? null : _wageCheck?['expected_per_gram'] as num?;
    setState(() {
      if (expected != null) {
        _wage.text = _plain(expected.toDouble());
        _wageWhole = false;
        _wageFrom = 'model';
      } else if (_lastWage != null) {
        _wage.text = _lastWage!;
        _wageWhole = _lastWhole;
        _wageFrom = 'last';
      } else {
        _wage.clear();
        _wageFrom = null;
      }
    });
  }

  /// 39.0 as «39», 12.5 as «12.5»: a figure as it would be typed.
  static String _plain(double v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';

  /// «تثبيت الوزن» (the owner, 29 Nov 2026): pieces of one fixed weight -- bars -- coded one after
  /// another, the weight typed once. Kept for the next piece -- its stones and its wage with it, the
  /// same piece again -- until it is changed or let go; a new line starts without it.
  bool _keepWeight = false;

  // The model and the size (ADR-093 M2): the model chosen once for the line,
  // the size kept for the next piece; both optional.
  List<Map<String, dynamic>> _models = const [];
  List<Map<String, dynamic>> _systemSizes = const [];
  bool _modelsFailed = false;
  Map<String, dynamic>? _model;
  int? _sizeId;
  Map<String, dynamic>? _wageCheck;

  /// «العدد المسبق» of the line open (the owner, 7 Dec 2026): optional; set, a piece past its count -- or of a
  /// model and size not counted -- is refused. Kept on this device, under the line, the coder's.
  CodingPlan _plan = CodingPlan();

  // The scale (ADR-106; the owner, 30 Nov 2026): a piece taken once its weight is stable, the next
  // after the pan was empty again; a weight typed by hand never overwritten. Where the field's weight
  // came from -- 'scale' or 'typed' -- is sent with the piece.
  ScaleService? _scale;
  late final ScaleField _scaleField;

  Map<String, dynamic> get _settings => Provider.of<SettingsProvider?>(context, listen: false)?.settings ?? const {};

  /// Where the field's weight came from, as the screen says it.
  String? get _weightSource => _scaleField.source;

  // ── «تسجيل تلقائي عند الثبات» (the owner, 11 Dec 2026: «اليس عمليا وضع خيار الطباعه التلقائية بعد
  // الاستقرار ؟» -- «ابدأ، وثانية مناسبة») ─────────────────────────────────────────────────────────────
  // Each coder's, on their device, off at first. A weight taken from the scale -- held a second -- is
  // registered by itself one second later, unless the piece is lifted, the weight changed or typed, Esc
  // pressed; and only when nothing is left to type: no stones open, a batch's wage written.
  static const autoWait = Duration(seconds: 1);
  bool _auto = false;
  Timer? _autoTimer;

  LocalDraftStore get _autoStore => LocalDraftStore.of(context, 'piece_station_auto');

  Future<void> _loadAuto() async {
    final on = await _autoStore.read() == 'on';
    if (mounted && on != _auto) setState(() => _auto = on);
  }

  Future<void> _setAuto(bool on) async {
    setState(() => _auto = on);
    if (!on) _cancelAuto();
    on ? await _autoStore.write('on') : await _autoStore.remove();
  }

  bool get _autoPending => _autoTimer?.isActive ?? false;

  void _cancelAuto() {
    if (_autoTimer == null) return;
    _autoTimer?.cancel();
    _autoTimer = null;
    if (mounted) setState(() {});
  }

  /// Nothing left to type for this piece: its weight the scale's, no stones open, a batch's wage written.
  bool _autoMay(Map<String, dynamic> line) =>
      _auto &&
      _scaleField.sent == 'scale' &&
      !_stonesOpen &&
      !_saving &&
      (!_wageByPiece(line) || (readTypedNumber(_wage.text) ?? -1) >= 0);

  void _armAuto() {
    final line = _line;
    _autoTimer?.cancel();
    _autoTimer = null;
    if (line == null || !_autoMay(line)) return;
    final grams = readTypedNumber(_weight.text);
    _autoTimer = Timer(autoWait, () {
      _autoTimer = null;
      if (!mounted || _line == null || _sourceKey(_line!) != _sourceKey(line)) return;
      // the piece still on the pan, the same figure, the field still the scale's
      final now = _scale?.weight;
      final still = now != null && now.stable && grams != null && (now.grams - grams).abs() < 0.005;
      if (!still || readTypedNumber(_weight.text) != grams || !_autoMay(_line!)) {
        setState(() {});
        return;
      }
      _register();
    });
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _loadPending();
    _loadPrinter();
    _printerTimer = Timer.periodic(printerEvery, (_) => _loadPrinterState());
    // a wage filled for it is selected when its field is entered: a figure typed replaces it
    _wageFocus.addListener(() {
      if (_wageFocus.hasFocus) _wage.selection = TextSelection(baseOffset: 0, extentOffset: _wage.text.length);
    });
    _scale = widget.scale ?? Provider.of<ScaleService?>(context, listen: false);
    _scaleField = ScaleField(scale: _scale, controller: _weight, onTaken: _scaleTook)
      ..accepts = (() => _line != null && !_saving && mounted)
      ..start();
    _scale?.autoConnect(ScalePortSettings.fromSettings(_settings));
    // the pending registration ends when the piece leaves the pan or another figure comes
    _scale?.addListener(_scaleMoved);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadAuto());
  }

  void _scaleMoved() {
    if (!_autoPending) return;
    final w = _scale?.weight;
    final grams = readTypedNumber(_weight.text);
    if (w == null || !w.stable || grams == null || (w.grams - grams).abs() >= 0.005) _cancelAuto();
  }

  void _scaleTook() {
    if (!mounted) return;
    setState(() {});
    _askWeigh();
    _weightFocus.requestFocus();
    _armAuto();
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _scale?.removeListener(_scaleMoved);
    _scaleField.dispose();
    _printerTimer?.cancel();
    _weighTimer?.cancel();
    _weight.dispose();
    _stones.dispose();
    _stonesFocus.dispose();
    _weightFocus.dispose();
    _wage.dispose();
    _wageFocus.dispose();
    super.dispose();
  }

  Future<void> _loadPending() async {
    setState(() => _error = null);
    try {
      final pending = await _api.piecesPending();
      if (mounted) setState(() => _pending = pending);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  static bool _isBatch(Map<String, dynamic> l) => l['kind'] == 'stock';

  Future<void> _open(Map<String, dynamic> l) async {
    try {
      final body = _isBatch(l)
          ? await _api.pieceCoding(l['coding_id'] as int)
          : await _api.pieceLine(l['line_id'] as int);
      if (mounted) _show(body);
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    }
  }

  /// «إقفال الباقي»: its reason asked, the rest closed onto the shortage by the server.
  Future<void> _closeRest(Map<String, dynamic> line) async {
    final why = await showDialog<String>(
      context: context,
      builder: (_) => _CloseRestDialog(
        title: 'إقفال الباقي ${_g(line['rest'])} جم؟',
        body: 'يُسجَّل خسارة وزن بقيد باسمك، ولا يبقى من هذا السطر شيء يُرمَّز.',
        reason: 'فرق الميزان بين وزن الدفعة ووزن قطعها',
        action: 'أقفل الباقي',
      ),
    );
    final reason = why?.trim() ?? '';
    if (reason.isEmpty || !mounted) return;
    try {
      final body = await _api.closeCodingRest(
        lineId: _isBatch(line) ? null : line['line_id'] as int?,
        codingId: _isBatch(line) ? line['coding_id'] as int? : null,
        reason: reason,
      );
      if (!mounted) return;
      setState(() => _line = body['line'] as Map<String, dynamic>);
      AppFeedback.success(context, 'أُقفل الباقي وسُجّل خسارة وزن');
      _refreshQueue();
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    }
  }

  /// The line and its pieces as the server sent them: the shown, the older left, every piece's mark.
  void _take(Map<String, dynamic> body) {
    _line = body['line'] as Map<String, dynamic>;
    _pieces = (body['pieces'] as List? ?? []).cast<Map<String, dynamic>>();
    _more = (body['more'] as num?)?.toInt() ?? 0;
    _marks = [for (final m in (body['marks'] as List? ?? _pieces)) markOf(Map<String, dynamic>.from(m as Map))];
  }

  /// A piece's mark: what the count and the weight's check read of it.
  static Map<String, dynamic> markOf(Map<String, dynamic> p) => {
        'id': p['id'],
        'uncoded_at': p['uncoded_at'],
        'model': p['model'] == null ? null : {'id': (p['model'] as Map)['id']},
        'size': p['size'] == null ? null : {'id': (p['size'] as Map)['id']},
        'weight': p['weight'],
        'standing_weight': p['standing_weight'],
      };

  Future<void> _loadOlder() async {
    final line = _line;
    if (line == null || _pieces.isEmpty || _loadingOlder) return;
    setState(() => _loadingOlder = true);
    try {
      final body = await _api.pieceOlder(
        lineId: _isBatch(line) ? null : line['line_id'] as int?,
        codingId: _isBatch(line) ? line['coding_id'] as int? : null,
        before: _pieces.first['id'] as int,
      );
      if (!mounted || _line == null || _sourceKey(_line!) != _sourceKey(line)) return;
      setState(() {
        _pieces = [...(body['pieces'] as List? ?? []).cast<Map<String, dynamic>>(), ..._pieces];
        _more = (body['more'] as num?)?.toInt() ?? 0;
      });
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  void _show(Map<String, dynamic> body) {
    setState(() {
      _take(body);
      _chosen = null;
      _last = null;
      _requestKey = null;
      _weight.clear();
      // a new line: its first piece only after the pan was seen empty
      _scaleField.restart();
      // and its wages its own
      _wage.clear();
      _lastWage = null;
      _lastWhole = false;
      _wageFrom = null;
      _stones.clear();
      _stonesOpen = false;
      _keepWeight = false;
      _weighed = null;
      _model = null;
      _sizeId = null;
      _wageCheck = null;
      _plan = CodingPlan();
    });
    _weightFocus.requestFocus();
    _loadModels(body['line'] as Map<String, dynamic>);
    _loadPlan(body['line'] as Map<String, dynamic>);
  }

  // ── «العدد المسبق» (the owner, 7 Dec 2026) ─────────────────────────────

  /// A line's or a batch's own key -- its view is replaced at each piece, its key stays.
  static String _sourceKey(Map<String, dynamic> line) =>
      _isBatch(line) ? 'coding:${line['coding_id']}' : 'line:${line['line_id']}';

  LocalDraftStore _planStore(Map<String, dynamic> line) =>
      LocalDraftStore.of(context, 'piece_station_plan:${_sourceKey(line)}');

  Future<void> _loadPlan(Map<String, dynamic> line) async {
    final raw = await _planStore(line).read();
    if (!mounted || _line == null || _planStore(_line!).screenKey != _planStore(line).screenKey) return;
    setState(() => _plan = CodingPlan.decode(raw));
  }

  Future<void> _savePlan() async {
    final line = _line;
    if (line == null) return;
    final store = _planStore(line);
    _plan.active ? await store.write(_plan.encode()) : await store.remove();
  }

  int? get _modelId => (_model?['id'] as num?)?.toInt();
  String get _modelWords => _model == null ? 'بلا موديل' : '${_model!['name']}';
  String? get _sizeLabel {
    final size = _offeredSizes.where((s) => s['id'] == _sizeId).toList();
    return size.isEmpty ? null : '${size.first['label']}';
  }

  /// This pile -- the model and the size chosen now -- in words.
  String get _pileWords => '$_modelWords${_sizeLabel == null ? '' : ' مقاس $_sizeLabel'}';

  PlanCheck get _planNow => _plan.check(_marks, _modelId, _sizeId, words: _pileWords);

  /// What is left of this pile, said beside the choices kept.
  String? get _planWords {
    if (!_plan.active) return null;
    final now = _planNow;
    final entry = now.entry;
    if (entry == null) return 'ليس في العدد المسبق';
    return 'بقي ${now.left} من ${entry.count}';
  }

  /// The count of the model chosen now: each of its sizes' piles.
  Future<void> _openPlan() async {
    final sizes = _offeredSizes;
    final ids = sizes.isEmpty ? const <int?>[null] : [for (final s in sizes) (s['id'] as num).toInt()];
    final counts = {
      for (final id in ids)
        if (_plan.entries[CodingPlan.keyOf(_modelId, id)] != null)
          id: _plan.entries[CodingPlan.keyOf(_modelId, id)]!.count,
    };
    final coded = {for (final id in ids) id: CodingPlan.coded(_marks, _modelId, id)};
    final chosen = await showDialog<Map<int?, int>>(
      context: context,
      builder: (_) => CodingPlanDialog(modelName: _modelWords, sizes: sizes, counts: counts, coded: coded),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      for (final MapEntry(key: id, value: count) in chosen.entries) {
        final size = sizes.where((s) => s['id'] == id).toList();
        _plan.put(PlanEntry(modelId: _modelId, modelName: _modelWords, sizeId: id,
            sizeLabel: size.isEmpty ? null : '${size.first['label']}', count: count));
      }
    });
    await _savePlan();
    _weightFocus.requestFocus();
  }

  /// The next piece against the count: allowed, or refused -- «زِد العدد» the explicit way when the count was
  /// wrong. A size kept from the pile before is caught at its first piece past the count.
  Future<bool> _planAllows() async {
    final now = _planNow;
    if (now.allowed) return true;
    final entry = now.entry;
    final words = entry == null
        ? '${now.notCountedWords} ليس في العدد المسبق: اختر الموديل والمقاس الصحيحين، أو أضفه إن كان العدّ ناقصًا.'
        : 'عددتم ${entry.count} من ${entry.words}، وهذه رقم ${(now.done ?? 0) + 1}: اختر الموديل أو المقاس التالي، '
            'أو زِد العدد إن كان العدّ خطأ.';
    final raise = await showDialog<bool>(
      context: context,
      builder: (dialog) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('plan-refused'),
          title: const Text('خارج العدد المسبق'),
          content: Text(words),
          actions: [
            TextButton(
              key: const Key('plan-refused-raise'),
              onPressed: () => Navigator.of(dialog).pop(true),
              child: Text(entry == null ? 'أضفه بقطعة وسجّل' : 'زِد العدد وسجّل'),
            ),
            FilledButton(
              key: const Key('plan-refused-back'),
              onPressed: () => Navigator.of(dialog).pop(false),
              child: const Text('رجوع'),
            ),
          ],
        ),
      ),
    );
    if (raise != true || !mounted) return false;
    setState(() => _plan.raise(_modelId, _sizeId, modelName: _modelWords, sizeLabel: _sizeLabel));
    await _savePlan();
    return true;
  }

  /// The line's category's models and its size system's sizes.
  Future<void> _loadModels(Map<String, dynamic> line) async {
    try {
      final models = await _api.getPieceModels(categoryId: line['category_id'] as int?);
      final systemId = line['size_system_id'];
      var sizes = const <Map<String, dynamic>>[];
      if (systemId != null) {
        final systems = await _api.getSizeSystems();
        final system = systems.where((s) => s['id'] == systemId).firstOrNull;
        sizes = [for (final s in (system?['sizes'] as List? ?? const [])) Map<String, dynamic>.from(s as Map)];
      }
      if (!mounted || _line?['category_id'] != line['category_id']) return;
      setState(() {
        _models = models;
        _systemSizes = sizes;
        _modelsFailed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _modelsFailed = true);
    }
  }

  /// The sizes offered: the model's when it names them, else its category's system's.
  List<Map<String, dynamic>> get _offeredSizes {
    final named = [for (final s in (_model?['sizes'] as List? ?? const [])) Map<String, dynamic>.from(s as Map)];
    return named.isNotEmpty ? named : _systemSizes;
  }

  /// A model added here by whoever codes, its category the line's (the owner, 9 Dec 2026: «المرمّز يضيف،
  /// والصورة اختيارية»): its name, its photo if one is taken. A name the category has is that model --
  /// chosen, said so. The models' screen keeps the rest: its supplier's code, its wage, its sizes.
  Future<Map<String, dynamic>?> _addModel(String typed) async {
    final line = _line;
    if (line == null) return null;
    final model = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _AddModelDialog(
        api: _api,
        typed: typed,
        pickPhoto: widget.pickPhoto,
        lineId: _isBatch(line) ? null : line['line_id'] as int?,
        codingId: _isBatch(line) ? line['coding_id'] as int? : null,
      ),
    );
    if (model == null || !mounted) return null;
    setState(() {
      _models = [..._models.where((m) => m['id'] != model['id']), model]
        ..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    });
    return model;
  }

  Future<void> _chooseModel() async {
    // searched by its name or the supplier's code (the owner, 30 Nov 2026: «الموديلات … هل تدعم البحث؟»)
    var query = '';
    // its letters as the shop writes them (the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف»)
    bool matches(Map<String, dynamic> m) {
      final q = normalizeForSearch(query);
      return q.isEmpty || normalizeForSearch('${m['name']} ${m['supplier_code'] ?? ''}').contains(q);
    }
    // a name none has -- its letters read the same -- may be added (the owner: «المرمّز يضيف»)
    bool named() => _models.any((m) => normalizeForSearch('${m['name']}') == normalizeForSearch(query));

    final chosen = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            if (_models.length > 1 || !_modelsFailed)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: TextField(
                  key: const Key('station-model-search'),
                  autofocus: true,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'ابحث باسم الموديل أو رمز المورد، أو اكتب اسم موديل جديد',
                  ),
                  onChanged: (text) => setSheet(() => query = text),
                ),
              ),
            ListTile(
              key: const Key('station-model-none'),
              leading: const Icon(Icons.block),
              title: const Text('بلا موديل'),
              onTap: () => Navigator.pop(context, const <String, dynamic>{}),
            ),
            for (final m in _models.where(matches))
              ListTile(
                key: Key('station-model-${m['id']}'),
                leading: SizedBox(
                  width: 56,
                  height: 56,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: ModelImage(api: _api, attachmentId: m['thumbnail_id'] as int?, fullId: m['photo_id'] as int?),
                  ),
                ),
                title: Text('${m['name']}'),
                subtitle: Text('${m['supplier_code'] ?? ''}'),
                onTap: () => Navigator.pop(context, m),
              ),
            if (!_models.any(matches) && query.trim().isEmpty)
              const ListTile(title: Text('لا موديلات لهذا التصنيف: اكتب اسم موديل جديد')),
            if (!_models.any(matches) && query.trim().isNotEmpty && _modelsFailed)
              const ListTile(title: Text('لا موديل بهذا البحث')),
            if (query.trim().isNotEmpty && !named() && !_modelsFailed)
              ListTile(
                key: const Key('station-model-add'),
                leading: const Icon(Icons.add),
                title: Text('أضف موديل «${query.trim()}»'),
                subtitle: const Text('إلى تصنيف السطر، والصورة اختيارية'),
                onTap: () async {
                  final added = await _addModel(query.trim());
                  if (added != null && context.mounted) Navigator.pop(context, added);
                },
              ),
          ],
        ),
        ),
        ),
      ),
    );
    if (!mounted) return;
    // the weight, where the fingers go next -- chosen or not
    _weightFocus.requestFocus();
    if (chosen == null) return;
    setState(() {
      _model = chosen.isEmpty ? null : chosen;
      _wageCheck = null;
      if (!_offeredSizes.any((s) => s['id'] == _sizeId)) _sizeId = null;
    });
    final line = _line;
    final model = _model;
    if (model == null) _fillWage();
    if (line == null || model == null) return;
    try {
      final check = await _api.pieceWageCheck(
        lineId: _isBatch(line) ? null : line['line_id'] as int,
        codingId: _isBatch(line) ? line['coding_id'] as int : null,
        modelId: model['id'] as int,
      );
      if (mounted && _model?['id'] == model['id']) {
        setState(() => _wageCheck = check);
        _fillWage();
      }
    } catch (_) {
      // the warning is a help: without it the piece is still its invoice's
    }
  }

  // ── its label (ADR-097) ────────────────────────────────────────────────

  /// The printer and the labels waiting: read, never a reason to stop coding.
  Future<void> _loadPrinter() async {
    try {
      final printers = ((await _api.labelPrinters())['printers'] as List? ?? [])
          .cast<Map<String, dynamic>>()
          .where((p) => p['is_active'] == true)
          .toList();
      if (!mounted) return;
      setState(() => _printerId = printers.isEmpty ? null : printers.first['id'] as int);
      if (_printerId != null) {
        final state = await _api.labelPrinterStatus(_printerId!);
        if (mounted) setState(() => _printerState = state['status'] as Map<String, dynamic>?);
      }
    } catch (_) {
      if (mounted) setState(() => _printerState = null);
    }
    await _refreshQueue();
  }

  Future<void> _refreshQueue() async {
    try {
      final open = await _api.printJobsOpen();
      if (!mounted) return;
      setState(() {
        _queueCounts = (open['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
        _openJobs = (open['jobs'] as List? ?? []).cast<Map<String, dynamic>>();
      });
    } catch (_) {}
  }

  void _setLabel(int pieceId, Map<String, dynamic> label) {
    Map<String, dynamic> withIt(Map<String, dynamic> p) => p['id'] == pieceId ? {...p, 'label': label} : p;
    setState(() {
      _pieces = [for (final p in _pieces) withIt(p)];
      if (_last != null) _last = withIt(_last!);
    });
  }

  Future<void> _loadPrinterState() async {
    if (_printerId == null) return;
    try {
      final state = await _api.labelPrinterStatus(_printerId!);
      if (mounted) setState(() => _printerState = state['status'] as Map<String, dynamic>?);
    } catch (_) {}
  }

  /// Zone 1, the station's bar: the printer's state, the labels waiting or
  /// failed -- said only when there are some -- and how a piece's label is
  /// printed. Calm when all is well; the error's colour only for a stop.
  Widget _printerBar(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final state = _printerState;
    final ready = state?['ready'] == true;
    final pending = (_queueCounts['pending'] as num?)?.toInt() ?? 0;
    final failed =
        ((_queueCounts['failed'] as num?)?.toInt() ?? 0) + ((_queueCounts['needs_attention'] as num?)?.toInt() ?? 0);
    final text = _printerId == null
        ? 'لا طابعة بطاقات مفعّلة'
        : state == null
        ? 'حالة الطابعة غير معروفة'
        : ready
        ? 'الطابعة جاهزة'
        : '${state['message'] ?? 'الطابعة متوقفة'}';
    final ink = ready ? theme.colorScheme.onSurface : theme.colorScheme.onErrorContainer;
    final said = Row(
      children: [
        Icon(ready ? Icons.print : Icons.print_disabled, color: ready ? tones.ready.fg : ink),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            key: const Key('station-printer'),
            style: TextStyle(color: ink),
          ),
        ),
      ],
    );
    final counts = [if (pending > 0) 'بانتظار البطاقة $pending', if (failed > 0) 'فاشلة $failed'];
    final queue = counts.isEmpty
        ? null
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                counts.join(' · '),
                key: const Key('station-queue'),
                style: TextStyle(color: ink),
              ),
              if (failed > 0)
                TextButton(key: const Key('station-failures'), onPressed: _failures, child: const Text('معالجة الفشل')),
            ],
          );
    // how the next piece's label is printed: the station's, beside its printer
    final mode = _line == null
        ? null
        : SegmentedButton<bool>(
            key: const Key('station-print-mode'),
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: const [
              ButtonSegment(value: true, label: Text('طباعة تلقائية')),
              ButtonSegment(value: false, label: Text('تسجيل فقط')),
            ],
            selected: {_autoPrint},
            onSelectionChanged: (v) => setState(() => _autoPrint = v.first),
          );
    final acts = <Widget>[
      IconButton(
        key: const Key('station-printer-refresh'),
        tooltip: 'سؤال الطابعة',
        icon: const Icon(Icons.refresh),
        onPressed: _loadPrinter,
      ),
      // the printers are the manager's (system.settings)
      if (Provider.of<AuthProvider?>(context, listen: false)?.hasPermission('system.settings') == true)
        IconButton(
          key: const Key('station-printers-setup'),
          tooltip: 'إعداد الطابعات',
          icon: const Icon(Icons.settings_outlined),
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => LabelPrintersScreen(api: _api))).then((_) => _loadPrinter()),
        ),
    ];
    return Material(
      key: const Key('station-bar'),
      color: ready ? theme.colorScheme.surfaceContainer : theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        // a phone: its words on a line of their own, never squeezed letter by letter
        child: AppBreakpoints.isPhone(context)
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: said),
                      ...acts,
                    ],
                  ),
                  if (queue != null) Align(alignment: AlignmentDirectional.centerStart, child: queue),
                  if (mode != null) SizedBox(width: double.infinity, child: mode),
                ],
              )
            : Row(
                children: [
                  Expanded(child: said),
                  if (queue != null) ...[queue, const SizedBox(width: 12)],
                  if (mode != null) mode,
                  ...acts,
                ],
              ),
      ),
    );
  }

  /// The choices kept for the next piece, said where the weight is typed (ر1):
  /// a size kept by mistake is seen before ten pieces carry it.
  Widget _current(BuildContext context) {
    final theme = Theme.of(context);
    final size = _offeredSizes.where((s) => s['id'] == _sizeId).toList();
    final words = [
      _model == null ? 'بلا موديل' : '${_model!['name']}',
      if (_offeredSizes.isNotEmpty) size.isEmpty ? 'بلا مقاس' : 'مقاس ${size.first['label']}',
      if (_planWords case final left?) left,
      _autoPrint ? 'طباعة تلقائية' : 'تسجيل فقط',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Icon(Icons.tune, size: 18, color: theme.colorScheme.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              words.join(' · '),
              key: const Key('station-current'),
              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          // «العدد المسبق» of the model chosen now: optional (the owner, 7 Dec 2026); on a phone its icon
          // alone, the weight kept where it rises to
          if (AppBreakpoints.isPhone(context))
            IconButton(
              key: const Key('station-plan'),
              onPressed: _openPlan,
              tooltip: 'العدد المسبق',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.format_list_numbered),
            )
          else
            TextButton.icon(
              key: const Key('station-plan'),
              onPressed: _openPlan,
              icon: const Icon(Icons.format_list_numbered),
              label: const Text('العدد المسبق'),
            ),
        ],
      ),
    );
  }

  /// A weight typed far from the line's own pieces -- 143.7 typed for 14.37 -- asked
  /// before it is sent (ر1): a piece is never deleted once registered. Only the
  /// typing is checked here -- a scale's reading is not (10 Dec 2026); the server
  /// stays the judge of the line's rest.
  Future<bool> _weightLooksRight(double weight) async {
    final others = [
      // the scale's figure against the scale's: the pieces' standing weights
      for (final p in _marks)
        if (((p['standing_weight'] ?? p['weight']) as num? ?? 0) > 0)
          ((p['standing_weight'] ?? p['weight']) as num).toDouble(),
    ];
    if (others.length < 2) return true;
    final average = others.reduce((a, b) => a + b) / others.length;
    if (weight <= average * 2 && weight >= average / 2) return true;
    final tenth = weight / 10;
    final guess = (tenth >= average / 2 && tenth <= average * 2) ? tenth : null;
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialog) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('weight-unusual'),
          title: Text('وزن غير معتاد: ${_g(weight)} جم'),
          content: Text(
            'متوسط قطع السطر ${_g(average)} جم.'
            '${guess == null ? '' : ' لعلّ الوزن ${_g(guess)} جم؟'}',
          ),
          actions: [
            FilledButton(
              key: const Key('weight-fix'),
              autofocus: true,
              onPressed: () => Navigator.of(dialog).pop(false),
              child: const Text('تصحيح الوزن'),
            ),
            TextButton(
              key: const Key('weight-confirm'),
              onPressed: () => Navigator.of(dialog).pop(true),
              child: const Text('الوزن صحيح، سجّل'),
            ),
          ],
        ),
      ),
    );
    return sure == true;
  }

  /// The failed and unknown jobs, each with its action.
  Future<void> _failures() async {
    await _refreshQueue();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => Directionality(
        textDirection: TextDirection.rtl,
        child: ListView(
          key: const Key('station-failures-sheet'),
          shrinkWrap: true,
          children: [
            for (final j in _openJobs.where((j) => j['status'] == 'failed' || j['status'] == 'needs_attention'))
              ListTile(
                title: Text('${j['item_code']}', textDirection: TextDirection.ltr, textAlign: TextAlign.right),
                subtitle: Text('${(j['last_attempt'] as Map?)?['message'] ?? ''}'),
                trailing: j['status'] == 'failed'
                    ? TextButton(
                        onPressed: () {
                          Navigator.of(sheet).pop();
                          _labels.retry(context, j['item_id'] as int, j['id'] as int);
                        },
                        child: const Text('إعادة المحاولة'),
                      )
                    : TextButton(
                        onPressed: () {
                          Navigator.of(sheet).pop();
                          _labels.resolve(
                            context,
                            j['item_id'] as int,
                            '${j['item_code']}',
                            (j['last_attempt'] as Map)['id'] as int,
                          );
                        },
                        child: const Text('حسم المحاولة'),
                      ),
              ),
          ],
        ),
      ),
    );
  }

  /// «ترميز من المخزون الموجود»: a batch opened, then coded here.
  Future<void> _fromStock() async {
    final body = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _FromStockDialog(api: _api),
    );
    if (body == null || !mounted) return;
    try {
      final opened = await _api.openStockCoding(body);
      if (!mounted) return;
      _show(opened);
      // the category's sales since the allocation began, brought from the unclassified (the owner, 27 Nov 2026)
      final line = opened['line'] as Map<String, dynamic>? ?? const {};
      final settled = (line['settled_grams'] as num?)?.toDouble() ?? 0;
      if (settled > 0) {
        AppFeedback.success(context,
            'نُقل ${_g(settled)} جم من «بلا تصنيف» إلى «${line['category_name']}»: مبيعاته منذ بدء التوزيع');
      }
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    }
  }

  /// A batch undone by the manager: each of its pieces still held, its coding undone; the batch ended.
  Future<void> _uncodeBatch(Map<String, dynamic> line) async {
    final why = await showDialog<String>(
      context: context,
      builder: (_) => _CloseRestDialog(
        title: 'إلغاء الدفعة؟',
        body: 'يُلغى ترميز كل قطعها التي في المخزون: يعود ذهبها إلى تصنيفها وتُلغى رقاقاتها، وتنتهي الدفعة. '
            'انزع بطاقاتها. بعدها يمكن إرجاع التصنيف إلى «بالوزن».',
        reason: '',
        action: 'ألغِ الدفعة',
      ),
    );
    final reason = why?.trim() ?? '';
    if (reason.isEmpty || !mounted) return;
    try {
      final body = await _api.uncodeStockCoding(line['coding_id'] as int, reason);
      if (!mounted) return;
      AppFeedback.success(context, 'أُلغيت الدفعة: أُلغي ترميز ${body['undone']} قطعة');
      await _close();
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    }
  }

  /// A piece registered by mistake (the owner, 30 Nov 2026: «صلاحية منفصلة»): whoever holds «إلغاء ترميز
  /// قطعة», a piece in the stock that is not a split's part. The server judges the rest and says why.
  /// Its model and size edited where it is (the owner, 8 Dec 2026): a piece in the stock, by who edits items.
  bool _canEdit(Map<String, dynamic> p) =>
      p['in_stock'] != false &&
      p['uncoded_at'] == null &&
      Provider.of<AuthProvider?>(context, listen: false)?.hasPermission(PermissionCodes.itemsEdit) == true;

  Future<void> _editPiece(Map<String, dynamic> p) async {
    final after = await editPieceWords(
      context,
      api: _api,
      labels: _labels,
      piece: p,
      models: _models,
      sizesFor: (model) {
        final named = [for (final s in (model?['sizes'] as List? ?? const [])) Map<String, dynamic>.from(s as Map)];
        return named.isNotEmpty ? named : _systemSizes;
      },
    );
    if (after == null || !mounted) return;
    Map<String, dynamic> withIt(Map<String, dynamic> q) =>
        q['id'] == p['id'] ? {...q, 'model': after['model'], 'size': after['size']} : q;
    setState(() {
      _pieces = [for (final q in _pieces) withIt(q)];
      _marks = [for (final q in _marks) withIt(q)];
      if (_last != null) _last = withIt(_last!);
    });
  }

  bool _canUncode(Map<String, dynamic> p) =>
      p['in_stock'] != false &&
      p['split_part_id'] == null &&
      p['uncoded_at'] == null &&
      Provider.of<AuthProvider?>(context, listen: false)?.hasPermission(PermissionCodes.itemsUncode) == true;

  // ── «إلغاء ترميز المحدَّد» (the owner, 13 Dec 2026: «هل تنصح بتحديد اكثر من قطعه والغاء ترميزها لذات
  // السبب؟» -- «ابدأ»: 31 undone one by one that day, 17 in a row) ─────────────────────────────────────────
  /// The pieces chosen to undo together; null while not choosing.
  Set<int>? _chosen;

  void _choosing(bool on) => setState(() => _chosen = on ? <int>{} : null);

  void _toggle(Map<String, dynamic> p) {
    final chosen = _chosen;
    if (chosen == null || !_canUncode(p)) return;
    final id = p['id'] as int;
    setState(() => chosen.contains(id) ? chosen.remove(id) : chosen.add(id));
  }

  /// Every piece shown between the first and the last chosen -- a run coded in the wrong batch, chosen by
  /// its two ends.
  void _chooseBetween() {
    final chosen = _chosen;
    if (chosen == null || chosen.length < 2) return;
    final low = chosen.reduce(min), high = chosen.reduce(max);
    setState(() {
      for (final p in _pieces) {
        final id = p['id'] as int;
        if (id >= low && id <= high && _canUncode(p)) chosen.add(id);
      }
    });
  }

  Future<void> _uncodeChosen() async {
    final chosen = _chosen;
    final line = _line;
    if (chosen == null || chosen.isEmpty || line == null) return;
    final pieces = [for (final p in _pieces) if (chosen.contains(p['id'])) p];
    final grams = pieces.fold<double>(0, (sum, p) => sum + ((p['weight'] as num?)?.toDouble() ?? 0));
    final why = await showDialog<UncodeChoice>(
      context: context,
      builder: (_) => _uncodeDialog(
        line,
        title: 'إلغاء ترميز ${pieces.length} قطعة؟',
        body: 'تُلغى رقائقها، وتبقى أرقامها في السجلّ ولا تُستعمل ثانية. انزع بطاقاتها وأتلفها.\n'
            'تُلغى كلها أو لا يُلغى شيء: إن رُفضت قطعة قيل أيّها ولماذا.',
        grams: grams,
      ),
    );
    final reason = why?.reason ?? '';
    if (why == null || reason.isEmpty || !mounted) return;
    try {
      await _api.uncodePieces(chosen.toList()..sort(), reason, toUnclassified: why.toUnclassified);
      final body = _isBatch(line)
          ? await _api.pieceCoding(line['coding_id'] as int)
          : await _api.pieceLine(line['line_id'] as int);
      if (!mounted) return;
      setState(() {
        _take(body);
        if (chosen.contains(_last?['id'])) _last = null;
        _weighed = null;
        _chosen = null;
      });
      AppFeedback.success(context, 'أُلغي ترميز ${pieces.length} قطعة: انزع بطاقاتها وأتلفها، ثم سجّلها من جديد');
      _weightFocus.requestFocus();
      _refreshQueue();
    } catch (e) {
      if (mounted) AppFeedback.error(context, e, title: 'لم يُلغَ شيء');
    }
  }

  /// The log's head: its count, and -- for whoever may undo -- the choosing of several pieces.
  Widget _logHead(BuildContext context) {
    final theme = Theme.of(context);
    final chosen = _chosen;
    final may = Provider.of<AuthProvider?>(context, listen: false)?.hasPermission(PermissionCodes.itemsUncode) == true;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('قطع السطر (${_marks.length})', style: theme.textTheme.titleSmall),
        if (may && chosen == null && _pieces.any(_canUncode))
          TextButton.icon(
            key: const Key('station-choose'),
            onPressed: () => _choosing(true),
            icon: const Icon(Icons.checklist),
            label: const Text('تحديد للإلغاء'),
          ),
        if (chosen != null) ...[
          Text('المحدَّد: ${chosen.length}', key: const Key('station-chosen-count')),
          TextButton(
            key: const Key('station-choose-between'),
            onPressed: chosen.length < 2 ? null : _chooseBetween,
            child: const Text('حدّد ما بينهما'),
          ),
          FilledButton.icon(
            key: const Key('station-uncode-chosen'),
            onPressed: chosen.isEmpty ? null : _uncodeChosen,
            icon: const Icon(Icons.undo),
            label: Text('ألغِ ترميز المحدَّد (${chosen.length})'),
          ),
          TextButton(key: const Key('station-choose-cancel'), onPressed: () => _choosing(false), child: const Text('إلغاء التحديد')),
        ],
      ],
    );
  }

  /// «إلغاء الترميز»'s question for a piece or pieces of [line]: where their gold goes -- an open batch's to its
  /// category in its place, or (chosen) the place's «بلا تصنيف»; a weighed batch's or a receipt's to its rest
  /// (the owner, 17 Dec 2026).
  Widget _uncodeDialog(Map<String, dynamic> line, {required String title, required String body, required double grams}) {
    final open = _isBatch(line) && line['open_batch'] == true;
    final place = line['safe_name'] as String?;
    return UncodeDialog(
      title: title,
      body: body,
      grams: grams,
      toCategory: open
          ? '«${line['category_name'] ?? ''}»${place == null ? '' : ' في «$place»'} بلا رقم'
          : 'باقي ${_isBatch(line) ? 'الدفعة' : 'السطر'} لتُسجَّل من جديد',
      mayUnclassified: open,
      karat: (line['karat'] as num?)?.toInt(),
      placeName: place,
      action: 'ألغِ ترميزها',
      keyPrefix: 'station-close-rest',
    );
  }

  /// Its coding undone with its reason -- never its weight edited, never deleted: its number lifted off
  /// the line, its weight the line's rest again, its chip stopped; then registered anew.
  Future<void> _uncodePiece(Map<String, dynamic> p) async {
    // its number kept whole in the Arabic words: «إلغاء ترميز KJ-000010؟», never «؟KJ-000010» (the rehearsal)
    final code = ltrIsolate('${p['item_code']}');
    final line = _line;
    if (line == null) return;
    final why = await showDialog<UncodeChoice>(
      context: context,
      builder: (_) => _uncodeDialog(
        line,
        title: 'إلغاء ترميز $code؟',
        body: 'يُرفع رقمها عن السطر، وتُلغى رقاقتها، ويبقى رقمها في السجلّ ولا يُستعمل ثانية. انزع بطاقتها '
            'وأتلفها.\nالمقاس أو الموديل يُعدَّلان من تفاصيل القطعة دون إلغاء ترميزها.',
        // no reason written for it (the owner, 8 Dec 2026: 17 undone «وزن مكتوب خطأ», most of them a size)
        grams: (p['weight'] as num?)?.toDouble() ?? 0,
      ),
    );
    final reason = why?.reason ?? '';
    if (why == null || reason.isEmpty || !mounted) return;
    try {
      await _api.uncodePiece(p['id'] as int, reason, toUnclassified: why.toUnclassified);
      final body = _isBatch(line)
          ? await _api.pieceCoding(line['coding_id'] as int)
          : await _api.pieceLine(line['line_id'] as int);
      if (!mounted) return;
      setState(() {
        _take(body);
        if (_last?['id'] == p['id']) _last = null;
        _weighed = null;
      });
      AppFeedback.success(context, 'أُلغي ترميز $code: انزع بطاقتها وأتلفها، ثم سجّلها من جديد');
      _weightFocus.requestFocus();
      _refreshQueue();
    } catch (e) {
      if (mounted) AppFeedback.error(context, e, title: 'لم يُلغَ الترميز');
    }
  }

  /// A batch with no weight ended: it takes no piece after; nothing written but its end.
  Future<void> _endBatch(Map<String, dynamic> line) async {
    final left = _plan.unfinished(_marks);
    if (left.isNotEmpty) {
      final end = await showDialog<bool>(
        context: context,
        builder: (dialog) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            key: const Key('plan-unfinished'),
            title: const Text('العدد المسبق لم يكتمل'),
            // each model -- its sizes' sum -- then each size left
            content: Text([
              for (final (name, done, count) in _plan.byModel(_marks))
                if (done < count) '$name: رُمّز $done من $count، بقيت ${count - done}',
              for (final (e, n) in left) '${e.words}: بقيت $n',
            ].join('\n')),
            actions: [
              TextButton(
                key: const Key('plan-unfinished-end'),
                onPressed: () => Navigator.of(dialog).pop(true),
                child: const Text('أنهِ الدفعة رغم ذلك'),
              ),
              FilledButton(
                key: const Key('plan-unfinished-back'),
                onPressed: () => Navigator.of(dialog).pop(false),
                child: const Text('رجوع'),
              ),
            ],
          ),
        ),
      );
      if (end != true || !mounted) return;
    }
    try {
      await _api.endStockCoding(line['coding_id'] as int);
      if (!mounted) return;
      setState(() => _plan = CodingPlan());
      await _savePlan();
      if (!mounted) return;
      AppFeedback.success(context, 'انتهت الدفعة: ${line['pieces']} قطعة، ${_g(line['pieces_weight'])} جم');
      await _close();
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    }
  }

  Future<void> _close() async {
    setState(() {
      _line = null;
      _chosen = null;
      _pieces = const [];
      _marks = const [];
      _more = 0;
      _last = null;
    });
    await _loadPending();
  }

  /// The last piece heavier than the rest by the scale's drift (the owner, 25
  /// Nov 2026: «ماذا ان كان الفرق سالب؟»): its reason asked, registered whole,
  /// its excess the count's surplus -- the server's.
  Future<void> _registerOverRest(String excess) async {
    final why = await showDialog<String>(
      context: context,
      builder: (_) => _CloseRestDialog(
        title: 'تسجيل القطعة وزيادة $excess جم؟',
        body: 'تُسجَّل القطعة بوزنها، والزيادة زيادة جرد بقيد باسمك، ويُغلق هذا السطر.',
        reason: 'فرق الميزان: القطعة الأخيرة أثقل من الباقي',
        action: 'سجّلها',
      ),
    );
    final reason = why?.trim() ?? '';
    if (reason.isEmpty || !mounted) return;
    await _register(overRestReason: reason);
  }

  Future<void> _register({String? overRestReason}) async {
    final line = _line;
    final weight = readTypedNumber(_weight.text) ?? 0;
    if (line == null || _saving) return;
    if (weight <= 0) {
      AppFeedback.warning(context, 'أدخل وزن القطعة');
      _weightFocus.requestFocus();
      return;
    }
    final refused = _refusedNow;
    if (overRestReason == null && refused != null) {
      AppFeedback.warning(context, refused);
      _weightFocus.requestFocus();
      return;
    }
    // a piece sent again after a lost answer is the same piece: counted once (its key kept)
    if (_requestKey == null && !await _planAllows()) {
      if (mounted) _weightFocus.requestFocus();
      return;
    }
    // the doubt is a typing slip's (143.7 for 14.37): a scale's reading, untouched, is not asked (the owner,
    // 10 Dec 2026: 81 asks on 920 pieces of a stock's weights, 73 of them on the scale's) -- edited, it is typed
    if (_requestKey == null && _scaleField.sent != 'scale' && !await _weightLooksRight(weight)) {
      if (mounted) _weightFocus.requestFocus();
      return;
    }
    if (!mounted) return;
    final byPiece = _wageByPiece(line);
    final wage = byPiece ? readTypedNumber(_wage.text) : null;
    if (byPiece && (wage == null || wage < 0)) {
      AppFeedback.warning(context, 'أدخل أجرة القطعة: صفر أو أكثر');
      _wageFocus.requestFocus();
      return;
    }
    // One attempt, one key: sent again after a lost answer, the same piece.
    // 0x7fffffff, not 1 << 32: on the web a shift is 32-bit.
    _requestKey ??= '${Random.secure().nextInt(0x7fffffff)}-${Random.secure().nextInt(0x7fffffff)}';
    setState(() => _saving = true);
    try {
      final saved = await _api.registerPiece({
        if (_isBatch(line)) 'coding_id': line['coding_id'] else 'line_id': line['line_id'],
        'weight': weight,
        'stones_weight': readTypedNumber(_stones.text) ?? 0,
        if (_model != null) 'model_id': _model!['id'],
        if (_sizeId != null) 'size_id': _sizeId,
        if (byPiece) ...{'wage': wage, 'wage_whole': _wageWhole},
        if (overRestReason != null) 'over_rest_reason': overRestReason,
        'weight_source': _scaleField.sent,
        'request_key': _requestKey,
      });
      if (!mounted) return;
      final piece = saved['piece'] as Map<String, dynamic>;
      setState(() {
        _line = saved['line'] as Map<String, dynamic>;
        _pieces = [..._pieces.where((p) => p['id'] != piece['id']), piece];
        _marks = [..._marks.where((p) => p['id'] != piece['id']), markOf(piece)];
        _last = piece;
        _requestKey = null;
        _saving = false;
        _scaleField.saved(); // a weight kept is not read for the next piece: the hand's
        if (!_keepWeight) {
          _weight.clear();
          _stones.clear();
          if (byPiece) {
            _lastWage = _wage.text.trim();
            _lastWhole = _wageWhole;
          } else {
            _wage.clear();
          }
        }
        _weighed = null;
        if (_keepWeight) {
          // the next piece as this one: a weight typed replaces it at once, Enter codes it again
          _weight.selection = TextSelection(baseOffset: 0, extentOffset: _weight.text.length);
        }
      });
      if (byPiece && !_keepWeight) _fillWage();
      _weightFocus.requestFocus();
      if (_keepWeight) _askWeigh(); // its rest after it, read again
      // Its label: a job of its own -- printed now, or waiting (ADR-097 law 1).
      _labels.print(context, piece, run: _autoPrint);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        // Refused (400), nothing was saved: the next attempt is a new one.
        // Any other answer may hide a saved piece: the key kept.
        if (e.statusCode == 400) _requestKey = null;
      });
      AppFeedback.error(context, e);
    } catch (e) {
      // The answer lost: the key kept, sending again gives the same piece.
      if (!mounted) return;
      setState(() => _saving = false);
      AppFeedback.error(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final line = _line;
    // inside a line the device's or the browser's back returns to the lines, as the bar's arrow does
    return PopScope(
      canPop: line == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      // the app's keys (UI-6; the owner, 10 Dec 2026: «الا يجب ان تكون شاملة»): Ctrl+S registers the piece as
      // Enter does, Ctrl+F chooses its model, Esc returns to the lines (then leaves), F1 says them
      child: AppDocumentShortcuts(
        onSave: () {
          if (_line != null && !_saving) _register();
        },
        extra: {
          // a registration pending: Esc stops it; else back, as every screen's Esc
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              _autoPending ? _cancelAuto() : Navigator.maybePop(context),
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): _modelKey,
          const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _modelKey,
        },
        extraHelp: [
          (keys: 'Enter', what: 'تسجيل القطعة (كما Ctrl+S)'),
          (keys: 'Ctrl+F', what: 'اختيار الموديل أو إضافته'),
          (keys: 'Esc', what: 'إيقاف التسجيل التلقائي المنتظر'),
          ...ScaleStrip.help,
        ],
        child: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('محطة ترميز القطع'),
            leading: line == null
                ? null
                : IconButton(
                    key: const Key('station-back'),
                    icon: const Icon(Icons.arrow_back),
                    tooltip: 'أسطر الترميز',
                    onPressed: _close,
                  ),
          ),
          body: Column(
            children: [
              _printerBar(context),
              Expanded(child: line == null ? _list(context) : _station(context, line)),
            ],
          ),
        ),
      ),
      ),
    );
  }

  /// «تسجيل تلقائي عند الثبات»: the coder's switch, and the registration pending -- said, Esc to stop.
  Widget _autoRow(BuildContext context) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    return Row(
      children: [
        Switch(key: const Key('station-auto'), value: _auto, onChanged: _saving ? null : _setAuto),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            _autoPending ? 'يُسجَّل… (Esc أو ارفع القطعة للإيقاف)' : 'تسجيل تلقائي عند الثبات',
            key: Key(_autoPending ? 'station-auto-pending' : 'station-auto-label'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: _autoPending ? tones.warning.fg : null,
              fontWeight: _autoPending ? FontWeight.w700 : null,
            ),
          ),
        ),
      ],
    );
  }

  /// Ctrl+F: the model's choice, inside a line whose models were read.
  void _modelKey() {
    if (_line != null && !_modelsFailed) _chooseModel();
  }

  Widget _list(BuildContext context) {
    final pending = _pending;
    if (_error != null) {
      return AppErrorView(title: 'تعذّر تحميل أسطر الترميز', error: _error, onRetry: _loadPending);
    }
    if (pending == null) return const AppLoadingView();
    if (pending.isEmpty) {
      return AppEmptyView(
        title: 'لا سطر ينتظر الترميز',
        hint:
            'تظهر هنا أسطر الاستلام في التصنيفات المتتبَّعة بالقطعة، '
            'ودفعات الترميز من المخزون الموجود',
        icon: Icons.task_alt,
        actionLabel: 'ترميز من المخزون الموجود',
        actionIcon: Icons.inventory_outlined,
        onAction: _fromStock,
      );
    }
    return RefreshIndicator(
      onRefresh: _loadPending,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              key: const Key('station-from-stock'),
              onPressed: _fromStock,
              icon: const Icon(Icons.inventory_outlined),
              label: const Text('ترميز من المخزون الموجود'),
            ),
          ),
          const SizedBox(height: 8),
          // each line read at a glance: karat, name, figures, whence, state (the owner, 16 Dec 2026)
          for (final l in pending)
            StationLineCard(
              key: Key(_isBatch(l) ? 'station-coding-${l['coding_id']}' : 'station-line-${l['line_id']}'),
              line: l,
              onTap: () => _open(l),
            ),
        ],
      ),
    );
  }

  /// A batch's pieces are each written their own wage (ADR-096 §4).
  static bool _wageByPiece(Map<String, dynamic> l) => l['wage_by_piece'] == true;

  /// From 2027's opening a batch's piece takes its pool's average (ADR-096
  /// ت3): shown where the wage was written, not asked.
  static bool _wageFromPool(Map<String, dynamic> l) => l['wage_from_pool'] == true;

  Widget _poolWage(Map<String, dynamic> l) {
    final perGram = l['pool_wage_per_gram'] as num?;
    return InputDecorator(
      key: const Key('piece-wage-from-pool'),
      decoration: const InputDecoration(labelText: 'الأجرة من الوعاء', helperText: 'بمتوسط أجور التصنيف'),
      child: Text(
        perGram == null ? 'لا أجرة في الوعاء' : '${formatAmount(perGram.toDouble())} للجرام',
        textDirection: perGram == null ? null : TextDirection.ltr,
        style: Theme.of(context).textTheme.titleLarge,
      ),
    );
  }

  /// How the piece's wage is written: per gram or its whole -- kept for the
  /// next piece.
  Widget _wageKind() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: SegmentedButton<bool>(
        key: const Key('piece-wage-kind'),
        segments: const [
          ButtonSegment(value: false, label: Text('أجرة الجرام')),
          ButtonSegment(value: true, label: Text('أجرة القطعة كلها')),
        ],
        selected: {_wageWhole},
        onSelectionChanged: (v) => setState(() => _wageWhole = v.first),
      ),
    ),
  );

  /// The piece's wage, written after its weight, and the model's expected
  /// one under it -- a help, not a figure filled in.
  Widget _wageField() {
    final expected = _wageCheck?['expected_per_gram'] as num?;
    return TextField(
      key: const Key('piece-wage'),
      controller: _wage,
      focusNode: _wageFocus,
      textDirection: TextDirection.ltr,
      style: Theme.of(context).textTheme.headlineSmall,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: _wageWhole ? 'أجرة القطعة كلها' : 'أجرة الجرام',
        labelStyle: Theme.of(context).textTheme.bodyLarge,
        helperText: switch (_wageFrom) {
          'model' => 'من الموديل',
          'last' => 'كالقطعة السابقة',
          _ => expected != null
              ? 'الموديل: ${formatAmount(expected.toDouble())} للجرام'
              : (_wageWhole ? 'للقطعة كلها' : 'لكل جرام'),
        },
      ),
      // a figure typed is the piece's own
      onChanged: (_) {
        if (_wageFrom != null) setState(() => _wageFrom = null);
      },
      onSubmitted: (_) => _register(),
    );
  }

  /// A receipt line's supplier, or a batch's location.
  static String _whence(Map<String, dynamic> l) => '${(_isBatch(l) ? l['safe_name'] : l['supplier_name']) ?? '-'}';

  static String _g(Object? v) => formatGrams((v as num? ?? 0).toDouble(), decimals: 2);

  /// The line's model (optional) and the wage warning: the invoice's wage per
  /// gram against the model's expected one -- the piece keeps the invoice's.
  Widget _modelSection(BuildContext context) {
    final theme = Theme.of(context);
    final model = _model;
    final check = _wageCheck;
    final failedWords = _modelsFailed ? 'تعذّر تحميل الموديلات: القطعة تُسجَّل بلا موديل' : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // on a phone -- the reader -- one line (the owner, 22 Nov 2026): the weight, the field most used,
        // rises to the screen's upper half
        if (AppBreakpoints.isPhone(context))
          Card(
            child: Padding(
              key: const Key('station-model'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              child: Row(
                children: [
                  SizedBox(
                    width: 32,
                    height: 32,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: ModelImage(api: _api, attachmentId: model?['thumbnail_id'] as int?, fullId: model?['photo_id'] as int?),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'الموديل: ${model == null ? 'بلا موديل' : '${model['name']}'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                  if (!_modelsFailed)
                    TextButton(
                      key: const Key('station-model-change'),
                      // one line on the phone: the weight rises (the owner, 22 Nov 2026)
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: _chooseModel,
                      child: Text(model == null ? 'اختيار' : 'تغيير'),
                    ),
                ],
              ),
            ),
          )
        else
          Card(
            child: ListTile(
              key: const Key('station-model'),
              leading: SizedBox(
                width: 56,
                height: 56,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: ModelImage(api: _api, attachmentId: model?['thumbnail_id'] as int?, fullId: model?['photo_id'] as int?),
                ),
              ),
              title: Text(model == null ? 'بلا موديل' : '${model['name']}'),
              subtitle: Text(
                failedWords ?? (_models.isEmpty ? 'لا موديلات لهذا التصنيف: أضف من «اختيار»' : 'الموديل (اختياري)'),
              ),
              trailing: _modelsFailed
                  ? null
                  : OutlinedButton(
                      key: const Key('station-model-change'),
                      onPressed: _chooseModel,
                      child: Text(model == null ? 'اختيار' : 'تغيير'),
                    ),
            ),
          ),
        if (failedWords != null && AppBreakpoints.isPhone(context))
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(failedWords, style: theme.textTheme.bodySmall),
          ),
        if (check != null && check['state'] == 'model_wage_differs')
          Card(
            key: const Key('station-wage-differs'),
            color: theme.colorScheme.tertiaryContainer,
            child: ListTile(
              leading: Icon(Icons.warning_amber_rounded, color: theme.colorScheme.onTertiaryContainer),
              title: Text(
                'أجرة الفاتورة تختلف عن الموديل',
                style: TextStyle(color: theme.colorScheme.onTertiaryContainer),
              ),
              subtitle: Text(
                'الفاتورة ${formatAmount((check['invoice_per_gram'] as num).toDouble())} للجرام · '
                'الموديل ${formatAmount((check['expected_per_gram'] as num).toDouble())}. '
                'القطع تأخذ أجرة الفاتورة.',
                style: TextStyle(color: theme.colorScheme.onTertiaryContainer),
              ),
            ),
          ),
        if (check != null && check['state'] == 'awaiting_invoice')
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'أجرة الفاتورة لم تُكتب بعد. أجرة الموديل المتوقّعة '
              '${formatAmount((check['expected_per_gram'] as num).toDouble())} للجرام، وتُقارَن حين تُكمَل الفاتورة.',
              key: const Key('station-wage-awaiting'),
              style: theme.textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 12),
      ],
    );
  }

  /// The weight -- the field the eye goes to -- the stones behind «+ فصوص»,
  /// the wage and the button: one row from a tablet up; on a phone the weight
  /// on its own line, the button full width.
  Widget _entry(BuildContext context, Map<String, dynamic> line) {
    final theme = Theme.of(context);
    final weight = TextField(
      key: const Key('piece-weight'),
      controller: _weight,
      focusNode: _weightFocus,
      autofocus: true,
      textDirection: TextDirection.ltr,
      style: theme.textTheme.headlineSmall,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: 'وزن القطعة (جم)',
        labelStyle: theme.textTheme.bodyLarge,
        helperText: _keepWeight
            ? 'ثابت لكل قطعة حتى تغيّره'
            : switch (_weightSource) {
                'scale' => 'من الميزان',
                'typed' => 'مكتوب باليد',
                _ => 'كما يقول الميزان',
              },
        suffixIcon: IconButton(
          key: const Key('piece-weight-keep'),
          tooltip: _keepWeight ? 'إلغاء تثبيت الوزن' : 'تثبيت الوزن للقطع التالية',
          isSelected: _keepWeight,
          icon: const Icon(Icons.push_pin_outlined),
          selectedIcon: const Icon(Icons.push_pin),
          onPressed: () {
            setState(() => _keepWeight = !_keepWeight);
            _weightFocus.requestFocus();
          },
        ),
      ),
      onChanged: (text) {
        // typed by hand -- or a scale's figure edited: the hand's
        _cancelAuto();
        setState(() => _scaleField.typed(text));
        _askWeigh();
      },
      onSubmitted: (_) => _submitWeight(line),
    );
    // Most pieces have none: the field opened once, kept open for the line.
    final stones = _stonesOpen || _stones.text.isNotEmpty
        ? TextField(
            key: const Key('piece-stones'),
            controller: _stones,
            focusNode: _stonesFocus,
            textDirection: TextDirection.ltr,
            style: theme.textTheme.headlineSmall,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            // one line with the weight: its style, a helper line as the weight has (the owner, 30 Nov 2026)
            decoration: InputDecoration(
              labelText: 'الفصوص (جم)',
              // the label at the body's size: the field's large figures are its value's, not its name's
              labelStyle: theme.textTheme.bodyLarge,
              helperText: line['stones_kind'] == 'priced' ? 'تُضاف على الوزن' : 'ضمن الوزن',
            ),
            onChanged: (_) => _askWeigh(),
            onSubmitted: (_) => _register(),
          )
        : null;
    final addStones = TextButton.icon(
      key: const Key('piece-stones-add'),
      onPressed: () {
        setState(() => _stonesOpen = true);
        WidgetsBinding.instance.addPostFrameCallback((_) => _stonesFocus.requestFocus());
      },
      icon: const Icon(Icons.add),
      label: const Text('فصوص'),
    );
    final wage = _wageByPiece(line)
        ? _wageField()
        : _wageFromPool(line)
        ? _poolWage(line)
        : null;
    final button = FilledButton.icon(
      key: const Key('piece-register'),
      onPressed: _saving || _refusedNow != null ? null : _register,
      icon: const Icon(Icons.qr_code),
      label: const Text('تسجيل القطعة'),
    );
    if (AppBreakpoints.isPhone(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          weight,
          const SizedBox(height: 8),
          if (stones != null || wage != null)
            Row(
              children: [
                if (stones != null) Expanded(child: stones),
                if (stones != null && wage != null) const SizedBox(width: 12),
                if (wage != null) Expanded(child: wage),
              ],
            ),
          if (stones == null) Align(alignment: AlignmentDirectional.centerStart, child: addStones),
          const SizedBox(height: 12),
          button,
        ],
      );
    }
    // One line from a tablet up (the owner, 30 Nov 2026: «تاكد من تصميمها ومحاذاتها»): the fields one
    // top and one height -- each its helper under it -- and «+ فصوص» and the button level with their
    // boxes, not centred against the helpers.
    Widget level(Widget child) => SizedBox(height: _fieldBox, child: Center(child: child));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 2, child: weight),
        const SizedBox(width: 12),
        if (stones != null) Expanded(child: stones) else level(addStones),
        if (wage != null) ...[const SizedBox(width: 12), Expanded(child: wage)],
        const SizedBox(width: 12),
        Align(alignment: AlignmentDirectional.topStart, child: level(button)),
      ],
    );
  }

  /// The height of an entry field's box (its helper under it): the button and «+ فصوص» stand level with it.
  static const _fieldBox = 64.0;

  /// Enter on the weight: a batch's piece whose wage is not yet written goes
  /// to its wage -- the next field, not a warning (the tour of 30 Nov 2026);
  /// otherwise the piece is registered.
  void _submitWeight(Map<String, dynamic> line) {
    if (_wageByPiece(line) && readTypedNumber(_wage.text) == null && (readTypedNumber(_weight.text) ?? 0) > 0) {
      _wageFocus.requestFocus();
      return;
    }
    _register();
  }

  /// The weight typed, asked of the server a moment after the last key: the
  /// newest answer kept, an older one arriving late dropped.
  void _askWeigh() {
    _weighTimer?.cancel();
    final line = _line;
    final weight = readTypedNumber(_weight.text) ?? 0;
    if (line == null || weight <= 0) {
      if (_weighed != null) setState(() => _weighed = null);
      return;
    }
    // a refusal is of the figures it was asked for: another typed, it is not theirs -- the press freed
    if (_weighed?['refused'] != null) setState(() => _weighed = null);
    final stones = readTypedNumber(_stones.text) ?? 0;
    _weighTimer = Timer(weighAfter, () async {
      final asked = ++_weighAsked;
      try {
        final answer = await _api.weighPiece(
          lineId: _isBatch(line) ? null : line['line_id'] as int?,
          codingId: _isBatch(line) ? line['coding_id'] as int? : null,
          weight: weight,
          stonesWeight: stones,
        );
        if (mounted && asked == _weighAsked && _line == line) {
          setState(() {
            _weighed = answer;
            _weighedFor = (weight, stones);
          });
        }
      } catch (_) {
        // a help: without it the piece is still registered, and refused there if it must be
        if (mounted && asked == _weighAsked) setState(() => _weighed = null);
      }
    });
  }

  /// The server's refusal of the figures typed now -- its words, or null. The
  /// press waits for another weight (the tour of 30 Nov 2026); the server stays
  /// the judge, and without its answer the press is free.
  String? get _refusedNow {
    final refused = _weighed?['refused'] as Map<String, dynamic>?;
    if (refused == null || _weighedFor == null) return null;
    final now = (readTypedNumber(_weight.text) ?? 0, readTypedNumber(_stones.text) ?? 0);
    return now == _weighedFor ? '${refused['message']}' : null;
  }

  /// The server's reading of the weight typed, under the entry: the piece's
  /// net, its stones and how they count, the rest after it -- or the refusal.
  Widget _weighedLine(BuildContext context) {
    final theme = Theme.of(context);
    final answer = _weighed;
    if (answer == null) return const SizedBox.shrink();
    final refused = answer['refused'] as Map<String, dynamic>?;
    final w = answer['weighed'] as Map<String, dynamic>?;
    if (refused == null && w == null) return const SizedBox.shrink();
    final tones = AppSemanticColors.of(context);
    final words = refused != null
        ? '${refused['message']}'
        : [
            'الوزن ${_g(w!['grams'])} جم',
            if (((w['stones_weight'] as num?) ?? 0) > 0) _stonesWords(w['stones_weight'], w['stones_kind']),
            'يبقى ${_g(w['rest_after'])} جم',
          ].join(' · ');
    // heavier by the scale's drift alone: registered with its excess the surplus, when said so
    final over = refused?['over_rest_closable'] == true;
    final tone = over ? tones.warning : (refused != null ? tones.blocked : tones.info);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(
          children: [
            Icon(refused != null ? Icons.error_outline : Icons.scale_outlined, size: 18, color: tone.fg),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                words,
                key: const Key('station-weighed'),
                style: theme.textTheme.bodyMedium?.copyWith(color: tone.fg, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        if (over)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const Key('station-over-rest'),
              icon: const Icon(Icons.add_task),
              label: const Text('سجّلها والزيادة زيادة جرد'),
              onPressed: _saving ? null : () => _registerOverRest(_g(refused!['over_rest'])),
            ),
          ),
      ]),
    );
  }

  /// A piece's facts in one line: its weight, its stones, its size, its model.
  /// Its weight -- its grams in the books, what is sold as gold -- its stones
  /// beside it: within it, or «+» out of it when priced apart (the owner,
  /// 20 Nov 2026).
  static String _facts(Map<String, dynamic> p) => [
    '${_g(p['weight'])} جم',
    if (((p['stones_weight'] as num?) ?? 0) > 0) _stonesWords(p['stones_weight'], p['stones_kind']),
    if (p['size'] != null) 'مقاس ${(p['size'] as Map)['label']}',
    if (p['model'] != null) '${(p['model'] as Map)['name']}',
  ].join(' · ');

  /// Stones counted as gold are within the weight; priced apart, added to it.
  static String _stonesWords(Object? stones, Object? kind) =>
      kind == 'priced' ? '+ فصوص ${_g(stones)} جم' : 'فصوص ${_g(stones)} جم ضمن الوزن';

  static String _wageWords(Map<String, dynamic> p) =>
      p['wage_known'] == true ? 'الأجرة ${formatAmount((p['wage'] as num).toDouble())}' : 'بانتظار الفاتورة';

  /// The last attempt's three steps, each its own (ADR-097): printed, its tag
  /// written, read back. Not yet known is said as such, never as done.
  Widget _steps(BuildContext context, Map<String, dynamic> label) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    Widget step(String word, Object? done) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          done == true ? Icons.check_circle : (done == false ? Icons.cancel : Icons.remove_circle_outline),
          size: 18,
          color: done == true ? tones.ready.fg : (done == false ? tones.blocked.fg : theme.colorScheme.outline),
        ),
        const SizedBox(width: 4),
        Text(word, style: theme.textTheme.bodySmall),
      ],
    );
    return Wrap(
      spacing: 16,
      runSpacing: 4,
      children: [
        step('طُبعت', label['printed']),
        step('كُتبت الرقاقة', label['written']),
        step('قُرئت وطابقت', label['verified']),
      ],
    );
  }

  /// Zone 2: the line -- what it is, and how far it is coded.
  Widget _lineCard(BuildContext context, Map<String, dynamic> line) {
    final theme = Theme.of(context);
    final weight = (line['weight'] as num? ?? 0).toDouble();
    final coded = (line['pieces_weight'] as num? ?? 0).toDouble();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${line['category_name'] ?? '-'} · عيار ${line['karat']}', style: theme.textTheme.titleMedium),
            Text('${_whence(line)} — ${line['invoice_number'] ?? ''}', style: theme.textTheme.bodySmall),
            if (line['stones_kind'] == 'priced') ...[
              const SizedBox(height: 6),
              Text(
                'فصوص هذا السطر مسعَّرة بالقيراط: خارج ذهبه، فوزن القطعة صافيها والفصوص تُضاف عليه.',
                key: const Key('station-stones-priced'),
                style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
            const SizedBox(height: 12),
            // a batch with no weight declared has nothing to reach: what is coded, and what the place
            // still holds to code (the owner, 27 Nov 2026)
            if (line['open_batch'] == true) ...[
              Text(
                'قطعة قطعة · رُمّز ${_g(coded)} جم · ${line['pieces']} قطعة · المتاح في الموقع ${_g(line['rest'])} جم',
                key: const Key('station-counter'),
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(
                  key: const Key('station-end-batch'),
                  icon: const Icon(Icons.flag_outlined),
                  label: const Text('إنهاء الدفعة'),
                  onPressed: () => _endBatch(line),
                ),
                // not finished before the shop opens: its pieces' coding undone, the category free to go
                // back to weight -- the manager's (the owner, 28 Nov 2026)
                if (Provider.of<AuthProvider?>(context, listen: false)?.hasPermission('items.delete') == true)
                  TextButton.icon(
                    key: const Key('station-uncode-batch'),
                    icon: const Icon(Icons.undo),
                    label: const Text('إلغاء الدفعة'),
                    onPressed: () => _uncodeBatch(line),
                  ),
              ]),
            ] else ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  key: const Key('station-progress'),
                  value: weight > 0 ? (coded / weight).clamp(0.0, 1.0) : 0,
                  minHeight: 8,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'رُمّز ${_g(coded)} من ${_g(weight)} جم · ${line['pieces']} قطعة · الباقي ${_g(line['rest'])} جم',
                key: const Key('station-counter'),
                style: theme.textTheme.titleSmall,
              ),
            ],
            // the scale's drift left after its pieces, written off within the tolerance
            // (the owner, 25 Nov 2026: «إقفال الباقي»); beyond it, a count's
            if (line['rest_closable'] == true) ...[
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  key: const Key('station-close-rest'),
                  icon: const Icon(Icons.done_all),
                  label: Text('إقفال الباقي (${_g(line['rest'])} جم)'),
                  onPressed: () => _closeRest(line),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Zone 3's side: the piece just registered -- its number, its facts, its
  /// label's state in full, its one action, and its label as it prints.
  Widget _currentCard(BuildContext context) {
    final theme = Theme.of(context);
    final last = _last;
    if (last == null) {
      return Card(
        key: const Key('station-current-empty'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Icon(Icons.qr_code_2, size: 40, color: theme.colorScheme.outline),
              const SizedBox(height: 8),
              Text('القطعة الحالية', style: theme.textTheme.titleSmall),
              Text(
                'سجّل قطعة: تظهر هنا مع حالة بطاقتها ومعاينتها.',
                style: theme.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    final label = last['label'] as Map<String, dynamic>?;
    final look = LabelLook.of(last);
    final message = look == LabelLook.done ? null : (label?['printer_message'] ?? label?['message']);
    return Card(
      key: const Key('station-last'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // a Wrap: on a phone its state goes under its number, never squeezing it
            Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${last['item_code']}',
                  key: const Key('station-last-code'),
                  textDirection: TextDirection.ltr,
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
                ),
                LabelBadge(piece: last, large: true),
              ],
            ),
            Text(_facts(last), style: theme.textTheme.bodyMedium),
            if (message != null) ...[
              const SizedBox(height: 8),
              Text('$message', key: const Key('station-last-message'), style: theme.textTheme.bodyMedium),
            ],
            if (label?['attempt_id'] != null) ...[const SizedBox(height: 8), _steps(context, label!)],
            Row(
              children: [
                if (_canUncode(last))
                  TextButton.icon(
                    key: Key('station-uncode-${last['id']}'),
                    icon: const Icon(Icons.undo),
                    label: const Text('إلغاء ترميزها'),
                    onPressed: () => _uncodePiece(last),
                  ),
                const Spacer(),
                PieceLabelCell(
                  piece: last,
                  busy: _printing.contains(last['id']),
                  actions: _labels,
                  showState: false,
                ),
              ],
            ),
            // its label as it prints, both faces (ADR-097 ط5)
            Center(
              child: PieceLabelPreview(api: _api, pieceId: last['id'] as int),
            ),
          ],
        ),
      ),
    );
  }

  /// Zone 4: a row of the log -- its label's state and its one action at its
  /// side from a tablet up, under its words on a phone; its details on a tap.
  Widget _logRow(BuildContext context, Map<String, dynamic> p) {
    final cell = PieceLabelCell(piece: p, busy: _printing.contains(p['id']), actions: _labels);
    final title = Text('${p['item_code']}', textDirection: TextDirection.ltr, textAlign: TextAlign.right);
    final subtitle = Text('${_facts(p)} · ${_wageWords(p)}');
    // choosing: a tap chooses; a piece that cannot be undone shows no box
    final chosen = _chosen;
    final box = chosen == null
        ? null
        : _canUncode(p)
            ? Checkbox(
                key: Key('station-choose-${p['id']}'),
                value: chosen.contains(p['id']),
                onChanged: (_) => _toggle(p),
              )
            : const SizedBox(width: 48);
    void open() => chosen == null ? _details(p) : _toggle(p);
    if (!AppBreakpoints.isPhone(context)) {
      return ListTile(
        key: Key('station-piece-${p['id']}'),
        dense: true,
        leading: box,
        title: title,
        subtitle: subtitle,
        trailing: cell,
        onTap: open,
      );
    }
    return Column(
      key: Key('station-piece-${p['id']}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(dense: true, leading: box, title: title, subtitle: subtitle, onTap: open),
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 16, end: 16, bottom: 8),
          child: Align(alignment: AlignmentDirectional.centerEnd, child: cell),
        ),
      ],
    );
  }

  /// A piece's details: its facts and its label's -- which print, which
  /// generation, the three steps of its last attempt, and what it said.
  Future<void> _details(Map<String, dynamic> p) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) {
        final theme = Theme.of(sheet);
        final label = p['label'] as Map<String, dynamic>?;
        Widget fact(String name, String value, {bool ltr = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Expanded(child: Text(name, style: theme.textTheme.bodyMedium)),
              Text(
                value,
                textDirection: ltr ? TextDirection.ltr : null,
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
        );
        final message = label?['printer_message'] ?? label?['message'];
        return Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: SingleChildScrollView(
              key: Key('piece-details-${p['id']}'),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('${p['item_code']}', textDirection: TextDirection.ltr, style: theme.textTheme.titleLarge),
                      LabelBadge(piece: p, large: true),
                    ],
                  ),
                  const SizedBox(height: 8),
                  fact('الوزن', '${_g(p['weight'])} جم'),
                  if (p['weight_source'] != null)
                    fact('مصدر الوزن', p['weight_source'] == 'scale' ? 'من الميزان' : 'مكتوب باليد'),
                  if (((p['stones_weight'] as num?) ?? 0) > 0) ...[
                    fact('الفصوص', _stonesWords(p['stones_weight'], p['stones_kind'])),
                    if (p['stones_kind'] == 'priced' && p['standing_weight'] != null)
                      fact('القائم على الميزان', '${_g(p['standing_weight'])} جم'),
                    if (p['stones_kind'] != 'priced' && p['net_weight'] != null)
                      fact('ذهبها وحده', '${_g(p['net_weight'])} جم'),
                  ],
                  if (p['size'] != null) fact('المقاس', '${(p['size'] as Map)['label']}'),
                  if (p['model'] != null) fact('الموديل', '${(p['model'] as Map)['name']}'),
                  fact(
                    'الأجرة',
                    p['wage_known'] == true ? formatAmount((p['wage'] as num).toDouble()) : 'بانتظار الفاتورة',
                  ),
                  const Divider(height: 24),
                  Text('البطاقة', style: theme.textTheme.titleSmall),
                  if (label == null)
                    Text(p['tag'] != null ? 'رقاقة معتمدة قبل سجلّ الطباعة' : 'لم تُطلب لها بطاقة بعد')
                  else ...[
                    fact('الطلب', label['kind'] == 'reprint' ? 'إعادة طباعة' : 'الطباعة الأولى'),
                    if (label['generation'] != null) fact('الجيل', '${label['generation']}', ltr: true),
                    if (label['attempt_id'] != null) ...[const SizedBox(height: 4), _steps(sheet, label)],
                    if (message != null) ...[const SizedBox(height: 8), Text('$message')],
                  ],
                  if (_canEdit(p)) ...[
                    const Divider(height: 24),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton.icon(
                        key: Key('piece-details-edit-${p['id']}'),
                        icon: const Icon(Icons.edit_outlined),
                        label: const Text('تعديل الموديل والمقاس'),
                        onPressed: () {
                          Navigator.of(sheet).pop();
                          _editPiece(p);
                        },
                      ),
                    ),
                  ],
                  if (_canUncode(p)) ...[
                    const Divider(height: 24),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton.icon(
                        key: Key('piece-details-uncode-${p['id']}'),
                        icon: const Icon(Icons.undo),
                        label: const Text('إلغاء ترميز هذه القطعة'),
                        onPressed: () {
                          Navigator.of(sheet).pop();
                          _uncodePiece(p);
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// The station: the line, the work and the piece just registered, the log
  /// -- at a width the eye can follow on a wide screen.
  Widget _station(BuildContext context, Map<String, dynamic> line) {
    final theme = Theme.of(context);
    final rest = (line['rest'] as num? ?? 0).toDouble();
    final work = rest > 0.0005
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _modelSection(context),
              if (_offeredSizes.isNotEmpty) ...[
                Text('المقاس', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in _offeredSizes)
                      ChoiceChip(
                        key: Key('station-size-${s['id']}'),
                        selected: _sizeId == s['id'],
                        label: Text('${s['label']}', textDirection: TextDirection.ltr),
                        onSelected: (on) {
                          setState(() => _sizeId = on ? s['id'] as int : null);
                          _weightFocus.requestFocus();
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (_scale != null)
                ScaleStrip(
                  scale: _scale!,
                  settings: _settings,
                  keyPrefix: 'station',
                  canTake: !_saving,
                  onTake: _scaleField.take,
                  // the weight is the work here: a scale not connected said as a red card (the owner, 16 Dec 2026)
                  prominentOff: true,
                  large: true,
                ),
              if (_scale != null) _autoRow(context),
              // the wage's kind right above the entry its wage field is in
              if (_wageByPiece(line)) _wageKind(),
              _current(context),
              _entry(context, line),
              _weighedLine(context),
            ],
          )
        : const AppEmptyView(title: 'رُمّز السطر كله', icon: Icons.task_alt);
    final wide = AppBreakpoints.of(context) == DeviceClass.wide;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _lineCard(context, line),
            const SizedBox(height: 12),
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: work),
                  const SizedBox(width: 16),
                  Expanded(flex: 2, child: _currentCard(context)),
                ],
              )
            else ...[
              work,
              const SizedBox(height: 16),
              _currentCard(context),
            ],
            const SizedBox(height: 16),
            _logHead(context),
            for (final p in _pieces.reversed) _logRow(context, p),
            if (_more > 0)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const Key('station-older'),
                  onPressed: _loadingOlder ? null : _loadOlder,
                  icon: const Icon(Icons.expand_more),
                  label: Text('عرض الأقدم ($_more)'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A batch of a location's stock to code (R3.5): the location, the category
/// tracked by the piece, what it holds not yet coded (the server's) and the
/// weight to code. No wage: each piece is written its own (ADR-096 §4).
/// Returns the request's body.
class _FromStockDialog extends StatefulWidget {
  const _FromStockDialog({required this.api});
  final ApiService api;

  @override
  State<_FromStockDialog> createState() => _FromStockDialogState();
}

class _FromStockDialogState extends State<_FromStockDialog> {
  List<SafeBoxModel>? _safes;
  List<Category> _categories = const [];
  Object? _error;
  int? _safeId;
  int? _categoryId;
  double? _room;
  double? _unclassified;
  double _categoryNet = 0;
  int? _karat;
  bool _wageFromPool = false;
  String? _problem;

  final _weight = TextEditingController();
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _weight.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final safes = await widget.api.getSafeBoxes(safeType: 'gold', isActive: true);
      final categories = await widget.api.getCategories();
      if (!mounted) return;
      setState(() {
        // an office's deposit is its gold, not ours to code (ADR-052)
        _safes = safes.where((s) => s.id != null && s.stockLocation != null && s.stockLocation != 'deposit').toList();
        _categories = categories
            .whereType<Map<String, dynamic>>()
            .map(Category.fromJson)
            .where((c) => c.id != null && c.isActive && !c.isScrap && c.byThePiece)
            .toList();
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _readRoom() async {
    final safe = _safeId, category = _categoryId;
    setState(() => _room = null);
    if (safe == null || category == null) return;
    try {
      final room = await widget.api.stockCodingRoom(safe, category);
      if (mounted) {
        setState(() {
          _room = (room['room'] as num?)?.toDouble();
          _unclassified = (room['unclassified'] as num?)?.toDouble();
          _categoryNet = (room['category_net'] as num?)?.toDouble() ?? 0;
          _karat = (room['karat'] as num?)?.toInt();
          _wageFromPool = room['wage_from_pool'] == true;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _problem = AppFeedback.messageOf(e));
    }
  }

  /// The weight is optional: empty, the batch is coded piece by piece from the place's unclassified grams
  /// (the owner, 27 Nov 2026); typed, it is declared and bounded by the category's grams, as before.
  void _submit() {
    final typed = _weight.text.trim();
    final weight = readTypedNumber(typed) ?? 0;
    if (_safeId == null || _categoryId == null) {
      setState(() => _problem = 'اختر الموقع والتصنيف');
    } else if (typed.isNotEmpty && weight <= 0) {
      setState(() => _problem = 'وزن الدفعة أكبر من صفر، أو اتركه فارغًا');
    } else {
      Navigator.of(context).pop(<String, dynamic>{
        'safe_box_id': _safeId,
        'category_id': _categoryId,
        if (typed.isNotEmpty) 'weight': weight,
        if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final safes = _safes;
    return AlertDialog(
      title: const Text('ترميز من المخزون الموجود'),
      content: SizedBox(
        width: 420,
        child: _error != null
            ? AppErrorView(title: 'تعذّر تحميل المواقع والتصنيفات', error: _error, onRetry: _load)
            : safes == null
            ? const AppLoadingView()
            : _categories.isEmpty
            ? const AppEmptyView(
                title: 'لا تصنيف يُتتبَّع بالقطعة',
                hint: 'اجعل التصنيف «بالقطعة» من تعديل التصنيف أولًا',
                icon: Icons.category_outlined,
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DropdownButtonFormField<int>(
                      key: const Key('coding-safe'),
                      initialValue: _safeId,
                      decoration: const InputDecoration(labelText: 'الموقع'),
                      items: [for (final s in safes) DropdownMenuItem(value: s.id, child: Text(s.name))],
                      onChanged: (v) {
                        setState(() => _safeId = v);
                        _readRoom();
                      },
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int>(
                      key: const Key('coding-category'),
                      initialValue: _categoryId,
                      decoration: const InputDecoration(labelText: 'التصنيف'),
                      items: [for (final c in _categories) DropdownMenuItem(value: c.id, child: Text(c.name))],
                      onChanged: (v) {
                        setState(() => _categoryId = v);
                        _readRoom();
                      },
                    ),
                    if (_room != null) ...[
                      const SizedBox(height: 8),
                      Text('المتاح للترميز: ${formatGrams(_room!, decimals: 2)} جم', key: const Key('coding-room')),
                    ],
                    if (_unclassified != null) ...[
                      const SizedBox(height: 4),
                      Text('في الموقع عيار ${_karat ?? ''} بلا تصنيف: ${formatGrams(_unclassified!, decimals: 2)} جم',
                          key: const Key('coding-unclassified')),
                    ],
                    if (_categoryNet < -0.0005) ...[
                      const SizedBox(height: 4),
                      Text(
                        'بلا وزن: يُنقل ${formatGrams(-_categoryNet, decimals: 2)} جم من «بلا تصنيف» إلى التصنيف '
                        'عند الفتح — مبيعاته منذ بدء التوزيع',
                        key: const Key('coding-settle'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('coding-weight'),
                      controller: _weight,
                      textDirection: TextDirection.ltr,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'وزن الدفعة (جم) — اختياري',
                        helperText: 'اتركه فارغًا للترميز قطعة قطعة من غير المصنّف',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _wageFromPool
                          ? 'لا أجرة للدفعة: كل قطعة تأخذ متوسط أجور تصنيفها.'
                          : 'لا أجرة للدفعة: تُكتب أجرة كل قطعة عند تسجيلها.',
                      key: const Key('coding-wage-by-piece'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('coding-note'),
                      controller: _note,
                      decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
                    ),
                    if (_problem != null) ...[
                      const SizedBox(height: 8),
                      Text(_problem!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('إلغاء')),
        FilledButton(
          key: const Key('coding-open'),
          onPressed: _categories.isEmpty ? null : _submit,
          child: const Text('فتح الدفعة'),
        ),
      ],
    );
  }
}


/// «أضف موديل»: its name -- the one typed in the search -- and a photo if one is taken; saved, the model
/// popped, the category's own when the name was taken (said so).
class _AddModelDialog extends StatefulWidget {
  const _AddModelDialog({
    required this.api,
    required this.typed,
    required this.pickPhoto,
    this.lineId,
    this.codingId,
  });

  final ApiService api;
  final String typed;
  final PhotoPicker pickPhoto;
  final int? lineId;
  final int? codingId;

  @override
  State<_AddModelDialog> createState() => _AddModelDialogState();
}

class _AddModelDialogState extends State<_AddModelDialog> {
  late final _name = TextEditingController(text: widget.typed);
  ({Uint8List photo, int photoId, int thumbnailId})? _photo;
  bool _sendingPhoto = false;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _choosePhoto() async {
    final sent = await sendModelPhoto(context, widget.api, widget.pickPhoto,
        sending: (on) { if (mounted) setState(() => _sendingPhoto = on); });
    if (sent != null && mounted) setState(() => _photo = sent);
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    setState(() => _saving = true);
    try {
      final body = await widget.api.addStationModel(
        lineId: widget.lineId,
        codingId: widget.codingId,
        name: name,
        photoId: _photo?.photoId,
        thumbnailId: _photo?.thumbnailId,
      );
      if (!mounted) return;
      final model = Map<String, dynamic>.from(body['model'] as Map);
      if (body['added'] == true) {
        AppFeedback.success(context, 'أُضيف الموديل «${model['name']}»');
      } else {
        AppFeedback.success(context, '«${model['name']}» موجود في التصنيف: اخترته');
      }
      Navigator.of(context).pop(model);
    } catch (e) {
      if (mounted) AppFeedback.error(context, e, title: 'لم يُضَف الموديل');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final photo = _photo;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        key: const Key('model-add'),
        title: const Text('موديل جديد'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('model-add-name'),
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'اسم الموديل'),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  if (photo != null)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(photo.photo, width: 56, height: 56, fit: BoxFit.cover),
                    ),
                  if (photo != null) const SizedBox(width: 8),
                  OutlinedButton.icon(
                    key: const Key('model-add-photo'),
                    onPressed: _sendingPhoto || _saving ? null : _choosePhoto,
                    icon: const Icon(Icons.photo_camera_outlined),
                    label: Text(_sendingPhoto ? 'تُرفع الصورة…' : photo == null ? 'صورة (اختيارية)' : 'تغيير الصورة'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text('رمز المورد والأجرة المتوقعة والمقاسات تُكمَل من شاشة الموديلات.',
                  style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('إلغاء')),
          FilledButton(
            key: const Key('model-add-save'),
            onPressed: _saving || _sendingPhoto || _name.text.trim().isEmpty ? null : _save,
            child: const Text('أضف واختره'),
          ),
        ],
      ),
    );
  }
}

/// «إقفال الباقي»'s question: its reason, the dialog's own field -- popped with it, or nothing.
class _CloseRestDialog extends StatefulWidget {
  const _CloseRestDialog({required this.title, required this.body, required this.reason, required this.action});
  final String title;
  final String body;
  final String reason;
  final String action;

  @override
  State<_CloseRestDialog> createState() => _CloseRestDialogState();
}

class _CloseRestDialogState extends State<_CloseRestDialog> {
  late final _reason = TextEditingController(text: widget.reason)..addListener(() => setState(() {}));

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(widget.title),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(widget.body),
            const SizedBox(height: 12),
            TextField(
              key: const Key('station-close-rest-reason'),
              controller: _reason,
              maxLength: 200,
              decoration: const InputDecoration(labelText: 'السبب'),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('رجوع')),
            FilledButton(
              key: const Key('station-close-rest-sure'),
              // no reason, no press: never a dialog that closes and does nothing (FC-4)
              onPressed: _reason.text.trim().isEmpty ? null : () => Navigator.of(context).pop(_reason.text),
              child: Text(widget.action),
            ),
          ],
        ),
      );
}
