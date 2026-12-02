// A finger lifted ends its touch (ADR-108): the guard listens to the browser on the web, nowhere else.
export 'pointer_end_guard_stub.dart' if (dart.library.js_interop) 'pointer_end_guard_web.dart';
