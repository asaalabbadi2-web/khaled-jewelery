/// The wire to the scale (ADR-106): a serial port the browser opens (Web
/// Serial). One interface, its browser implementation in
/// `src/scale_link_web.dart`, none elsewhere -- and a fake in the tests.
library;

import 'dart:async';

/// The port's settings: the scale's own, set in its menu and written in the
/// system's settings to match (a policy, ADR-106). Web Serial knows no
/// software handshake: the scale's is set to none.
class ScalePortSettings {
  const ScalePortSettings({
    this.baudRate = 9600,
    this.dataBits = 8,
    this.parity = 'none',
    this.stopBits = 1,
    this.flowControl = 'none',
  });

  final int baudRate;
  final int dataBits;
  final String parity; // none, even, odd
  final int stopBits;
  final String flowControl; // none, hardware

  static const bauds = [1200, 2400, 4800, 9600, 19200, 38400];
  static const parities = ['none', 'even', 'odd'];
  static const flows = ['none', 'hardware'];

  /// From the system's settings (scale_baud_rate, scale_frame «8N1», scale_flow_control), their
  /// defaults where none is written. The server checks them (services/scale.py).
  factory ScalePortSettings.fromSettings(Map<String, dynamic>? s) {
    final frame = '${s?['scale_frame'] ?? '8N1'}'.toUpperCase();
    final ok = RegExp(r'^[78][NEO][12]$').hasMatch(frame);
    return ScalePortSettings(
      baudRate: (s?['scale_baud_rate'] as num?)?.toInt() ?? 9600,
      dataBits: ok ? int.parse(frame[0]) : 8,
      parity: ok ? const {'N': 'none', 'E': 'even', 'O': 'odd'}[frame[1]]! : 'none',
      stopBits: ok ? int.parse(frame[2]) : 1,
      flowControl: (s?['scale_flow_control'] as String?) ?? 'none',
    );
  }

  /// «8N1»: data bits, parity, stop bits.
  String get frame => '$dataBits${parity[0].toUpperCase()}$stopBits';

  @override
  String toString() => '$baudRate · $frame · ${flowControl == 'none' ? 'بلا تحكم بالتدفق' : 'تحكم بالأسلاك'}';
}

/// Why a port did not open.
enum ScaleOpenFailure { cancelled, none, busy, failed }

class ScaleOpenException implements Exception {
  const ScaleOpenException(this.failure, [this.detail]);
  final ScaleOpenFailure failure;
  final String? detail;
}

abstract class ScaleLink {
  /// The browser can reach a serial port here: Web Serial, on a secure page
  /// (https, or localhost on the scale's own computer).
  bool get supported;

  /// Opens the port: [choose] asks the user to pick it (a press is needed);
  /// otherwise the one picked before on this computer, if any.
  /// Throws [ScaleOpenException].
  Future<void> open(ScalePortSettings settings, {required bool choose});

  /// The text the scale sends, chunk by chunk, until the port closes.
  Stream<String> get chunks;

  Future<void> write(String text);

  /// A port picked before on this computer, plugged in again (Chrome's «connect» event): the app
  /// connects to it by itself.
  Stream<void> get plugged;

  /// Closes the port -- always safe: a port already closed, or never opened, is left so.
  Future<void> close();
}
