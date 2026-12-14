import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import '../services/reader_broadcast.dart';
import '../utils/bidi.dart';

/// One thing a handheld reader sent: a value read -- a tag's or a label's
/// printed code -- or its button pressed; its press, and when on the reader.
typedef ReaderEvent = ({String kind, String? value, String gapBefore, int press, int ms});

/// What a handheld reader sends the browser (ADR-085 ت0; seen on the owner's
/// reader, 21 Nov 2026), one reading for «فحص القارئ» and «جرد بالمسح»:
///
/// - each tag it reads typed whole into the focused field, then Enter (its
///   Send mode Focus, its Suffix Enter); a value is a tag's -- 24 characters,
///   «4B4A» first -- or a printed code «KJ-», found wherever it is in what was
///   typed, so a reader that puts nothing between two is read too;
/// - its button as the key F12, repeated every ~50 ms while held.
///
/// - on the reader app (Android), its send mode Broadcast: each value whole, heard ([heard]) by the
///   reading of the screen shown ([hearBroadcast]) -- not typed (the reader app, stage م1).
///
/// Events closer than [pressGap] to the one before -- a read or the button --
/// are one press. Time is a stopwatch from the first event, not the clock:
/// only the gaps are asked.
class ReaderCapture {
  ReaderCapture({required this.onEvents, this.elapsed, int pressesBefore = 0, this.clearAfterRead = false})
      : _press = pressesBefore;

  // a stand's label too (ADR-114: «KJS-» and six digits) -- what a count by the stands reads
  static final value = RegExp(r'4B4A[0-9A-F]{20}|KJ-\d{6,}|KJS-\d{6}');
  static const pressGap = 500;

  // ── what a value is: said here alone (the owner, 26 Nov 2026: «مصدر واحد لاستخراج القيمة الكاملة»;
  // test/reader_value_one_source_test.dart) ──────────────────────────────────────────────────────

  static final _tag = RegExp(r'^4B4A[0-9A-F]{20}$');
  static final _tagShaped = RegExp(r'^[0-9A-F]{24}$');
  static final _printedCode = RegExp(r'^KJ-\d{6,}$');
  static final _printedCodes = RegExp(r'KJ-\d{6,}', caseSensitive: false);
  // a stand's label (ADR-114): «KJS-» and six digits -- a sale reads it, a count of pieces does not
  static final _standCode = RegExp(r'^KJS-\d{6}$');
  static final _labelCodes = RegExp(r'KJ-\d{6,}|KJS-\d{6}', caseSensitive: false);

  /// What the reader typed, read as the keys it pressed (the owner, 5 Dec 2026, a 2D reader on the
  /// shop's computer: «عندما تكون اللغه والارقام عربية تكتب عربية ولا يتعرف عليها النظام»). A reader
  /// types keys and the keyboard's language says what they write: on Arabic, «KJ-» is «،ـ-» (Shift+K,
  /// Shift+J) or «نت-» (k, j), its digits ٠-٩ or ۰-۹. One character for one: a place in what was
  /// typed is its place here.
  static String keysOf(String text) {
    final out = StringBuffer();
    for (final rune in text.runes) {
      out.write(switch (rune) {
        >= 0x0660 && <= 0x0669 => String.fromCharCode(0x30 + rune - 0x0660),   // ٠-٩
        >= 0x06F0 && <= 0x06F9 => String.fromCharCode(0x30 + rune - 0x06F0),   // ۰-۹
        0x060C || 0x0646 => 'K',                                                // ، (Shift+K), ن (k)
        0x0640 || 0x062A => 'J',                                                // ـ (Shift+J), ت (j)
        0x064D || 0x0633 => 'S',                                                // ٍ (Shift+S), س (s): a stand's «KJS-»
        _ => String.fromCharCode(rune),
      });
    }
    return out.toString();
  }

  /// One of our tags: what the print engine writes, «4B4A» («KJ») first.
  static bool isTag(String v) => _tag.hasMatch(keysOf(v.trim()).toUpperCase());

  /// A chip's value of any maker -- ours or a blank's: 24 characters, 0-9 and A-F.
  static bool isTagShaped(String v) => _tagShaped.hasMatch(keysOf(v.trim()).toUpperCase());

  /// A piece's printed number, whole: «KJ-» and its digits.
  static bool isPrintedCode(String v) => _printedCode.hasMatch(keysOf(v.trim()).toUpperCase());

  /// The printed numbers in [text], as typed -- a field the hand types in too (the sale's).
  static List<String> printedCodesIn(String text) =>
      [for (final m in _printedCodes.allMatches(keysOf(text))) m.group(0)!.toUpperCase()];

  /// A stand's code, whole: «KJS-» and its six digits (ADR-114).
  static bool isStandCode(String v) => _standCode.hasMatch(keysOf(v.trim()).toUpperCase());

  /// The labels' codes in [text] -- a piece's number or a stand's -- in their order, as typed: what a sale
  /// takes from its field.
  static List<String> labelCodesIn(String text) =>
      [for (final m in _labelCodes.allMatches(keysOf(text))) m.group(0)!.toUpperCase()];

  /// How long the reader is quiet before a printed number at the field's end is taken: its digits
  /// may not have all come -- «KJ-1000005» was taken at «KJ-100000» (the owner, 26 Nov 2026). A tag
  /// is whole at its 24th character, taken at once.
  static const quiet = Duration(milliseconds: 120);
  Timer? _quiet;

  final void Function(List<ReaderEvent> events) onEvents;

  /// Milliseconds from the first event -- a stopwatch unless given (a test's).
  final int Function()? elapsed;

