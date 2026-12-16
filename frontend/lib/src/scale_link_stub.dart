// No serial port outside a browser (ADR-106): the scale is said unreachable.
import 'dart:async';

import '../services/scale/scale_link.dart';

ScaleLink createScaleLink() => _NoScaleLink();

class _NoScaleLink implements ScaleLink {
  @override
  bool get supported => false;

  @override
  Future<void> open(ScalePortSettings settings, {required bool choose}) async =>
      throw const ScaleOpenException(ScaleOpenFailure.none);

  @override
  Stream<String> get chunks => const Stream.empty();

  @override
  Future<void> write(String text) async {}

  @override
  Stream<void> get plugged => const Stream.empty();

  @override
  Future<void> close() async {}
}
