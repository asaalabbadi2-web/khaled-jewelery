// The station reads the scale (ADR-106; the owner, 30 Nov 2026: «تلقائيًا عند
// الاستقرار» -- «ممكنة، ويُسجَّل مصدرها»). A piece put on the pan is taken once
// its weight is stable, written in the weight field, and Enter registers it,
// its weight said «من الميزان». The next is taken only after the pan was empty
// again: a piece left on it is never registered twice. A weight typed by hand
// is never overwritten by the scale, and is sent «مكتوب باليد»; one read and
// then edited is the hand's. With no scale -- or a browser that cannot reach
// one -- the station works as before, its weights typed.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/screens/piece_station_screen.dart';
import 'package:frontend/services/scale/scale_link.dart';
import 'package:frontend/services/scale/scale_service.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_scale_link.dart';

Map<String, dynamic> _line({int pieces = 0, double coded = 0}) => {
      'kind': 'receipt', 'line_id': 7, 'invoice_id': 900, 'invoice_number': 'REC-2027-00031', 'stage': 'received',
      'supplier_name': 'المورد ب', 'category_id': 28, 'category_name': 'بنجرة ذهب 21', 'karat': 21, 'weight': 60.0,
      'pieces': pieces, 'pieces_weight': coded, 'rest': double.parse((60.0 - coded).toStringAsFixed(3)),
    };

class _Api extends ApiService {
  final sent = <Map<String, dynamic>>[];
  int _n = 0;
  double _coded = 0;

  @override
  Future<List<Map<String, dynamic>>> piecesPending() async => [_line()];

  @override
  Future<Map<String, dynamic>> pieceLine(int lineId) async => {'line': _line(), 'pieces': []};

  @override
  Future<List<Map<String, dynamic>>> getPieceModels({int? categoryId, String? q, bool includeInactive = false}) async =>
      [];

  @override
  Future<Map<String, dynamic>> weighPiece({int? lineId, int? codingId, required double weight, double stonesWeight = 0}) async =>
      {'weighed': {'grams': weight, 'stones_weight': 0.0, 'rest_after': 60.0 - _coded - weight}, 'refused': null};

  @override
  Future<Map<String, dynamic>> labelPrinters() async => {'printers': []};

  @override
  Future<Map<String, dynamic>> printJobsOpen() async => {'jobs': [], 'counts': {}};

  @override
  Future<Map<String, dynamic>> printPieceLabel(int pieceId, Map<String, dynamic> body) async =>
      throw const ApiException(statusCode: 400, code: 'no_printer', message: 'لا طابعة');

  @override
  Future<Map<String, dynamic>> labelPreview(int pieceId) async => {'faces': <String, dynamic>{}};

  @override
  Future<Map<String, dynamic>> registerPiece(Map<String, dynamic> body) async {
    sent.add(body);
    _n++;
    final w = (body['weight'] as num).toDouble();
    _coded += w;
    return {
      'piece': {'id': 100 + _n, 'item_code': 'KJ-00030$_n', 'weight': w, 'stones_weight': 0, 'wage': null,
                'wage_known': false, 'weight_source': body['weight_source']},
      'line': _line(pieces: _n, coded: _coded),
    };
  }
}

Future<void> _open(WidgetTester tester, _Api api, ScaleService? scale) async {
  SharedPreferences.setMockInitialValues({'jwt_token': 't'});
  tester.view.physicalSize = const Size(1400, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: LightTheme.theme, home: PieceStationScreen(api: api, scale: scale)));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('station-line-7')));
  await tester.pumpAndSettle();
}

String _weight(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(const Key('piece-weight'))).controller!.text;

Future<void> _says(WidgetTester tester, FakeScaleLink link, double grams, {bool stable = true}) async {
  link.weighs(grams, stable: stable);
  await tester.pump();
  await tester.pump();
}

Future<(FakeScaleLink, ScaleService)> _scale() async {
  final link = FakeScaleLink();
  return (link, ScaleService(link: link));
}

