/// One scale for the whole app (ADR-106): the coding station and a scrap
/// purchase's line read the same connection, each taking its own pieces
/// (ScaleCapture). It reads; it writes nothing to the books.
library;

import 'dart:async';

import 'package:clock/clock.dart';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../src/scale_link_platform.dart';
import 'mt_sics.dart';
import 'scale_link.dart';

enum ScaleState { unsupported, idle, connecting, connected, silent, failed }

class ScaleService extends ChangeNotifier {
  ScaleService({ScaleLink? link, this.silence = const Duration(seconds: 3)}) : _link = link ?? createScaleLink() {
    if (!_link.supported) {
      _state = ScaleState.unsupported;
      _words = unsupportedWords;
    }
    ready = _readKnown();
    _pluggedSub = _link.plugged.listen((_) => _pluggedIn());
  }

  StreamSubscription<void>? _pluggedSub;

  /// A port picked before plugged in again: connected by itself, with the settings it had (the owner, 16 Dec
  /// 2026) -- unless a scale is connected, or connecting, already.
  void _pluggedIn() {
    if (_disposed || connected || _state == ScaleState.connecting) return;
    unawaited(connect(_settings, choose: false));
  }

  /// Whether a scale was ever connected on this device -- kept on it (the owner, 14 Dec 2026: «تختفي بطاقته
  /// وتظهر باتصاله»): the strips show a scale's device only. Read at start ([ready]); set at a connection.
  static const knownKey = 'scale_known_here';
  bool _knownHere = false;
  bool get knownHere => _knownHere || connected;

  /// The device's word read: whether it is the scale's.
  late final Future<void> ready;

