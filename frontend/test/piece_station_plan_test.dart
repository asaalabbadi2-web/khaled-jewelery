// «العدد المسبق» at the station (the owner, 7 Dec 2026: «في ترميز البناجر كنا نقع في خطأ الخلط في المقاسات
// والموديلات حيث نكمل الترميز دون ان ننتبه لتغيير المقاس او الموديل» -- «ما رأيك ان يكون هناك عدد للموديل وعدد
// لكل مقاس؟» -- «اختياري» -- «يرفض»). Before coding, the pieces sorted into piles and counted by eye: how many
// of each model and size. A piece past its count -- the size kept from the pile before -- is refused at once,
// «زِد العدد» the explicit way when the count was wrong; a model or size not counted is refused the same; what
// is left of each is said where the weight is typed; a batch ended with a count unfinished asks first. With
// no count the station codes as it did. What was coded is the server's pieces, never a count kept here.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/screens/piece_station_screen.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _batch({int pieces = 0, double coded = 0}) => {
      'kind': 'stock', 'line_id': null, 'coding_id': 6, 'invoice_number': 'ترميز مخزون #6',
      'safe_name': 'المعرض', 'category_id': 28, 'category_name': 'بنجرة ذهب 21', 'size_system_id': 1, 'karat': 21,
      'weight': coded, 'open_batch': true, 'ended_at': null, 'wage_per_gram': null, 'wage_by_piece': true,
      'wage_from_pool': false, 'pool_wage_per_gram': null, 'pieces': pieces, 'pieces_weight': coded,
      'rest': double.parse((14490.0 - coded).toStringAsFixed(3)), 'rest_closable': false,
    };

const _sizes = [
  {'id': 11, 'label': '17', 'position': 1},
  {'id': 12, 'label': '18', 'position': 2},
  {'id': 13, 'label': '19', 'position': 3},
];

class _Api extends ApiService {
  final sent = <Map<String, dynamic>>[];
  final ended = <int>[];
  final pieces = <Map<String, dynamic>>[];

  @override
  Future<List<Map<String, dynamic>>> piecesPending() async => [_batch()];

  /// Pieces coded before, not among those shown -- the server sends only the newest in full, and every
  /// piece's mark (the owner, 9 Dec 2026).
  List<Map<String, dynamic>> earlier = const [];

  @override
  Future<Map<String, dynamic>> pieceCoding(int codingId) async => {
        'line': _batch(pieces: earlier.length + pieces.length),
        'pieces': pieces,
        'more': earlier.length,
        'marks': [...earlier, ...pieces],
      };

  @override
  Future<List<Map<String, dynamic>>> getPieceModels({int? categoryId, String? q, bool includeInactive = false}) async =>
      [
        {'id': 5, 'name': 'بنجرة الشمس', 'supplier_code': 'A', 'thumbnail': null, 'sizes': []},
        {'id': 6, 'name': 'بنجرة القمر', 'supplier_code': 'B', 'thumbnail': null, 'sizes': []},
      ];

  @override
  Future<List<Map<String, dynamic>>> getSizeSystems() async => [
        {'id': 1, 'name': 'مقاسات البناجر', 'sizes': _sizes, 'categories': []},
      ];

  @override
  Future<Map<String, dynamic>> pieceWageCheck({int? lineId, int? codingId, required int modelId}) async =>
      {'state': 'ok'};

  @override
  Future<Map<String, dynamic>> endStockCoding(int codingId) async {
    ended.add(codingId);
    return {'line': {..._batch(pieces: pieces.length), 'ended_at': '2026-12-07T20:00:00'}};
  }

