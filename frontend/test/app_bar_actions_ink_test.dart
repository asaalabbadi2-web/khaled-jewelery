// A text or outlined button in an app bar wears the bar's ink (the owner, 30
// Nov 2026: «اضافة موديل في الوضع الفاتح غير ظاهره»). A text button's colour
// is the theme's primary -- the light bar's own gold -- so on the bar it is
// gold on gold: «موديل جديد», «نظام جديد» and two more were unseen in the
// light theme, while five other screens had each found it alone. The law: an
// app bar's text or outlined action names its foreground; `appBarInk` is the one.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Each text or outlined button inside an `AppBar(... actions: [...])` with no foreground of its own.
List<String> unseenAppBarButtons(String root) {
  final found = <String>[];
  for (final file in Directory(root).listSync(recursive: true).whereType<File>()) {
    if (!file.path.endsWith('.dart')) continue;
    final s = file.readAsStringSync();
    for (final m in RegExp(r'AppBar\(').allMatches(s)) {
      var depth = 1, j = m.end;
      while (depth > 0 && j < s.length) {
        if (s[j] == '(') depth++;
        if (s[j] == ')') depth--;
        j++;
      }
      final bar = s.substring(m.end, j);
      final at = bar.indexOf('actions:');
      if (at < 0) continue;
      final actions = bar.substring(at);
      for (final b in RegExp(r'\b(TextButton|OutlinedButton)(\.icon)?\(').allMatches(actions)) {
        var d = 1, k = b.end;
        while (d > 0 && k < actions.length) {
          if (actions[k] == '(') d++;
          if (actions[k] == ')') d--;
          k++;
        }
        final button = actions.substring(b.start, k);
        if (!button.contains('foregroundColor') && !button.contains('appBarInk')) {
          final line = '\n'.allMatches(s.substring(0, m.end + at + b.start)).length + 1;
          found.add('${file.path}:$line');
        }
      }
    }
  }
  return found;
}

void main() {
  test('every text or outlined button in an app bar wears the bar\'s ink', () {
    expect(unseenAppBarButtons('lib'), isEmpty);
  });

  test('the scan finds one: a button with no ink of its own', () {
    final dir = Directory.systemTemp.createTempSync('ink');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/a.dart').writeAsStringSync(
        "AppBar(title: Text('x'), actions: [TextButton.icon(onPressed: f, icon: i, label: l)])");
    File('${dir.path}/b.dart').writeAsStringSync(
        "AppBar(actions: [TextButton(style: appBarInk(context), onPressed: f, child: c)])");
    expect(unseenAppBarButtons(dir.path), ['${dir.path}/a.dart:1']);
  });
}
