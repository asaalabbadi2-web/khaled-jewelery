// The station's line card (the owner, 16 Dec 2026: «الأسطر متشابهة ويصعب مسحها بصرياً بسرعة»): its karat
// a mark of its own, its pieces and grams the figures, where it comes from, its state, and its failed labels
// shown only when there are some.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:frontend/widgets/station_line_card.dart';

Future<void> _show(WidgetTester tester, Map<String, dynamic> line, {VoidCallback? onTap}) =>
    tester.pumpWidget(MaterialApp(
      theme: LightTheme.theme,
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(body: StationLineCard(line: line, onTap: onTap ?? () {})),
      ),
    ));

String _text(WidgetTester tester, String key) => tester
    .widget<Text>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(Text), matchRoot: true).first)
    .data!
    .replaceAll(RegExp('[\u2066-\u2069]'), ''); // the direction marks isolateLatin puts round figures

void main() {
  testWidgets('a stock batch at work: karat, figures, whence, state, its failed labels', (tester) async {
    var opened = 0;
    await _show(tester, {
      'kind': 'stock', 'open_batch': true, 'karat': 21, 'category_name': 'عقد ذهب (ناعم)',
      'safe_name': 'الذهب المعروض', 'date': '2026-12-07', 'pieces': 98, 'pieces_weight': 180.41,
      'failed_labels': 2,
    }, onTap: () => opened++);
    expect(find.text('عقد ذهب (ناعم)'), findsOneWidget);
    expect(_text(tester, 'station-card-karat'), contains('21'));
    expect(_text(tester, 'station-card-pieces'), contains('98 قطعة'));
    expect(_text(tester, 'station-card-grams'), contains('180.41 جم'));
    expect(_text(tester, 'station-card-from'), contains('من المخزون · الذهب المعروض'));
    expect(_text(tester, 'station-card-state'), 'جارية');
    expect(_text(tester, 'station-card-failed'), contains('بطاقات فاشلة 2'));
    expect(find.byType(LinearProgressIndicator), findsNothing, reason: 'a batch has no weight to fill');
    await tester.tap(find.text('عقد ذهب (ناعم)'));
    expect(opened, 1, reason: 'the whole card opens the line');
  });

  testWidgets('a receipt line not begun: no failed badge, its progress and rest', (tester) async {
    await _show(tester, {
      'kind': 'receipt', 'open_batch': false, 'karat': 18, 'category_name': 'خواتم',
      'supplier_name': 'مورد', 'invoice_number': 'PUR-1', 'date': '2026-12-10', 'pieces': 0,
      'pieces_weight': 0, 'weight': 30, 'rest': 30, 'failed_labels': 0,
    });
    expect(_text(tester, 'station-card-state'), 'لم تبدأ');
    expect(find.byKey(const Key('station-card-failed')), findsNothing);
    expect(_text(tester, 'station-card-grams'), contains('0.00 من 30.00 جم'));
    expect(_text(tester, 'station-card-from'), contains('مورد · PUR-1'));
    expect(_text(tester, 'station-card-rest'), 'الباقي 30.00 جم');
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });
}
