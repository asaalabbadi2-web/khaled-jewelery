// A count by the stands (ADR-114 س4; the owner, 14 Dec 2026: «٤ استندات حلق صغير»): a line with stands
// shows its total and «عدّ بالستاندات», never a weight to type; its window weighs each stand -- chosen by its
// label read or a touch, its weight from the scale once stable or typed -- and what is off the stands; the
// next unread chosen after each. A session left with a stand unread of a bucket read in part asks why.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/inventory_count_screen.dart';
import 'package:frontend/services/scale/scale_service.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_scale_link.dart';

const _stands = [
  {'id': 11, 'code': 'KJS-000011', 'name': 'ستاند 1', 'tare_grams': 180.0},
  {'id': 12, 'code': 'KJS-000012', 'name': 'ستاند 2', 'tare_grams': 170.0},
];

final _readings = <int?, Map<String, dynamic>>{};
final _sent = <Map<String, dynamic>>[];
final _closes = <Map<String, dynamic>>[];

double? get _total =>
    _readings.isEmpty ? null : _readings.values.fold<double>(0, (t, r) => t + (r['net_grams'] as num).toDouble());

Map<String, dynamic> _line() => {
      'id': 1, 'session_id': 7, 'branch_id': null, 'safe_box_id': 30, 'safe_box_name': 'الذهب المعروض',
      'category_id': 54, 'category_name': 'حلق ذهب 21', 'karat': 21.0, 'expected_weight': null,
      'expected_ledger_id': null, 'counted_weight': _total, 'variance': null, 'counted_by': null,
      'counted_at': null, 'notes': null, 'weight_source': null, 'stands': 2,
    };

Map<String, dynamic> _session({String status = 'counting'}) => {
      'id': 7, 'branch_id': null, 'safe_box_id': 30, 'safe_box_name': 'الذهب المعروض', 'entry_id': null,
      'status': status, 'lines_total': 1, 'lines_counted': _readings.isEmpty ? 0 : 1, 'session_type': 'periodic',
      'blind_count': true, 'snapshot_ledger_id': null, 'opened_by': 't', 'opened_at': '2026-12-14T10:00:00',
      'closed_at': null, 'approved_by': null, 'approved_at': null, 'notes': null, 'lines': [_line()],
      'by_karat': <Object>[],
    };

Map<String, dynamic> _view() => {
      'stands': [for (final s in _stands) {...s, 'reading': _readings[s['id']]}],
      'loose': _readings[null],
      'line': _line(),
    };