  Future<void> _readKnown() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // only ever up: a connection before this read is not undone by it
      if ((prefs.getBool(knownKey) ?? false) && !_knownHere) {
        _knownHere = true;
        if (!_disposed) notifyListeners();
      }
    } catch (_) {
      // no store (a test without one): the device is the scale's once it connects
    }
  }

  /// The device is the scale's from now: said at once, kept on the device behind -- never waited for (a
  /// store slow or absent held the connection at «يتصل…»).
  void _keepKnown() {
    if (_knownHere) return;
    _knownHere = true;
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(knownKey, true);
      } catch (_) {}
    }());
  }

  final ScaleLink _link;

  /// No line for this long while connected: the scale is said to send nothing.
  final Duration silence;

  static const unsupportedWords =
      'المتصفح لا يصل إلى الميزان هنا: افتح النظام في Chrome على حاسب الميزان بعنوان localhost';
  static const idleWords = 'الميزان غير متصل';

  ScaleState _state = ScaleState.idle;
  String? _words = idleWords;
  String? _model;
  ScaleWeight? _weight;
  ScaleRefusal? _refusal;
  ScalePortSettings _settings = const ScalePortSettings();

  ScaleState get state => _state;
  String? get words => _words;
  String? get model => _model;

  /// The latest weight the scale said, stable or moving.
  ScaleWeight? get weight => _weight;

  /// The latest refusal, until a weight comes again.
  ScaleRefusal? get refusal => _refusal;
  ScalePortSettings get settings => _settings;
  bool get connected => _state == ScaleState.connected || _state == ScaleState.silent;

  final _recent = <String>[];

  /// The last lines the scale sent, as they came -- the check screen's, to see what the wire says.
  List<String> get recent => List.unmodifiable(_recent);
  static const recentKept = 30;

  final _answers = StreamController<ScaleAnswer>.broadcast();

  // the figure standing stable now, and since when (ScaleWeight.heldFor)
  double? _heldGrams;
  DateTime _heldSince = DateTime.fromMillisecondsSinceEpoch(0);

  /// Every answer, as it comes: each screen takes its own pieces from it.
  Stream<ScaleAnswer> get answers => _answers.stream;

  StreamSubscription<String>? _sub;
  final _lines = ScaleLines();
  Timer? _quiet;
  Completer<void>? _awaiting;
  bool _disposed = false;

  void _set(ScaleState state, String? words) {
    _state = state;
    _words = words;
    if (!_disposed) notifyListeners();
  }

  /// The port picked before on this computer, opened with no question; none
  /// picked yet, nothing said beyond «غير متصل».
  Future<void> autoConnect(ScalePortSettings settings) async {
    if (!_link.supported || connected || _state == ScaleState.connecting) return;
    await connect(settings, choose: false);
  }

  /// Opens the port ([choose]: the user picks it -- after a press), then
  /// stops a sending left from before, asks the model, and the weights.
  Future<void> connect(ScalePortSettings settings, {required bool choose}) async {
    if (!_link.supported) return _set(ScaleState.unsupported, unsupportedWords);
    await _closePort();
    _settings = settings;
    _set(ScaleState.connecting, 'يتصل بالميزان…');
    try {
      await _link.open(settings, choose: choose);
    } on ScaleOpenException catch (e) {
      return switch (e.failure) {
        ScaleOpenFailure.cancelled || ScaleOpenFailure.none => _set(ScaleState.idle, idleWords),
        // never ours: the port is closed before every open (_closePort) -- another program or tab holds it
        ScaleOpenFailure.busy =>
          _set(ScaleState.failed, 'منفذ الميزان مفتوح في برنامج أو نافذة أخرى: أغلقها ثم أعد الاتصال'),
        ScaleOpenFailure.failed => _set(ScaleState.failed, 'تعذّر فتح منفذ الميزان${e.detail == null ? '' : ': ${e.detail}'}'),
      };
    }
    _sub = _link.chunks.listen(_heard, onDone: _unplugged, onError: (_) => _unplugged());
    _keepKnown();                           // a scale connected here: the device is the scale's
    _set(ScaleState.connected, 'الميزان متصل');
    _expectLines();
    await _link.write(MtSics.stop);
    await _link.write(MtSics.model);
    await _link.write(MtSics.streamWeights);
  }

  void _heard(String chunk) {
    for (final line in _lines.add(chunk)) {
      _recent.add(line);
      if (_recent.length > recentKept) _recent.removeAt(0);
      final answer = MtSics.parse(line);
      _expectLines();
      if (_state == ScaleState.silent) _set(ScaleState.connected, _model ?? 'الميزان متصل');
      switch (answer) {
        case ScaleWeight():
          // how long this same figure has stood stable: the scale's own «stable» comes at the slightest pause
          final now = clock.now();
          if (!answer.stable || _heldGrams != answer.grams) {
            _heldGrams = answer.stable ? answer.grams : null;
            _heldSince = now;
          }
          _weight = answer.holding(answer.stable ? now.difference(_heldSince) : Duration.zero);
          _refusal = null;
        case ScaleRefusal():
          _refusal = answer;
        case ScaleInfo():
          _model = answer.text;
          _words = answer.text;
        case ScaleTared() || ScaleZeroed():
          _awaiting?.complete();
          _awaiting = null;
        case ScaleUnknown():
          break;
      }
      if (answer is ScaleRefusal && (answer.raw.startsWith('T') || answer.raw.startsWith('Z'))) {
        _awaiting?.complete();
        _awaiting = null;
      }
      if (!_answers.isClosed) _answers.add(answer is ScaleWeight ? _weight! : answer);
      if (!_disposed) notifyListeners();
    }
  }

  void _expectLines() {
    _quiet?.cancel();
    _quiet = Timer(silence, () {
      if (_state == ScaleState.connected) {
        // its last figure is not what the pan holds now: dropped -- nothing stands to be taken (the owner,
        // 16 Dec 2026); the next line reads it again
        _weight = null;
        _heldGrams = null;
        _set(ScaleState.silent, 'لا يصل شيء من الميزان: تحقّق من الكابل، ومن أن إعداد الاتصال ($_settings) يطابق قائمة الميزان');
      }
    });
  }

  /// The reading ended -- the cable pulled, or a read error: the port is closed at once, so connecting
  /// again opens it (the owner, 16 Dec 2026: left open, Chrome refused it, said «في نافذة أخرى»).
  void _unplugged() {
    _quiet?.cancel();
    _sub = null;
    _weight = null;
    unawaited(_link.close());
    if (_state != ScaleState.idle) _set(ScaleState.idle, 'انقطع الميزان: أعد الاتصال');
  }

  /// A tare (`T`) or a zero (`Z`): its answer awaited -- it stops the
  /// repeated sending -- then the weights asked again.
  Future<void> tare() => _command(MtSics.tare);
  Future<void> zero() => _command(MtSics.zero);

  Future<void> _command(String command) async {
    if (!connected) return;
    final answered = _awaiting = Completer<void>();
    await _link.write(command);
    await answered.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    await _link.write(MtSics.streamWeights);
  }

  Future<void> disconnect() async {
    await _closePort();
    _set(ScaleState.idle, idleWords);
  }

  Future<void> _closePort() async {
    _quiet?.cancel();
    final sub = _sub;
    _sub = null;
    await sub?.cancel();
    if (sub != null) {
      try {
        await _link.write(MtSics.stop);
      } catch (_) {}
    }
    // closed whether or not it was read: a port left open is refused by the next open
    await _link.close();
    _weight = null;
    _refusal = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _quiet?.cancel();
    _sub?.cancel();
    _pluggedSub?.cancel();
    _answers.close();
    super.dispose();
  }
}
