/// A weight field fed by the scale (ADR-106): the one rule the coding station
/// and a scrap purchase's entry row both follow -- a piece taken once its
/// weight is stable, the next after the pan was empty again; a weight typed by
/// hand never overwritten; where the field's weight came from kept ('scale' or
/// 'typed') to be sent with it.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import 'mt_sics.dart';
import 'scale_service.dart';

class ScaleField {
  ScaleField({required this.scale, required this.controller, required this.onTaken});

  /// The app's scale, or none: the field is then typed as before.
  final ScaleService? scale;
  final TextEditingController controller;

  /// Called after the scale wrote the field: the screen redraws, asks, focuses.
  final VoidCallback onTaken;

  ScaleCapture _capture = ScaleCapture();
  StreamSubscription<ScaleAnswer>? _sub;

  /// Taking from the scale only while this says so (a line open, nothing saving).
  bool Function() accepts = () => true;

  /// Where the field's weight came from: 'scale', 'typed', or null while empty.
  String? source;

  void start() {
    _sub ??= scale?.answers.listen(_said);
  }

  void _said(ScaleAnswer answer) {
    if (answer is! ScaleWeight) return;
    if (!accepts()) {
      // an empty pan is seen whether the screen takes a weight or not (the owner, 14 Dec 2026, the sale:
      // the earrings put on before their category is chosen) -- nothing is taken while it does not
      if (answer.grams < ScaleCapture.empty) _capture.feed(answer);
      return;
    }
    final grams = _capture.feed(answer);
    if (grams == null) return;
    if (controller.text.trim().isNotEmpty && source != 'scale') return; // the hand's stays
    take(grams);
  }

  /// The scale's grams written in the field -- taken by itself, or by «خذ الوزن».
  void take(double grams) {
    controller.text = grams.toStringAsFixed(2);
    source = 'scale';
    onTaken();
  }

  /// The field changed by hand: typed -- a scale's figure edited is the hand's.
  void typed(String text) => source = text.trim().isEmpty ? null : 'typed';

  /// What to send: the field's source, «typed» when the hand wrote it.
  String get sent => source ?? 'typed';

  /// The field emptied after a save: the piece on the pan is still not taken again.
  void saved() => source = null;

  /// Another line or entry: its first piece only after the pan was seen empty.
  void restart() {
    _capture = ScaleCapture();
    source = null;
  }

  /// A stable weight on the pan now, to take by hand (a piece already there).
  double? get takeable {
    final w = scale?.weight;
    return w != null && w.held && w.grams >= ScaleCapture.empty ? w.grams : null;
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
  }
}
