// «القطع والمخزون» in the owner's dashboard (18 Dec 2026): a card only when
// something deserves a look -- a category short at the pace of its sales, or
// categories with more than a year's stock -- the server's states, drawn; a
// tap opens the summary; nothing to say, no card; the server down, said.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/screens/reports/pieces_summary_screen.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:frontend/widgets/pieces_alert_card.dart';

Map<String, dynamic> _summary(List<Map<String, dynamic>> rows, int aYear) => {
      'id': 'pieces_summary', 'title': 'تحليل القطع والمخزون', 'basis': 'posted_entries',
      'period': {'start': '2026-09-19', 'end': '2026-12-17'},
      'columns': [{'key': 'category', 'label': 'التصنيف', 'kind': 'text'}],
      'rows': rows,
      'totals': {'a_year': aYear, 'short': rows.where((r) => r['state'] == 'قليل').length,
                 'from_30': '2026-11-18', 'from_pace': '2026-09-19'},
      'checks': [], 'read_at': '2026-12-17T23:00:00',
    };

class _Server extends ApiService {
  _Server(this.answer);

  Map<String, dynamic>? answer;
  int asked = 0;

  @override
  Future<Map<String, dynamic>> getPiecesSummary({int pace = 90, int year = 365, int slowDays = 90}) async {
    asked++;
    if (answer == null) throw Exception('down');
    return answer!;
  }

  @override
  Future<Map<String, dynamic>> getUncodedGold() async => {
        'id': 'uncoded_gold', 'title': 'ذهب المعروض بلا رقم قطعة', 'basis': 'posted_entries',
        'period': {'start': null, 'end': '2026-12-17'}, 'columns': [], 'rows': [],
        'totals': {'uncoded': 0}, 'checks': [], 'read_at': '2026-12-17T23:00:00',
      };
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<_Server> _open(WidgetTester tester, Map<String, dynamic>? answer) async {
  final server = _Server(answer);
  await tester.pumpWidget(MaterialApp(
    theme: LightTheme.theme,
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: ListView(children: [PiecesAlertCard(api: server)])),
    ),
  ));
  await _settle(tester);
  return server;
}

final _bars = {'category_id': 40, 'category': 'سبايك ذهب عيار 24', 'cover': 44, 'state': 'قليل'};
final _bangles = {'category_id': 12, 'category': 'بنجرة ذهب 21', 'cover': 147, 'state': 'مناسب'};

void main() {
  testWidgets('a category short and the year\'s stock said; a tap opens the summary', (tester) async {
    await _open(tester, _summary([_bars, _bangles], 13));
    expect(find.byKey(const ValueKey('pieces-alert-short-40')), findsOneWidget);
    expect(find.textContaining('سبايك ذهب عيار 24 يكفي'), findsOneWidget);
    expect(find.byKey(const ValueKey('pieces-alert-short-12')), findsNothing, reason: 'enough is no alert');
    expect(find.byKey(const ValueKey('pieces-alert-a-year')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pieces-alert')));
    await _settle(tester);
    expect(find.byType(PiecesSummaryScreen), findsOneWidget);
  });

  testWidgets('nothing to say: no card', (tester) async {
    await _open(tester, _summary([_bangles], 0));
    expect(find.byKey(const ValueKey('pieces-alert')), findsNothing);
  });

  testWidgets('the server down: said, and read again', (tester) async {
    final server = await _open(tester, null);
    expect(find.byKey(const ValueKey('pieces-alert-error')), findsOneWidget);
    server.answer = _summary([_bars], 0);
    await tester.tap(find.text('إعادة المحاولة'));
    await _settle(tester);
    expect(server.asked, 2);
    expect(find.byKey(const ValueKey('pieces-alert')), findsOneWidget);
  });
}
