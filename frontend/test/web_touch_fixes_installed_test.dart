// The web's touch fixes are set once, before the app (ADR-108; the owner's third condition: «لا يضيف
// مستمعين متكررين عند التنقل بين الشاشات أو إعادة بناء التطبيق»): main() settles the iPhone's text
// fields and installs the guard before runApp, and nothing else in lib/ does -- not a screen, not a
// widget's build, so no route or rebuild adds a listener or a rule. Their web sides are tested in a
// browser (test/web/); elsewhere they are nothing.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final main = File('lib/main.dart').readAsStringSync();

  for (final call in ['await settleIosWebTextFields();', 'installPointerEndGuard();']) {
    test('main() calls $call before runApp', () {
      final at = main.indexOf(call);
      expect(at, greaterThan(0), reason: 'main() sets it');
      expect(at, lessThan(main.indexOf('runApp(')), reason: 'before the app, once');
    });
  }

  test('nothing else sets them, and nothing else listens to the window\'s touches', () {
    final found = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final path = f.path.replaceAll(r'\', '/');
      if (path.startsWith('lib/src/pointer_end_guard_') || path.startsWith('lib/src/ios_web_text_fields_')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i];
        if (l.trimLeft().startsWith('//')) continue;
        final sets = (l.contains('installPointerEndGuard(') || l.contains('settleIosWebTextFields(')) &&
            path != 'lib/main.dart';
        final listens = RegExp(r"""addEventListener\(\s*['"](touch(start|end|cancel)|pointer(up|cancel))""").hasMatch(l);
        final context = l.contains('BrowserContextMenu.');
        if (sets || listens || context) found.add('$path:${i + 1}: ${l.trim()}');
      }
    }
    expect(found, isEmpty, reason: 'set once, by main():\n${found.join('\n')}');
  });
}
