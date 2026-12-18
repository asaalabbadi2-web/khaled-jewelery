import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../api_service.dart';
import '../services/reader_broadcast.dart' show ReaderBroadcast, ReaderUse;
import '../theme/app_semantic_colors.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_state_views.dart';
import '../widgets/piece_history_view.dart' show showPieceHistory;
import '../widgets/piece_scan_result.dart';
import '../widgets/scan_piece_tile.dart';
import '../widgets/reader_capture.dart';
import '../widgets/reader_receiver.dart';
import '../widgets/scan_read_button.dart';
import 'safe_transfer_screen.dart';
import '../utils/bidi.dart';
import '../utils/currency_utils.dart' show formatGrams;
import '../utils/display_date.dart';
import '../utils/scan_feedback.dart';

/// «جرد بالمسح» on the handheld reader (ADR-085 ت2 ج1; the owner, 21 Nov 2026).
///
/// A location, its kind, its scope -- a section, a category, or every piece --
/// then the reader passed over every place the pieces are shown, its button
/// held or pressed. What the reader sends ([ReaderCapture]) goes to the server
/// in batches, each once by its key; every verdict and every figure is the
/// server's. A batch the server did not take for a passing reason -- no
/// answer, restarted, failed inside, the session ended -- is kept in this page
/// and sent again under its key (the key makes a second sending harmless), and
/// the screen says where its reads are: in this page alone, not on the reader;
/// only a refusal that would come again drops it. Nothing finishes by itself:
/// «إنهاء الجرد» waits for the server's «complete» -- no new tag in the last
/// presses -- and for every read sent; before it only an early finish with its
/// reason, said so in the scan's log.
///
/// A location holds more than 500 pieces (the owner, 27 Nov 2026): a batch's
/// answer carries every alert and only the reads after the last one this screen
/// holds ([_reads], merged by id); its figures -- found, alerts, other scope --
/// are the server's of every read.
class PieceScanScreen extends StatefulWidget {
  const PieceScanScreen(
      {super.key,
      this.api,
      this.elapsed,
      this.sendEvery = const Duration(milliseconds: 400),
      this.broadcast,
      this.initialLocationId,
      this.initialCategoryId});
  final ApiService? api;

  /// Opened from «متابعة الجرد» (ADR-115 م1ب): its place and its category chosen, the start still the user's.
  final int? initialLocationId;
  final int? initialCategoryId;

  /// The reader app's reader -- the app's own unless given (a test's).
  final ReaderBroadcast? broadcast;

  /// Milliseconds on the reader -- a stopwatch unless given (a test's).
  final int Function()? elapsed;

  /// How often what the reader sent goes to the server.
  final Duration sendEvery;

  /// The most reads a batch carries: the server takes 2000 at most (services/piece_scan.EVENTS_A_BATCH)
  /// and refuses a longer one for good -- what waited while it was out of reach goes in batches of
  /// this many, none refused.
  static const batchMost = 1000;

  @override
  State<PieceScanScreen> createState() => _PieceScanScreenState();
}

class _PieceScanScreenState extends State<PieceScanScreen> {
  late final ApiService _api = widget.api ?? ApiService();
  ReaderBroadcast get _reader => widget.broadcast ?? ReaderBroadcast.instance;

  // ── the start ──
  List<Map<String, dynamic>>? _locations;
  List<Map<String, dynamic>> _sections = const [];
  List<Map<String, dynamic>> _categories = const [];
  List<Map<String, dynamic>> _open = const [];
  Object? _error;
  int? _locationId;
  String _kind = 'check';
  String _scopeKind = 'all';
  int? _sectionId;
  int? _categoryId;
  bool _starting = false;

  // ── the scan ──
  Map<String, dynamic>? _scan;
  ReaderCapture? _capture;
  final _focus = FocusNode();
  final List<Map<String, dynamic>> _waiting = [];
  ({String key, List<Map<String, dynamic>> events})? _sending;
  Timer? _sendTimer;
  /// Why the last batch is waiting to be sent again, or null: [_noServer] or [_sessionEnded].
  String? _unsent;
  bool _finishing = false;

  /// Every read the server has said, by its id -- an answer brings the reads after the last held.
  final Map<int, Map<String, dynamic>> _reads = {};

  /// The list shown under the figures: what is left (first), the alerts, the found.
  String _tab = 'left';
  int get _lastReadId => _reads.keys.fold(0, max);

  /// The scan's expected pieces, as the server said them when it was read whole (opened, read again):
  /// what is left to read is these, the found taken away (the owner, 27 Nov 2026: «ما بقي»).
  List<Map<String, dynamic>> _expected = const [];

  /// The alerts a tone has said, and whether «every piece found» has (the owner, 27 Nov 2026: the
  /// eyes on the vitrine, the reader's own beep off): each once; a found read says nothing.
  final Set<Object?> _heard = {};
  bool _allFoundHeard = false;

  /// «أنهِ الجرد؟» asked once this scan's every piece was read.
  bool _finishOffered = false;
  Timer? _offerTimer;

