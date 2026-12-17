// A report opened on a category (the owner, 18 Dec 2026: «تحليل القطع والمخزون»
// opens each report on its row's category): the server is asked for that
// category, the report says so in a chip above it -- with the period, its
// choices -- and the chip's x reads the report again, the category gone.
// The four reports the summary opens: sales, slow pieces, what to ask the
// supplier for, the models' movement.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/screens/reports/model_movement_report_screen.dart';
import 'package:frontend/screens/reports/model_reorder_report_screen.dart';
import 'package:frontend/screens/reports/sales_analysis_report_screen.dart';
import 'package:frontend/screens/reports/slow_pieces_report_screen.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:frontend/widgets/report_shell.dart';

Map<String, dynamic> _report(String id) => {
      'id': id, 'title': id, 'basis': 'documents', 'period': {'start': null, 'end': '2026-12-17'},
      'columns': [{'key': 'group', 'label': 'المجموعة', 'kind': 'text'}],
      'rows': [{'group': 'بنجرة التاج'}], 'totals': <String, dynamic>{}, 'checks': [],
      'read_at': '2026-12-18T09:00:00',
    };

class _Server extends ApiService {
  final asked = <String>[];

  @override
  Future<Map<String, dynamic>> getSalesAnalysis({
    String? startDate,
    String? endDate,
    String by = 'employee',
    bool compare = false,
    int? categoryId,
  }) async {
    asked.add('sales $startDate $endDate $by $categoryId');
    return _report('sales_analysis');
  }

  @override
  Future<Map<String, dynamic>> getSlowPieces({
    required String asOf,
    int minDays = 90,
    String by = 'piece',
    int? categoryId,
  }) async {
    asked.add('slow $asOf $minDays $by $categoryId');
    return _report('slow_pieces');
  }

  @override
  Future<Map<String, dynamic>> getModelReorder({required String asOf, int days = 30, int? categoryId}) async {
    asked.add('reorder $asOf $days $categoryId');
    return _report('model_reorder');
  }

  @override
  Future<Map<String, dynamic>> getModelMovement({
    required String startDate,
    required String endDate,
    String by = 'model_size',
    int? categoryId,
  }) async {
    asked.add('movement $startDate $endDate $by $categoryId');
    return _report('model_movement');
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<_Server> _open(WidgetTester tester, Widget Function(_Server) screen) async {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final server = _Server();
  await tester.pumpWidget(MaterialApp(
    theme: LightTheme.theme,
    home: Directionality(textDirection: TextDirection.rtl, child: screen(server)),
  ));
  await _settle(tester);
  return server;
}

final _bangles = [ReportFilter.category(12, 'بنجرة ذهب 21')];
final _ninety = DateTimeRange(start: DateTime(2026, 9, 19), end: DateTime(2026, 12, 17));
final _day = DateTimeRange(start: DateTime(2026, 12, 17), end: DateTime(2026, 12, 17));
DateTime _today() => DateTime(2026, 12, 18);

void main() {
  testWidgets('the sales of one category, by model, in the 90 days the summary read; the chip says it, '
      'its x reads them all', (tester) async {
    final server = await _open(tester, (s) => SalesAnalysisReportScreen(
        api: s, now: _today, filters: _bangles, initialChoices: const {'by': 'model'}, initialRange: _ninety));
    expect(server.asked.single, 'sales 2026-09-19 2026-12-17 model 12');
    final chip = find.byKey(const ValueKey('report-filter-category_id'));
    expect(chip, findsOneWidget);
    expect(find.descendant(of: chip, matching: find.text('التصنيف: بنجرة ذهب 21')), findsOneWidget);
    await tester.tap(find.descendant(of: chip, matching: find.byTooltip('أزل الفلتر')));
    await _settle(tester);
    expect(server.asked.last, 'sales 2026-09-19 2026-12-17 model null');
    expect(chip, findsNothing);
  });

  testWidgets('what sits of one category on the summary\'s day', (tester) async {
    final server = await _open(tester, (s) => SlowPiecesReportScreen(
        api: s, now: _today, filters: _bangles, initialRange: _day, initialChoices: const {'min_days': '30'}));
    expect(server.asked.single, 'slow 2026-12-17 30 piece 12');
    expect(find.text('التصنيف: بنجرة ذهب 21'), findsOneWidget);
  });

  testWidgets('what to ask the supplier for, of one category, at the 90 days\' pace', (tester) async {
    final server = await _open(tester, (s) => ModelReorderReportScreen(
        api: s, now: _today, filters: _bangles, initialRange: _day, initialChoices: const {'days': '90'}));
    expect(server.asked.single, 'reorder 2026-12-17 90 12');
  });

  testWidgets('the movement of one category\'s models', (tester) async {
    final server = await _open(tester, (s) => ModelMovementReportScreen(
        api: s, now: _today, filters: _bangles, initialRange: _ninety));
    expect(server.asked.single, 'movement 2026-09-19 2026-12-17 model_size 12');
  });

  testWidgets('opened from the centre, no filter: as ever', (tester) async {
    final server = await _open(tester, (s) => SlowPiecesReportScreen(api: s, now: _today));
    expect(server.asked.single, 'slow 2026-12-18 90 piece null');
    expect(find.byKey(const ValueKey('report-filter-category_id')), findsNothing);
  });
}
