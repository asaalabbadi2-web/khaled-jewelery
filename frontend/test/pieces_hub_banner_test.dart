// «تحليل القطع والمخزون» first in the reports centre, as the owner approved
// the mock-up (18 Dec 2026): not a card like the others but the analysis's
// door -- its four figures from the summary's own reader and «افتح التحليل».
// The figures fail, it is said and the door still opens (FC-4); a search
// lists the analysis as a card like any report.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/screens/reports/pieces_summary_screen.dart';
import 'package:frontend/screens/reports/reports_main_screen.dart';
import 'package:frontend/theme/app_theme.dart';

class _Manager extends AuthProvider {
  @override
  bool hasPermission(String key) => true;
}

Map<String, dynamic> _summary(List<Map<String, dynamic>> rows) => {
      'id': 'pieces_summary', 'title': 'تحليل القطع والمخزون', 'basis': 'posted_entries',
      'period': {'start': '2026-09-19', 'end': '2026-12-17'},
      'columns': [{'key': 'category', 'label': 'التصنيف', 'kind': 'text'}],
      'rows': rows,
      'totals': {'pieces': 3946, 'weight': 20197.24, 'sold_30': 2874.11, 'a_year': 13,
                 'short': rows.where((r) => r['state'] == 'قليل').length,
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

final _bars = {'category_id': 40, 'category': 'سبايك ذهب عيار 24', 'cover': 44, 'state': 'قليل'};
final _mzant = {'category_id': 41, 'category': 'مزنط ذهب 21', 'cover': 64, 'state': 'قليل'};

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<_Server> _open(WidgetTester tester, Map<String, dynamic>? answer) async {
  tester.view.physicalSize = const Size(1440, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final server = _Server(answer);
  await tester.pumpWidget(ChangeNotifierProvider<AuthProvider>(
    create: (_) => _Manager(),
    child: MaterialApp(theme: LightTheme.theme, home: ReportsMainScreen(api: server)),
  ));
  await _settle(tester);
  return server;
}

void main() {
  testWidgets('the analysis opens the centre with its four figures and its door', (tester) async {
    await _open(tester, _summary([_bars, _mzant]));
    expect(find.byKey(const ValueKey('pieces-hub')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('pieces-hub-pieces')), matching: find.textContaining('3,946')),
        findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('pieces-hub-sold')), matching: find.textContaining('2,874.11')),
        findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('pieces-hub-short')), matching: find.textContaining('سبايك ذهب عيار 24 — يكفي')),
        findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('pieces-hub-a-year')), matching: find.textContaining('13')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pieces-hub-open')));
    await _settle(tester);
    expect(find.byType(PiecesSummaryScreen), findsOneWidget);
  });

  testWidgets('the figures fail: said, read again, and the door opens all the same', (tester) async {
    final server = await _open(tester, null);
    expect(find.byKey(const ValueKey('pieces-hub-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('pieces-hub-open')), findsOneWidget, reason: 'no dead end (FC-4)');
    server.answer = _summary([_bars]);
    await tester.tap(find.text('إعادة المحاولة'));
    await _settle(tester);
    expect(server.asked, 2);
    expect(find.byKey(const ValueKey('pieces-hub-short')), findsOneWidget);
  });

  testWidgets('a search lists the analysis as a card, like any report', (tester) async {
    await _open(tester, _summary([_bars]));
    await tester.enterText(find.byType(TextField), 'راكد');
    await tester.pump();
    expect(find.byKey(const ValueKey('pieces-hub')), findsNothing);
    expect(find.text('تحليل القطع والمخزون'), findsWidgets);
  });
}
