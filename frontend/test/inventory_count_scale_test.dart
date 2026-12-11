// The count reads the scale (ADR-106; the owner, 3 Dec 2026: «هل يدعم جرد
// المخزون القرائة من الميزان؟» -- «نعم، ابنه»). A category's gold put on the
// pan is written as its counted weight once stable, and Enter saves it «من
// الميزان» and goes on to the next line. The next line takes a weight only
// after the pan was empty again: the last category's gold left on it is never
// counted for this one. A weight typed by hand is never overwritten, and is
// sent «مكتوب باليد». With no scale the count works as before, its weights typed.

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

Map<String, dynamic> _line(int id, String name, {double? counted, String? source}) => {
      'id': id, 'session_id': 7, 'branch_id': null, 'safe_box_id': 30, 'safe_box_name': 'الذهب المعروض',
      'category_id': id, 'category_name': name, 'karat': 21.0, 'expected_weight': null,
      'expected_ledger_id': null, 'counted_weight': counted, 'variance': null, 'counted_by': null,
      'counted_at': null, 'notes': null, 'weight_source': source,
    };

Map<String, dynamic> _session() => {
      'id': 7, 'branch_id': null, 'safe_box_id': 30, 'safe_box_name': 'الذهب المعروض', 'entry_id': null,
      'status': 'counting', 'lines_total': 2, 'lines_counted': 0, 'session_type': 'periodic', 'blind_count': true,
      'snapshot_ledger_id': null, 'opened_by': 't', 'opened_at': '2026-12-03T10:00:00', 'closed_at': null,
      'approved_by': null, 'approved_at': null, 'notes': null,
      'lines': [_line(1, 'بنجرة ذهب 21'), _line(2, 'خواتم ذهب 21')],
      'by_karat': <Object>[],
    };

final _saved = <Map<String, dynamic>>[];

Object _answer(http.Request r) {
  if (r.method == 'PUT') {
    final body = jsonDecode(r.body) as Map<String, dynamic>;
    _saved.add(body);
    final id = body['category_id'] as int;
    return _line(id, '—', counted: (body['counted_weight'] as num).toDouble(),
        source: body['weight_source'] as String?);
  }
  return _session();
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

String _weight(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(const Key('count-weight'))).controller!.text;

Future<void> _says(WidgetTester tester, FakeScaleLink link, double grams, {bool stable = true}) async {
  link.weighs(grams, stable: stable);
  await tester.pump();
  await tester.pump();
  // stable, the scale says it on and on (SIR): again a second later -- held (ScaleCapture.hold)
  if (stable) {
    await tester.pump(const Duration(seconds: 1));
    link.weighs(grams);
    await tester.pump();
    await tester.pump();
  }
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
  _saved.clear();
  await http.runWithClient(() async {
    await tester.pumpWidget(MaterialApp(
        theme: LightTheme.theme, home: InventoryCountScreen(sessionId: 7, scale: scale)));
    await _settle(tester);
    await body();
  }, () => MockClient((r) async => http.Response(jsonEncode(_answer(r)), 200,
      headers: {'content-type': 'application/json; charset=utf-8'})));
}

Future<(FakeScaleLink, ScaleService)> _scale() async {
  final link = FakeScaleLink();
  final scale = ScaleService(link: link);
  return (link, scale);
}

void main() {
  testWidgets('a category on the pan: taken once stable, Enter saves it «من الميزان», the next waits for an empty pan',
      (tester) async {
    final (link, scale) = await _scale();
    await _run(tester, scale, () async {
      expect(find.byKey(const Key('count-scale')), findsOneWidget);
      await _says(tester, link, 0);
      await _says(tester, link, 512.30, stable: false);
      expect(_weight(tester), '', reason: 'moving: not taken');
      await _says(tester, link, 512.40);
      expect(_weight(tester), '512.40');
      expect(find.byKey(const Key('count-weight-from-scale')), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect((_saved.single['counted_weight'], _saved.single['weight_source']), (512.4, 'scale'));

      // the next line: the last category's gold still on the pan is not its
      expect(find.text('خواتم ذهب 21'), findsWidgets);
      await _says(tester, link, 512.40);
      expect(_weight(tester), '', reason: 'the same gold still on the pan');
      await _says(tester, link, 0);
      await _says(tester, link, 301.15);
      expect(_weight(tester), '301.15');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect((_saved.last['counted_weight'], _saved.last['weight_source']), (301.15, 'scale'));
    });
    scale.dispose();
  });

  testWidgets('a weight typed by hand is never overwritten by the scale, and is sent «typed»', (tester) async {
    final (link, scale) = await _scale();
    await _run(tester, scale, () async {
      await _says(tester, link, 0);
      await tester.enterText(find.byKey(const Key('count-weight')), '45.5');
      await tester.pump();
      await _says(tester, link, 99.0);
      expect(_weight(tester), '45.5');
      expect(find.byKey(const Key('count-weight-from-scale')), findsNothing);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect((_saved.single['counted_weight'], _saved.single['weight_source']), (45.5, 'typed'));
    });
    scale.dispose();
  });

  testWidgets('a scale weight edited by hand is the hand\'s', (tester) async {
    final (link, scale) = await _scale();
    await _run(tester, scale, () async {
      await _says(tester, link, 0);
      await _says(tester, link, 20.0);
      expect(_weight(tester), '20.00');
      await tester.enterText(find.byKey(const Key('count-weight')), '20.05');
      await tester.pump();
      expect(find.byKey(const Key('count-weight-from-scale')), findsNothing);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect(_saved.single['weight_source'], 'typed');
    });
    scale.dispose();
  });

  testWidgets('no scale: no strip, the weight typed and sent «typed»', (tester) async {
    await _run(tester, null, () async {
      expect(find.byKey(const Key('count-scale')), findsNothing);
      await tester.enterText(find.byKey(const Key('count-weight')), '12.25');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect((_saved.single['counted_weight'], _saved.single['weight_source']), (12.25, 'typed'));
    });
  });
}
