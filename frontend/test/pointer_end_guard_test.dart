// A finger lifted ends its touch (ADR-108; the owner, 2 Dec 2026, his four conditions): the guard ends
// the touch whose pointer the browser left down -- that one alone, by its cancel, once -- and never a
// pointer whose finger is still on the glass. Measured first on the owner's iPhone: 29 touches ended,
// 26 pointers; the screen held where it was pulled and its fields deaf.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/utils/pointer_end_guard.dart';

/// The grace, run by hand: what was asked to run after it, run when [elapse] is called.
class _Later {
  final _due = <void Function()>[];

  Timer after(Duration _, void Function() run) {
    _due.add(run);
    return _NoTimer();
  }

  void elapse() {
    final due = [..._due];
    _due.clear();
    for (final run in due) {
      run();
    }
  }

  bool get nothingDue => _due.isEmpty;
}

class _NoTimer implements Timer {
  @override
  void cancel() {}
  @override
  bool get isActive => false;
  @override
  int get tick => 0;
}

void main() {
  late _Later later;
  late List<int> cancelled;
  late PointerEndGuard guard;

  setUp(() {
    later = _Later();
    cancelled = [];
    guard = PointerEndGuard(cancel: cancelled.add, after: later.after);
  });

  /// A finger down at (x, y): its pointer, then its touch -- as Safari sends them.
  void down(int pointer, int touch, double x, double y) {
    guard.pointerDown(pointer, 'touch', x, y);
    guard.touchStart([(id: touch, x: x, y: y)]);
  }

  test('the iPhone\'s fault: a touch ended with no pointer end -- that pointer is cancelled, once', () {
    down(7, 1, 100, 200);
    guard.touchEnd([1], remaining: 0); // touchend came; pointerup never did
    expect(cancelled, isEmpty, reason: 'the grace first: its end may yet come');
    later.elapse();
    expect(cancelled, [7]);
    expect(guard.cancels.single.reason, 'touch_ended_without_pointer_end');
    expect(guard.openPointers, 0);
    later.elapse();
    expect(cancelled, [7], reason: 'once');
  });

  test('two fingers, one lifted whole: nothing cancelled -- the other is still a finger', () {
    down(7, 1, 100, 200);
    down(8, 2, 300, 400);
    guard.pointerUp(7, 'touch');
    guard.touchEnd([1], remaining: 1);
    later.elapse();
    expect(cancelled, isEmpty);
    expect(guard.openPointers, 1, reason: 'the second finger, untouched');
    guard.pointerUp(8, 'touch');
    guard.touchEnd([2], remaining: 0);
    later.elapse();
    expect(cancelled, isEmpty);
  });

  test('two fingers, one lifted with its pointer left down: that one alone, the other kept', () {
    down(7, 1, 100, 200);
    down(8, 2, 300, 400);
    guard.touchEnd([1], remaining: 1); // no pointerup for 7
    later.elapse();
    expect(cancelled, [7]);
    expect(guard.openPointers, 1, reason: '8 is a finger on the glass');
  });

  test('every finger lifted: every pointer left down is ended, each once', () {
    down(7, 1, 100, 200);
    down(8, 2, 300, 400);
    guard.touchEnd([1, 2], remaining: 0);
    later.elapse();
    expect(cancelled..sort(), [7, 8]);
    later.elapse();
    expect(cancelled, hasLength(2));
  });

  test('a pointer never paired with its touch is ended only when no finger is left', () {
    guard.pointerDown(9, 'touch', 50, 50);
    guard.touchStart([(id: 3, x: 250, y: 250)]); // another place: not its touch
    guard.touchEnd([3], remaining: 1);
    later.elapse();
    expect(cancelled, isEmpty, reason: 'a finger is still on the glass: 9 may be it');
    guard.touchEnd([], remaining: 0);
    later.elapse();
    expect(cancelled, [9]);
    expect(guard.cancels.single.reason, 'no_finger_on_screen');
  });

  test('its pointerup within the grace: nothing to do', () {
    down(7, 1, 100, 200);
    guard.touchEnd([1], remaining: 0); // touchend first
    guard.pointerUp(7, 'touch'); // then its end, in time
    later.elapse();
    expect(cancelled, isEmpty);
    expect(guard.pointerUps, 1);
  });

  test('a pointerup after the guard\'s cancel: late, not cancelled twice', () {
    down(7, 1, 100, 200);
    guard.touchEnd([1], remaining: 0);
    later.elapse();
    guard.pointerUp(7, 'touch');
    later.elapse();
    expect(cancelled, [7]);
    expect(guard.lateEnds, 1);
    expect(guard.pointerUps, 0, reason: 'counted late, not as an end of its own');
  });

  test('a finger held -- a long press, the magnifier, a drag -- is never cancelled', () {
    down(7, 1, 100, 200);
    later.elapse(); // as long as it is held: no touchend, nothing due
    expect(later.nothingDue, isTrue);
    expect(cancelled, isEmpty);
    guard.pointerUp(7, 'touch'); // and lifted whole
    guard.touchEnd([1], remaining: 0);
    later.elapse();
    expect(cancelled, isEmpty);
  });

  test('its touch heard before its pointer: paired all the same', () {
    guard.touchStart([(id: 1, x: 100, y: 200)]);
    guard.pointerDown(7, 'touch', 100, 200);
    guard.touchEnd([1], remaining: 1); // another finger still down elsewhere
    later.elapse();
    expect(cancelled, [7]);
  });

  test('the same pointer id down again within the grace: the new touch is not ended', () {
    down(7, 1, 100, 200);
    guard.touchEnd([1], remaining: 0); // ended, its pointerup lost
    guard.pointerCancel(7, 'touch'); // the browser's own end after all
    down(7, 2, 120, 220); // a new finger, the id given again
    later.elapse();
    expect(cancelled, isEmpty);
    expect(guard.openPointers, 1);
  });

  test('a mouse or a pen is not a touch: never looked at', () {
    guard.pointerDown(1, 'mouse', 10, 10);
    guard.pointerDown(2, 'pen', 20, 20);
    guard.touchEnd([], remaining: 0);
    later.elapse();
    expect(cancelled, isEmpty);
    expect(guard.pointerDowns, 0);
  });

  test('what was heard and done is counted, each cancel with its reason', () {
    down(7, 1, 100, 200);
    guard.pointerUp(7, 'touch');
    guard.touchEnd([1], remaining: 0);
    down(8, 2, 100, 200);
    guard.touchEnd([2], remaining: 0, cancelled: true); // touchcancel
    later.elapse();
    expect(
      (guard.touchStarts, guard.touchEnds, guard.touchCancels, guard.pointerDowns, guard.pointerUps),
      (2, 1, 1, 2, 1),
    );
    expect([for (final c in guard.cancels) (c.pointerId, c.reason)], [(8, 'touch_ended_without_pointer_end')]);
  });
}
