// «الموديلات» (ADR-093 M1; the owner, 17 Nov 2026): a model its pieces share
// -- its photo, its expected wage, the sizes it comes in. The photo is sized
// down on the device with a thumbnail for the lists, both sent to the
// attachments' store and named by their ids -- never text (ADR-094); the sizes are its
// category's size system's; the expected wage is said to be the invoice's
// comparison, never a piece's wage; once a piece is of it its category stays
// and it is stopped, not deleted.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/screens/piece_model_form_screen.dart';
import 'package:frontend/screens/piece_models_screen.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:image/image.dart' as img;

Uint8List _png(int w, int h) => Uint8List.fromList(img.encodePng(img.Image(width: w, height: h)));

const _bangles = {'id': 3, 'name': 'بنجرة ذهب 21', 'is_scrap': false, 'size_system_id': 1};
const _sets = {'id': 4, 'name': 'طقم ذهب 21', 'is_scrap': false, 'size_system_id': null};
const _scrap = {'id': 5, 'name': 'كسر 21', 'is_scrap': true, 'size_system_id': null};

Map<String, dynamic> _sun({int pieces = 9, bool active = true}) => {
      'id': 7,
      'name': 'بنجرة الشمس',
      'category': {'id': 3, 'name': 'بنجرة ذهب 21', 'size_system_id': 1},
      'supplier_code': 'SUP-A-118',
      'expected_wage_per_gram': 39.0,
      'has_stones': false,
      'is_active': active,
      'sizes': [
        {'id': 11, 'label': '17', 'position': 1},
        {'id': 12, 'label': '18', 'position': 2},
      ],
      'thumbnail': null,
      'has_photo': false,
      'photo': null,
      'pieces': pieces,
    };

class _FakeApi extends ApiService {
  _FakeApi({this.models = const [], this.model});

  final List<Map<String, dynamic>> models;
  final Map<String, dynamic>? model;
  final asked = <String?>[];
  final created = <Map<String, dynamic>>[];
  final updated = <Map<String, dynamic>>[];
  final sent = <String>[];
  final sentBytes = <List<int>>[];

  @override
  Future<Map<String, dynamic>> uploadAttachment(List<int> bytes,
      {String role = 'scrap_gold_photo', String filename = 'photo.jpg'}) async {
    sent.add(role);
    sentBytes.add(bytes);
    return {'id': 60 + sent.length};
  }

  final read = <int>[];

  @override
  Future<Uint8List> attachmentBytes(int id) async {
    read.add(id);
    return _png(24, 18);
  }

  @override
  Future<List<dynamic>> getCategories({bool includeInactive = false}) async => [_bangles, _sets, _scrap];

  @override
  Future<List<Map<String, dynamic>>> getSizeSystems() async => [
        {
          'id': 1,
          'name': 'مقاسات البناجر',
          'sizes': [
            {'id': 11, 'label': '17', 'position': 1, 'pieces': 0},
            {'id': 12, 'label': '18', 'position': 2, 'pieces': 0},
            {'id': 13, 'label': '19', 'position': 3, 'pieces': 0},
          ],
          'categories': [],
        },
      ];

  @override
  Future<List<Map<String, dynamic>>> getPieceModels({int? categoryId, String? q, bool includeInactive = false}) async {
    asked.add(q);
    return models;
  }

  @override
  Future<Map<String, dynamic>> getPieceModel(int id) async => model!;

  @override
  Future<Map<String, dynamic>> createPieceModel(Map<String, dynamic> body) async {
    created.add(body);
    return {...body, 'id': 8};
  }

  @override
  Future<Map<String, dynamic>> updatePieceModel(int id, Map<String, dynamic> body) async {
    updated.add(body);
    return model!;
  }
}

Future<void> _pump(WidgetTester tester, Widget screen) async {
  tester.view.physicalSize = const Size(1280, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: Directionality(textDirection: TextDirection.rtl, child: screen)));
  await tester.pumpAndSettle();
}

