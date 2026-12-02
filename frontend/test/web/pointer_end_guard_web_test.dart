// The guard's browser side, in a real browser (ADR-108): it hears the window's touches and pointers,
// and the cancel it sends is a `pointercancel` on the Flutter view for that pointer -- where the engine
// hears the browser's own. Run with `flutter test --platform chrome test/web`; skipped on the VM.
@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/pointer_end_guard_web.dart';
import 'package:web/web.dart' as web;

void main() {
  late web.Element view;
  final heard = <int>[];

  setUpAll(() {
    view = web.document.querySelector('flutter-view') ??
        (web.document.createElement('flutter-view')..let((e) => web.document.body!.append(e)));
    view.addEventListener(
      'pointercancel',
      ((web.PointerEvent e) => heard.add(e.pointerId)).toJS,
    );
    installPointerEndGuard();
  });

  void pointer(String type, int id) => web.document.body!.dispatchEvent(web.PointerEvent(
        type,
        web.PointerEventInit(pointerId: id, pointerType: 'touch', clientX: 40, clientY: 60, bubbles: true),
      ));

  web.Touch touch(int id) => web.Touch(
        web.TouchInit(identifier: id, target: web.document.body!, clientX: 40, clientY: 60),
      );

  void touches(String type, web.Touch changed, List<web.Touch> onGlass) => web.document.body!.dispatchEvent(
        web.TouchEvent(
          type,
          web.TouchEventInit(changedTouches: [changed].toJS, touches: onGlass.toJS, bubbles: true),
        ),
      );

  test('installed once: a second install adds nothing', () {
    final guard = installedPointerEndGuard;
    installPointerEndGuard();
    expect(installedPointerEndGuard, same(guard));
  });

  test('a touch ended with its pointer left down: that pointer\'s cancel, on the view, once; '
      'its late pointerup is late', () async {
    heard.clear();
    final guard = installedPointerEndGuard!;
    final before = guard.cancels.length;
    pointer('pointerdown', 41);
    final t = touch(1);
    touches('touchstart', t, [t]);
    touches('touchend', t, []); // Safari's fault: no pointerup
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(heard, [41]);
    expect(guard.cancels.length, before + 1);
    expect(guard.cancels.last.reason, 'touch_ended_without_pointer_end');

    pointer('pointerup', 41); // came late after all
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(heard, [41], reason: 'not cancelled twice');
    expect(guard.lateEnds, 1);
  });

  test('a touch ended whole: nothing sent', () async {
    heard.clear();
    pointer('pointerdown', 42);
    final t = touch(2);
    touches('touchstart', t, [t]);
    pointer('pointerup', 42);
    touches('touchend', t, []);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(heard, isEmpty);
  });
}

extension<T> on T {
  T let(void Function(T) f) {
    f(this);
    return this;
  }
}