  @override
  Future<Map<String, dynamic>> registerPiece(Map<String, dynamic> body) async {
    sent.add(body);
    final w = (body['weight'] as num).toDouble();
    final size = _sizes.where((s) => s['id'] == body['size_id']).firstOrNull;
    final piece = {
      'id': 100 + sent.length, 'item_code': 'KJ-00030${sent.length}', 'weight': w, 'stones_weight': 0,
      'wage': 10, 'wage_known': true, 'uncoded_at': null,
      'size': size == null ? null : {'id': size['id'], 'label': size['label']},
      'model': body['model_id'] == null ? null : {'id': body['model_id'], 'name': body['model_id'] == 5 ? 'بنجرة الشمس' : 'بنجرة القمر'},
    };
    pieces.add(piece);
    return {'piece': piece, 'line': _batch(pieces: pieces.length, coded: w)};
  }
}

Future<void> _open(WidgetTester tester, _Api api) async {
  SharedPreferences.setMockInitialValues({'jwt_token': 't'});
  tester.view.physicalSize = const Size(1400, 2200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: LightTheme.theme, home: PieceStationScreen(api: api)));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('station-coding-6')));
  await tester.pumpAndSettle();
}

Future<void> _model(WidgetTester tester, int id) async {
  await tester.tap(find.byKey(const Key('station-model-change')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key('station-model-$id')));
  await tester.pumpAndSettle();
}

/// The count of the model chosen now: each size's number typed, then saved.
Future<void> _count(WidgetTester tester, Map<int, String> bySize) async {
  await tester.tap(find.byKey(const Key('station-plan')));
  await tester.pumpAndSettle();
  for (final MapEntry(:key, :value) in bySize.entries) {
    await tester.enterText(find.byKey(Key('plan-count-$key')), value);
  }
  await tester.tap(find.byKey(const Key('plan-save')));
  await tester.pumpAndSettle();
}

Future<void> _size(WidgetTester tester, int id) async {
  await tester.tap(find.byKey(Key('station-size-$id')));
  await tester.pumpAndSettle();
}

Future<void> _piece(WidgetTester tester, [String weight = '12.40']) async {
  await tester.enterText(find.byKey(const Key('piece-weight')), weight);
  await tester.enterText(find.byKey(const Key('piece-wage')), '10');
  await tester.tap(find.byKey(const Key('piece-register')));
  await tester.pumpAndSettle();
}

String _said(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('station-current'))).data!;

