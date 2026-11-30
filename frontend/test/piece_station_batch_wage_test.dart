// A batch of the stock on hand, each piece its own wage (ADR-096 §4) -- filled
// for it now (the owner, 30 Nov 2026: «من الموديل وإلا الأخيرة»): the model's
// expected wage a gram when one is chosen and has it, else the last wage
// written in this batch, as it was written (a gram's or the piece's whole).
// Said where it came from, selected so a figure typed replaces it; with a
// wage there, Enter after the weight registers -- the scale's piece and one
// key. A new batch starts with none.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/screens/piece_station_screen.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _batch(int id, {int pieces = 0, double coded = 0}) => {
      'kind': 'stock', 'line_id': null, 'coding_id': id, 'invoice_number': 'ترميز مخزون #$id',
      'safe_name': 'المعرض', 'category_id': 28, 'category_name': 'بنجرة ذهب 21', 'karat': 21, 'weight': 100.0,
      'wage_by_piece': true, 'wage_from_pool': false, 'pieces': pieces, 'pieces_weight': coded,
      'rest': double.parse((100.0 - coded).toStringAsFixed(3)),
    };

class _Api extends ApiService {
  final sent = <Map<String, dynamic>>[];
  int _n = 0;
  double _coded = 0;

  @override
  Future<List<Map<String, dynamic>>> piecesPending() async => [_batch(5), _batch(6)];

  @override
  Future<Map<String, dynamic>> pieceCoding(int codingId) async => {'line': _batch(codingId), 'pieces': []};

  @override
  Future<List<Map<String, dynamic>>> getPieceModels({int? categoryId, String? q, bool includeInactive = false}) async => [
        {'id': 5, 'name': 'بنجرة الشمس', 'supplier_code': 'SUP-A-118', 'sizes': []},
        {'id': 6, 'name': 'بنجرة بلا أجرة', 'supplier_code': 'SUP-C-1', 'sizes': []},
      ];

  @override
  Future<Map<String, dynamic>> pieceWageCheck({int? lineId, int? codingId, required int modelId}) async =>
      {'state': 'by_piece', 'invoice_per_gram': null, 'expected_per_gram': modelId == 5 ? 39.0 : null};

  @override
  Future<Map<String, dynamic>> weighPiece({int? lineId, int? codingId, required double weight, double stonesWeight = 0}) async =>
      {'weighed': {'grams': weight, 'stones_weight': 0.0, 'rest_after': 100.0 - _coded - weight}, 'refused': null};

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
      'piece': {'id': 200 + _n, 'item_code': 'KJ-00040$_n', 'weight': w, 'stones_weight': 0, 'wage': 1.0,
                'wage_known': true},
      'line': _batch(body['coding_id'] as int, pieces: _n, coded: _coded),
    };
  }
}

Future<void> _open(WidgetTester tester, _Api api, {int batch = 5}) async {
  SharedPreferences.setMockInitialValues({'jwt_token': 't'});
  tester.view.physicalSize = const Size(1400, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: LightTheme.theme, home: PieceStationScreen(api: api)));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key('station-coding-$batch')));
  await tester.pumpAndSettle();
}

String _wage(WidgetTester tester) => tester.widget<TextField>(find.byKey(const Key('piece-wage'))).controller!.text;

String? _wageSaid(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(const Key('piece-wage'))).decoration?.helperText;

Future<void> _weighAndEnter(WidgetTester tester, String weight) async {
  await tester.enterText(find.byKey(const Key('piece-weight')), weight);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    final cairo = FontLoader('Cairo');
    for (final w in ['Regular', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$w.ttf'));
    }
    await cairo.load();
  });

  testWidgets('no model: the first wage written, then kept for the next -- Enter after the weight registers',
      (tester) async {
    final api = _Api();
    await _open(tester, api);
    expect(_wage(tester), isEmpty, reason: 'a new batch: none yet');
    await _weighAndEnter(tester, '12.40');
    expect(api.sent, isEmpty, reason: 'no wage yet: the next field');
    await tester.enterText(find.byKey(const Key('piece-wage')), '20');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((api.sent.single['wage'], api.sent.single['wage_whole']), (20.0, false));
    expect(_wage(tester), '20', reason: 'the last kept');
    expect(_wageSaid(tester), 'كالقطعة السابقة');
    await _weighAndEnter(tester, '11.10');
    expect(api.sent, hasLength(2));
    expect((api.sent.last['weight'], api.sent.last['wage']), (11.10, 20.0), reason: 'one key');
  });

  testWidgets('the piece\'s whole kept as the whole', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await tester.tap(find.text('أجرة القطعة كلها'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('piece-weight')), '10');
    await tester.enterText(find.byKey(const Key('piece-wage')), '300');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await _weighAndEnter(tester, '9.5');
    expect(api.sent, hasLength(2), reason: 'the second registered by Enter after its weight');
    expect((api.sent.last['wage'], api.sent.last['wage_whole']), (300.0, true));
  });

  testWidgets('a model with its expected wage: filled from it a gram, before the last one', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await tester.tap(find.text('أجرة القطعة كلها'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('piece-weight')), '10');
    await tester.enterText(find.byKey(const Key('piece-wage')), '300');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('station-model-change')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('station-model-5')));
    await tester.pumpAndSettle();
    expect(_wage(tester), '39');
    expect(_wageSaid(tester), 'من الموديل');
    await _weighAndEnter(tester, '12.00');
    expect((api.sent.last['wage'], api.sent.last['wage_whole'], api.sent.last['model_id']), (39.0, false, 5));
    expect(_wage(tester), '39', reason: 'the model\'s again for the next');
  });

  testWidgets('a model with none: the last one stays', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await tester.enterText(find.byKey(const Key('piece-weight')), '10');
    await tester.enterText(find.byKey(const Key('piece-wage')), '22');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('station-model-change')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('station-model-6')));
    await tester.pumpAndSettle();
    expect(_wage(tester), '22');
    expect(_wageSaid(tester), 'كالقطعة السابقة');
  });

  testWidgets('a figure typed over it is the piece\'s; another batch starts with none', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await tester.enterText(find.byKey(const Key('piece-weight')), '10');
    await tester.enterText(find.byKey(const Key('piece-wage')), '22');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('piece-weight')), '8');
    await tester.enterText(find.byKey(const Key('piece-wage')), '25');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(api.sent.last['wage'], 25.0);
    await tester.tap(find.byKey(const Key('station-back')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('station-coding-6')));
    await tester.pumpAndSettle();
    expect(_wage(tester), isEmpty, reason: 'another batch: its own wages');
  });
}
