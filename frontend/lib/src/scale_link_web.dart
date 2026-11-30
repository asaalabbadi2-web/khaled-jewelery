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

  @override
  Future<void> open(ScalePortSettings settings, {required bool choose}) async {
    final serial = _serial;
    if (serial == null) throw const ScaleOpenException(ScaleOpenFailure.none);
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
      // a port already open (InvalidStateError) or held by another program (NetworkError)
      final said = e.toString();
      final busy = said.contains('InvalidStateError') || said.contains('NetworkError');
      throw ScaleOpenException(busy ? ScaleOpenFailure.busy : ScaleOpenFailure.failed, said);
    }
    _port = port;
    final out = _out = StreamController<String>.broadcast();
    unawaited(_read(port, out));
  }

  Future<void> _read(_SerialPort port, StreamController<String> out) async {
    final readable = port.readable;
    if (readable == null) return out.close();
    final reader = _reader = readable.getReader() as web.ReadableStreamDefaultReader;
    final decoder = web.TextDecoder();
    try {
      while (true) {
        final result = await reader.read().toDart;
        if (result.done) break;
        final value = result.value;
        if (value != null) {
          out.add(decoder.decode(value as JSObject, web.TextDecodeOptions(stream: true)));
        }
      }
    } catch (_) {
      // the cable pulled or the port closed: the stream ends
    } finally {
      try {
        reader.releaseLock();
      } catch (_) {}
      if (!out.isClosed) await out.close();
    }
  }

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
    final reader = _reader;
    _reader = null;
    try {
      await reader?.cancel().toDart;
    } catch (_) {}
    final port = _port;
    _port = null;
    try {
      await port?.close().toDart;
    } catch (_) {}
    final out = _out;
    if (out != null && !out.isClosed) await out.close();
  }
}