void main() {
  testWidgets('a size past its count -- kept from the pile before -- is refused at once', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await _model(tester, 5);
    await _count(tester, {12: '2', 13: '1'});
    await _size(tester, 12);
    expect(_said(tester), contains('بقي 2 من 2'));
    await _piece(tester);
    expect(_said(tester), contains('بقي 1 من 2'));
    await _piece(tester);
    expect(api.sent, hasLength(2));
    await _piece(tester);                           // the 19 pile begun, 18 still chosen
    expect(api.sent, hasLength(2), reason: 'the third «18» never sent');
    expect(find.byKey(const Key('plan-refused')), findsOneWidget);
    expect(find.textContaining('عددتم 2 من بنجرة الشمس مقاس 18'), findsOneWidget);
    await tester.tap(find.byKey(const Key('plan-refused-back')));
    await tester.pumpAndSettle();
    await _size(tester, 13);
    await _piece(tester);
    expect([for (final b in api.sent) b['size_id']], [12, 12, 13]);
  });

  // the owner, 9 Dec 2026: a batch opens with its newest pieces in full; its count reads every piece's mark
  testWidgets('the count reads the pieces coded before, shown or not', (tester) async {
    final api = _Api()
      ..earlier = [
        for (var i = 0; i < 2; i++)
          {'id': 50 + i, 'uncoded_at': null, 'model': {'id': 5}, 'size': {'id': 12}, 'weight': 12.4,
           'standing_weight': 12.4},
      ];
    await _open(tester, api);
    await _model(tester, 5);
    await _count(tester, {12: '2'});
    await _size(tester, 12);
    expect(_said(tester), contains('بقي 0 من 2'));
    await _piece(tester);
    expect(api.sent, isEmpty, reason: 'the two coded before are counted, though not shown');
    expect(find.byKey(const Key('plan-refused')), findsOneWidget);
  });

  testWidgets('«زِد العدد»: the count was wrong -- raised by one, and the piece coded', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await _model(tester, 5);
    await _count(tester, {12: '1'});
    await _size(tester, 12);
    await _piece(tester);
    await _piece(tester);
    await tester.tap(find.byKey(const Key('plan-refused-raise')));
    await tester.pumpAndSettle();
    expect(api.sent, hasLength(2));
    expect(_said(tester), contains('بقي 0 من 2'));
  });

  testWidgets('a model or a size not counted is refused the same', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await _model(tester, 5);
    await _count(tester, {12: '3'});
    await _size(tester, 11);
    await _piece(tester);
    expect(api.sent, isEmpty);
    Finder refusal(String words) =>
        find.descendant(of: find.byKey(const Key('plan-refused')), matching: find.textContaining(words));
    expect(refusal('بنجرة الشمس مقاس 17 ليس في العدد المسبق'), findsOneWidget);
    expect(_said(tester), contains('ليس في العدد المسبق'), reason: 'said beside the choices too');
    await tester.tap(find.byKey(const Key('plan-refused-back')));
    await tester.pumpAndSettle();
    await _model(tester, 6);                        // another model, no count of its own
    await _size(tester, 12);
    await _piece(tester);
    expect(api.sent, isEmpty);
    expect(refusal('بنجرة القمر مقاس 18 ليس في العدد المسبق'), findsOneWidget);
  });

  testWidgets('a batch ended with a count unfinished asks first, and says what is left', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await _model(tester, 5);
    await _count(tester, {12: '2', 13: '1'});
    await _size(tester, 12);
    await _piece(tester);
    await tester.tap(find.byKey(const Key('station-end-batch')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('plan-unfinished')), findsOneWidget);
    expect(find.textContaining('بنجرة الشمس: رُمّز 1 من 3، بقيت 2'), findsOneWidget, reason: 'the model\'s, its sizes\' sum');
    expect(find.textContaining('بنجرة الشمس مقاس 18: بقيت 1'), findsOneWidget);
    expect(find.textContaining('بنجرة الشمس مقاس 19: بقيت 1'), findsOneWidget);
    await tester.tap(find.byKey(const Key('plan-unfinished-back')));
    await tester.pumpAndSettle();
    expect(api.ended, isEmpty, reason: 'back: the batch still open');
    await tester.tap(find.byKey(const Key('station-end-batch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('plan-unfinished-end')));
    await tester.pumpAndSettle();
    expect(api.ended, [6]);
  });

  testWidgets('with no count the station codes as it did', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await _size(tester, 12);
    await _piece(tester);
    await _piece(tester);
    expect(api.sent, hasLength(2));
    expect(_said(tester), isNot(contains('بقي')));
    await tester.tap(find.byKey(const Key('station-end-batch')));
    await tester.pumpAndSettle();
    expect(api.ended, [6], reason: 'no count, nothing asked');
  });

  testWidgets('the model\'s count is its sizes\' sum, said as it is typed', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await _model(tester, 5);
    await tester.tap(find.byKey(const Key('station-plan')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('plan-count-12')), '7');
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const Key('plan-total'))).data, 'المجموع: 7');
    await tester.enterText(find.byKey(const Key('plan-count-13')), '٣');
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const Key('plan-total'))).data, 'المجموع: 10', reason: 'Arabic digits too');
  });

  testWidgets('a count below what is coded already is refused in its dialog', (tester) async {
    final api = _Api();
    await _open(tester, api);
    await _model(tester, 5);
    await _size(tester, 12);
    await _piece(tester);
    await _piece(tester);
    await _count(tester, {12: '1'});
    expect(find.textContaining('رُمّز منه 2'), findsOneWidget, reason: 'the dialog stays, saying why');
  });
}
