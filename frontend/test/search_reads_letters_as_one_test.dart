// Every search reads letters as one (the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف» -- «هل طبق
// البحث بتوحيد الحرف في جميع حقول البحث بالنظام»): 23 screens and pickers compared the letters as typed,
// so «بنجره» missed «بنجرة», «اساور» missed «أساور». A search compares through searchMatches or
// normalizeForSearch (lib/utils/arabic_search.dart); a comparison of the text as typed is refused here:
//
// 1. `.toLowerCase().contains(` -- the search as typed -- nowhere, but the lines listed below, which are
//    not a search (each with its reason);
// 2. `.contains(q)`, `.contains(query)`... -- a query compared -- only in a file that reads it through
//    normalizeForSearch or searchMatches;
// 3. a name made of `.toLowerCase()` then given to `.contains(...)` -- the same comparison on two lines,
//    as the sale's items dialog wrote it and (1) did not see (the owner, 9 Dec 2026: «ديالوج قائمة الاصناف»).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Not a search: what each compares, and why it stays as it is.
const _notASearch = <String, String>{
  "type.contains('قبض') || type.contains('rv') || type.toLowerCase().contains('receipt')":
      'a voucher\'s kind read from its type, not a search typed',
};

final _asTyped = RegExp(r'\.toLowerCase\(\)\s*\.contains\(');
final _queryCompared = RegExp(r'\.contains\((q|query|searchTerm|normalizedQuery|nl|part|text|term|needle)\)');
final _lowered = RegExp(r'(?:final|var|String\??)\s+(\w+)\s*=\s*[^;]*\.toLowerCase\(\)\s*;');

void main() {
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  test('no search compares the text as typed', () {
    final found = <String>[];
    for (final f in files) {
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (!_asTyped.hasMatch(line)) continue;
        if (_notASearch.keys.any(line.contains)) continue;
        found.add('${f.path}:${i + 1}: ${line.trim()}');
      }
    }
    expect(found, isEmpty, reason: 'compare through searchMatches or normalizeForSearch:\n${found.join('\n')}');
  });

  test('a query is compared only where it is read as one', () {
    final found = <String>[];
    for (final f in files) {
      final text = f.readAsStringSync();
      if (!_queryCompared.hasMatch(text)) continue;
      if (text.contains('normalizeForSearch(') || text.contains('searchMatches(')) continue;
      found.add(f.path);
    }
    expect(found, isEmpty, reason: 'these compare a query as typed:\n${found.join('\n')}');
  });

  test('no name made lower-case is searched in', () {
    final found = <String>[];
    for (final f in files) {
      final lines = f.readAsLinesSync();
      final text = lines.join('\n');
      for (final name in {for (final m in _lowered.allMatches(text)) m.group(1)!}) {
        final searched = RegExp(r'\.contains\(\s*' + RegExp.escape(name) + r'\s*\)');
        for (var i = 0; i < lines.length; i++) {
          if (searched.hasMatch(lines[i]) && !_notASearch.keys.any(lines[i].contains)) {
            found.add('${f.path}:${i + 1}: ${lines[i].trim()}');
          }
        }
      }
    }
    expect(found, isEmpty, reason: 'compare through searchMatches or normalizeForSearch:\n${found.join('\n')}');
  });
}