  /// The field emptied after each value taken, so it never grows: what follows
  /// the last value kept -- not waiting for Enter, which a one-line field
  /// never takes (the owner, 21 Nov 2026: «الحقل يكدّس الأكواد»).
  final bool clearAfterRead;

  final TextEditingController field = TextEditingController();
  final Stopwatch _since = Stopwatch();
  int _taken = 0;
  int _press;
  int? _lastEvent;
  int? _lastButton;

  /// The presses so far, and the button's own (F12): a key held is one press.
  int get press => _press;
  int buttonPresses = 0;

  /// The last value taken and its press -- said under an emptied field, so the
  /// coder sees what the reader read (the owner, 21 Nov 2026).
  String? lastValue;
  int? lastPress;

  /// What the screen learned of a value from the server -- the piece and its
  /// verdict -- said in its place (the owner, 22 Nov 2026: a tag's raw 24
  /// characters meant nothing on the panel).
  final Map<String, String> _described = {};

  void describe(String value, String words) => _described[value] = words;

  /// «آخر قراءة: … · الضغطة n», or null before the first: what the server
  /// said of it, a printed code as read, a tag not yet answered «رقاقة».
  String? get lastWords {
    final value = lastValue;
    if (value == null) return null;
    final said = _described[value] ?? (value.startsWith('KJ-') ? value : 'رقاقة');
    return isolateLatin('آخر قراءة: $said · الضغطة $lastPress');
  }

  int get _now {
    if (!_since.isRunning) _since.start();
    return elapsed?.call() ?? _since.elapsedMilliseconds;
  }

  int _pressAt(int now) {
    final last = _lastEvent;
    if (last == null || now - last > pressGap) _press++;
    _lastEvent = now;
    return _press;
  }

  void start() => HardwareKeyboard.instance.addHandler(_key);

  void dispose() {
    _quiet?.cancel();
    HardwareKeyboard.instance.removeHandler(_key);
    final hearer = _hearer;
    if (hearer != null) (_broadcast ?? ReaderBroadcast.instance).detach(hearer);
    field.dispose();
  }

  ReaderBroadcastHearer? _hearer;
  ReaderBroadcast? _broadcast;

  /// Hears the reader's broadcasts while [context]'s screen is the one shown -- as the focused field did:
  /// a screen under another, or under a dialog, hears nothing. Once; let go by [dispose].
  /// [use]: what the screen reads for -- one piece, or a count -- the library reading at its power (ADR-111 ب3).
  void hearBroadcast(BuildContext context, {ReaderBroadcast? broadcast, ReaderUse use = ReaderUse.one}) {
    if (_hearer != null) return;
    _broadcast = broadcast;
    final hearer = (
      current: () => context.mounted && (ModalRoute.of(context)?.isCurrent ?? true),
      hear: heard,
      use: use,
    );
    _hearer = hearer;
    (broadcast ?? ReaderBroadcast.instance).attach(hearer);
  }

  /// What the reader broadcast: its values, each whole -- read by the same rule as what is typed ([value]),
  /// one press as near reads are, the field untouched.
  void heard(String text) {
    final upper = keysOf(text).toUpperCase();
    final found = value.allMatches(upper).toList();
    if (found.isEmpty) return;
    final now = _now;
    final press = _pressAt(now);
    final events = <ReaderEvent>[
      for (final m in found) (kind: 'read', value: m.group(0)!, gapBefore: '', press: press, ms: now),
    ];
    lastValue = events.last.value;
    lastPress = press;
    onEvents(events);
  }

  bool _key(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.f12 || event is KeyUpEvent) return false;
    final now = _now;
    final lastButton = _lastButton;
    _lastButton = now;
    if (lastButton == null || now - lastButton > pressGap) buttonPresses++;
    onEvents([(kind: 'button', value: null, gapBefore: '', press: _pressAt(now), ms: now)]);
    return false;
  }

  /// The field's text as it now is: its new values, each an event. A printed number at its very end
  /// waits for what follows it, or for [quiet].
  void typed(String text) => _typed(text, settled: false);

  /// The reader quiet: a printed number left at the field's end is whole.
  void settle() => _typed(field.text, settled: true);

  void _typed(String text, {required bool settled}) {
    _quiet?.cancel();
    final typedUpper = text.toUpperCase();
    final upper = keysOf(typedUpper);           // what was read; what was typed kept for what is left
    var found = value.allMatches(upper).toList();
    if (!settled && found.isNotEmpty && found.last.end == upper.length && found.last.group(0)!.startsWith('KJ-')) {
      found = found.sublist(0, found.length - 1);
      _quiet = Timer(quiet, settle);
    }
    if (found.length <= _taken) return;
    final now = _now;
    final press = _pressAt(now);
    final events = <ReaderEvent>[
      for (var i = _taken; i < found.length; i++)
        (
          kind: 'read',
          value: found[i].group(0)!,
          gapBefore: i > 0 ? typedUpper.substring(found[i - 1].end, found[i].start) : '',
          press: press,
          ms: now,
        ),
    ];
    _taken = found.length;
    lastValue = events.last.value;
    lastPress = press;
    if (clearAfterRead) {
      final rest = typedUpper.substring(found.last.end).replaceFirst(RegExp(r'^\s+'), '');
      field.value = TextEditingValue(text: rest, selection: TextSelection.collapsed(offset: rest.length));
      _taken = 0;
    }
    onEvents(events);
  }

  /// From the start again: no press, no time.
  void reset() {
    _quiet?.cancel();
    field.clear();
    _taken = 0;
    _press = 0;
    _lastEvent = null;
    _lastButton = null;
    buttonPresses = 0;
    lastValue = null;
    lastPress = null;
    _described.clear();
    _since
      ..stop()
      ..reset();
  }
}
