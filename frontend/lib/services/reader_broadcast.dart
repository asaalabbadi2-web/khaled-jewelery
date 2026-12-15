import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../widgets/reader_capture.dart';

/// One broadcast the reader sent: the value in the extra named, if it held one, and the names of the extras
/// it held -- so the right one can be found from «فحص القارئ».
typedef ReaderBroadcastHeard = ({String? value, List<String> keys});

/// What a screen reads for (ADR-111 ب3): one piece at a time -- near, not the next showcase -- or a count.
enum ReaderUse { one, count }

/// Who hears the reader now: the reading of the screen shown ([current]), the last attached first; and what it
/// reads for -- the library reads at that use's power.
typedef ReaderBroadcastHearer = ({bool Function() current, void Function(String text) hear, ReaderUse use});

/// The reader app, stage م1 (the owner, 3 Dec 2026: «نريد تطبيق خاص بالقارئ»): on the reader itself, the app
/// hears its send mode Broadcast -- each value a broadcast of the reader's own service -- instead of having it
/// typed into the focused field (send mode Focus, the browser's only way), which is as fast as the reader's
/// keyboard output and no faster.
///
/// - **where**: on Android alone ([supported]); the browser and the computer keep the field;
/// - **what**: the broadcast's action and its extra are the reader's settings, written on the device
///   ([save]) and kept there;
/// - **to whom**: one reading hears it -- the screen shown, as the focused field was (a screen under another,
///   or under a dialog, hears nothing); the value is read by the one reading (ReaderCapture.heard), never here.
///
/// - **or the maker's library** (ADR-111 ب1): on a Seuic reader the app opens the reader itself
///   ([sdk]) -- its button starts and stops the reading, its tags come over `kj/reader/sdk` -- with nothing
///   set in the reader's own app. One source at a time; whatever the source, a value reaches the screen shown
///   by the one door ([_hand]). Its button reads for a screen shown alone, at the power of that screen's use
///   ([powerFor]); none shown, the reader does not read (ب3). A screen of one piece takes the nearest tag of
///   each press -- the strongest signal among ours -- when the button is let go; a count takes every tag as it
///   comes (the owner, 5 Dec 2026: a tag at 5 cm read with some at 50 cm).
/// - **or the count's own button** (ب5; the owner, 15 Dec 2026: «زر جرد في الجرد بالمسح للقراءة دون ضغط
///   الزر كما هو الحال في تطبيق القارئ»): a count shown starts a reading itself, the reader's button not
///   held ([startReading]), and stops it ([stopReading]); it ends by itself after [latchMost], when the
///   screen shown is no count, and when the reader's button is pressed -- which then reads as it always does.
class ReaderBroadcast extends ChangeNotifier {
  ReaderBroadcast({
    EventChannel channel = const EventChannel('kj/reader/broadcast'),
    EventChannel sdkChannel = const EventChannel('kj/reader/sdk'),
    MethodChannel control = const MethodChannel('kj/reader/sdk-control'),
    bool? supported,
  })  : _channel = channel,
        _sdkChannel = sdkChannel,
        _control = control,
        _supported = supported;

  static ReaderBroadcast instance = ReaderBroadcast();

  /// Seuic's scanner service, by default; the reader's own settings say its RFID one.
  static const defaultAction = 'com.android.server.scannerservice.broadcast';
  static const defaultExtra = 'scannerdata';

  static const _actionKey = 'reader_broadcast_action';
  static const _extraKey = 'reader_broadcast_extra';
  static const _onKey = 'reader_broadcast_on';
  static const _sdkKey = 'reader_sdk_on';
  static const _powerKey = 'reader_sdk_power';
  static const _onePowerKey = 'reader_sdk_power_one';

  /// The library's read power, in dBm (ADR-111 ب2): nearest, near, medium, full -- this device's choice.
  static const powers = [10, 15, 25, 33];
  static const defaultPower = 33;
  static const defaultOnePower = 10;

