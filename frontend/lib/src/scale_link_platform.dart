// The scale's wire where the app runs (ADR-106): a browser's serial port on
// the web, none elsewhere.
export 'scale_link_stub.dart' if (dart.library.js_interop) 'scale_link_web.dart';
