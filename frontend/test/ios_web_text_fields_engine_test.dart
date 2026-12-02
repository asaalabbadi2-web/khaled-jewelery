// What the web touch fixes lean on in Flutter's web engine (ADR-108), read from the engine in this
// Flutter SDK -- an upgrade that changes either turns this red before a phone finds it:
// - the hidden field's class (settleIosWebTextFields makes `.flt-text-editing` fully transparent);
// - a `pointercancel` on the view is heard and ends that touch's pointer (the guard's cancel), and a
//   touch's `pointerup` with nothing down is let go (a late end after the guard's cancel).
// The engine's sources come with the web artifacts (`flutter precache --web`); without them it says so.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String? _engine(String relative) {
  final exe = Platform.resolvedExecutable.replaceAll(r'\', '/');
  final at = exe.indexOf('/bin/cache/');
  // WEB_ENGINE_ROOT: another SDK's engine to read (how this test was shown red on a renamed class)
  final root = Platform.environment['WEB_ENGINE_ROOT'] ??
      Platform.environment['FLUTTER_ROOT'] ??
      (at > 0 ? exe.substring(0, at) : null);
  if (root == null) return null;
  final file = File('$root/bin/cache/flutter_web_sdk/lib/_engine/engine/$relative');
  return file.existsSync() ? file.readAsStringSync() : null;
}

void main() {
  test('the hidden field is still `flt-text-editing`', () {
    final source = _engine('text_editing/text_editing.dart');
    if (source == null) return markTestSkipped('no web engine sources in this SDK: flutter precache --web');
    expect(source, contains("static const String textEditingClass = 'flt-text-editing';"));
  });

  test('a pointercancel on the view ends its pointer; a late pointerup with none down is let go', () {
    final source = _engine('pointer_binding.dart');
    if (source == null) return markTestSkipped('no web engine sources in this SDK: flutter precache --web');
    expect(source, contains("_addPointerEventListener(_viewTarget, 'pointercancel'"));
    expect(source, contains('sanitizeCancelEvent()'));
    final up = source.indexOf("_addPointerEventListener(_globalTarget, 'pointerup'");
    expect(up, greaterThan(0));
    expect(source.substring(up, up + 300), contains('if (_hasSanitizer(device))'),
        reason: 'a pointer already ended has no sanitizer: its late pointerup does nothing');
  });
}
