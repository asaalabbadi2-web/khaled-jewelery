// The scale's wire in the browser (ADR-106): Web Serial. Chrome opens a serial
// port only on a secure page -- https, or http://localhost on the scale's own
// computer -- and only one the user picked once on that computer.
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import '../services/scale/scale_link.dart';

ScaleLink createScaleLink() => _WebSerialLink();

extension type _Serial._(JSObject _) implements JSObject {
  external JSPromise<JSArray<_SerialPort>> getPorts();
  external JSPromise<_SerialPort> requestPort();
}

extension type _SerialPort._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> open(JSObject options);
  external JSPromise<JSAny?> close();
  external web.ReadableStream? get readable;
  external web.WritableStream? get writable;
}

class _WebSerialLink implements ScaleLink {
  _Serial? get _serial {
    final navigator = web.window.navigator as JSObject;
    if (!navigator.has('serial')) return null;
    return navigator['serial'] as _Serial?;
  }

  @override
  bool get supported => web.window.isSecureContext && _serial != null;

  _SerialPort? _port;
  web.ReadableStreamDefaultReader? _reader;
  StreamController<String>? _out;

  @override
  Stream<String> get chunks => _out?.stream ?? const Stream.empty();

  /// Chrome's «connect»: a port this page was granted, plugged in again.
  StreamController<void>? _plugged;

  @override
  Stream<void> get plugged {
    final made = _plugged;
    if (made != null) return made.stream;
    final ctrl = _plugged = StreamController<void>.broadcast();
    final serial = _serial;
    if (serial != null) {
      (serial as web.EventTarget).addEventListener('connect', ((web.Event _) => ctrl.add(null)).toJS);
    }
    return ctrl.stream;
  }

  @override
  Future<void> open(ScalePortSettings settings, {required bool choose}) async {
    final serial = _serial;
    if (serial == null) throw const ScaleOpenException(ScaleOpenFailure.none);
    // a port of ours left open is refused by Chrome (InvalidStateError): closed first, always
    await close();
    _SerialPort port;
    try {
      if (choose) {
        port = await serial.requestPort().toDart;
      } else {
        final ports = (await serial.getPorts().toDart).toDart;
        if (ports.isEmpty) throw const ScaleOpenException(ScaleOpenFailure.none);
        port = ports.first;
      }
    } on ScaleOpenException {
      rethrow;
    } catch (e) {
      // the picker closed with no port chosen
      throw const ScaleOpenException(ScaleOpenFailure.cancelled);
    }
    final options = JSObject()
      ..['baudRate'] = settings.baudRate.toJS
      ..['dataBits'] = settings.dataBits.toJS
      ..['stopBits'] = settings.stopBits.toJS
      ..['parity'] = settings.parity.toJS
      ..['flowControl'] = settings.flowControl.toJS;
    try {
      await port.open(options).toDart;
    } catch (e) {
      var said = e.toString();
      if (said.contains('InvalidStateError')) {
        // this port object open still -- from this page: closed, and opened once more
        try {
          await port.close().toDart;
          await port.open(options).toDart;
          said = '';
        } catch (again) {
          said = again.toString();
        }
      }
      if (said.isNotEmpty) {
        // held by another program or tab (NetworkError), or open still
        final busy = said.contains('InvalidStateError') || said.contains('NetworkError');
        throw ScaleOpenException(busy ? ScaleOpenFailure.busy : ScaleOpenFailure.failed, said);
      }
    }
    _port = port;
    final out = _out = StreamController<String>.broadcast();
    unawaited(_read(port, out));
  }

  /// Reads until the port is closed or gone. A read error the port lives through (a framing, parity,
  /// overrun or break error) gives the port a new readable: read on from it -- never taken for the cable
  /// pulled (the owner, 16 Dec 2026: the connection lost and hard to get back). The cable pulled leaves
  /// no readable: the stream ends.
  Future<void> _read(_SerialPort port, StreamController<String> out) async {
    final decoder = web.TextDecoder();
    var errorsInRow = 0;
    try {
      while (identical(_port, port) && errorsInRow < _errorsKept) {
        final readable = port.readable;
        if (readable == null) break;
        final reader = _reader = readable.getReader() as web.ReadableStreamDefaultReader;
        try {
          while (true) {
            final result = await reader.read().toDart;
            if (result.done) break;
            final value = result.value;
            if (value != null) {
              errorsInRow = 0;
              out.add(decoder.decode(value as JSObject, web.TextDecodeOptions(stream: true)));
            }
          }
          break; // done: closed by us (close) -- not an error
        } catch (_) {
          errorsInRow++;
        } finally {
          try {
            reader.releaseLock();
          } catch (_) {}
        }
      }
    } finally {
      if (!out.isClosed) await out.close();
    }
  }

  /// Read errors in a row, with nothing read between, before the reading is given up.
  static const _errorsKept = 5;

  @override
  Future<void> write(String text) async {
    final writable = _port?.writable;
    if (writable == null) return;
    final writer = writable.getWriter();
    try {
      await writer.write(web.TextEncoder().encode(text)).toDart;
    } finally {
      writer.releaseLock();
    }
  }

  @override
  Future<void> close() async {
    // the port let go first: the reading loop sees it and stops (_read)
    final port = _port;
    _port = null;
    final reader = _reader;
    _reader = null;
    try {
      await reader?.cancel().toDart;
    } catch (_) {}
    try {
      await port?.close().toDart;
    } catch (_) {}
    final out = _out;
    if (out != null && !out.isClosed) await out.close();
  }
}