  final EventChannel _channel;
  final EventChannel _sdkChannel;
  final MethodChannel _control;
  final bool? _supported;

  bool get supported => _supported ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  String action = defaultAction;
  String extra = defaultExtra;
  bool on = false;

  /// Read through the maker's library instead of the broadcast (ADR-111): this device's choice.
  bool sdk = false;

  /// A tag heard is one piece's: the library's nearest of a press (ADR-111 ب3) -- what a screen of one piece
  /// may take a chip from (the sale, a scrap purchase). The broadcast and a typed tag are the reader's own
  /// reading, at its own power -- a showcase's tags among them -- and are not.
  bool get picksNearest => supported && sdk;

  /// The power a count reads at (and the library opens the reader at), and one piece's.
  int power = defaultPower;
  int onePower = defaultOnePower;

  /// The power a use reads at, held within what the reader can do (ADR-111 ب4: another maker's range).
  int powerFor(ReaderUse use) => _withinRange(use == ReaderUse.count ? power : onePower);

  int _withinRange(int dbm) {
    final low = sdkMinPower, high = sdkMaxPower;
    if (low != null && dbm < low) return low;
    if (high != null && dbm > high) return high;
    return dbm;
  }

  /// The choices this reader can read at: [powers] within the range it reported, its most when none is.
  List<int> get availablePowers {
    final low = sdkMinPower ?? powers.first, high = sdkMaxPower ?? powers.last;
    final within = [for (final p in powers) if (p >= low && p <= high) p];
    return within.isEmpty ? [high] : within;
  }

  /// The library's reader: opened, and its button's presses since; and what it said it reads with -- its power,
  /// region and module, as the reader reports them, not as asked.
  bool sdkOpen = false;
  int presses = 0;
  int? sdkPower;
  String? sdkFacts;

  /// The reader's power range as its driver reported it -- a maker's own (ADR-111 ب4); unknown until opened.
  int? sdkMinPower;
  int? sdkMaxPower;

  /// Reads that were not our tags -- another maker's chips near the reader (a printer's blank roll): the
  /// screen reads ours alone, so they are counted here, by the one rule of what our tag is (ReaderCapture).
  int foreign = 0;

  /// The app opens the reader itself through its maker's library (ADR-111): the field's focus says nothing then.
  bool get library => supported && sdk;

  /// The reader reading now: its button held, or the count's own reading (ب5).
  bool get readingNow => _held || latched;

  /// A reading the count started itself (ب5), the button not held -- and its end if nothing ends it before.
  bool latched = false;
  Timer? _latchEnd;

  /// The longest a reading started from the screen lasts: a reading left on is no count, and it spends the
  /// reader's battery.
  static const latchMost = Duration(seconds: 60);

  /// The screen shown can start a reading itself: the library's reader is open, and the screen is a count.
  bool get canLatch => supported && sdk && sdkOpen && _shown()?.use == ReaderUse.count;

  /// Starts a reading for the count shown at its power, the button not held (ب5); false when none can be.
  Future<bool> startReading() async {
    if (latched) return true;
    final shown = _shown();
    if (!canLatch || shown == null) return false;
    _pressUse = ReaderUse.count;
    _nearest.clear();
    final started = await _control
        .invokeMethod<bool>('latch', {'power': powerFor(shown.use)})
        .catchError((Object _) => false);
    if (started == true) _latchOn();
    return started == true;
  }

  /// Ends the reading the screen started (ب5); a press of the reader's button is not touched.
  Future<void> stopReading() async {
    if (!latched) return;
    _latchOff();
    await _control.invokeMethod<bool>('stop').catchError((Object _) => false);
  }

  void _latchOn() {
    if (latched) return;
    latched = true;
    _latchEnd = Timer(latchMost, stopReading);
    notifyListeners();
  }

  void _latchOff() {
    _latchEnd?.cancel();
    _latchEnd = null;
    if (!latched) return;
    latched = false;
    notifyListeners();
  }

