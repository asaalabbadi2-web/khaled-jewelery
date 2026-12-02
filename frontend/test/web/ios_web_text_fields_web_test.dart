// The iPhone's text fields are Flutter's alone (ADR-108), in a real browser: on the iPhone the engine's
// hidden field is made fully transparent -- iOS then runs none of its text tools over it, and drops no
// touch's end -- once; on any other platform nothing is changed. Run with
// `flutter test --platform chrome test/web`; skipped on the VM.
@TestOn('browser')
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/ios_web_text_fields_web.dart';
import 'package:web/web.dart' as web;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized(); // the browser's menu is set through the services binding
  // the menu's message, answered here as the engine answers it (platform_dispatcher: 'flutter/contextmenu')
  final menu = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.contextMenu,
    (call) async {
      menu.add(call.method);
      return true;
    },
  );

  web.HTMLElement hiddenField() {
    final el = web.document.createElement('textarea') as web.HTMLElement;
    el.classList.add(engineHiddenFieldClass);
    el.style.opacity = '1'; // as the engine sets it
    web.document.body!.append(el);
    return el;
  }

  int rules() => web.document.querySelectorAll('style#ios-web-text-fields').length;

  test('not the iPhone: nothing changed', () async {
    await settleIosWebTextFields(platform: TargetPlatform.android);
    await settleIosWebTextFields(platform: TargetPlatform.macOS);
    expect(rules(), 0);
    expect(BrowserContextMenu.enabled, isTrue, reason: 'the browser\'s own copy/paste menu kept');
    expect(menu, isEmpty);
    final field = hiddenField();
    expect(web.window.getComputedStyle(field).opacity, '1');
    field.remove();
  });

  test('the iPhone: the hidden field fully transparent, whatever the engine sets; once', () async {
    await settleIosWebTextFields(platform: TargetPlatform.iOS);
    await settleIosWebTextFields(platform: TargetPlatform.iOS);
    expect(rules(), 1);
    expect(BrowserContextMenu.enabled, isFalse, reason: 'Flutter\'s copy/paste menu instead');
    expect(menu, ['disableContextMenu'], reason: 'asked of the engine once');
    final field = hiddenField();
    expect(web.window.getComputedStyle(field).opacity, '0');
    field.remove();
  });
}
