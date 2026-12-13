// The count's tones in the reader app (the owner, 13 Dec 2026: «التطبيق لا يصدر اصوات في الجرد»): off the web
// they were a stub; on Android each is asked of the app's own `kj/scan/tone` (ScanTones.kt), by its name.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/utils/scan_feedback.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('kj/scan/tone');
  final asked = <String>[];

  setUp(() {
    asked.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      return null;
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('on Android each tone is the app\'s, by its name', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    ScanFeedback.added();
    ScanFeedback.refused();
    ScanFeedback.complete();
    ScanFeedback.stalled();
    await Future<void>.delayed(Duration.zero);
    expect(asked, ['added', 'refused', 'complete', 'stalled']);
  });

  test('elsewhere -- a desktop, an iPhone -- nothing asked', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    ScanFeedback.added();
    ScanFeedback.complete();
    await Future<void>.delayed(Duration.zero);
    expect(asked, isEmpty);
  });

  test('an Android build with no such channel says it in words alone: no error', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    ScanFeedback.refused();
    await Future<void>.delayed(Duration.zero);
  });
}
