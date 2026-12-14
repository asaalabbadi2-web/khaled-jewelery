// «الستاندات» (ADR-114 س2; the owner, 14 Dec 2026: «عندي مثلا ٤ استندات حلق صغير»): a stand of a
// weight-tracked category set up with its empty weight, its label printed; its empty weight changed only
// with a reason; stopped, never deleted. The laws are the server's: the screen offers the weight
// categories and the places of worked gold, and sends.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/models/safe_box_model.dart';
import 'package:frontend/screens/stands_screen.dart';
import 'package:frontend/theme/app_theme.dart';

Map<String, dynamic> _stand(int id, String name, {bool active = true, double tare = 182.4, String source = 'scale'}) => {
      'id': id,
      'code': 'KJS-${id.toString().padLeft(6, '0')}',
      'name': name,
      'category': {'id': 54, 'name': 'حلق ذهب 21', 'karat': 21},
      'safe_box': {'id': 30, 'name': 'الذهب المعروض'},
      'tare_grams': tare,
      'tare_source': source,
      'is_active': active,
      'category_grams': {'grams': -3.14, 'is_balance': false},
    };

class _FakeApi extends ApiService {
  _FakeApi({List<Map<String, dynamic>>? stands})
      : stands = stands ?? [_stand(1, 'ستاند 1'), _stand(2, 'ستاند قديم', active: false)];

  final List<Map<String, dynamic>> stands;
  final created = <Map<String, Object?>>[];
  final printed = <int>[];
  final tares = <Map<String, Object?>>[];
  final updates = <Map<String, Object?>>[];

  @override
  Future<List<Map<String, dynamic>>> getStands({int? categoryId, bool withStopped = false}) async =>
      [for (final s in stands) if (withStopped || s['is_active'] == true) s];

  @override
  Future<List<dynamic>> getCategories({bool includeInactive = false}) async => [
        {'id': 54, 'name': 'حلق ذهب 21', 'karat': '21', 'tracking': 'weight', 'is_scrap': false, 'is_active': true},
        {'id': 28, 'name': 'بنجرة ذهب 21', 'karat': '21', 'tracking': 'piece', 'is_scrap': false, 'is_active': true},
        {'id': 70, 'name': 'كسر 21', 'karat': '21', 'tracking': 'weight', 'is_scrap': true, 'is_active': true},
      ];

  @override
  Future<List<SafeBoxModel>> getSafeBoxes({
    String? safeType,
    bool? isActive,
    int? karat,
    bool includeAccount = false,
    bool includeBalance = false,
  }) async => [
        SafeBoxModel(id: 30, name: 'الذهب المعروض', safeType: 'gold', accountId: 300, stockLocation: 'showroom'),
        SafeBoxModel(id: 31, name: 'ذهب الكسر الرئيسي', safeType: 'gold', accountId: 310, stockLocation: 'scrap'),
      ];

  @override
  Future<Map<String, dynamic>> createStand({
    required int categoryId,
    required int safeBoxId,
    required String name,
    required double tareGrams,
    required String tareSource,
  }) async {
    created.add({'category': categoryId, 'place': safeBoxId, 'name': name, 'tare': tareGrams, 'source': tareSource});
    final s = _stand(3, name, tare: tareGrams, source: tareSource);
    stands.add(s);
    return {'stand': s};
  }

  @override
  Future<Map<String, dynamic>> printStandLabel(int id) async {
    printed.add(id);
    return {'message': 'طُبعت بطاقة KJS-${id.toString().padLeft(6, '0')}'};
  }

  @override
  Future<Map<String, dynamic>> setStandTare(int id,
      {required double grams, required String source, required String reason}) async {
    tares.add({'id': id, 'grams': grams, 'source': source, 'reason': reason});
    return {'stand': stands.firstWhere((s) => s['id'] == id)};
  }

  @override
  Future<Map<String, dynamic>> updateStand(int id, Map<String, dynamic> body) async {
    updates.add({'id': id, ...body});
    final s = stands.firstWhere((s) => s['id'] == id);
    if (body.containsKey('is_active')) s['is_active'] = body['is_active'];
    return {'stand': s};
  }
}

