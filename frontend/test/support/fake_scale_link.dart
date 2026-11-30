// A scale on a fake wire (ADR-106): what the screens send is recorded; what
// the scale says is pushed by the test, chunk by chunk, as a port gives it.

import 'dart:async';

import 'package:frontend/services/scale/scale_link.dart';

class FakeScaleLink implements ScaleLink {
  FakeScaleLink({this.supported = true, this.granted = true});

  @override
  final bool supported;

  /// A port picked before on this computer: opened with no question.
  bool granted;

  /// The next open fails so.
  ScaleOpenFailure? failNext;

  final written = <String>[];
  final opened = <(ScalePortSettings, bool)>[];
  var _out = StreamController<String>.broadcast();
  bool isOpen = false;

  /// Answers the scale gives to a command, at once.
  final replies = <String, String>{'I2\r\n': 'I2 A "JE3002GE        3200.0 g"\r\n'};

  @override
  Future<void> open(ScalePortSettings settings, {required bool choose}) async {
    opened.add((settings, choose));
    final fail = failNext;
    failNext = null;
    if (fail != null) throw ScaleOpenException(fail);
    if (!choose && !granted) throw const ScaleOpenException(ScaleOpenFailure.none);
    granted = true;
    if (_out.isClosed) _out = StreamController<String>.broadcast();
    isOpen = true;
  }

  @override
  Stream<String> get chunks => _out.stream;

  @override
  Future<void> write(String text) async {
    written.add(text);
    final reply = replies[text];
    if (reply != null) scheduleMicrotask(() => say(reply));
  }

  /// The scale sends [text].
  void say(String text) {
    if (isOpen) _out.add(text);
  }

  /// The scale's live reading: a weight, stable or moving.
  void weighs(double grams, {bool stable = true}) =>
      say('S ${stable ? 'S' : 'D'} ${grams.toStringAsFixed(2).padLeft(10)} g\r\n');

  /// The cable pulled: the port's stream ends.
  Future<void> unplug() async {
    isOpen = false;
    await _out.close();
  }

  @override
  Future<void> close() async {
    isOpen = false;
    if (!_out.isClosed) await _out.close();
  }
}