  /// The press now: whether the button is held, what the screen it reads for reads for, and -- for one piece --
  /// the strongest signal of each of our tags heard during it.
  bool _held = false;
  ReaderUse? _pressUse;
  final Map<String, int> _nearest = {};

  /// What was heard since the app opened: broadcasts, and the extras of the last one.
  int heard = 0;
  List<String> lastKeys = const [];
  String? error;

  StreamSubscription<dynamic>? _subscription;
  final List<ReaderBroadcastHearer> _hearers = [];

  /// The device's settings, read once the app opens; listening if they say so.
  Future<void> load() async {
    if (!supported) return;
    final prefs = await SharedPreferences.getInstance();
    action = prefs.getString(_actionKey) ?? defaultAction;
    extra = prefs.getString(_extraKey) ?? defaultExtra;
    on = prefs.getBool(_onKey) ?? false;
    sdk = prefs.getBool(_sdkKey) ?? false;
    power = prefs.getInt(_powerKey) ?? defaultPower;
    onePower = prefs.getInt(_onePowerKey) ?? defaultOnePower;
    _listen();
  }

  Future<void> save(
      {required String action,
      required String extra,
      required bool on,
      bool sdk = false,
      int? power,
      int? onePower}) async {
    this.action = action.trim();
    this.extra = extra.trim();
    this.on = on;
    this.sdk = sdk;
    if (power != null) this.power = power;
    if (onePower != null) this.onePower = onePower;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_actionKey, this.action);
    await prefs.setString(_extraKey, this.extra);
    await prefs.setBool(_onKey, on);
    await prefs.setBool(_sdkKey, sdk);
    await prefs.setInt(_powerKey, this.power);
    await prefs.setInt(_onePowerKey, this.onePower);
    _listen();
  }

  void _listen() {
    _latchOff(); // the reader closed with it: a reading it held ended
    _subscription?.cancel();
    _subscription = null;
    error = null;
    sdkOpen = false;
    sdkPower = null;
    sdkFacts = null;
    sdkMinPower = null;
    sdkMaxPower = null;
    if (supported && sdk) {
      // the library alone: the broadcast is not heard with it (ADR-111 4)
      _subscription = _sdkChannel.receiveBroadcastStream({'power': power}).listen(_heardSdk, onError: (Object e) {
        error = _refusal(e);
        notifyListeners();
      });
    } else if (supported && on && action.isNotEmpty) {
      _subscription = _channel
          .receiveBroadcastStream({'action': action, 'extra': extra})
          .listen(_heardOne, onError: (Object e) {
        error = _refusal(e);
        notifyListeners();
      });
    }
    notifyListeners();
  }

  /// Why the app could not listen, in the user's words (ADR-049 UI-1): never the exception's own text.
  static String _refusal(Object e) => switch (e) {
        PlatformException(code: 'no_action') => 'اكتب اسم الإجراء كما في إعداد القارئ',
        PlatformException(code: 'sdk_missing') => 'هذا الجهاز لا يحمل مكتبة قارئ يعرفها التطبيق',
        PlatformException(code: 'open_failed') => 'لم يُفتح القارئ — أغلق تطبيق القارئ الأصلي وأعد المحاولة',
        PlatformException(:final code) => 'لم يقبل الجهاز الاستماع ($code)',
        _ => 'لم يقبل الجهاز الاستماع',
      };

  void _heardOne(dynamic event) {
    final map = Map<String, dynamic>.from(event as Map);
    heard++;
    lastKeys = [for (final k in (map['keys'] as List? ?? const [])) '$k'];
    notifyListeners();
    _hand(map['value'] as String?);
  }

  /// What the library sent: the reader opened, its button pressed or let go, the tags it read.
  void _heardSdk(dynamic event) {
    final map = Map<String, dynamic>.from(event as Map);
    if (map['state'] == 'open') {
      sdkOpen = true;
      error = null;   // opened on returning to the screen, after a refusal
      sdkPower = map['power'] as int?;
      sdkMinPower = map['minPower'] as int?;
      sdkMaxPower = map['maxPower'] as int?;
      _reported
        ..clear()
        ..addAll({for (final k in const ['maker', 'region', 'firmware']) if (map[k] is String) k: map[k] as String});
      _sayFacts();
    }
    // the region and the module, said once the reader has settled after opening (the shop, 5 Dec 2026)
    if (map['facts'] is Map) {
      final facts = Map<String, dynamic>.from(map['facts'] as Map);
      for (final k in const ['region', 'firmware']) {
        if (facts[k] is String) _reported[k] = facts[k] as String;
      }
      _sayFacts();
    }
    // a reading the screen started, begun or ended by the reader -- its button pressed, the app left (ب5)
    if (map['latched'] == true) _latchOn();
    if (map['latched'] == false) _latchOff();
    if (map['key'] == 'down') {
      presses++;
      final shown = _shown();
      _held = true;
      _pressUse = shown?.use;
      _nearest.clear();
      _startFor(shown);
    }
    final tags = [for (final t in (map['tags'] as List? ?? const [])) Map<String, dynamic>.from(t as Map)];
    heard += tags.length;
    foreign += tags.where((t) => !ReaderCapture.isTag('${t['value'] ?? ''}')).length;
    notifyListeners();
    // the screen's reading reads for a count shown alone: another screen shown, it ends, its tags not handed
    if (latched && tags.isNotEmpty && _shown()?.use != ReaderUse.count) {
      unawaited(stopReading());
      return;
    }
    for (final tag in tags) {
      final value = '${tag['value'] ?? ''}';
      if (_pressUse != ReaderUse.one) {
        _hand(value);
      } else if (_held && ReaderCapture.isTag(value)) {
        final rssi = (tag['rssi'] as num?)?.toInt() ?? -1000;
        if (rssi > (_nearest[value] ?? -1000)) _nearest[value] = rssi;
      }
      // one piece, the button let go: a tag still arriving is not a second piece
    }
    if (map['key'] == 'up') {
      _held = false;
      notifyListeners(); // the reading stopped: the panel says so
      if (_pressUse == ReaderUse.one && _nearest.isNotEmpty) {
        final nearest = _nearest.entries.reduce((a, b) => b.value > a.value ? b : a).key;
        _nearest.clear();
        _hand(nearest);
      }
    }
  }

  /// The reading of the screen shown, if any: the last attached that is current.
  ReaderBroadcastHearer? _shown() {
    for (final hearer in _hearers.reversed) {
      if (hearer.current()) return hearer;
    }
    return null;
  }

  /// The button pressed: the reading starts for the screen shown, at its use's power; none shown, none.
  void _startFor(ReaderBroadcastHearer? shown) {
    if (shown == null) return;
    _control.invokeMethod<bool>('start', {'power': powerFor(shown.use)}).catchError((Object _) => false);
  }

  /// What the reader reported of itself: its maker, region and module -- shown as it came, never a name the app
  /// knows (ADR-111 ب4).
  final Map<String, String> _reported = {};

  void _sayFacts() {
    final facts = [for (final k in const ['maker', 'region', 'firmware']) _reported[k]]
        .whereType<String>()
        .where((f) => f.isNotEmpty);
    sdkFacts = facts.isEmpty ? null : facts.join(' · ');
    notifyListeners();
  }

  /// The one door (ADR-111 2): a value, whatever its source, to the reading of the screen shown alone.
  void _hand(String? value) {
    if (value == null || value.isEmpty) return;
    _shown()?.hear(value);
  }

  /// A reading that hears the reader while its screen is the one shown; [detach] when it goes.
  void attach(ReaderBroadcastHearer hearer) => _hearers.add(hearer);
  void detach(ReaderBroadcastHearer hearer) {
    _hearers.remove(hearer);
    if (latched && _shown()?.use != ReaderUse.count) unawaited(stopReading());
  }

  @visibleForTesting
  int get hearers => _hearers.length;
}