void main() {
  test('the photo is sized down with a thumbnail; what is not an image is said', () {
    final pair = modelPhotoPair(_png(2400, 1200))!;
    expect(img.findDecoderForData(pair.photo), isA<img.JpegDecoder>());
    final photo = img.decodeImage(pair.photo)!;
    final thumb = img.decodeImage(pair.thumbnail)!;
    expect((photo.width, photo.height), (photoSide, 600));
    expect((thumb.width, thumb.height), (thumbnailSide, 240));
    // the owner, 27 Nov 2026: «صور الموديلات تبدو متدنية الدقه» -- a list's box of 140 points is 280 to
    // 420 pixels on a phone, a reader or a Mac: a thumbnail of 240 was stretched
    expect(thumbnailSide, greaterThanOrEqualTo(480));
    expect(modelPhotoPair(Uint8List.fromList([1, 2, 3])), isNull);
  });

  testWidgets('no model yet: says what a model is, and makes the first', (tester) async {
    await _pump(tester, PieceModelsScreen(api: _FakeApi()));
    expect(find.text('لا موديلات بعد'), findsOneWidget);
    expect(find.byKey(const Key('models-new')), findsOneWidget);
  });

  testWidgets('a model card: its name, wage, pieces and sizes; a stopped one says so', (tester) async {
    await _pump(tester, PieceModelsScreen(api: _FakeApi(models: [_sun(), {..._sun(), 'id': 9, 'is_active': false}])));
    expect(find.text('أجرة متوقّعة 39.00 للجرام · 9 قطعة'), findsNWidgets(2), reason: 'a figure as money is written');
    expect(find.text('17'), findsNWidgets(2));
    expect(find.text('موقوف'), findsOneWidget);
  });

  testWidgets('a new model: its photo, its category\'s sizes, the wage said as a comparison', (tester) async {
    final api = _FakeApi();
    await _pump(tester, PieceModelFormScreen(api: api, categoryId: 3, pickPhoto: (_) async => _png(300, 200)));
    expect(find.byKey(const Key('model-wage-note')), findsOneWidget);
    expect(find.text('من نظام «مقاسات البناجر»'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('model-name')), 'بنجرة المفتول');
    await tester.enterText(find.byKey(const Key('model-wage')), '32');
    await tester.tap(find.byKey(const Key('model-size-12')));
    await tester.tap(find.byKey(const Key('model-size-13')));
    await tester.tap(find.byKey(const Key('model-photo')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('crop-skip')));           // the cut offered first (27 Nov 2026)
    await tester.pumpAndSettle();
    expect(find.text('تغيير الصورة'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model-save')));
    await tester.pumpAndSettle();
    final body = api.created.single;
    expect((body['category_id'], body['name'], body['expected_wage_per_gram']), (3, 'بنجرة المفتول', '32'));
    expect((body['size_ids'] as List).toSet(), {12, 13});
    expect(api.sent, ['model_photo', 'model_thumbnail'], reason: 'both sent to the store');
    expect((body['photo_id'], body['thumbnail_id']), (61, 62));
    expect(body.values.whereType<String>().where((v) => v.startsWith('data:')), isEmpty, reason: 'never text');
  });

  testWidgets('a category with no size system says where to choose one', (tester) async {
    await _pump(tester, PieceModelFormScreen(api: _FakeApi(), categoryId: 4));
    expect(find.byKey(const Key('model-no-system')), findsOneWidget);
    expect(find.byType(FilterChip), findsNothing);
  });

  testWidgets('a model pieces are of: its category stays, it is stopped not deleted, its photo kept', (tester) async {
    final api = _FakeApi(model: _sun());
    await _pump(tester, PieceModelFormScreen(api: api, modelId: 7));
    final category = tester.widget<DropdownButtonFormField<int>>(find.byKey(const Key('model-category')));
    expect(category.onChanged, isNull);
    expect(find.byKey(const Key('model-delete')), findsNothing);
    expect(find.byKey(const Key('model-stop')), findsOneWidget);
    await tester.tap(find.byKey(const Key('model-save')));
    await tester.pumpAndSettle();
    expect(api.updated.single.containsKey('photo_id'), isFalse, reason: 'an unchanged photo is not sent again');
  });

  // Cut to the piece when chosen (the owner, 27 Nov 2026): a square the piece fills, its frame moved and
  // zoomed -- or the photo as it is.
  test('the square cut is what the frame shows, in the photo\'s pixels', () {
    const side = 300.0;
    final cover = side / 800;                                // a 1200 x 800 photo covering the square
    final centred = Matrix4.identity()..translateByDouble((side - 1200 * cover) / 2, 0, 0, 1);
    expect(cropRectOf(const Size(1200, 800), side, centred), const Rect.fromLTWH(200, 0, 800, 800));
    final zoomed = Matrix4.identity()
      ..translateByDouble(-side / 2 + (side - 1200 * cover), -side / 2, 0, 1)
      ..scaleByDouble(2, 2, 1, 1);
    final cut = cropRectOf(const Size(1200, 800), side, zoomed);
    expect((cut.width, cut.height), (400, 400), reason: 'twice as close: half the side');
  });

  for (final (button, size) in [('crop-use', (200, 200)), ('crop-skip', (300, 200))]) {
    testWidgets('a photo chosen is cut to its square, or kept whole: $button', (tester) async {
      final api = _FakeApi();
      await _pump(tester, PieceModelFormScreen(api: api, categoryId: 3, pickPhoto: (_) async => _png(300, 200)));
      await tester.tap(find.byKey(const Key('model-photo')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('crop-frame')), findsOneWidget, reason: 'the frame to cut it in, first');
      await tester.tap(find.byKey(Key(button)));
      await tester.pumpAndSettle();
      final photo = img.decodeImage(Uint8List.fromList(api.sentBytes.first))!;
      expect((photo.width, photo.height), size);
      expect(api.sent, ['model_photo', 'model_thumbnail']);
    });
  }

  // Tapped in a list, a model's photo opens whole (the owner, 27 Nov 2026): its engraving is what tells
  // one model from another, and a list's box is too small for it.
  testWidgets('a model\'s photo in a list opens whole on a tap', (tester) async {
    ModelImage.forgetRead();
    final api = _FakeApi();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SizedBox(height: 56, width: 56,
          child: ModelImage(api: api, attachmentId: 62, fullId: 61))),
    ));
    await tester.pumpAndSettle();
    expect(api.read, [62]);
    await tester.tap(find.byType(ModelImage));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('model-photo-full')), findsOneWidget);
    expect(api.read, [62, 61], reason: 'the photo itself, not its thumbnail');
    expect(find.byType(InteractiveViewer), findsOneWidget, reason: 'pinched to look closer');
  });

  testWidgets('a model\'s photo is read through the server, once however often it is shown', (tester) async {
    ModelImage.forgetRead();
    final api = _FakeApi();
    await tester.pumpWidget(MaterialApp(
      home: Column(children: [
        SizedBox(height: 120, child: ModelImage(api: api, attachmentId: 62)),
        SizedBox(height: 120, child: ModelImage(api: api, attachmentId: 62)),
      ]),
    ));
    await tester.pumpAndSettle();
    expect(api.read, [62]);
    expect(find.byType(Image), findsNWidgets(2));
  });

  // The owner, 30 Nov 2026: «ما رأيك ان تآخذ جولة في الموديلات واضافة موديل». Drawn light and dark at
  // three widths -- what it found:
  testWidgets('«موديل جديد» reads on the light bar: the bar\'s ink, not its gold', (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: LightTheme.theme,
      home: Directionality(textDirection: TextDirection.rtl, child: PieceModelsScreen(api: _FakeApi())),
    ));
    await tester.pumpAndSettle();
    final button = tester.widget<TextButton>(find.byKey(const Key('models-new')));
    expect(button.style?.foregroundColor?.resolve({}), LightTheme.theme.appBarTheme.foregroundColor);
  });

  testWidgets('searched as it is typed, no Enter needed', (tester) async {
    final api = _FakeApi(models: [_sun()]);
    await _pump(tester, PieceModelsScreen(api: api));
    api.asked.clear();
    await tester.enterText(find.byKey(const Key('models-search')), 'شمس');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(api.asked, ['شمس']);
  });

  testWidgets('the expected wage said: a comparison, and the station\'s figure for a batch\'s piece', (tester) async {
    await _pump(tester, PieceModelFormScreen(api: _FakeApi(), categoryId: 3));
    expect(tester.widget<Text>(find.byKey(const Key('model-wage-note'))).data, contains('المحطة'));
    await tester.enterText(find.byKey(const Key('model-wage')), 'abc');
    await tester.tap(find.byKey(const Key('model-save')));
    await tester.pumpAndSettle();
    expect(find.text('اكتب رقمًا، أو اتركها فارغة'), findsOneWidget, reason: 'refused before it is sent');
  });

  testWidgets('its wage shown as written: 39, not 39.0', (tester) async {
    await _pump(tester, PieceModelFormScreen(api: _FakeApi(model: _sun()), modelId: 7));
    expect(tester.widget<TextFormField>(find.byKey(const Key('model-wage'))).controller!.text, '39');
  });

  testWidgets('a category locked by its pieces says why', (tester) async {
    await _pump(tester, PieceModelFormScreen(api: _FakeApi(model: _sun()), modelId: 7));
    expect(find.byKey(const Key('model-category-locked')), findsOneWidget);
  });

  testWidgets('all its category\'s sizes at once, and none again', (tester) async {
    final api = _FakeApi();
    await _pump(tester, PieceModelFormScreen(api: api, categoryId: 3));
    await tester.tap(find.byKey(const Key('model-sizes-all')));
    await tester.pumpAndSettle();
    bool on(int id) => tester.widget<FilterChip>(find.byKey(Key('model-size-$id'))).selected;
    expect([on(11), on(12), on(13)], [true, true, true]);
    await tester.tap(find.byKey(const Key('model-sizes-all')));
    await tester.pumpAndSettle();
    expect([on(11), on(12), on(13)], [false, false, false]);
  });

  testWidgets('on a phone the name first, the photo after; on a wide screen a width the eye follows', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Directionality(textDirection: TextDirection.rtl, child: PieceModelFormScreen(api: _FakeApi(), categoryId: 3)),
    ));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(const Key('model-name'))).top,
        lessThan(tester.getRect(find.byKey(const Key('model-photo'))).top));
    tester.view.physicalSize = const Size(1600, 1000);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(const Key('model-name'))).width, lessThanOrEqualTo(700));
  });
}
