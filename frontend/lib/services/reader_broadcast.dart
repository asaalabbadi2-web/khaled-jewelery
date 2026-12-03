import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One broadcast the reader sent: the value in the extra named, if it held one, and the names of the extras
/// it held -- so the right one can be found from «فحص القارئ».
typedef ReaderBroadcastHeard = ({String? value, List<String> keys});

/// Who hears the reader now: the reading of the screen shown ([current]), the last attached first.
typedef ReaderBroadcastHearer = ({bool Function() current, void Function(String text) hear});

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
class ReaderBroadcast extends ChangeNotifier {
  ReaderBroadcast({EventChannel channel = const EventChannel('kj/reader/broadcast'), bool? supported})
      : _channel = channel,
        _supported = supported;

  static ReaderBroadcast instance = ReaderBroadcast();

  /// Seuic's scanner service, by default; the reader's own settings say its RFID one.
  static const defaultAction = 'com.android.server.scannerservice.broadcast';
  static const defaultExtra = 'scannerdata';

  static const _actionKey = 'reader_broadcast_action';
  static const _extraKey = 'reader_broadcast_extra';
  static const _onKey = 'reader_broadcast_on';

  final EventChannel _channel;
  final bool? _supported;

  bool get supported => _supported ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  String action = defaultAction;
  String extra = defaultExtra;
  bool on = false;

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
    _listen();
  }

  Future<void> save({required String action, required String extra, required bool on}) async {
    this.action = action.trim();
    this.extra = extra.trim();
    this.on = on;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_actionKey, this.action);
    await prefs.setString(_extraKey, this.extra);
    await prefs.setBool(_onKey, on);
    _listen();
  }

  void _listen() {
    _subscription?.cancel();
    _subscription = null;
    error = null;
    if (supported && on && action.isNotEmpty) {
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
        PlatformException(:final code) => 'لم يقبل الجهاز الاستماع ($code)',
        _ => 'لم يقبل الجهاز الاستماع',
      };

  void _heardOne(dynamic event) {
    final map = Map<String, dynamic>.from(event as Map);
    heard++;
    lastKeys = [for (final k in (map['keys'] as List? ?? const [])) '$k'];
    notifyListeners();
    final value = map['value'] as String?;
    if (value == null || value.isEmpty) return;
    for (final hearer in _hearers.reversed) {
      if (hearer.current()) {
        hearer.hear(value);
        return;
      }
    }
  }

  /// A reading that hears the reader while its screen is the one shown; [detach] when it goes.
  void attach(ReaderBroadcastHearer hearer) => _hearers.add(hearer);
  void detach(ReaderBroadcastHearer hearer) => _hearers.remove(hearer);

  @visibleForTesting
  int get hearers => _hearers.length;
}