void main() {
  testWidgets('a piece on the pan: taken once stable, Enter registers it «من الميزان»', (tester) async {
    final api = _Api();
    final (link, scale) = await _scale();
    await _open(tester, api, scale);
    expect(find.byKey(const Key('station-scale')), findsOneWidget);
    await _says(tester, link, 0);
    await _says(tester, link, 12.30, stable: false);
    expect(_weight(tester), '', reason: 'moving: not taken');
    expect(tester.widget<Text>(find.byKey(const Key('station-scale-live'))).data, '12.30');
    await _says(tester, link, 12.34);
    expect(_weight(tester), '12.34');
    expect(find.text('من الميزان'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((api.sent.single['weight'], api.sent.single['weight_source']), (12.34, 'scale'));
    scale.dispose();
  });

  testWidgets('left on the pan, never taken twice; lifted and the next put, taken', (tester) async {
    final api = _Api();
    final (link, scale) = await _scale();
    await _open(tester, api, scale);
    await _says(tester, link, 0);
    await _says(tester, link, 12.34);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await _says(tester, link, 12.34);
    expect(_weight(tester), '', reason: 'the same piece still on the pan');
    await _says(tester, link, 0);
    await _says(tester, link, 15.43);
    expect(_weight(tester), '15.43');
    scale.dispose();
  });

  testWidgets('a weight typed by hand is never overwritten, and is sent «مكتوب باليد»', (tester) async {
    final api = _Api();
    final (link, scale) = await _scale();
    await _open(tester, api, scale);
    await tester.enterText(find.byKey(const Key('piece-weight')), '14.37');
    await _says(tester, link, 0);
    await _says(tester, link, 12.34);
    expect(_weight(tester), '14.37');
    expect(find.text('مكتوب باليد'), findsOneWidget);
    await tester.tap(find.byKey(const Key('piece-register')));
    await tester.pumpAndSettle();
    expect((api.sent.single['weight'], api.sent.single['weight_source']), (14.37, 'typed'));
    scale.dispose();
  });

  testWidgets('read, then edited by hand: the hand\'s', (tester) async {
    final api = _Api();
    final (link, scale) = await _scale();
    await _open(tester, api, scale);
    await _says(tester, link, 0);
    await _says(tester, link, 12.34);
    await tester.enterText(find.byKey(const Key('piece-weight')), '12.35');
    await tester.tap(find.byKey(const Key('piece-register')));
    await tester.pumpAndSettle();
    expect(api.sent.single['weight_source'], 'typed');
    scale.dispose();
  });

  testWidgets('a piece already on the pan when the line opened: taken by «خذ الوزن»', (tester) async {
    final api = _Api();
    final (link, scale) = await _scale();
    await _open(tester, api, scale);
    await _says(tester, link, 14.37);
    expect(_weight(tester), '', reason: 'the pan was not seen empty');
    await tester.tap(find.byKey(const Key('station-scale-take')));
    await tester.pump();
    expect(_weight(tester), '14.37');
    await tester.tap(find.byKey(const Key('piece-register')));
    await tester.pumpAndSettle();
    expect(api.sent.single['weight_source'], 'scale');
    scale.dispose();
  });

  testWidgets('the scale\'s refusal is said on its bar, nothing written', (tester) async {
    final api = _Api();
    final (link, scale) = await _scale();
    await _open(tester, api, scale);
    link.say('S +\r\n');
    await tester.pump();
    await tester.pump();
    expect(find.text('حمل زائد على الميزان'), findsOneWidget);
    expect(_weight(tester), '');
    scale.dispose();
  });

  testWidgets('a browser that cannot reach the scale: said, and the weight typed as before', (tester) async {
    final api = _Api();
    final scale = ScaleService(link: FakeScaleLink(supported: false));
    await _open(tester, api, scale);
    expect(find.textContaining('localhost'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('piece-weight')), '14.37');
    await tester.tap(find.byKey(const Key('piece-register')));
    await tester.pumpAndSettle();
    expect(api.sent.single['weight_source'], 'typed');
    scale.dispose();
  });

  testWidgets('no scale in the app at all: the station as before, no bar', (tester) async {
    final api = _Api();
    await _open(tester, api, null);
    expect(find.byKey(const Key('station-scale')), findsNothing);
    await tester.enterText(find.byKey(const Key('piece-weight')), '14.37');
    await tester.tap(find.byKey(const Key('piece-register')));
    await tester.pumpAndSettle();
    expect(api.sent.single['weight_source'], 'typed');
  });

  testWidgets('connected on opening when the port was picked before; the port settings the system\'s', (tester) async {
    final api = _Api();
    final (link, scale) = await _scale();
    await _open(tester, api, scale);
    expect(link.opened.single.$2, isFalse, reason: 'no question: picked before');
    expect(link.opened.single.$1.baudRate, const ScalePortSettings().baudRate);
    expect(scale.state, ScaleState.connected);
    scale.dispose();
  });
}
