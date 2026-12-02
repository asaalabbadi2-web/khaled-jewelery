import 'dart:async';

/// A cancel the guard sent: the browser's touch, which pointer, why.
typedef GuardCancel = ({int pointerId, String reason, DateTime at});

/// A finger lifted ends its touch (the owner, 2 Dec 2026: «فقدان الاستجابة للمس ... ولا تعود الشاشة»).
///
/// Safari on the iPhone sometimes ends a touch -- its `touchend` comes -- with no `pointerup` and no
/// `pointercancel` (measured on the owner's iPhone, iOS 18.7: 29 touches ended, 26 pointers). Flutter
/// on the web hears pointers alone, so that pointer stays down in it for good: the scroll under it
/// never ends its drag -- the screen held where it was pulled -- and, its drag accepted, takes every
/// later touch on the screen at once, a field's tap among them (DragGestureRecognizer._addPointer).
///
/// The guard hears both and, a grace after a touch ended, ends **that** touch's pointer if it is still
/// down -- by the cancel the browser should have sent ([cancel]); never a pointer whose finger is still
/// on the glass:
///
/// - a touch and its pointer are paired where they start, by their place (the same point, at once);
/// - a touch ended, its paired pointer still down after [grace]: that pointer, alone, is cancelled
///   (`touch_ended_without_pointer_end`);
/// - no finger left on the screen: every touch pointer still down after [grace] is cancelled -- none
///   can be a finger (`no_finger_on_screen`); one never paired is cancelled only so;
/// - each pointer once: a `pointerup` that comes after the guard's cancel is counted late, not cancelled
///   again; one that comes within [grace] leaves nothing to do;
/// - a finger held -- a long press, the magnifier, a drag -- has no `touchend`: nothing is done;
/// - a mouse or a pen is not a touch: never looked at.
///
/// Since the iPhone's hidden field was made fully transparent (src/ios_web_text_fields_web.dart) the
/// loss stopped -- 141 touches, 141 ends, no cancel on the owner's iPhone -- and the guard is the net for
/// any that comes back.
///
/// Pure Dart: the browser's events come through `src/pointer_end_guard_web.dart`; tests drive it here.
class PointerEndGuard {
  PointerEndGuard({
    required this.cancel,
    this.grace = const Duration(milliseconds: 250),
    Timer Function(Duration, void Function())? after,
    DateTime Function()? now,
  }) : _after = after ?? Timer.new,
       _now = now ?? DateTime.now;

  /// Ends [pointerId] the way the browser would have: its `pointercancel`.
  final void Function(int pointerId) cancel;
  final Duration grace;
  final Timer Function(Duration, void Function()) _after;
  final DateTime Function() _now;

  /// A touch pointer down: where it started, and its touch once paired.
  final Map<int, ({double x, double y, int? touch, int gen})> _open = {};
  int _gen = 0;

  /// Touches on the glass with no pointer paired yet: their start.
  final Map<int, ({double x, double y})> _unpaired = {};

  /// The pointer paired with each touch on the glass.
  final Map<int, int> _pointerOfTouch = {};

  /// Touches (by their pointer's generation) already looked at after they ended: one look each.
  final Set<int> _looking = {};

  /// Pointers the guard ended: a late `pointerup` of one is late, not another cancel.
  final List<int> _ended = [];

  // what was heard, and what was done -- read by a diagnostic strip, never by the app
  int touchStarts = 0, touchEnds = 0, touchCancels = 0;
  int pointerDowns = 0, pointerUps = 0, pointerCancels = 0;
  int lateEnds = 0;
  final List<GuardCancel> cancels = [];

  /// Touch pointers down now.
  int get openPointers => _open.length;

  static const double _samePlace = 1.0;

  bool _at(double x1, double y1, double x2, double y2) =>
      (x1 - x2).abs() <= _samePlace && (y1 - y2).abs() <= _samePlace;

  void pointerDown(int pointerId, String pointerType, double x, double y) {
    if (pointerType != 'touch') return;
    pointerDowns++;
    _ended.remove(pointerId);
    int? touch;
    for (final t in _unpaired.entries) {
      if (_at(t.value.x, t.value.y, x, y)) {
        touch = t.key;
        break;
      }
    }
    if (touch != null) {
      _unpaired.remove(touch);
      _pointerOfTouch[touch] = pointerId;
    }
    _open[pointerId] = (x: x, y: y, touch: touch, gen: ++_gen);
  }

  void pointerUp(int pointerId, String pointerType) => _pointerEnded(pointerId, pointerType, up: true);

  void pointerCancel(int pointerId, String pointerType) => _pointerEnded(pointerId, pointerType, up: false);

  void _pointerEnded(int pointerId, String pointerType, {required bool up}) {
    if (pointerType != 'touch') return;
    if (_ended.remove(pointerId)) {
      lateEnds++; // the browser's own end, after the guard's: nothing more to do
      return;
    }
    up ? pointerUps++ : pointerCancels++;
    final open = _open.remove(pointerId);
    if (open?.touch case final touch?) _pointerOfTouch.remove(touch);
  }

  void touchStart(List<({int id, double x, double y})> changed) {
    for (final t in changed) {
      touchStarts++;
      int? pointer;
      for (final p in _open.entries) {
        if (p.value.touch == null && _at(p.value.x, p.value.y, t.x, t.y)) {
          pointer = p.key;
          break;
        }
      }
      if (pointer != null) {
        final p = _open[pointer]!;
        _open[pointer] = (x: p.x, y: p.y, touch: t.id, gen: p.gen);
        _pointerOfTouch[t.id] = pointer;
      } else {
        _unpaired[t.id] = (x: t.x, y: t.y);
      }
    }
  }

  /// [changed]: the touches that ended; [remaining]: the fingers still on the glass (`touches.length`).
  void touchEnd(List<int> changed, {required int remaining, bool cancelled = false}) {
    for (final id in changed) {
      cancelled ? touchCancels++ : touchEnds++;
      _unpaired.remove(id);
      final pointer = _pointerOfTouch.remove(id);
      if (pointer != null) _lookAfterGrace(pointer, 'touch_ended_without_pointer_end');
    }
    if (remaining == 0) {
      _unpaired.clear();
      _pointerOfTouch.clear();
      for (final pointer in _open.keys.toList()) {
        _lookAfterGrace(pointer, 'no_finger_on_screen');
      }
    }
  }

  void _lookAfterGrace(int pointer, String reason) {
    final gen = _open[pointer]?.gen;
    if (gen == null || !_looking.add(gen)) return;
    _after(grace, () {
      _looking.remove(gen);
      final open = _open[pointer];
      if (open == null) return; // its end came within the grace
      if (open.gen != gen) return; // the same id down again since: another touch, not this one
      _open.remove(pointer);
      _ended.add(pointer);
      if (_ended.length > 64) _ended.removeAt(0);
      cancels.add((pointerId: pointer, reason: reason, at: _now()));
      if (cancels.length > 50) cancels.removeAt(0);
      cancel(pointer);
    });
  }
}