  Future<void> _offerFinish() async {
    final scan = _scan;
    if (!mounted || scan == null || scan['status'] != 'open' || _finishing) return;
    final finish = await showDialog<bool>(
      context: context,
      builder: (dialog) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('scan-all-found'),
          title: const Text('وُجدت كل القطع'),
          content: Text(isolateLatin('${scan['found'] ?? ''} من ${scan['expected'] ?? ''}: أنهِ الجرد الآن؟')),
          actions: [
            TextButton(
              key: const Key('scan-all-found-later'),
              onPressed: () => Navigator.of(dialog).pop(false),
              child: const Text('تابع المسح'),
            ),
            FilledButton(
              key: const Key('scan-all-found-finish'),
              autofocus: true,
              onPressed: () => Navigator.of(dialog).pop(true),
              child: const Text('أنهِ الجرد'),
            ),
          ],
        ),
      ),
    );
    if (finish == true && mounted) await _finish();
  }

  /// Whether «quiet, pieces still unread» has been said for the quiet now -- said again only after
  /// a new read and another quiet.
  bool _stalledHeard = false;

  static bool _stalledIn(Map<String, dynamic> scan) {
    final c = scan['completeness'] as Map?;
    return c?['complete'] == true && c?['all_found'] != true;
  }

  static bool _isAlert(Map<String, dynamic> r) => r['verdict'] != 'found' && r['verdict'] != 'other_scope';

  /// What the server's answer to a batch says aloud: a tone for a read to look at not heard before,
  /// the completion's own when every piece expected is found -- the system's own word ([ScanFeedback]).
  /// Both in one answer -- every piece and an alert read in one press (the owner's trial, 27 Nov
  /// 2026): the completion after the alert's tone, not under it.
  void _sayAloud(Map<String, dynamic> scan) {
    final alerts = (scan['reads'] as List? ?? const []).whereType<Map<String, dynamic>>().where(_isAlert);
    final alerted = alerts.map((r) => r['id']).where(_heard.add).toList().isNotEmpty;
    if (alerted) ScanFeedback.refused();
    final allFound = (scan['completeness'] as Map?)?['all_found'] == true;
    void after(void Function() say) => alerted ? Timer(_afterAlert, say) : say();
    if (allFound && !_allFoundHeard) {
      after(ScanFeedback.complete);
      // every piece read: asked to finish, once (the owner, 13 Dec 2026: scans left open, every piece read)
      if (!_finishOffered) {
        _finishOffered = true;
        _offerTimer?.cancel();
        _offerTimer = Timer(_afterAlert, _offerFinish);
      }
    }
    _allFoundHeard = allFound;
    // every piece found: a reading the screen started has nothing left to find (ب5)
    if (allFound) unawaited(_reader.stopReading());
    // quiet with pieces still unread: once as it becomes so
    final stalled = _stalledIn(scan);
    if (stalled && !_stalledHeard) after(ScanFeedback.stalled);
    _stalledHeard = stalled;
  }

  /// The alert's tone is over by then: two notes and a buzz in under half a second.
  static const _afterAlert = Duration(milliseconds: 600);

  /// The scan as the server said it: its reads merged into [_reads] -- replaced when it said them all.
  void _hold(Map<String, dynamic> scan) {
    if (scan['status'] != 'open') unawaited(_reader.stopReading()); // finished or left: no reading for it
    final expected = scan['expected_pieces'];
    if (scan['status'] == 'open' && expected is List) _expected = expected.cast<Map<String, dynamic>>();
    final said = (scan['reads'] as List? ?? const []).whereType<Map<String, dynamic>>();
    if (scan['reads_since'] == null) _reads.clear();
    for (final r in said) {
      if (r['id'] is int) _reads[r['id'] as int] = r;
    }
    _scan = scan;
  }

  static const _noServer =
      'لا يصل الخادم: قراءات لم تُرسل بعد، وهي في هذه الصفحة وحدها — لا تغلقها ولا تُعِد تحميلها حتى تُرسل';
  static const _sessionEnded =
      'انتهت الجلسة: سجّل الدخول من جديد في نافذة أخرى — القراءات في هذه الصفحة تُرسل بعده، فلا تغلقها';

  /// A batch not taken for a passing reason, sent again under its key: no answer (not an
  /// [ApiException]), the server restarted or failed inside (5xx), the session ended (401), too
  /// many or too slow (429, 408). Any other refusal would come again: the batch is dropped, said.
  static bool _passing(ApiException e) =>
      e.statusCode >= 500 || const {401, 408, 429}.contains(e.statusCode);

  static const kinds = {'opening': 'جرد فتح', 'closing': 'جرد إغلاق', 'check': 'تحقّق'};

  @override
  void initState() {
    super.initState();
    _locationId = widget.initialLocationId;
    if (widget.initialCategoryId != null) {
      _scopeKind = 'category';
      _categoryId = widget.initialCategoryId;
    }
    _loadStart();
  }

  @override
  void dispose() {
    _sendTimer?.cancel();
    unawaited(_reader.stopReading());
    _capture?.dispose();
    _offerTimer?.cancel();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _loadStart() async {
    setState(() => _error = null);
    try {
      final results = await Future.wait([
        _api.pieceScanLocations(),
        _api.itemSections(),
        _api.getCategories(),
        _api.openPieceScans(),
      ]);
      if (!mounted) return;
      setState(() {
        _locations = ((results[0] as Map)['locations'] as List? ?? []).cast<Map<String, dynamic>>();
        _sections = ((results[1] as Map)['sections'] as List? ?? [])
            .cast<Map<String, dynamic>>()
            .where((s) => s['is_active'] != false)
            .toList();
        _categories = (results[2] as List)
            .cast<Map<String, dynamic>>()
            .where((c) => c['is_scrap'] != true)
            .toList();
        _open = ((results[3] as Map)['scans'] as List? ?? []).cast<Map<String, dynamic>>();
        // a place or category chosen before (from «متابعة الجرد») kept only if it can be counted here
        if (_locationId != null && !_locations!.any((l) => l['id'] == _locationId)) _locationId = null;
        _locationId ??= _locations!.isEmpty ? null : _locations!.first['id'] as int;
        if (_scopeKind == 'category' && !_categories.any((c) => c['id'] == _categoryId)) {
          _scopeKind = 'all';
          _categoryId = null;
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _start() async {
    if (_locationId == null) return;
    if (_scopeKind == 'section' && _sectionId == null || _scopeKind == 'category' && _categoryId == null) {
      AppFeedback.warning(context, _scopeKind == 'section' ? 'اختر القسم' : 'اختر التصنيف');
      return;
    }
    setState(() => _starting = true);
    try {
      final body = await _api.startPieceScan({
        'safe_box_id': _locationId,
        'kind': _kind,
        if (_scopeKind == 'section') 'section_id': _sectionId,
        if (_scopeKind == 'category') 'category_id': _categoryId,
      });
      if (!mounted) return;
      // the same place, kind and scope had one open: the server goes on with it (13 Dec 2026)
      if (body['resumed'] == true) AppFeedback.info(context, 'جرد مفتوح على النطاق نفسه: تتابعه بدل جرد جديد');
      _enter(body['scan'] as Map<String, dynamic>);
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  /// An open scan left from the list -- as «ترك الجرد» inside it: nothing judged, its reads kept.
  Future<void> _leaveOpen(Map<String, dynamic> o) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialog) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text('ترك جرد ${o['scope_words'] ?? ''}؟'),
          content: const Text('لا يُحكم على شيء، ويبقى في السجلّ «متروكًا».'),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: const Text('رجوع')),
            FilledButton(
              key: const Key('scan-open-leave-sure'),
              onPressed: () => Navigator.of(dialog).pop(true),
              child: const Text('اترك الجرد'),
            ),
          ],
        ),
      ),
    );
    if (sure != true || !mounted) return;
    try {
      await _api.abandonPieceScan(o['id'] as int);
      if (mounted) await _loadStart();
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    }
  }

  Future<void> _resume(int scanId) async {
    try {
      final body = await _api.pieceScan(scanId);
      if (mounted) _enter(body['scan'] as Map<String, dynamic>);
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    }
  }

  /// The scan opened: the reader's presses go on from the server's count.
  void _enter(Map<String, dynamic> scan) {
    _capture?.dispose();
    final capture = ReaderCapture(
      onEvents: _took,
      elapsed: widget.elapsed,
      pressesBefore: (scan['presses'] as num?)?.toInt() ?? 0,
      clearAfterRead: true,
    )
      ..start()
      ..hearBroadcast(context, broadcast: widget.broadcast, use: ReaderUse.count); // the reader app, this screen shown
    _finishOffered = false;
    _heard
      ..clear()
      ..addAll([for (final r in (scan['reads'] as List? ?? const []).whereType<Map<String, dynamic>>()) if (_isAlert(r)) r['id']]);
    _allFoundHeard = (scan['completeness'] as Map?)?['all_found'] == true;
    _stalledHeard = _stalledIn(scan);
    setState(() {
      _hold(scan);
      _capture = capture;
      _waiting.clear();
      _sending = null;
    });
    _sendTimer?.cancel();
    _sendTimer = Timer.periodic(widget.sendEvery, (_) => _send());
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  void _took(List<ReaderEvent> events) {
    if (_scan?['status'] != 'open') return;
    _waiting.addAll([
      for (final e in events) {'kind': e.kind, if (e.value != null) 'value': e.value, 'press': e.press, 'ms': e.ms},
    ]);
  }

  static String _newKey() => '${Random.secure().nextInt(0x7fffffff)}-${Random.secure().nextInt(0x7fffffff)}';

  /// One batch at a time, each once by its key: a batch that met no answer is
  /// sent again under the same key, so the server keeps it once.
  Future<void> _send() async {
    final scan = _scan;
    if (scan == null || scan['status'] != 'open') return;
    if (_sending == null) {
      if (_waiting.isEmpty) return;
      final take = min(_waiting.length, PieceScanScreen.batchMost);
      _sending = (key: _newKey(), events: List.of(_waiting.take(take)));
      _waiting.removeRange(0, take);
    }
    final batch = _sending!;
    try {
      final body = await _api.pieceScanReads(scan['id'] as int, batch.key, batch.events, since: _lastReadId);
      if (!mounted) return;
      // the panel says each value as the server judged it, not the tag's raw value
      for (final r in ((body['scan'] as Map?)?['reads'] as List? ?? const []).whereType<Map>()) {
        final words = r['words'] ?? r['verdict_words'];
        if (r['value'] != null && words != null) _capture?.describe('${r['value']}', '$words');
      }
      _sayAloud(body['scan'] as Map<String, dynamic>);
      setState(() {
        _hold(body['scan'] as Map<String, dynamic>);
        _sending = null;
        _unsent = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (_passing(e)) {
        final why = e.statusCode == 401 ? _sessionEnded : _noServer;
        if (_unsent != why) setState(() => _unsent = why);
        return;
      }
      // refused for good (the scan closed elsewhere, a batch not understood): said, not sent again
      setState(() {
        _sending = null;
        _unsent = null;
      });
      AppFeedback.error(context, e);
    } catch (_) {
      if (mounted && _unsent != _noServer) setState(() => _unsent = _noServer);
    }
  }

  /// Reads the reader sent that the server has not taken yet.
  bool get _readsUnsent => _sending != null || _waiting.isNotEmpty;

  Future<void> _finish({bool early = false}) async {
    final scan = _scan;
    if (scan == null) return;
    String? reason;
    if (early) {
      reason = await _askReason();
      if (reason == null || reason.trim().isEmpty || !mounted) return;
    }
    setState(() => _finishing = true);
    await _send();
    if (!mounted) return;
    if (_readsUnsent) {
      // judged without them, a piece read only in them would be said missing
      setState(() => _finishing = false);
      AppFeedback.warning(context, 'قراءات لم تصل الخادم بعد: لا يُنهى الجرد حتى تُرسل');
      return;
    }
    try {
      final body = await _api.finishPieceScan(scan['id'] as int, early: early, reason: reason);
      if (!mounted) return;
      _sendTimer?.cancel();
      setState(() => _hold(body['scan'] as Map<String, dynamic>));
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    } finally {
      if (mounted) setState(() => _finishing = false);
    }
  }

  Future<String?> _askReason() =>
      showDialog<String>(context: context, builder: (_) => const _EarlyReasonDialog());

  Future<void> _abandon() async {
    final scan = _scan;
    if (scan == null) return;
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialog) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('ترك الجرد؟'),
          content: const Text('لا يُحكم على شيء، ويبقى في السجلّ «متروكًا».'),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: const Text('رجوع')),
            FilledButton(
              key: const Key('scan-abandon-sure'),
              onPressed: () => Navigator.of(dialog).pop(true),
              child: const Text('اترك الجرد'),
            ),
          ],
        ),
      ),
    );
    if (sure != true || !mounted) return;
    try {
      final body = await _api.abandonPieceScan(scan['id'] as int);
      if (!mounted) return;
      _sendTimer?.cancel();
      setState(() => _hold(body['scan'] as Map<String, dynamic>));
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    }
  }

  void _again() {
    _sendTimer?.cancel();
    _capture?.dispose();
    setState(() {
      _scan = null;
      _capture = null;
      _reads.clear();
      _expected = const [];
      _tab = 'left';
    });
    _loadStart();
  }

  bool get _openNow => _scan != null && _scan!['status'] == 'open';

  /// Leaving an open scan: finished, kept open to come back to, or left -- asked, not left open unsaid
  /// (the owner, 13 Dec 2026: twenty open).
  Future<void> _leaveAsked() async {
    final scan = _scan;
    if (scan == null) return;
    final complete = (scan['completeness'] as Map?)?['complete'] == true;
    final choice = await showDialog<String>(
      context: context,
      builder: (dialog) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('scan-leave'),
          title: const Text('الجرد ما زال مفتوحًا'),
          content: Text(isolateLatin('موجودة ${scan['found'] ?? ''} من ${scan['expected'] ?? ''}. ماذا تفعل به؟')),
          actions: [
            TextButton(
              key: const Key('scan-leave-abandon'),
              onPressed: () => Navigator.of(dialog).pop('abandon'),
              child: const Text('ترك الجرد'),
            ),
            TextButton(
              key: const Key('scan-leave-keep'),
              onPressed: () => Navigator.of(dialog).pop('keep'),
              child: const Text('اتركه مفتوحًا'),
            ),
            FilledButton(
              key: const Key('scan-leave-finish'),
              autofocus: true,
              onPressed: () => Navigator.of(dialog).pop('finish'),
              child: Text(complete ? 'أنهِ الجرد' : 'أنهِه قبل اكتماله'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'finish':
        await _finish(early: !complete);
      case 'abandon':
        await _abandon();
      case 'keep':
        _sendTimer?.cancel();
        setState(() => _leaving = true);
        Navigator.of(context).pop();
    }
  }

  bool _leaving = false;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_openNow || _leaving,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _leaveAsked();
        },
        child: _buildScreen(context),
      );

  Widget _buildScreen(BuildContext context) {
    final scan = _scan;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('جرد بالمسح'),
          actions: [
            if (scan != null && scan['status'] == 'open')
              PopupMenuButton<String>(
                key: const Key('scan-menu'),
                onSelected: (what) => what == 'early' ? _finish(early: true) : _abandon(),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'early', key: Key('scan-early'), child: Text('إنهاء قبل اكتمال المسح')),
                  PopupMenuItem(value: 'abandon', key: Key('scan-abandon'), child: Text('ترك الجرد')),
                ],
              ),
          ],
        ),
        body: scan == null
            ? _startView(context)
            : scan['status'] == 'open'
                ? _scanView(context, scan)
                : _resultView(context, scan),
      ),
    );
  }

  // ── the start ──

  Widget _startView(BuildContext context) {
    final theme = Theme.of(context);
    final locations = _locations;
    if (_error != null && locations == null) {
      return AppErrorView(title: 'تعذّر تحميل الجرد', error: _error!, onRetry: _loadStart);
    }
    if (locations == null) return const AppLoadingView();
    if (locations.isEmpty) {
      return const AppEmptyView(title: 'لا موقع مخزون يُجرد', icon: Icons.inventory_2_outlined);
    }
    return ListView(padding: const EdgeInsets.all(16), children: [
      for (final o in _open)
        Card(
          key: Key('scan-open-${o['id']}'),
          child: ListTile(
            leading: const Icon(Icons.play_circle_outline),
            title: Text('جلسة مفتوحة: ${o['safe_name']} — ${o['kind_words']} — ${o['scope_words']}'),
            subtitle: Text(isolateLatin(
                'بدأها ${o['started_by_name'] ?? o['started_by'] ?? ''} · موجودة ${o['found']} من ${o['expected']}')),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  key: Key('scan-open-leave-${o['id']}'),
                  onPressed: () => _leaveOpen(o),
                  child: const Text('ترك'),
                ),
                TextButton(onPressed: () => _resume(o['id'] as int), child: const Text('متابعة')),
              ],
            ),
          ),
        ),
      Text('الموقع', style: theme.textTheme.titleSmall),
      DropdownButtonFormField<int>(
        key: const Key('scan-location'),
        initialValue: _locationId,
        items: [for (final l in locations) DropdownMenuItem(value: l['id'] as int, child: Text('${l['name']}'))],
        onChanged: (v) => setState(() => _locationId = v),
      ),
      const SizedBox(height: 6),
      _lastScan(context, locations),
      const SizedBox(height: 16),
      Text('النوع', style: theme.textTheme.titleSmall),
      const SizedBox(height: 8),
      SegmentedButton<String>(
        key: const Key('scan-kind'),
        showSelectedIcon: false,
        segments: [for (final k in kinds.entries) ButtonSegment(value: k.key, label: Text(k.value))],
        selected: {_kind},
        onSelectionChanged: (v) => setState(() => _kind = v.first),
      ),
      const SizedBox(height: 16),
      Text('النطاق', style: theme.textTheme.titleSmall),
      const SizedBox(height: 8),
      SegmentedButton<String>(
        key: const Key('scan-scope'),
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 'all', label: Text('كل القطع')),
          ButtonSegment(value: 'section', label: Text('قسم')),
          ButtonSegment(value: 'category', label: Text('تصنيف')),
        ],
        selected: {_scopeKind},
        onSelectionChanged: (v) => setState(() => _scopeKind = v.first),
      ),
      if (_scopeKind == 'section')
        DropdownButtonFormField<int>(
          key: const Key('scan-section'),
          initialValue: _sectionId,
          hint: Text(_sections.isEmpty ? 'لا أقسام بعد: تُضبط من «إدارة التصنيفات»' : 'اختر القسم'),
          items: [for (final s in _sections) DropdownMenuItem(value: s['id'] as int, child: Text('${s['name']}'))],
          onChanged: (v) => setState(() => _sectionId = v),
        ),
      if (_scopeKind == 'category')
        DropdownButtonFormField<int>(
          key: const Key('scan-category'),
          initialValue: _categoryId,
          hint: const Text('اختر التصنيف'),
          items: [for (final c in _categories) DropdownMenuItem(value: c['id'] as int, child: Text('${c['name']}'))],
          onChanged: (v) => setState(() => _categoryId = v),
        ),
      const SizedBox(height: 24),
      FilledButton.icon(
        key: const Key('scan-start'),
        onPressed: _starting ? null : _start,
        icon: const Icon(Icons.sensors),
        label: const Text('ابدأ الجرد'),
      ),
    ]);
  }

  /// The chosen place's last finished count, as the server says it with the places.
  Widget _lastScan(BuildContext context, List<Map<String, dynamic>> locations) {
    final theme = Theme.of(context);
    final place = locations.where((l) => l['id'] == _locationId).firstOrNull;
    final last = place?['last_scan'] as Map?;
    final missing = (last?['missing'] as num? ?? 0).toInt();
    return Text(
      last == null
          ? 'لم يُجرد هذا الموقع بالمسح بعد'
          : isolateLatin('آخر جرد: ${last['kind_words']} · ${displayDateTime(last['finished_at'])} · '
              '${last['finished_by_name'] ?? ''} — موجودة ${last['found']} من ${last['expected']}'
              '${missing > 0 ? ' · ناقصة $missing' : ''}'
              '${last['complete'] == false ? ' · أُنهي قبل اكتمال المسح' : ''}'),
      key: const Key('scan-last'),
      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
  }

  // ── the scan ──

  /// «ضغطة واحدة», «ضغطتان», «3 ضغطات», «11 ضغطة».
  static String _presses(int n) => switch (n) {
        <= 1 => 'ضغطة واحدة',
        2 => 'ضغطتان',
        >= 3 && <= 10 => '$n ضغطات',
        _ => '$n ضغطة',
      };

  Widget _scanView(BuildContext context, Map<String, dynamic> scan) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final complete = (scan['completeness'] as Map?)?['complete'] == true;
    // every piece expected found: none left to wait for (the owner's rehearsal, 23 Nov 2026)
    final allFound = (scan['completeness'] as Map?)?['all_found'] == true;
    final needs = (scan['completeness'] as Map?)?['needs_presses'] ?? 3;
    final quiet = ((scan['completeness'] as Map?)?['quiet_presses'] as num? ?? 0).toInt();
    final expected = (scan['expected'] as num? ?? 0).toInt();
    final foundCount = (scan['found'] as num? ?? 0).toInt();
    // every alert in each answer; the found as merged from the answers; the counts the server's
    final alerts = (scan['reads'] as List? ?? [])
        .cast<Map<String, dynamic>>()
        .where((r) => r['verdict'] != 'found' && r['verdict'] != 'other_scope')
        .toList();
    final alertIds = {for (final r in alerts) r['id']};
    final found = _reads.values.where((r) => r['verdict'] == 'found' && !alertIds.contains(r['id'])).toList();
    final counts = (scan['counts'] as Map?) ?? const {};
    final others = (counts['other_scope'] as num? ?? 0).toInt();
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('${scan['safe_name']} — ${scan['kind_words']} — ${scan['scope_words']}',
          key: const Key('scan-title'), style: theme.textTheme.titleSmall),
      const SizedBox(height: 12),
      // two tiles on a reader -- the count large, its total small under it; the alerts (the shots of
      // 27 Nov 2026: three tiles broke «95 من 122» on two lines and the grams on three)
      Row(children: [
        Expanded(child: ScanFigure(figureKey: 'scan-found', name: 'موجودة', value: '${scan['found']}',
            of: 'من ${scan['expected']}', tone: tones.ready)),
        const SizedBox(width: 12),
        Expanded(child: ScanFigure(figureKey: 'scan-alerts', name: 'تنبيهات', value: '${scan['alerts']}',
            tone: (scan['alerts'] as num? ?? 0) > 0 ? tones.warning : null)),
      ]),
      // the grams found against the grams expected, a line (the owner's rehearsal, 23 Nov 2026: «عرض
      // لبيانات مثل الوزن الممسوح»), and each karat's under it when there is more than one
      if (scan['expected_grams'] != null) ...[
        const SizedBox(height: 8),
        Text(
          isolateLatin('الوزن الموجود: ${formatGrams(scan['found_grams'] as num? ?? 0, decimals: 2)} من '
              '${formatGrams(scan['expected_grams'] as num, decimals: 2)} جم'),
          key: const Key('scan-grams'),
          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
      ],
      if (((scan['by_karat'] as List?)?.length ?? 0) > 1) ...[
        const SizedBox(height: 8),
        ScanKaratGrams(scan: scan),
      ],
      if (expected > 0) ...[
        const SizedBox(height: 8),
        Semantics(
          label: 'موجودة $foundCount من $expected',
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              key: const Key('scan-progress'),
              value: foundCount / expected,
              minHeight: 8,
              color: tones.ready.fg,
              backgroundColor: tones.ready.container,
            ),
          ),
        ),
      ],
      const SizedBox(height: 12),
      Row(children: [
        Icon(complete ? Icons.check_circle_outline : Icons.sensors, color: complete ? tones.ready.fg : theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            allFound
                ? 'وُجدت كل القطع المتوقعة — يمكنك إنهاء الجرد'
                : complete
                ? 'لا جديد في آخر $needs ضغطات — أنهِ إن مررت على كل أماكن العرض، أو تابع المسح'
                : 'جارٍ المسح… مرّ بالقارئ على كل أماكن العرض',
            key: const Key('scan-state'),
            style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
      ]),
      if (_unsent != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_unsent!, key: const Key('scan-offline'), style: TextStyle(color: tones.blocked.fg)),
        ),
      const SizedBox(height: 8),
      ReaderReceiver(
          capture: _capture!, focusNode: _focus, fieldKey: const Key('scan-field'), broadcast: widget.broadcast),
      ScanReadButton(reader: _reader),
      const SizedBox(height: 12),
      FilledButton.icon(
        key: const Key('scan-finish'),
        onPressed: complete && !_finishing ? () => _finish() : null,
        icon: const Icon(Icons.flag_outlined),
        label: const Text('إنهاء الجرد'),
      ),
      if (!complete)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'يُتاح الإنهاء بعد ${_presses(needs as int)} بلا قراءة جديدة — بقي ${_presses(needs - quiet)}',
            key: const Key('scan-finish-hint'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      const SizedBox(height: 16),
      // what a count is for first: what is left, its alerts and the found a tap away -- no list hiding
      // another (the owner, 18 Dec 2026: «يصعب الوصول الى القطع الناقصه وهي الاهم»)
      _lists(context, alerts: alerts, found: found, others: others, foundCount: (counts['found'] as num?)?.toInt()),
    ]);
  }

  Widget _lists(BuildContext context,
      {required List<Map<String, dynamic>> alerts,
      required List<Map<String, dynamic>> found,
      required int others,
      int? foundCount}) {
    final foundIds = {for (final r in found) r['item_id']};
    final notRead = _expected.where((p) => !foundIds.contains(p['item_id'])).toList();
    // a piece with no tag of ours cannot be read: never «left» to wait for, said apart with its label
    final left = notRead.where((p) => p['tagged'] != false).toList()
      ..sort((a, b) => ((b['weight'] as num?) ?? 0).compareTo((a['weight'] as num?) ?? 0));
    final untagged = notRead.where((p) => p['tagged'] == false).toList();
    final tab = _tab;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SegmentedButton<String>(
          key: const Key('scan-tabs'),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: 'left', label: Text('ما بقي (${left.length})', key: const Key('scan-tab-left'))),
            ButtonSegment(value: 'alerts', label: Text('التنبيهات (${alerts.length})', key: const Key('scan-tab-alerts'))),
            ButtonSegment(
                value: 'found', label: Text('الموجودة (${foundCount ?? found.length})', key: const Key('scan-tab-found'))),
          ],
          selected: {tab},
          onSelectionChanged: (s) => setState(() => _tab = s.first),
        ),
      ),
      const SizedBox(height: 8),
      if (tab == 'left') ...[
        if (untagged.isNotEmpty)
          ExpansionTile(
            key: const Key('scan-untagged'),
            tilePadding: EdgeInsets.zero,
            title: Text('لا تُقرأ: بلا رقاقة (${untagged.length})'),
            subtitle: const Text('لا يقرؤها القارئ، ولا تُعدّ ناقصة'),
            children: [for (final p in untagged) _pieceTile(p)],
          ),
        if (_expected.isNotEmpty) ..._leftList(context, left),
      ],
      if (tab == 'alerts') ...[
        if (alerts.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('لا تنبيهات')),
        ScanAlertGroups(alerts: alerts, tile: (r) => _readTile(context, r)),
        if (others > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('من نطاق آخر: $others — خارج حساب هذا الجرد', key: const Key('scan-other-scope'),
                style: Theme.of(context).textTheme.bodySmall),
          ),
      ],
      if (tab == 'found')
        Column(key: const Key('scan-found-list'), children: [for (final r in found) _readTile(context, r)]),
    ]);
  }

  Widget _pieceTile(Map<String, dynamic> p) => ScanPieceTile(
        key: Key('scan-left-${p['item_id']}'),
        piece: p,
        onTap: p['item_id'] == null
            ? null
            : () => showPieceHistory(context,
                api: _api, pieceId: p['item_id'] as int, code: '${p['item_code']}', wide: false),
      );

  /// What is left to read: the expected pieces with a tag not found yet, the heaviest first -- each one
  /// while they are few, by what they are when many (how many, their grams, the most first), each kind
  /// opened to its pieces: a vitrine of thousands is read by its kinds, not a list of numbers.
  List<Widget> _leftList(BuildContext context, List<Map<String, dynamic>> left) {
    if (left.isEmpty) return const [Padding(padding: EdgeInsets.all(8), child: Text('لم يبقَ شيء'))];
    if (left.length <= 30) {
      return [Column(key: const Key('scan-remaining'), children: [for (final p in left) _pieceTile(p)])];
    }
    final kinds = <String, List<Map<String, dynamic>>>{};
    for (final p in left) {
      kinds.putIfAbsent('${p['model'] ?? p['piece_name'] ?? 'بلا اسم'}', () => []).add(p);
    }
    final order = kinds.entries.toList()..sort((a, b) => b.value.length.compareTo(a.value.length));
    return [
      Column(key: const Key('scan-remaining'), children: [
        for (final k in order)
          ExpansionTile(
            key: Key('scan-left-kind-${k.key}'),
            tilePadding: EdgeInsets.zero,
            title: Text(isolateLatin('${k.key}: ${piecesWord(k.value.length)} · '
                '${formatGrams(k.value.fold<double>(0, (g, p) => g + ((p['weight'] as num?) ?? 0).toDouble()), decimals: 2)} جم')),
            children: [for (final p in k.value) _pieceTile(p)],
          ),
      ]),
    ];
  }

  Widget _readTile(BuildContext context, Map<String, dynamic> r) {
    final theme = Theme.of(context);
    // a print attempt whose end is not known, its tag read here: settled by
    // this very reading (ADR-085 ت2 §3) -- while the scan is open
    final settle = _scan?['status'] == 'open' && r['verdict'] == 'unconfirmed' && r['unsettled'] == true;
    return ListTile(
      key: Key('scan-read-${r['value']}'),
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('${r['verdict_words'] ?? r['verdict']}', style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
      subtitle: Text(isolateLatin([
        '${r['words'] ?? r['value']}',
        // what it is and its weight, at a glance
        if (r['weight'] != null)
          '${r['piece_name'] ?? ''} ${formatGrams(r['weight'] as num, decimals: 2)} جم'.trim(),
        if (r['moved'] != null) '${r['moved']}',
      ].join(' — '))),
      trailing: settle
          ? TextButton(
              key: Key('scan-settle-${r['value']}'),
              onPressed: () => _settle(r),
              child: const Text('اعتمد هذه البطاقة'),
            )
          : null,
    );
  }

  Future<void> _settle(Map<String, dynamic> read) async {
    final scan = _scan;
    if (scan == null) return;
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialog) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('اعتماد هذه البطاقة؟'),
          content: Text(isolateLatin('قرأ القارئ رقاقتها الآن: تُعتمد محاولتها بجيلها، ويُكتب ذلك باسمك.\n${read['words'] ?? ''}')),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: const Text('رجوع')),
            FilledButton(
              key: const Key('scan-settle-sure'),
              onPressed: () => Navigator.of(dialog).pop(true),
              child: const Text('اعتمدها'),
            ),
          ],
        ),
      ),
    );
    if (sure != true || !mounted) return;
    try {
      final body = await _api.settlePieceScanRead(scan['id'] as int, read['id'] as int);
      if (mounted) setState(() => _hold(body['scan'] as Map<String, dynamic>));
    } catch (e) {
      if (mounted) AppFeedback.error(context, e);
    }
  }

  // ── the result: one view with the computer's log ──

  /// The voucher that corrects pieces read here that the books hold elsewhere: from there to here, its
  /// pieces named -- looked at and sent by the employee, as any voucher (the owner, 27 Nov 2026).
  void _transfer(Map<String, dynamic> scan, int fromId, List<String> pieces) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => SafeTransferScreen(
        api: _api,
        initialMode: 'gold',
        initialFromSafeId: fromId,
        initialToSafeId: scan['safe_box_id'] as int?,
        initialPieces: pieces,
        initialNotes: 'تصحيح موقع بعد جرد بالمسح رقم ${scan['id']}',
        popOnSuccess: true,
      ),
    ));
  }

  /// Another check of the same place and scope: the missing are in «ما بقي» as the reader goes.
  void _checkAgain(Map<String, dynamic> scan) {
    setState(() {
      _locationId = scan['safe_box_id'] as int?;
      _kind = 'check';
      _sectionId = scan['section_id'] as int?;
      _categoryId = scan['category_id'] as int?;
      _scopeKind = _sectionId != null ? 'section' : (_categoryId != null ? 'category' : 'all');
    });
    _start();
  }

  Widget _resultView(BuildContext context, Map<String, dynamic> scan) => PieceScanResult(
        scan: scan,
        onPiece: (p) => showPieceHistory(context,
            api: _api, pieceId: p['item_id'] as int, code: '${p['item_code']}', wide: false),
        onTransfer: (fromId, pieces) => _transfer(scan, fromId, pieces),
        onCheckAgain: () => _checkAgain(scan),
        trailing: OutlinedButton.icon(
          key: const Key('scan-again'),
          onPressed: _again,
          icon: const Icon(Icons.restart_alt),
          label: const Text('جرد جديد'),
        ),
      );
}

/// «إنهاء قبل اكتمال المسح»: its reason asked, its field its own -- disposed
/// once the dialog is gone, not while it closes.
class _EarlyReasonDialog extends StatefulWidget {
  const _EarlyReasonDialog();

  @override
  State<_EarlyReasonDialog> createState() => _EarlyReasonDialogState();
}

class _EarlyReasonDialogState extends State<_EarlyReasonDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('scan-early-dialog'),
          scrollable: true,
          title: const Text('إنهاء قبل اكتمال المسح'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('القطع التي لم تُقرأ تُقال «لم تُقرأ (مسح غير مكتمل)» لا «ناقصة»، ويقول السجلّ إن الجرد أُنهي مبكرًا.'),
            TextField(
              key: const Key('scan-early-reason'),
              controller: _reason,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'السبب'),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('رجوع')),
            FilledButton(
              key: const Key('scan-early-sure'),
              onPressed: () => Navigator.of(context).pop(_reason.text),
              child: const Text('إنهاء'),
            ),
          ],
        ),
      );
}
