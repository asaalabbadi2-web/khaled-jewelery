// A voucher's amounts and weights are typed with their fraction on a phone
// (the owner, 13 Dec 2026: «الفاصله في اوزان السطر والمبالغ في الشاشات الصغيره
// لسندات غير مدعومه»). `TextInputType.number` is a digits-only keyboard on a
// phone (inputmode=numeric on the web): no «.» nor «٫» to type 2.5 with. A
// number field of the voucher screen opens the keyboard with its decimal key
// -- but the ones that are digits by nature, named here with their reason.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/voucher_screen_harness.dart';

/// Digits by nature: the key near the field, and why.
const _digitsOnly = <String, String>{
  'expense-vat-tax-number': 'a VAT number is fifteen digits, no fraction',
};

void main() {
  setUpAll(loadCairo);

  test('no number field of the voucher screen opens a keyboard without its decimal key, '
      'but the ones digits by nature', () {
    final lines = File('lib/screens/add_voucher_screen.dart').readAsLinesSync();
    final found = <String>[];
    for (var i = 0; i < lines.length; i++) {
      if (!RegExp(r'TextInputType\.number\b(?!WithOptions)').hasMatch(lines[i])) continue;
      final near = lines.sublist(i < 25 ? 0 : i - 25, i).join('\n');
      if (_digitsOnly.keys.any(near.contains)) continue;
      found.add('add_voucher_screen.dart:${i + 1}  ${lines[i].trim()}');
    }
    expect(found, isEmpty,
        reason: 'a digits-only keyboard on a phone -- TextInputType.numberWithOptions(decimal: true):\n'
            '${found.join('\n')}');
  });

  testWidgets('a cash line\'s amount on a phone offers the decimal key', (tester) async {
    await openVoucher(tester, size: const Size(390, 844));
    final field = tester.widget<TextField>(
        find.descendant(of: find.byKey(const ValueKey('cash-amount-0')), matching: find.byType(TextField)).first);
    expect(field.keyboardType, const TextInputType.numberWithOptions(decimal: true));
  });
}
