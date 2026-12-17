// «تحليل القطع والمخزون» (the owner, 18 Dec 2026, approving the design): the
// showroom's categories at a glance, each figure its report's on the row's
// category -- the server's figures, the days they read said above them; on a
// phone the table is cards; another pace asks again; the gold with no piece
// in its parts; and it is the first section of the reports' centre.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/screens/reports/pieces_summary_screen.dart';
import 'package:frontend/screens/reports/sales_analysis_report_screen.dart';
import 'package:frontend/theme/app_theme.dart';

Map<String, dynamic> _summary(int pace) => {
      'id': 'pieces_summary', 'title': 'تحليل القطع والمخزون', 'basis': 'posted_entries',
      'period': {'start': '2026-09-19', 'end': '2026-12-17'},
      'columns': [
        {'key': 'category', 'label': 'التصنيف', 'kind': 'text'},
        {'key': 'pieces', 'label': 'القطع', 'kind': 'count'},
        {'key': 'weight', 'label': 'الوزن في المعروض', 'kind': 'grams'},
        {'key': 'sold_30', 'label': 'بِيع 30 يومًا', 'kind': 'grams'},
        {'key': 'sold_pace', 'label': 'بِيع $pace يومًا', 'kind': 'grams'},
        {'key': 'cover', 'label': 'يكفي (يوم)', 'kind': 'count'},
        {'key': 'state', 'label': 'الحال', 'kind': 'text'},
        {'key': 'slow', 'label': 'راكدة +90 يومًا', 'kind': 'count'},
        {'key': 'last', 'label': 'آخر بيع', 'kind': 'date'},
      ],
      'rows': [
        {'category_id': 12, 'category': 'بنجرة ذهب 21', 'pieces': 901, 'weight': 5526.41, 'sold_30': 1357.17,
         'sold_pace': 3372.94, 'cover': 147, 'state': 'مناسب', 'slow': 0, 'last': '2026-12-16'},
        {'category_id': 40, 'category': 'سبايك ذهب عيار 24', 'pieces': 37, 'weight': 448.8, 'sold_30': 195.6,
         'sold_pace': 919.45, 'cover': 44, 'state': 'قليل', 'slow': 0, 'last': '2026-12-13'},
      ],
      'totals': {'pieces': 938, 'weight': 5975.21, 'sold_30': 1552.77, 'sold_pace': 4292.39, 'slow': 0,
                 'short': 1, 'run_out': 0, 'a_year': 0, 'none_sold': 0,
                 'from_30': '2026-11-18', 'from_pace': '2026-09-19'},
      'checks': [], 'read_at': '2026-12-17T23:00:00',
    };

Map<String, dynamic> get _uncoded => {
      'id': 'uncoded_gold', 'title': 'ذهب المعروض بلا رقم قطعة', 'basis': 'posted_entries',
      'period': {'start': null, 'end': '2026-12-17'},
      'columns': [
        {'key': 'place', 'label': 'المكان', 'kind': 'text'},
        {'key': 'karat', 'label': 'العيار', 'kind': 'count'},
        {'key': 'books', 'label': 'رصيد الدفاتر', 'kind': 'grams'},
        {'key': 'uncoded', 'label': 'بلا رقم', 'kind': 'grams'},
      ],
      'rows': [
        {'place': 'الذهب المعروض', 'karat': 21, 'books': 14113.68, 'coded': 12656.82, 'uncoded': 1456.86,
         'unclassified': 2.13, 'on_category': 1506.1, 'below_zero': -51.37,
         'on_category_by': [
           {'category': 'عقد ذهب 21', 'grams': 1178.59}, {'category': 'سلسال 21', 'grams': 270.47},
           {'category': 'بنجرة ذهب 21', 'grams': 55.34}, {'category': 'دبلة ذهب 21', 'grams': 1.7},
         ],
         'below_zero_by': [{'category': 'تعليقة ذهب 21', 'grams': -8.23}]},
      ],
      'totals': {'uncoded': 1456.86}, 'checks': [], 'read_at': '2026-12-17T23:00:00',
    };

class _Server extends ApiService {
  final asked = <String>[];
  bool fail = false;
  bool empty = false;

  @override
  Future<Map<String, dynamic>> getPiecesSummary({int pace = 90, int year = 365, int slowDays = 90}) async {
    asked.add('summary $pace $year $slowDays');
    if (fail) throw Exception('down');
    return empty ? (_summary(pace)..['rows'] = []) : _summary(pace);
  }

  @override
  Future<Map<String, dynamic>> getUncodedGold() async => empty ? (_uncoded..['rows'] = []) : _uncoded;

