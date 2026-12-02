import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

/// The class Flutter's web engine gives the hidden field it types through (its
/// `HybridTextEditing.textEditingClass`). An engine that renames it leaves the rule below on nothing:
/// test/ios_web_text_fields_engine_test.dart reads the engine and goes red.
const String engineHiddenFieldClass = 'flt-text-editing';

/// The hidden field invisible to the iPhone as well as to the eye.
const String hiddenFieldRule = '.$engineHiddenFieldClass { opacity: 0 !important; }';

const String _styleId = 'ios-web-text-fields';

/// The iPhone's text fields are Flutter's alone (the owner, 2 Dec 2026: «كأنها طبقتين تحديد متراكبة»,
/// «مكبرين يظهرا ... مكبر ابل وآخر»; measured on his iPhone, iOS 18.7):
///
/// - each field Flutter draws has a hidden field of the browser's laid over it, transparent but visible
///   to iOS. iOS runs its own text tools on it -- its selection, its magnifier, its menu -- over
///   Flutter's, and in taking a touch for them it **drops the touch's end** (a third of the touches with a
///   field open: the screen held where it was pulled, a field deaf -- ADR-108). Made fully transparent
///   (opacity 0) iOS leaves it alone: on the owner's iPhone 141 touches began and 141 ended, the guard
///   cancelling none, one selection and one magnifier -- Flutter's;
/// - with it, iOS's copy/paste menu goes too: Flutter's own is shown instead.
///
/// On the iPhone's browser alone ([platform] iOS): a computer's browser and Android keep theirs. Once.
/// Done when the browser's menu is off (a message to the engine): main() waits for it.
Future<void> settleIosWebTextFields({TargetPlatform? platform}) async {
  if ((platform ?? defaultTargetPlatform) != TargetPlatform.iOS) return;
  if (web.document.getElementById(_styleId) != null) return; // settled already
  final style = web.document.createElement('style')
    ..id = _styleId
    ..textContent = hiddenFieldRule;
  web.document.head!.append(style);
  await BrowserContextMenu.disableContextMenu();
}