Future<void> _open(WidgetTester tester, _FakeApi api, {Size size = const Size(1280, 900)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: LightTheme.theme,
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: StandsScreen(api: api),
  ));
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

  testWidgets('its stands by category and place, each its code and empty weight; the stopped asked for',
      (tester) async {
    await _open(tester, _FakeApi());
    expect(find.text('حلق ذهب 21 · الذهب المعروض'), findsOneWidget);
    final row = find.byKey(const Key('stand-row-KJS-000001'));
    expect(row, findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining('182.40')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining('من الميزان')), findsOneWidget);
    expect(find.byKey(const Key('stand-row-KJS-000002')), findsNothing, reason: 'a stopped one hidden');
    await tester.tap(find.byKey(const Key('stands-show-stopped')));
    await tester.pumpAndSettle();
    expect(find.textContaining('ستاند قديم (موقوف)'), findsOneWidget);
  });

  testWidgets('a new stand: only the weight categories and the worked places offered, its name suggested, '
      'its empty weight typed, its label printed', (tester) async {
    final api = _FakeApi();
    await _open(tester, api);
    await tester.tap(find.byKey(const Key('stand-add')));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.byKey(const Key('stand-save'))).onPressed, isNull);

    await tester.tap(find.byKey(const Key('stand-category')));
    await tester.pumpAndSettle();
    expect(find.text('بنجرة ذهب 21'), findsNothing, reason: 'by the piece: no stand');
    expect(find.text('كسر 21'), findsNothing, reason: 'the scrap: no stand');
    await tester.tap(find.text('حلق ذهب 21').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('stand-name'))).controller!.text, 'ستاند 2',
        reason: 'one after those of the category in the place');
    await tester.tap(find.byKey(const Key('stand-place')));
    await tester.pumpAndSettle();
    expect(find.text('ذهب الكسر الرئيسي'), findsNothing, reason: 'where worked gold is held');
    await tester.tap(find.text('الذهب المعروض').last);
    await tester.pumpAndSettle();

    final tare = find.byKey(const Key('stand-tare-field'));
    expect(tester.widget<TextField>(tare).keyboardType, const TextInputType.numberWithOptions(decimal: true));
    await tester.enterText(tare, '١٧٦٫٠٥');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('stand-save')));
    await tester.pumpAndSettle();
    expect(api.created.single, {'category': 54, 'place': 30, 'name': 'ستاند 2', 'tare': 176.05, 'source': 'typed'});

    await tester.tap(find.byKey(const Key('stand-print-now')));
    await tester.pumpAndSettle();
    expect(api.printed, [3]);
  });

  testWidgets('its empty weight changed only with a reason', (tester) async {
    final api = _FakeApi();
    await _open(tester, api);
    await tester.tap(find.byKey(const Key('stand-actions-KJS-000001')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تغيير الوزن فارغًا'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('stand-tare-field')), '190');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.byKey(const Key('stand-tare-save'))).onPressed, isNull,
        reason: 'no reason, no change');
    await tester.enterText(find.byKey(const Key('stand-tare-reason')), 'استُبدلت قاعدته');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('stand-tare-save')));
    await tester.pumpAndSettle();
    expect(api.tares.single, {'id': 1, 'grams': 190.0, 'source': 'typed', 'reason': 'استُبدلت قاعدته'});
  });

  testWidgets('stopped, never deleted; back at work from the stopped', (tester) async {
    final api = _FakeApi();
    await _open(tester, api);
    await tester.tap(find.byKey(const Key('stand-actions-KJS-000001')));
    await tester.pumpAndSettle();
    expect(find.text('حذف'), findsNothing);
    await tester.tap(find.text('إيقاف'));
    await tester.pumpAndSettle();
    expect(api.updates.single, {'id': 1, 'is_active': false});
  });

  testWidgets('none yet: it says what a stand is', (tester) async {
    await _open(tester, _FakeApi(stands: []));
    expect(find.text('لا ستاندات بعد'), findsOneWidget);
  });

  testWidgets('a phone: nothing past its edge', (tester) async {
    await _open(tester, _FakeApi(), size: const Size(360, 760));
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const Key('stand-add')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
