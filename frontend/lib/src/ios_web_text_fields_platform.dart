// The text fields on the iPhone's browser are Flutter's alone (ADR-108): settled on the web, nowhere else.
export 'ios_web_text_fields_stub.dart' if (dart.library.js_interop) 'ios_web_text_fields_web.dart';