http.Response _answer(http.Request r) {
  Object body;
  var status = 200;
  final path = r.url.path;
  if (path.endsWith('/stand-readings')) {
    final sent = jsonDecode(r.body) as Map<String, dynamic>;
    _sent.add(sent);
    final id = sent['stand_id'] as int?;
    final tare = id == null ? 0.0 : (_stands.firstWhere((s) => s['id'] == id)['tare_grams'] as double);
    final gross = (sent['gross_grams'] as num).toDouble();
    _readings[id] = {'gross_grams': gross, 'tare_grams': tare, 'net_grams': gross - tare,
                     'source': sent['weight_source'], 'read_at': null, 'read_by': 't'};
    body = _view();
  } else if (path.endsWith('/stands')) {
    body = _view();
  } else if (path.endsWith('/close')) {
    final sent = r.body.isEmpty ? <String, dynamic>{} : jsonDecode(r.body) as Map<String, dynamic>;
    _closes.add(sent);
    if (sent['stands_missing_reason'] == null) {
      status = 400;
      body = {'error': 'ستاندات لم تُقرأ — «حلق ذهب 21»: ستاند 2. اقرأها، أو اكتب سبب تركها'};
    } else {
      body = _session(status: 'closed');
    }
  } else {
    body = _session();
  }
  return http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _says(WidgetTester tester, FakeScaleLink link, double grams) async {
  link.weighs(grams);
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  link.weighs(grams);
  await tester.pump();
  await tester.pump();
}

Future<void> _run(WidgetTester tester, ScaleService? scale, Future<void> Function() body) async {
  final cairo = FontLoader('Cairo');
  for (final f in ['Regular', 'SemiBold', 'Bold']) {
    cairo.addFont(rootBundle.load('assets/fonts/Cairo-$f.ttf'));
  }
  await cairo.load();
  SharedPreferences.setMockInitialValues({'jwt_token': 't'});
  tester.view.physicalSize = const Size(1440, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _readings.clear();
  _sent.clear();
  _closes.clear();
  await http.runWithClient(() async {
    await tester.pumpWidget(MaterialApp(theme: LightTheme.theme, home: InventoryCountScreen(sessionId: 7, scale: scale)));
    await _settle(tester);
    await body();
  }, () => MockClient((r) async => _answer(r)));
}

String _gross(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(const Key('stand-count-gross'))).controller!.text;

void main() {
  testWidgets('a line with stands: its total and «عدّ بالستاندات», no weight to type; each stand weighed from the '
      'scale, the next unread chosen; a label read chooses its stand; what is off the stands one more',
      (tester) async {
    final link = FakeScaleLink();
    final scale = ScaleService(link: link);
    await _run(tester, scale, () async {
      expect(find.byKey(const Key('count-weight')), findsNothing, reason: 'counted by its stands, never typed');
      await tester.tap(find.byKey(const Key('count-by-stands')));
      await _settle(tester);
      expect(tester.widget<ListTile>(find.byKey(const Key('stand-count-row-11'))).selected, isTrue,
          reason: 'the first unread chosen');

      await _says(tester, link, 0);
      await _says(tester, link, 230.55);
      expect(_gross(tester), '230.55');
      await tester.tap(find.byKey(const Key('stand-count-keep')));
      await _settle(tester);
      expect(_sent.single, {'safe_box_id': 30, 'category_id': 54, 'stand_id': 11, 'gross_grams': 230.55,
                            'weight_source': 'scale'});
      expect(tester.widget<ListTile>(find.byKey(const Key('stand-count-row-12'))).selected, isTrue,
          reason: 'the next unread chosen');
      expect(find.textContaining('50.55'), findsWidgets, reason: 'its net: 230.55 less 180.00');

      // a label read chooses its stand: weighed again, its reading replaced
      await tester.enterText(find.byKey(const Key('stand-count-scan')), 'KJS-000011');
      await _settle(tester);
      expect(tester.widget<ListTile>(find.byKey(const Key('stand-count-row-11'))).selected, isTrue);

      // what is off the stands, typed
      await tester.tap(find.byKey(const Key('stand-count-row--1')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('stand-count-gross')), '5.5');
      await tester.pump();
      await tester.tap(find.byKey(const Key('stand-count-keep')));
      await _settle(tester);
      expect(_sent.last, {'safe_box_id': 30, 'category_id': 54, 'stand_id': null, 'gross_grams': 5.5,
                          'weight_source': 'typed'});
      await tester.tap(find.byKey(const Key('stand-count-done')));
      await _settle(tester);
      expect(find.byKey(const Key('count-stands-total')), findsOneWidget);
      expect(find.textContaining('56.05'), findsWidgets, reason: 'the line, its readings\' sum');
    });
    scale.dispose();
  });

  testWidgets('a label of another category\'s stand: said, nothing chosen', (tester) async {
    await _run(tester, null, () async {
      await tester.tap(find.byKey(const Key('count-by-stands')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('stand-count-scan')), 'KJS-000099');
      await _settle(tester);
      expect(find.textContaining('ليس من ستاندات'), findsOneWidget);
      expect(tester.widget<ListTile>(find.byKey(const Key('stand-count-row-11'))).selected, isTrue);
    });
  });

  testWidgets('closed with a stand of a bucket read in part unread: why asked, sent with the close', (tester) async {
    await _run(tester, null, () async {
      await tester.tap(find.byKey(const Key('count-by-stands')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('stand-count-gross')), '230');
      await tester.pump();
      await tester.tap(find.byKey(const Key('stand-count-keep')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('stand-count-done')));
      await _settle(tester);

      await tester.tap(find.textContaining('إنهاء العدّ').first);
      await _settle(tester);
      final confirm = find.descendant(of: find.byType(AlertDialog), matching: find.text('إنهاء العدّ'));
      if (confirm.evaluate().isNotEmpty) {
        await tester.tap(confirm.last);
        await _settle(tester);
      }
      expect(find.byKey(const Key('count-stands-missing-reason')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('count-stands-missing-reason')), 'عند التلميع');
      await tester.pump();
      await tester.tap(find.byKey(const Key('count-stands-missing-confirm')));
      await _settle(tester);
      expect(_closes.last['stands_missing_reason'], 'عند التلميع');
    });
  });
}
