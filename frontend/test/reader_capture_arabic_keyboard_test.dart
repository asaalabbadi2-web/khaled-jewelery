// A reader on an Arabic keyboard (the owner, 5 Dec 2026, a 2D reader on the shop's computer: «عندما تكون
// اللغه والارقام عربية تكتب عربية ولا يتعرف عليها النظام»). A handheld reader types keys, and the
// keyboard's language says what they write: «KJ-000005» comes as «،ـ-٠٠٠٠٠٥» (Shift+K, Shift+J, Arabic
// digits) or «نت-000005» (k, j). What a value is is said in ReaderCapture alone, so every field the
// reader types into -- the sale's, the scrap purchase's, the station's, the count's -- reads it as its keys.

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/widgets/reader_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a printed code typed on an Arabic keyboard is the code', () {
    expect(ReaderCapture.printedCodesIn('،ـ-٠٠٠٠٠٥'), ['KJ-000005']);
    expect(ReaderCapture.printedCodesIn('نت-000005'), ['KJ-000005']);
    expect(ReaderCapture.printedCodesIn('KJ-۰۰۰۰۰۵'), ['KJ-000005'], reason: 'Persian digits too');
    expect(ReaderCapture.isPrintedCode('،ـ-٠٠٠٠٢٢'), isTrue);
    expect(ReaderCapture.isPrintedCode('KJ-000022'), isTrue, reason: 'Latin as before');
  });

  test('a name is not a code: Arabic words read as written', () {
    expect(ReaderCapture.printedCodesIn('خاتم نت'), isEmpty);
    expect(ReaderCapture.isPrintedCode('نت'), isFalse);
  });

  test('a field the reader types into takes the code, its rest as typed', () {
    final taken = <String>[];
    final capture = ReaderCapture(
      onEvents: (events) => taken.addAll([for (final e in events) e.value ?? '']),
      elapsed: () => 0,
      clearAfterRead: true,
    );
    capture.typed('،ـ-٠٠٠٠٠٥ ن');
    expect(taken, ['KJ-000005']);
    expect(capture.field.text, 'ن', reason: 'what follows the code kept as it was typed');
    capture.dispose();
  });

  // a stand's label (ADR-114 س3; the owner, 14 Dec 2026): «KJS-» on an Arabic keyboard -- Shift+S is «ٍ» on the
  // Windows layout, s is «س»
  test('a stand\'s code, typed on either keyboard, is the stand\'s -- a piece\'s number stays a piece\'s', () {
    for (final typed in ['KJS-000003', '،ـٍ-٠٠٠٠٠٣', 'نتس-000003', 'kjs-000003']) {
      expect(ReaderCapture.isStandCode(typed), isTrue, reason: typed);
      expect(ReaderCapture.labelCodesIn(typed), ['KJS-000003'], reason: typed);
      expect(ReaderCapture.isPrintedCode(typed), isFalse, reason: 'not a piece: $typed');
    }
    expect(ReaderCapture.labelCodesIn('KJ-000005KJS-000003،ـ-٠٠٠٠٠٧'), ['KJ-000005', 'KJS-000003', 'KJ-000007'],
        reason: 'in their order, a reader putting nothing between two');
    expect(ReaderCapture.isStandCode('KJS-00003'), isFalse, reason: 'six digits');
    expect(ReaderCapture.labelCodesIn('سلسال نتس'), isEmpty, reason: 'a name is not a code');
  });
}
