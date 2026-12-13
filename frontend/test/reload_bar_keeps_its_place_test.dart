// A list's reloading bar keeps its place (the owner, 13 Dec 2026: «بحث القطع ياخذ الحروف حرف حرف ويفقد
// التركيز من الحقل»): «القطع» put `if (_loading) LinearProgressIndicator` at its list's head; a list matches
// its rows by their place, so each load moved the search field one place and built it anew -- its keyboard
// lost after the first letter. A bar shown while loading is AppReloadBar (lib/widgets/app_state_views.dart),
// whose place is always kept; a progress bar that comes and goes is refused here, in any screen -- but one
// of an if/else, shown in the place of what is not loaded yet: it moves nothing.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _comesAndGoes = RegExp(r'if\s*\([^()]*(?:\([^()]*\)[^()]*)*\)\s*(?:const\s+)?LinearProgressIndicator\s*\(');

/// The bar is one branch of an if/else -- in the place of what loads, not ahead of it.
bool _inPlaceOf(String text, Match m) {
  if (RegExp(r'else\s*$').hasMatch(text.substring(0, m.start))) return true;
  var depth = 1;
  var i = m.end;
  while (i < text.length && depth > 0) {
    if (text[i] == '(') depth++;
    if (text[i] == ')') depth--;
    i++;
  }
  return RegExp(r'^\s*else\b').hasMatch(text.substring(i));
}

void main() {
  test('the rule sees the bar that comes and goes, on one line or two', () {
    expect(_comesAndGoes.hasMatch('if (_loading) const LinearProgressIndicator(),'), isTrue);
    expect(_comesAndGoes.hasMatch('if (_isLoading)\n  const LinearProgressIndicator(minHeight: 2),'), isTrue);
    expect(_comesAndGoes.hasMatch('if (load.isBusy(x)) LinearProgressIndicator()'), isTrue);
    expect(_comesAndGoes.hasMatch('AppReloadBar(loading: _loading),'), isFalse);
    expect(_comesAndGoes.hasMatch('LinearProgressIndicator(value: done / all)'), isFalse);
    bool inPlace(String text) => _inPlaceOf(text, _comesAndGoes.firstMatch(text)!);
    expect(inPlace('if (loading)\n  const LinearProgressIndicator(minHeight: 2)\nelse\n  Dropdown(),'), isTrue);
    expect(inPlace('if (a) Text(x) else if (loading) LinearProgressIndicator(c: f(1)) else Text(y)'), isTrue);
    expect(inPlace('if (loading) const LinearProgressIndicator(),\n Field(),'), isFalse);
  });

  test('no screen shows a progress bar that comes and goes -- AppReloadBar keeps its place', () {
    final found = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final text = f.readAsStringSync();
      for (final m in _comesAndGoes.allMatches(text)) {
        if (_inPlaceOf(text, m)) continue;
        final line = '\n'.allMatches(text.substring(0, m.start)).length + 1;
        found.add('${f.path}:$line  ${m.group(0)!.replaceAll(RegExp(r'\s+'), ' ')}');
      }
    }
    expect(found, isEmpty,
        reason: 'a bar that comes and goes moves the rows under it and rebuilds them '
            '(a search field loses its keyboard) -- use AppReloadBar(loading: ...):\n${found.join('\n')}');
  });
}
