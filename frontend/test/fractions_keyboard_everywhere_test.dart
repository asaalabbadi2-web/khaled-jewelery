// A number that carries a fraction is typed with it on a phone, in every
// screen (the owner, 13 Dec 2026: «الفاصله في اوزان السطر والمبالغ في الشاشات
// الصغيره لسندات غير مدعومه» -- then «أصلح الحقول التسعة»). TextInputType.number
// is digits only on a phone: no «.» nor «٫». A text field opening it is
// refused when the field itself says it carries a fraction -- it reads a
// double, its hint has decimals, or its label is an amount, a weight, a wage
// or a limit. A whole number by nature (a quantity, a count, a phone, a tax
// number, a PIN) keeps the digits keyboard.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _digitsKeyboard = RegExp(r'TextInputType\.number\b(?!WithOptions)');
final _carriesAFraction = RegExp(
    r"readTypedNumber|double\.tryParse|double\.parse|hintText:\s*'0\.0|"
    r"labelText:[^\n]*(المبلغ|مبلغ|الوزن|وزن|جرام|الأجرة|أجرة|ريال|حد التحذير|السعر|سعر|قيمة)");

/// The text field (TextField / TextFormField) a line sits in: from its opening
/// to its closing parenthesis.
String _fieldAround(String text, int offset) {
  final open = RegExp(r'\b(TextField|TextFormField)\(');
  Match? start;
  for (final m in open.allMatches(text.substring(0, offset))) {
    start = m;
  }
  if (start == null) return '';
  var depth = 0;
  for (var i = start.end - 1; i < text.length; i++) {
    final c = text[i];
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth == 0) return text.substring(start.start, i + 1);
    }
  }
  return '';
}

List<String> fractionsOnADigitsKeyboard(Directory root) {
  final found = <String>[];
  for (final f in root.listSync(recursive: true).whereType<File>()) {
    if (!f.path.endsWith('.dart')) continue;
    final text = f.readAsStringSync();
    for (final m in _digitsKeyboard.allMatches(text)) {
      final field = _fieldAround(text, m.start);
      if (field.isEmpty || !field.contains(m.group(0)!)) continue;
      // a conditional keyboard (`a ? TextInputType.number : ...`) says its own case
      final line = text.substring(text.lastIndexOf('\n', m.start) + 1, text.indexOf('\n', m.start));
      if (line.contains('?')) continue;
      final rest = field.replaceAll(RegExp(r'int\.tryParse\([^)]*\)'), '');
      if (_carriesAFraction.hasMatch(rest)) {
        found.add('${f.path}:${'\n'.allMatches(text.substring(0, m.start)).length + 1}');
      }
    }
  }
  return found;
}

void main() {
  test('no field that carries a fraction opens a digits-only keyboard', () {
    final found = fractionsOnADigitsKeyboard(Directory('lib'));
    expect(found, isEmpty,
        reason: 'TextInputType.numberWithOptions(decimal: true) -- digits only on a phone:\n${found.join('\n')}');
  });
}
