// The station reads the scale (ADR-106; the owner, 30 Nov 2026: «تلقائيًا عند
// الاستقرار» -- «ممكنة، ويُسجَّل مصدرها»). A piece put on the pan is taken once
// its weight is stable, written in the weight field, and Enter registers it,
// its weight said «من الميزان». The next is taken only after the pan was empty
// again: a piece left on it is never registered twice. A weight typed by hand
// is never overwritten by the scale, and is sent «مكتوب باليد»; one read and
// then edited is the hand's. With no scale -- or a browser that cannot reach
// one -- the station works as before, its weights typed.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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

Future<void> _open(WidgetTester tester, _Api api, ScaleService? scale, {Size size = const Size(1400, 1800)}) async {
  SharedPreferences.setMockInitialValues({'jwt_token': 't'});
  tester.view.physicalSize = size;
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
  // stable, the scale says it on and on (SIR): again a second later -- held (ScaleCapture.hold)
  if (stable) {
    await tester.pump(const Duration(seconds: 1));
    link.weighs(grams);
    await tester.pump();
    await tester.pump();
  }
}

Future<(FakeScaleLink, ScaleService)> _scale() async {
  final link = FakeScaleLink();
  return (link, ScaleService(link: link));
}

void main() {
  // the shop's font: a label measured in the test's own wide glyphs would never fit (the alignment's tests)
  setUpAll(() async {
    final cairo = FontLoader('Cairo');
    for (final w in ['Regular', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$w.ttf'));
    }
    await cairo.load();
  });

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

  // the owner, 10 Dec 2026: «في ترميز المخزون نصادف اوزان متباينه لنفس التصنيف فيواجهنا ديالوج التحقق كثيرا» --
  // 81 asks on the 920 pieces of the 8 Dec copy's batches, 73 of them on a scale's reading. The doubt is a
  // typing slip's (143.7 for 14.37); a scale does not slip: its reading is not asked, a weight typed is
  testWidgets('a scale\'s reading far from the line\'s pieces is not asked; the same typed by hand is', (tester) async {
    final api = _Api();
    final (link, scale) = await _scale();
    await _open(tester, api, scale);
    for (final w in [5.0, 5.2, 16.8]) {
      await _says(tester, link, 0);
      await _says(tester, link, w);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }
    expect(find.byKey(const Key('weight-unusual')), findsNothing, reason: 'three times the average, from the scale');
    expect([for (final b in api.sent) (b['weight'], b['weight_source'])], [(5.0, 'scale'), (5.2, 'scale'), (16.8, 'scale')]);
    await _says(tester, link, 0);
    await tester.enterText(find.byKey(const Key('piece-weight')), '51');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('weight-unusual')), findsOneWidget, reason: 'typed: the slip asked as before');
    scale.dispose();
  });

  // the owner, 11 Dec 2026: «الميزان يستقر ويتحرك بابسط حركه لذا واجهنا في ترميز امس طباعة اوزان بوزن اقل من
  // ملي جرام» -- KJ-001721 coded at 0.01 g between two pieces, KJ-001609 at 0.48 for a piece settling at 0.56
  testWidgets('a trace between pieces is never a piece; a weight is taken once it held a second', (tester) async {
    final api = _Api();
    final (link, scale) = await _scale();
    await _open(tester, api, scale);
    Future<void> raw(double g, {Duration after = const Duration(milliseconds: 200)}) async {
      await tester.pump(after);
      link.weighs(g);
      await tester.pump();
      await tester.pump();
    }

    await raw(0);
    for (var i = 0; i < 8; i++) {
      await raw(0.01);                                   // a breath on the pan, said stable on and on
    }
    expect(_weight(tester), '', reason: 'under 0.10 g: the pan empty, not a piece');
    await raw(0.48);                                     // the piece put down, the scale calls it stable at once
    expect(_weight(tester), '', reason: 'not held yet');
    expect(find.textContaining('يثبت'), findsOneWidget, reason: 'said: settling');
    await raw(0.56);
    for (var i = 0; i < 5; i++) {
      await raw(0.56);
    }
    expect(_weight(tester), '0.56', reason: 'the figure it settled on, held a second');
    expect(find.textContaining('مستقر'), findsOneWidget);
    scale.dispose();
  });

  // the owner, 11 Dec 2026: «اليس عمليا وضع خيار الطباعه التلقائية بعد الاستقرار ؟» -- «ابدأ، وثانية مناسبة»
  group('«تسجيل تلقائي عند الثبات»', () {
    Future<(FakeScaleLink, ScaleService, _Api)> openAuto(WidgetTester tester, {bool on = true}) async {
      final api = _Api();
      final (link, scale) = await _scale();
      await _open(tester, api, scale);
      if (on) {
        await tester.tap(find.byKey(const Key('station-auto')));
        await tester.pump();
      }
      await _says(tester, link, 0);
      return (link, scale, api);
    }

    testWidgets('off at first: the weight taken, nothing registered until Enter', (tester) async {
      final (link, scale, api) = await openAuto(tester, on: false);
      await _says(tester, link, 12.34);
      await tester.pump(const Duration(seconds: 3));
      expect(api.sent, isEmpty);
      expect(_weight(tester), '12.34');
      scale.dispose();
    });

    testWidgets('on: the piece held, said «يُسجَّل…», registered a second later from the scale', (tester) async {
      final (link, scale, api) = await openAuto(tester);
      await _says(tester, link, 12.34);
      expect(find.byKey(const Key('station-auto-pending')), findsOneWidget);
      expect(api.sent, isEmpty, reason: 'its second to stop it');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect((api.sent.single['weight'], api.sent.single['weight_source']), (12.34, 'scale'));
      scale.dispose();
    });

    testWidgets('lifted within the second: not registered', (tester) async {
      final (link, scale, api) = await openAuto(tester);
      await _says(tester, link, 12.34);
      link.weighs(0);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(api.sent, isEmpty);
      expect(find.byKey(const Key('station-auto-pending')), findsNothing);
      scale.dispose();
    });

    testWidgets('Esc within the second: not registered, and the line stays open', (tester) async {
      final (link, scale, api) = await openAuto(tester);
      await _says(tester, link, 12.34);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(seconds: 2));
      expect(api.sent, isEmpty);
      expect(find.byKey(const Key('piece-weight')), findsOneWidget, reason: 'Esc stopped it, did not leave');
      scale.dispose();
    });

    testWidgets('stones open: something left to type, not registered by itself', (tester) async {
      final (link, scale, api) = await openAuto(tester);
      await tester.tap(find.byKey(const Key('piece-stones-add')));
      await tester.pump();
      await _says(tester, link, 12.34);
      await tester.pump(const Duration(seconds: 2));
      expect(api.sent, isEmpty);
      scale.dispose();
    });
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

  // the owner, 14 Dec 2026: «تختفي بطاقته وتظهر باتصاله» -- a browser that cannot reach a scale is no
  // scale's device: no strip (its words are the scale screen's, in the settings)
  testWidgets('a browser that cannot reach the scale: no strip, and the weight typed as before', (tester) async {
    final api = _Api();
    final scale = ScaleService(link: FakeScaleLink(supported: false));
    await _open(tester, api, scale);
    expect(find.byKey(const Key('station-scale')), findsNothing);
    expect(find.byKey(const Key('station-scale-off')), findsNothing);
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

  // The owner, 30 Nov 2026: «حقول الادخال في محطة الترميز تاكد من تصميمها ومحاذاتها». Drawn at three
  // widths: the weight was taller than its row (its helper under it), the others centred against it;
  // the stones' label cut; on a phone the scale's words broke letter by letter.
  for (final size in const [Size(1400, 1800), Size(820, 1180)]) {
    testWidgets('${size.width.toInt()}: the entry\'s fields stand on one line -- one top, one height, the button beside',
        (tester) async {
      final (_, scale) = await _scale();
      await _open(tester, _Api(), scale, size: size);
      await tester.tap(find.byKey(const Key('piece-stones-add')));
      await tester.pumpAndSettle();
      final weight = tester.getRect(find.byKey(const Key('piece-weight')));
      final stones = tester.getRect(find.byKey(const Key('piece-stones')));
      final button = tester.getRect(find.byKey(const Key('piece-register')));
      expect(stones.top, weight.top, reason: 'one top');
      expect(stones.height, weight.height, reason: 'one height: each its helper line');
      // the field's box: its top to its helper line's top -- the button centred on it, not on box and helper
      final helper = tester.getRect(find.text('كما يقول الميزان'));
      final boxCentre = (weight.top + helper.top) / 2;
      expect((button.center.dy - boxCentre).abs(), lessThan(6), reason: 'the button level with the fields\' boxes');
      final label = tester.renderObject<RenderParagraph>(find.text('الفصوص (جم)'));
      expect(label.didExceedMaxLines, isFalse, reason: 'the stones\' label whole');
      scale.dispose();
    });
  }

  testWidgets('on a phone the scale\'s strip is two lines: the weight and its words, then its buttons', (tester) async {
    final (link, scale) = await _scale();
    await _open(tester, _Api(), scale, size: const Size(390, 1400));
    await _says(tester, link, 12.34);
    final live = tester.getRect(find.byKey(const Key('station-scale-live')));
    final take = tester.getRect(find.byKey(const Key('station-scale-take')));
    expect(take.top, greaterThanOrEqualTo(live.bottom), reason: 'the buttons under, the words never squeezed');
    final words = tester.renderObject<RenderParagraph>(find.text('جم · مستقر'));
    expect(words.size.height, lessThan(30), reason: 'one line');
    scale.dispose();
  });

  // «تثبيت الوزن» (the owner, 29 Nov 2026, built in another session) meets the scale: a weight pinned is
  // kept for the next piece -- the scale never writes over it, and the next pieces, not weighed, are the
  // hand's.
  testWidgets('a weight pinned: kept, never overwritten by the scale, the next pieces sent «مكتوب باليد»',
      (tester) async {
    final api = _Api();
    final (link, scale) = await _scale();
    await _open(tester, api, scale);
    await _says(tester, link, 0);
    await _says(tester, link, 12.34);
    expect(_weight(tester), '12.34');
    await tester.tap(find.byKey(const Key('piece-weight-keep')));
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((api.sent.single['weight'], api.sent.single['weight_source']), (12.34, 'scale'));
    await _says(tester, link, 0);
    await _says(tester, link, 15.43);
    expect(_weight(tester), '12.34', reason: 'pinned: the scale does not write over it');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((api.sent.last['weight'], api.sent.last['weight_source']), (12.34, 'typed'));
    scale.dispose();
  });
}
