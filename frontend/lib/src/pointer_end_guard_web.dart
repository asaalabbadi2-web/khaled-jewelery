import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../utils/pointer_end_guard.dart';

PointerEndGuard? _guard;

/// The guard's own `pointercancel` passing the window: not the browser's, not heard again.
bool _sending = false;

/// The guard, once installed -- for a diagnostic strip; the app reads nothing of it.
PointerEndGuard? get installedPointerEndGuard => _guard;

/// Installs the guard once, on the window, before the app runs: a second call does nothing, so no
/// screen, rebuild or route ever adds a listener (ADR-108).
void installPointerEndGuard() {
  if (_guard != null) return;
  final guard = _guard = PointerEndGuard(cancel: _cancel);

  void on(String type, void Function(web.Event) heard) =>
      web.window.addEventListener(type, heard.toJS, true.toJS); // capture: before anything stops it

  on('pointerdown', (e) {
    if (_sending) return;
    final p = e as web.PointerEvent;
    guard.pointerDown(p.pointerId, p.pointerType, p.clientX.toDouble(), p.clientY.toDouble());
  });
  on('pointerup', (e) {
    if (_sending) return;
    final p = e as web.PointerEvent;
    guard.pointerUp(p.pointerId, p.pointerType);
  });
  on('pointercancel', (e) {
    if (_sending) return;
    final p = e as web.PointerEvent;
    guard.pointerCancel(p.pointerId, p.pointerType);
  });
  List<({int id, double x, double y})> touches(web.TouchList list) => [
    for (var i = 0; i < list.length; i++)
      if (list.item(i) case final t?) (id: t.identifier, x: t.clientX.toDouble(), y: t.clientY.toDouble()),
  ];
  on('touchstart', (e) => guard.touchStart(touches((e as web.TouchEvent).changedTouches)));
  on('touchend', (e) {
    final t = e as web.TouchEvent;
    guard.touchEnd([for (final c in touches(t.changedTouches)) c.id], remaining: t.touches.length);
  });
  on('touchcancel', (e) {
    final t = e as web.TouchEvent;
    guard.touchEnd([for (final c in touches(t.changedTouches)) c.id], remaining: t.touches.length, cancelled: true);
  });
}

/// The cancel the browser did not send, sent where Flutter's engine hears the browser's own: its view.
/// The engine ends the pointer through its own handler -- its state and the framework's together -- and
/// a late `pointerup` of it finds nothing there to end.
void _cancel(int pointerId) {
  final view = web.document.querySelector('flutter-view');
  if (view == null) return;
  _sending = true;
  try {
    view.dispatchEvent(web.PointerEvent(
      'pointercancel',
      web.PointerEventInit(pointerId: pointerId, pointerType: 'touch', bubbles: true),
    ));
  } finally {
    _sending = false;
  }
}
