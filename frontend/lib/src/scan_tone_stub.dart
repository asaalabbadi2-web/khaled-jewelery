// The count's tones off the web (utils/scan_feedback.dart): the reader app on Android plays them itself
// (android/.../ScanTones.kt, `kj/scan/tone`; the owner, 13 Dec 2026: «التطبيق لا يصدر اصوات في الجرد») --
// the counts moved from the reader's browser to the app on 5 Dec, and this was silent. Elsewhere nothing.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _tone = MethodChannel('kj/scan/tone');

void _say(String which) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  // a device with no such channel (a test, an old build) says it in words alone
  _tone.invokeMethod<void>(which).catchError((Object _) {});
}

void play(bool added) => _say(added ? 'added' : 'refused');

void playComplete() => _say('complete');

void playStalled() => _say('stalled');