  @override
  Future<Map<String, dynamic>> getSalesAnalysis({
    String? startDate,
    String? endDate,
    String by = 'employee',
    bool compare = false,
    int? categoryId,
  }) async {
    asked.add('sales $startDate $endDate $by $categoryId');
    return {
      'id': 'sales_analysis', 'title': 'تحليل المبيعات', 'basis': 'documents',
      'period': {'start': startDate, 'end': endDate},
      'columns': [{'key': 'group', 'label': 'الموديل', 'kind': 'text'}],
      'rows': [{'group': 'بنجرة التاج'}], 'totals': <String, dynamic>{}, 'checks': [],
      'read_at': '2026-12-17T23:00:00',
    };
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<_Server> _open(WidgetTester tester, {double width = 1400, bool fail = false}) async {
  tester.view.physicalSize = Size(width, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final server = _Server()..fail = fail;
  await tester.pumpWidget(MaterialApp(
    theme: LightTheme.theme,
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: PiecesSummaryScreen(api: server, now: () => DateTime(2026, 12, 18)),
    ),
  ));
  await _settle(tester);
  return server;
}

void main() {
  testWidgets('the days it reads above it, its figures, the table; a sold figure opens the sales of its '
      'category by model in those days', (tester) async {
    final server = await _open(tester);
    expect(server.asked.single, 'summary 90 365 90');
    final when = find.byKey(const ValueKey('pieces-summary-when'));
    expect(find.descendant(of: when, matching: find.textContaining('30 يومًا')), findsOneWidget);
    expect(find.byKey(const ValueKey('pieces-summary-table')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('pieces-summary-short')), matching: find.textContaining('1')),
        findsWidgets);
    await tester.tap(find.byKey(const ValueKey('pieces-summary-12-sold_pace')));
    await _settle(tester);
    expect(find.byType(SalesAnalysisReportScreen), findsOneWidget);
    expect(server.asked.last, 'sales 2026-09-19 2026-12-17 model 12');
    expect(find.text('التصنيف: بنجرة ذهب 21'), findsOneWidget);
  });

  testWidgets('on a phone the table is cards, each figure a button', (tester) async {
    await _open(tester, width: 400);
    expect(find.byKey(const ValueKey('pieces-summary-table')), findsNothing);
    expect(find.byKey(const ValueKey('pieces-summary-card-12')), findsOneWidget);
    expect(find.byKey(const ValueKey('pieces-summary-12-cover')), findsOneWidget);
  });

  testWidgets('another pace asks again', (tester) async {
    final server = await _open(tester);
    await tester.tap(find.text('إيقاع 30 يومًا'));
    await _settle(tester);
    expect(server.asked.last, 'summary 30 365 90');
  });

  // the owner, 18 Dec 2026: «مما يتكون الذهب المعروض بلا رقم قطعه غير ظاهر» --
  // its figure opens its parts, each karat a card, every category named
  testWidgets('the gold with no piece: its figure opens its parts, every category named', (tester) async {
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('pieces-summary-uncoded-figure')));
    await _settle(tester);
    final card = find.byKey(const ValueKey('pieces-summary-uncoded-21'));
    expect(card.hitTestable(), findsOneWidget, reason: 'the figure scrolls to its parts');
    for (final words in ['بلا تصنيف', 'على تصنيف ولا قطعة له', 'سالب', 'عقد ذهب 21', 'دبلة ذهب 21', 'تعليقة ذهب 21']) {
      expect(find.descendant(of: card, matching: find.text(words)), findsOneWidget, reason: words);
    }
  });

  testWidgets('the server down: said, and asked again', (tester) async {
    final server = await _open(tester, fail: true);
    expect(find.textContaining('تعذّر تحميل تحليل القطع والمخزون'), findsOneWidget);
    server.fail = false;
    await tester.tap(find.text('إعادة المحاولة'));
    await _settle(tester);
    expect(server.asked.length, 2);
    expect(find.byKey(const ValueKey('pieces-summary-table')), findsOneWidget);
  });

  testWidgets('nothing in the showroom yet: said, no empty table', (tester) async {
    final server = _Server()..empty = true;
    tester.view.physicalSize = const Size(1400, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: LightTheme.theme,
      home: Directionality(textDirection: TextDirection.rtl, child: PiecesSummaryScreen(api: server)),
    ));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('لا تصنيفات في المعروض بعد'), findsOneWidget);
    expect(find.text('لا ذهب في المعروض بلا رقم قطعة'), findsOneWidget);
  });
}
