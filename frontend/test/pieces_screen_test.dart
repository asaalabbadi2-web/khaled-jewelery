// «القطع» (the owner, 16 Nov 2026; ADR-087): the pieces' list the server
// searches, filters, sorts and pages -- a table on a computer, cards on a
// phone, a piece's card with its receiving's facts, and its name and
// description the only things edited. The items' list while receiving is
// off; the pieces' once it works -- one door.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/models/app_user_model.dart';
import 'package:frontend/models/safe_box_model.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/settings_provider.dart';
import 'package:frontend/screens/items_or_pieces_screen.dart';
import 'package:frontend/screens/items_screen_enhanced.dart';
import 'package:frontend/screens/pieces_screen.dart';
import 'package:frontend/utils/bidi.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _piece(String code, String name, double weight,
        {String state = 'in_stock', double? wage, String? tag, double stones = 0, String? place = 'المعرض',
        Map<String, dynamic>? model, Map<String, dynamic>? size, int? codingId, int? splitPartId,
        Map<String, dynamic>? lastCounted, Map<String, dynamic>? lastSeen, String? weightSource,
        Map<String, dynamic>? leftDocument}) =>
    {
      'coding_id': codingId,
      'split_part_id': splitPartId,
      'id': int.parse(code.substring(3)),
      'item_code': code,
      'barcode': code,
      'name': name,
      'description': null,
      'karat': '21',
      'weight': weight,
      'stones_weight': stones,
      'wage': wage,
      'wage_known': wage != null,
      'tag': tag,
      'state': state,
      'in_stock': state == 'in_stock',
      'location': place == null ? null : {'id': 7, 'name': place},
      'left_at': state == 'in_stock' ? null : '2026-11-10',
      'category_id': 3,
      'category_name': 'بنجرة ذهب 21',
      'model': model,
      'size': size,
      'last_counted': lastCounted,
      'last_seen': lastSeen,
      'weight_source': weightSource,
      'left_document': leftDocument,
      'received': {
        'kind': 'receipt',
        'date': '2027-01-03',
        'document': 'REC-2027-00012',
        'invoice_id': 40,
        'supplier_name': 'المورد أ'
      },
    };

class _FakeApi extends ApiService {
  _FakeApi({this.pieces, this.fail = false});

  final List<Map<String, dynamic>>? pieces;
  final bool fail;
  /// While set, a reading waits for it -- the list as it loads (its bar shown).
  Completer<void>? hold;
  /// The pieces the filter matched, as the server counts them (none: the server said nothing).
  Map<String, dynamic>? matched;
  final asked = <Map<String, Object?>>[];
  /// The count record's filters each reading asked (ADR-115 م1).
  final askedCount = <(String?, String?)>[];
  /// The other filters each reading asked (ADR-115 م3), as the server reads them.
  final askedMore = <Map<String, String>>[];
  final exported = <Map<String, String>>[];

  @override
  Future<Map<String, dynamic>> itemSections() async => {
        'sections': [
          {'id': 4, 'name': 'أساور', 'is_active': true},
        ],
      };

  @override
  Future<List<dynamic>> getSuppliers() async => [
        {'id': 9, 'name': 'المورد أ'},
      ];

  @override
  Future<Map<String, dynamic>> exportPieces(Map<String, String> query) async {
    exported.add(query);
    return {
      'id': 'pieces', 'title': 'القطع', 'basis': 'documents', 'read_at': '2026-12-15T18:00:00',
      'columns': [{'key': 'item_code', 'label': 'رقم القطعة', 'kind': 'text'}, {'key': 'weight', 'label': 'الوزن', 'kind': 'grams'}],
      'rows': [{'item_code': 'KJ-000241', 'weight': 12.4}, {'item_code': 'KJ-000233', 'weight': 4.1}],
      'totals': {'weight': 16.5}, 'checks': [],
    };
  }
  final edits = <Map<String, dynamic>>[];
  final uncoded = <(int, String)>[];

  /// Sent with its gold to «بلا تصنيف» (17 Dec 2026).
  final sentToUnclassified = <int>[];

  @override
  Future<Map<String, dynamic>> uncodePiece(int pieceId, String reason, {bool toUnclassified = false}) async {
    if (toUnclassified) sentToUnclassified.add(pieceId);
    uncoded.add((pieceId, reason));
    return {'piece': {'id': pieceId, 'uncoded_at': '2026-11-28T09:00:00'}};
  }

  @override
  Future<Map<String, dynamic>> getPieces({
    String? q,
    int? categoryId,
    int? karat,
    int? safeBoxId,
    String? modelId,
    String? sizeId,
    String state = 'in_stock',
    bool untagged = false,
    String? count,
    String? seenBefore,
    PiecesMoreFilters more = const PiecesMoreFilters(),
    String sort = 'number',
    bool ascending = false,
    int page = 1,
    int perPage = 25,
    ApiCancelToken? cancel,
  }) async {
    askedCount.add((count, seenBefore));
    askedMore.add(more.query);
    asked.add({'q': q, 'category': categoryId, 'karat': karat, 'place': safeBoxId, 'state': state, 'sort': sort,
               'asc': ascending, 'page': page, 'model': modelId, 'size': sizeId, 'untagged': untagged});
    if (hold != null) await hold!.future;
    if (fail) throw ApiException.text('الخادم لا يجيب');
    final list = pieces ??
        [
          _piece('KJ-000241', 'بنجرة حرير', 12.4, wage: 160, tag: 'EPC1',
              model: {'id': 5, 'name': 'بنجرة الشمس'}, size: {'id': 12, 'label': '18'}),
          _piece('KJ-000238', 'طقم شمس بعقد وحلق وتصميم طويل الاسم', 56, wage: 2184, stones: 1.2, tag: 'EPC2'),
          _piece('KJ-000233', 'خاتم وتر', 4.1, weightSource: 'typed',
              lastCounted: {'date': '2026-12-15', 'verdict': 'missing', 'verdict_words': 'ناقصة'},
              lastSeen: {'date': '2026-12-13', 'verdict': 'elsewhere', 'verdict_words': 'في غير موقعها',
                         'place': {'id': 7, 'name': 'المعرض'}}),
        ];
    return {
      'pieces': list,
      'total': 186,
      'page': page,
      'per_page': perPage,
      'summary': {'in_stock_count': list.isEmpty ? 0 : 186, 'in_stock_weight': 2412.6, 'in_stock_untagged': 12, 'sold_this_month': 41},
      'matched': matched ?? {'count': 186, 'weight': 2412.6, 'untagged': 12},
    };
  }

  /// A piece's history as the server says it (ADR-115 م2).
  final historyAsked = <int>[];

  @override
  Future<Map<String, dynamic>> getPieceHistory(int pieceId) async {
    historyAsked.add(pieceId);
    return {
      'piece': {'id': pieceId},
      'events': [
        {'at': '2026-12-10T09:00:00', 'kind': 'born', 'words': 'رُمّزت من ذهب «المعرض» بلا رقم (دفعة ترميز 7)، في «المعرض»',
         'by': 'saleh'},
        {'at': '2026-12-11T10:00:00', 'kind': 'sold', 'words': 'بيعت بفاتورة SELL-2026-2088 — سارة',
         'document': {'type': 'invoice', 'number': 'SELL-2026-2088'}},
        {'at': '2026-12-13T14:41:00', 'kind': 'counted', 'verdict': 'missing',
         'words': 'تحقّق في «المعرض»: ناقصة', 'document': {'type': 'piece_scan', 'id': 51}},
      ],
    };
  }

  // Its label (ADR-097 ط4): each request recorded; the printer answers as told.
  final printed = <Map<String, dynamic>>[];
  String printOutcome = 'completed';
  String? stopCode;
  int _job = 0;

  @override
  Future<Map<String, dynamic>> labelPreview(int pieceId) async => {
        'faces': {'code': 'KJ-000$pieceId', 'number': 'KJ-000$pieceId', 'weight': '10.00g', 'karat': '21K',
                  'name': 'بنجرة أ', 'marks': null},
      };

  @override
  Future<Map<String, dynamic>> printPieceLabel(int pieceId, Map<String, dynamic> body) async {
    printed.add({...body, 'piece_id': pieceId});
    if (printOutcome == 'not_ready') {
      return {
        'job': {'id': ++_job, 'item_id': pieceId, 'kind': body['kind'], 'status': 'pending', 'last_attempt': null},
        'printer': {'ready': false, 'stops': ['paper_out'], 'message': 'انتهت الملصقات: ضع لفة جديدة ثم أعد المحاولة'},
      };
    }
    final failed = printOutcome == 'failed';
    return {
      'job': {
        'id': ++_job, 'item_id': pieceId, 'kind': body['kind'], 'status': printOutcome,
        'last_attempt': {
          'id': 900 + _job, 'generation': 1, 'printed': !failed, 'written': !failed, 'verified': !failed,
          'error_code': failed ? stopCode : null,
          'message': failed ? 'انتهت الملصقات: ضع لفة جديدة ثم أعد المحاولة' : null,
        },
      },
    };
  }

  @override
  Future<List<dynamic>> getCategories({bool includeInactive = false}) async => [
        {'id': 3, 'name': 'بنجرة ذهب 21', 'tracking': 'piece', 'size_system_id': 1},
        {'id': 4, 'name': 'سلسال 21', 'tracking': 'weight'},
      ];

  @override
  Future<List<SafeBoxModel>> getSafeBoxes({
    String? safeType,
    bool? isActive,
    int? karat,
    bool includeAccount = false,
    bool includeBalance = false,
  }) async =>
      [SafeBoxModel(id: 7, name: 'المعرض', safeType: 'gold', accountId: 70, stockLocation: 'showroom')];

  /// What the server says changed, as it says it: {field: [before, after]}.
  Map<String, dynamic> changedAnswer = const {};

  @override
  Future<Map<String, dynamic>> updatePiece(int id, Map<String, dynamic> body) async {
    edits.add({'id': id, ...body});
    return {'piece': {'id': id, 'item_code': 'KJ-000$id'}, 'changed': changedAnswer};
  }

  @override
  Future<List<Map<String, dynamic>>> getPieceModels({int? categoryId, String? q, bool includeInactive = false}) async => [
        {
          'id': 5, 'name': 'بنجرة الشمس', 'is_active': true, 'category': {'id': 3, 'name': 'بنجرة ذهب 21'},
          'sizes': [
            {'id': 11, 'label': '17', 'position': 1},
            {'id': 12, 'label': '18', 'position': 2},
          ],
        },
      ];

  @override
  Future<List<Map<String, dynamic>>> getSizeSystems() async => [
        {
          'id': 1, 'name': 'مقاسات البناجر', 'categories': [],
          'sizes': [
            {'id': 11, 'label': '17', 'position': 1, 'pieces': 0},
            {'id': 12, 'label': '18', 'position': 2, 'pieces': 0},
            {'id': 13, 'label': '19', 'position': 3, 'pieces': 0},
          ],
        },
      ];

  @override
  Future<List<dynamic>> getItems({bool? inStockOnly, int? categoryId, int? excludeCategoryId}) async => [];
}

Future<void> _mount(WidgetTester tester, Widget screen,
    {Size size = const Size(1280, 900), bool receiving = true, bool coding = false,
    List<String> permissions = const ['items.view', 'items.edit']}) async {
  SharedPreferences.setMockInitialValues({
    'jwt_token': 'token',
    'auth_current_user': jsonEncode(AppUserModel.fromJson({
      'id': 3, 'username': 'manager', 'full_name': 'المدير', 'role': 'manager', 'is_active': true,
      'is_admin': false, 'employee_id': 15, 'effective_permissions': permissions,
      'permissions': null, 'must_change_password': false,
    }).toStorageMap()),
    'app_settings': jsonEncode({'main_karat': 21, 'receiving_active': receiving, 'coding_active': coding}),
  });
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final settings = SettingsProvider();
  await settings.loadSettings(fetchRemote: false);
  final auth = AuthProvider();
  await auth.init();
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>.value(value: auth),
      ChangeNotifierProvider.value(value: settings),
    ],
    child: MaterialApp(
      theme: LightTheme.theme,
      builder: (context, child) => Directionality(textDirection: TextDirection.rtl, child: child!),
      home: screen,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('ar');
    await initializeDateFormatting('en');
    final cairo = FontLoader('Cairo');
    for (final w in ['Regular', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$w.ttf'));
    }
    await cairo.load();
  });

  testWidgets('one door: the items while there are no pieces, the pieces once coding or receiving works', (tester) async {
    await _mount(tester, ItemsOrPiecesScreen(api: _FakeApi()), receiving: false);
    expect(find.byType(ItemsScreenEnhanced), findsOneWidget);
    expect(find.byType(PiecesScreen), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await _mount(tester, ItemsOrPiecesScreen(api: _FakeApi()), receiving: true);
    expect(find.byType(PiecesScreen), findsOneWidget);
    expect(find.byType(ItemsScreenEnhanced), findsNothing);
  });

  // the owner, 29 Nov 2026: «لماذا مازالت تظهر لي شاشة قائمة الاصناف القديمه ،اريد ان تظهر لي الجديدة»
  // -- coding open (2026's stock coded piece by piece), receiving not yet: the pieces, not the items
  testWidgets('coding open, receiving not yet: the door is the pieces', (tester) async {
    await _mount(tester, ItemsOrPiecesScreen(api: _FakeApi()), receiving: false, coding: true);
    expect(find.byType(PiecesScreen), findsOneWidget);
    expect(find.byType(ItemsScreenEnhanced), findsNothing);
  });

  // the owner, 10 Dec 2026: «اختصارات الكيبورد ... الا يجب ان تكون شاملة» -- the list's keys, as the invoices'
  testWidgets('the app\'s keys: Ctrl+F puts the cursor in the search, F5 asks the list again', (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api));
    expect(tester.widget<TextField>(find.byKey(const Key('pieces-search'))).focusNode!.hasFocus, isFalse);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byKey(const Key('pieces-search')));
    expect(field.focusNode!.hasFocus, isTrue);
    final asked = api.asked.length;
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    await tester.pumpAndSettle();
    expect(api.asked.length, asked + 1, reason: 'F5: the list read again');
  });

  // the owner, 13 Dec 2026: «بحث القطع ياخذ الحروف حرف حرف ويفقد التركيز من الحقل» -- the bar shown while
  // loading moved every row below it one place down, so the search field was built anew, without its focus
  testWidgets('typing in the search keeps its cursor while the list loads and after', (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api));
    final search = find.byKey(const Key('pieces-search'));
    await tester.tap(search);
    await tester.pump();
    FocusNode node() => tester.widget<TextField>(search).focusNode!;
    expect(node().hasFocus, isTrue);
    api.hold = Completer<void>();
    tester.testTextInput.enterText('ب');
    await tester.pump(const Duration(milliseconds: 400));   // the pause over: the list asked, still loading
    expect(find.byType(LinearProgressIndicator), findsOneWidget, reason: 'it loads');
    expect(node().hasFocus, isTrue, reason: 'loading: the cursor still in the field');
    api.hold!.complete();
    api.hold = null;
    await tester.pump();
    await tester.pump();
    expect(node().hasFocus, isTrue, reason: 'loaded: the cursor still in the field');
    tester.testTextInput.enterText('بن');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(tester.widget<TextField>(search).controller!.text, 'بن');
    expect(api.asked.last, containsPair('q', 'بن'));
    expect(node().hasFocus, isTrue);
  });

  testWidgets('a computer: the table, each piece its facts, state, place and receiving; the summary is the server\'s',
      (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api));
    expect(find.byKey(const Key('pieces-table')), findsOneWidget);
    expect(api.asked.single, {'q': '', 'category': null, 'karat': null, 'place': null, 'state': 'in_stock',
                              'sort': 'number', 'asc': false, 'page': 1, 'model': null, 'size': null,
                              'untagged': false});
    final table = tester.widget<DataTable>(find.byKey(const Key('pieces-table')));
    DataRow row(String code) => table.rows.firstWhere((r) => r.key == ValueKey('piece-row-$code'));
    bool says(DataRow r, String text) => r.cells.any((c) =>
        find.descendant(of: find.byWidget(c.child), matching: find.text(text), matchRoot: true).evaluate().isNotEmpty);
    for (final said in ['KJ-000238', '56.00 جم', '1.20 جم', '2,184 ر.س', '39.00 للجرام', 'المعرض', 'في المخزون',
                        '2027-01-03', 'المورد أ', 'رقاقة معتمدة']) {
      expect(says(row('KJ-000238'), said), isTrue, reason: said);
    }
    expect(says(row('KJ-000233'), 'بانتظار الفاتورة'), isTrue);
    expect(says(row('KJ-000233'), 'بلا بطاقة'), isTrue, reason: 'its label waiting (ADR-097)');
    expect(find.descendant(of: find.byKey(const Key('pieces-summary-in-stock')), matching: find.text('2,412.60')),
        findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('pieces-summary-untagged')), matching: find.text('12')),
        findsOneWidget);
    expect(find.text('الوزن المسجّل'), findsNothing, reason: 'the catalogue weights summed were not stock');
  });

  // the owner, 13 Dec 2026: «اليس من الافضل عند فلترة القطع ان يتغير الوزن والعدد وغيرها ديناميكيا»
  testWidgets('a filter asked: the summary says what it matched, the shop\'s under it; none: the shop\'s',
      (tester) async {
    final api = _FakeApi()..matched = {'count': 37, 'weight': 412.5, 'untagged': 3};
    await _mount(tester, PiecesScreen(api: api));
    Finder inBlock(String key, String text) =>
        find.descendant(of: find.byKey(Key('pieces-summary-$key')), matching: find.text(text));
    expect(find.byKey(const Key('pieces-summary-matched')), findsNothing, reason: 'no filter: the shop\'s');
    expect(inBlock('in-stock', '2,412.60'), findsOneWidget);
    expect(inBlock('untagged', '12'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('pieces-search')), 'بنجرة');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byKey(const Key('pieces-summary-in-stock')), findsNothing);
    expect(inBlock('matched', '37'), findsOneWidget);
    expect(inBlock('matched', '412.50'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('pieces-summary-matched-shop'))).data,
        'من 186 قطعة · 2,412.60 جم في المخزون');
    expect(inBlock('untagged', '3'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('pieces-summary-untagged-shop'))).data, 'من 12 في المخزون');
    expect(inBlock('sold', '41'), findsOneWidget, reason: 'sold this month: the shop\'s, no filter\'s');

    await tester.enterText(find.byKey(const Key('pieces-search')), '');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byKey(const Key('pieces-summary-matched')), findsNothing, reason: 'the filter gone: the shop\'s');
    expect(inBlock('in-stock', '2,412.60'), findsOneWidget);
  });

  testWidgets('sorting and filtering ask the server, from the first page', (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api));
    await tester.tap(find.text('الوزن').first);
    await tester.pump(const Duration(milliseconds: 50));
    expect(api.asked.last, containsPair('sort', 'weight'));
    await tester.tap(find.text('التالي'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(api.asked.last, containsPair('page', 2));
    await tester.tap(find.byKey(const Key('pieces-state')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('بيعت').last);
    await tester.pumpAndSettle();
    expect(api.asked.last, allOf(containsPair('state', 'sold'), containsPair('page', 1)));
    await tester.enterText(find.byKey(const Key('pieces-search')), 'KJ-0002');
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.asked.last, allOf(containsPair('q', 'KJ-0002'), containsPair('page', 1)));
  });

  for (final (device, size) in [('an iPhone', const Size(390, 844)), ('an SE', const Size(375, 667)),
                                ('a 360 phone', const Size(360, 780))]) {
    testWidgets('a phone ($device): cards, nothing past its edge, nothing cut but a long name', (tester) async {
      await _mount(tester, PiecesScreen(api: _FakeApi()), size: Size(size.width, 2000));
      expect(find.byKey(const Key('pieces-table')), findsNothing);
      expect(find.byKey(const ValueKey('piece-card-KJ-000241')), findsOneWidget);
      expect(tester.takeException(), isNull);
      final cut = <String>[];
      for (final e in find.byType(RichText).evaluate()) {
        final p = e.renderObject! as RenderParagraph;
        if (p.didExceedMaxLines) cut.add(p.text.toPlainText());
      }
      expect(cut, isEmpty, reason: 'cut on $device: $cut');
    });
  }

  testWidgets('a piece\'s card says its facts; only its name and description are edited', (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api), size: const Size(390, 2000));
    await tester.tap(find.byKey(const ValueKey('piece-card-KJ-000241')));
    await tester.pumpAndSettle();
    final card = find.byKey(const Key('piece-card'));
    for (final said in ['12.40', 'بلا أحجار', '160 ر.س · 12.90 للجرام', 'المعرض', 'مربوطة', 'REC-2027-00012']) {
      expect(find.descendant(of: card, matching: find.text(said)), findsOneWidget, reason: said);
    }
    for (final said in ['بنجرة الشمس', '18']) {
      expect(find.descendant(of: card, matching: find.text(said)), findsOneWidget, reason: said);
    }
    await tester.tap(find.text('تعديل الوصف والموديل والمقاس'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('piece-edit-name')), 'بنجرة حرير ناعمة');
    await tester.enterText(find.byKey(const Key('piece-edit-description')), 'نقش يدوي');
    await tester.tap(find.byKey(const Key('piece-edit-save')));
    await tester.pumpAndSettle();
    expect(api.edits.single,
        {'id': 241, 'name': 'بنجرة حرير ناعمة', 'description': 'نقش يدوي', 'model_id': 5, 'size_id': 12},
        reason: 'its words, nothing of its receiving');
    expect(find.byKey(const Key('piece-reprint-offer')), findsNothing, reason: 'its name is not on its label');
  });

  // The owner, 8 Dec 2026: «وجدت فيما بعد انه يمكننا تعديل المقاس وغيره في القطع». Its label carries its model and
  // its size: edited, the label printed says the old -- its reprint offered, the reason the edit itself.
  testWidgets('its size edited on a printed label: its reprint offered, the edit its reason', (tester) async {
    final api = _FakeApi(pieces: [_piece('KJ-000250', 'بنجرة ذهب 21', 20.0, wage: 800, tag: 'T')])
      ..changedAnswer = {'size': ['19', '18']};
    await _mount(tester, PiecesScreen(api: api));
    await tester.tap(find.byKey(const Key('piece-actions-KJ-000250')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تعديل الوصف والموديل والمقاس'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('piece-edit-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('piece-reprint-offer')), findsOneWidget);
    expect(find.textContaining('المقاس 19'), findsWidgets, reason: 'what the printed label says');
    await tester.tap(find.byKey(const Key('piece-reprint-now')));
    await tester.pumpAndSettle();
    final sent = api.printed.single;
    expect((sent['piece_id'], sent['kind']), (250, 'reprint'));
    expect('${sent['reason']}', contains('المقاس 19 ← 18'));
  });

  testWidgets('no pieces yet: it says where a piece is born', (tester) async {
    await _mount(tester, PiecesScreen(api: _FakeApi(pieces: const [])));
    expect(find.text('القطعة تولد عند الاستلام، في «محطة ترميز القطع».'), findsOneWidget);
  });

  // A piece's coding undone (the owner, 28 Nov 2026), with its reason -- its grams back to its category,
  // its chip stopped, by the server. Its own permission since 30 Nov 2026 (items.uncode): the manager's,
  // and the coder given it -- a stock batch's piece or a receipt's.
  testWidgets('whoever is given «إلغاء ترميز قطعة» undoes a piece\'s coding with its reason', (tester) async {
    final api = _FakeApi(pieces: [_piece('KJ-000250', 'بنجرة ذهب 21', 20.0, wage: 800, codingId: 6)]);
    await _mount(tester, PiecesScreen(api: api), permissions: const ['items.view', 'items.uncode']);
    await tester.tap(find.byKey(const Key('piece-actions-KJ-000250')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إلغاء الترميز'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('piece-uncode-reason')), 'رُمّزت بالخطأ');
    await tester.pump();
    await tester.tap(find.byKey(const Key('piece-uncode-sure')));
    await tester.pumpAndSettle();
    expect(api.uncoded, [(250, 'رُمّزت بالخطأ')]);
    expect(api.sentToUnclassified, isEmpty, reason: 'its category, as ever');
  });

  // The owner, 17 Dec 2026: sets coded as necklaces, undone, their gold left on «عقد ذهب 21». An open batch's
  // piece may send its gold to the place's «بلا تصنيف»; the dialog says where it goes.
  testWidgets('an open batch\'s piece undone with its gold to «بلا تصنيف»', (tester) async {
    final api = _FakeApi(pieces: [
      {..._piece('KJ-004000', 'عقد ذهب 21', 11.69, wage: 300, codingId: 30),
       'uncode_to_unclassified': true, 'location': {'id': 30, 'name': 'الذهب المعروض'}, 'karat': '21'},
    ]);
    await _mount(tester, PiecesScreen(api: api), permissions: const ['items.view', 'items.uncode']);
    await tester.tap(find.byKey(const Key('piece-actions-KJ-004000')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إلغاء الترميز'));
    await tester.pumpAndSettle();
    expect(find.textContaining('في «الذهب المعروض» بلا رقم'), findsOneWidget);
    await tester.tap(find.byKey(const Key('piece-uncode-to-unclassified')));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const Key('piece-uncode-grams-to'))).data,
        contains('«بلا تصنيف» عيار 21 في «الذهب المعروض»'));
    await tester.tap(find.byKey(const Key('piece-uncode-sure')));
    await tester.pumpAndSettle();
    expect(api.uncoded.single.$2, 'تصنيف خطأ');
    expect(api.sentToUnclassified, [api.uncoded.single.$1]);
  });

  testWidgets('a piece not of an open batch: no choice of where its gold goes', (tester) async {
    final api = _FakeApi(pieces: [_piece('KJ-000251', 'بنجرة استلام', 20.0, wage: 800)]);
    await _mount(tester, PiecesScreen(api: api), permissions: const ['items.view', 'items.uncode']);
    await tester.tap(find.byKey(const Key('piece-actions-KJ-000251')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إلغاء الترميز'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('piece-uncode-to-unclassified')), findsNothing);
  });

  testWidgets('no undoing a coding without its own permission, nor a split\'s part', (tester) async {
    final api = _FakeApi(pieces: [
      _piece('KJ-000250', 'بنجرة ذهب 21', 20.0, wage: 800, codingId: 6),
      _piece('KJ-000251', 'بنجرة استلام', 20.0, wage: 800),
      _piece('KJ-000252', 'إسوارة من طقم', 10.0, wage: 300, splitPartId: 4),
    ]);
    await _mount(tester, PiecesScreen(api: api), permissions: const ['items.view', 'items.delete']);
    await tester.tap(find.byKey(const Key('piece-actions-KJ-000250')));
    await tester.pumpAndSettle();
    expect(find.text('إلغاء الترميز'), findsNothing, reason: 'its own permission, not deleting items');
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    await _mount(tester, PiecesScreen(api: api), permissions: const ['items.view', 'items.uncode']);
    await tester.tap(find.byKey(const Key('piece-actions-KJ-000251')));
    await tester.pumpAndSettle();
    expect(find.text('إلغاء الترميز'), findsOneWidget, reason: 'a receipt\'s piece too');
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('piece-actions-KJ-000252')));
    await tester.pumpAndSettle();
    expect(find.text('إلغاء الترميز'), findsNothing, reason: 'a split\'s part: its split\'s');
  });

  testWidgets('a first load that fails says so, and tries again', (tester) async {
    final api = _FakeApi(fail: true);
    await _mount(tester, PiecesScreen(api: api));
    expect(find.text('تعذّر تحميل القطع'), findsOneWidget);
  });

  testWidgets('a piece given a model: only the model\'s sizes offered; none takes its size away', (tester) async {
    final api = _FakeApi(pieces: [_piece('KJ-000250', 'بنجرة ذهب 21', 20.0, wage: 800)]);
    await _mount(tester, PiecesScreen(api: api));
    expect(tester.getRect(find.byKey(const Key('piece-actions-KJ-000250'))).left, greaterThanOrEqualTo(0),
        reason: 'its menu on the screen, not past its edge');
    await tester.tap(find.byKey(const Key('piece-actions-KJ-000250')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تعديل الوصف والموديل والمقاس'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('piece-edit-model')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('بنجرة الشمس').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('piece-edit-size-5')));
    await tester.pumpAndSettle();
    expect(find.text('19'), findsNothing, reason: 'the model comes in 17 and 18');
    await tester.tap(find.text('18').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('piece-edit-save')));
    await tester.pumpAndSettle();
    expect((api.edits.single['model_id'], api.edits.single['size_id']), (5, 12));
  });

  testWidgets('the table says each piece\'s model and size; the list filters by them', (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api));
    final table = tester.widget<DataTable>(find.byKey(const Key('pieces-table')));
    final labels = [for (final c in table.columns) ((c.label as Text).data)];
    expect(labels.sublist(1, 4), ['الاسم', 'الموديل', 'المقاس']);
    expect(find.text('بنجرة الشمس'), findsWidgets);
    await tester.tap(find.byKey(const Key('pieces-model')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('بلا موديل').last);
    await tester.pumpAndSettle();
    expect(api.asked.last['model'], 'none');
    expect(find.byKey(const Key('pieces-size')), findsNothing, reason: 'a size is its category\'s: choose it first');
    await tester.tap(find.byKey(const Key('pieces-category')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('بنجرة ذهب 21').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pieces-size')), findsOneWidget);
    for (final door in ['pieces-models', 'pieces-size-systems', 'pieces-categories']) {
      expect(find.byKey(Key(door)), findsOneWidget, reason: door);
    }
  });

  // ── its label (ADR-097 ط4) ─────────────────────────────────────────────

  List<Map<String, dynamic>> waiting() => [
        _piece('KJ-000301', 'بنجرة أ', 10.0),
        _piece('KJ-000302', 'بنجرة ب', 11.0),
        _piece('KJ-000303', 'بنجرة ج', 12.0, tag: 'EPC3'),
      ];

  Future<void> choose(WidgetTester tester, String code) async {
    await tester.tap(find.byKey(Key('piece-select-$code')));
    await tester.pumpAndSettle();
  }

  testWidgets('«بلا بطاقة» asks the server for the pieces with no adopted tag', (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api));
    await tester.tap(find.byKey(const Key('pieces-untagged')));
    await tester.pumpAndSettle();
    expect((api.asked.last['untagged'], api.asked.last['page']), (true, 1));
  });

  testWidgets('«اطبع المحدد»: one after another through the engine, a printed one left', (tester) async {
    final api = _FakeApi(pieces: waiting());
    await _mount(tester, PiecesScreen(api: api));
    for (final code in ['KJ-000301', 'KJ-000302', 'KJ-000303']) {
      await choose(tester, code);
    }
    await tester.tap(find.byKey(const Key('pieces-print-selected')));
    await tester.pumpAndSettle();
    expect([for (final p in api.printed) p['piece_id']], [301, 302], reason: 'the tagged one not printed again');
    expect(api.printed.every((p) => p['run'] == true && p['kind'] == 'first'), isTrue);
    expect(api.printed.map((p) => p['request_key']).toSet(), hasLength(2), reason: 'a key each');
    expect(find.text('طُبعت 2 من 3 · تُركت 1 (مطبوعة أو تحتاج حسمًا)'), findsOneWidget);
  });

  testWidgets('«اطبع المحدد» stops at the printer\'s own stop: the rest not sent', (tester) async {
    final api = _FakeApi(pieces: waiting())
      ..printOutcome = 'failed'
      ..stopCode = 'paper_out';
    await _mount(tester, PiecesScreen(api: api));
    await choose(tester, 'KJ-000301');
    await choose(tester, 'KJ-000302');
    await tester.tap(find.byKey(const Key('pieces-print-selected')));
    await tester.pumpAndSettle();
    expect(api.printed, hasLength(1), reason: 'the next would fail as well');
    expect(find.textContaining('توقّفت الطباعة: انتهت الملصقات'), findsOneWidget);
  });

  testWidgets('a piece\'s menu prints through the engine; a printed one is reprinted with its reason',
      (tester) async {
    final api = _FakeApi(pieces: waiting());
    await _mount(tester, PiecesScreen(api: api));
    await tester.tap(find.byKey(const Key('piece-actions-KJ-000301')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('طباعة البطاقة'));
    await tester.pumpAndSettle();
    expect((api.printed.single['piece_id'], api.printed.single['kind']), (301, 'first'));
    expect(find.text('طباعة الباركود'), findsNothing, reason: 'not the items\' screen');
    await tester.tap(find.byKey(const Key('piece-actions-KJ-000303')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('طباعة البطاقة'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('confirm-reason')), 'تلفت');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-action')));
    await tester.pumpAndSettle();
    expect((api.printed.last['piece_id'], api.printed.last['kind'], api.printed.last['reason']),
        (303, 'reprint', 'تلفت'));
  });

  testWidgets('a piece\'s card shows its label as it prints', (tester) async {
    final api = _FakeApi(pieces: waiting());
    await _mount(tester, PiecesScreen(api: api));
    await tester.tap(find.text('بنجرة أ').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('label-preview-second')), findsOneWidget);
  });

  testWidgets('«اطبع المحدد» stops when the printer is not ready: nothing spent on the rest', (tester) async {
    final api = _FakeApi(pieces: waiting())..printOutcome = 'not_ready';
    await _mount(tester, PiecesScreen(api: api));
    await choose(tester, 'KJ-000301');
    await choose(tester, 'KJ-000302');
    await tester.tap(find.byKey(const Key('pieces-print-selected')));
    await tester.pumpAndSettle();
    expect(api.printed, hasLength(1));
    expect(find.textContaining('توقّفت الطباعة: انتهت الملصقات'), findsOneWidget);
  });

  testWidgets('a piece is said by what is sold as gold; stones priced apart are «+»', (tester) async {
    final within = {
      ..._piece('KJ-000250', 'بنجرة فصوص', 56.0, stones: 1.20),
      'stones_kind': 'as_gold', 'standing_weight': 56.0, 'net_weight': 54.80,
    };
    final apart = {
      ..._piece('KJ-000251', 'بنجرة مفصولة', 54.80, stones: 1.20),
      'stones_kind': 'priced', 'standing_weight': 56.0, 'net_weight': 54.80,
    };
    final api = _FakeApi(pieces: [within, apart]);
    await _mount(tester, PiecesScreen(api: api));
    final table = tester.widget<DataTable>(find.byKey(const Key('pieces-table')));
    DataRow row(String code) => table.rows.firstWhere((r) => r.key == ValueKey('piece-row-$code'));
    bool says(DataRow r, String text) => r.cells.any((c) =>
        find.descendant(of: find.byWidget(c.child), matching: find.text(text), matchRoot: true).evaluate().isNotEmpty);
    expect(says(row('KJ-000250'), '56.00 جم'), isTrue, reason: 'its stones counted as gold: sold at 56.00');
    expect(says(row('KJ-000250'), '1.20 جم'), isTrue);
    expect(says(row('KJ-000251'), '54.80 جم'), isTrue);
    expect(says(row('KJ-000251'), '+1.20 جم'), isTrue, reason: 'priced apart: added to its gold');
  });

  // ADR-115 م1 (the owner, 15 Dec 2026: «مع إعطاء أولوية قصوى لدقة سجل الجرد»): each piece its last count and its
  // last sighting, as the server said them; the list filtered by them.
  testWidgets('each piece its last count and last sighting; a piece never counted said so', (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api));
    final missing = find.byKey(const Key('piece-count-233'));
    expect(find.descendant(of: missing, matching: find.text(isolateLatin('2026-12-15 · ناقصة'))), findsOneWidget);
    expect(find.descendant(of: missing, matching: find.text(isolateLatin('رُئيت 2026-12-13 · المعرض (في غير موقعها)'))),
        findsOneWidget, reason: 'seen where the books held it elsewhere: said so');
    final never = find.byKey(const Key('piece-count-241'));
    expect(find.descendant(of: never, matching: find.text('لم يشملها جرد')), findsOneWidget);
    expect(find.descendant(of: never, matching: find.text('لم تُرَ في أي جرد')), findsOneWidget);
  });

  testWidgets('«الجرد» and «لم تُرَ منذ» ask the server, from the first page', (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api));
    await tester.tap(find.byKey(const Key('pieces-count')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('لم تُرَ في أي جرد').last);
    await tester.pumpAndSettle();
    expect((api.askedCount.last, api.asked.last['page']), (('never_seen', null), 1));
    await tester.tap(find.byKey(const Key('pieces-seen-before')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(api.askedCount.last.$2, matches(RegExp(r'^\d{4}-\d{2}-01$')), reason: 'the day, as the server reads it');
    await tester.tap(find.byKey(const Key('pieces-seen-before-clear')));
    await tester.pumpAndSettle();
    expect(api.askedCount.last, ('never_seen', null));
  });

  testWidgets("a piece's card says its last count and last sighting", (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api), size: const Size(390, 2000));
    await tester.tap(find.byKey(const ValueKey('piece-card-KJ-000233')));
    await tester.pumpAndSettle();
    final card = find.byKey(const Key('piece-card'));
    expect(find.descendant(of: card, matching: find.text(isolateLatin('2026-12-15 · ناقصة'))), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text(isolateLatin('2026-12-13 · المعرض (في غير موقعها)'))),
        findsOneWidget);
  });

  // ADR-115 م2 (the owner, 15 Dec 2026: «سجل حركة القطعة»): from its card and its menu, each event as the server said it
  testWidgets("a piece's history: from its card, each event the server's, the earliest first", (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api), size: const Size(390, 2000));
    await tester.tap(find.byKey(const ValueKey('piece-card-KJ-000233')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('piece-card-history')));
    await tester.pumpAndSettle();
    expect(api.historyAsked, [233]);
    final history = find.byKey(const Key('piece-history'));
    for (final (i, said) in [
      (0, 'رُمّزت من ذهب «المعرض» بلا رقم (دفعة ترميز 7)، في «المعرض»'),
      (1, 'بيعت بفاتورة SELL-2026-2088 — سارة'),
      (2, 'تحقّق في «المعرض»: ناقصة'),
    ]) {
      expect(find.descendant(of: find.byKey(Key('piece-history-$i')), matching: find.text(isolateLatin(said))),
          findsOneWidget, reason: said);
    }
    expect(find.descendant(of: history, matching: find.text(isolateLatin('2026-12-10 09:00 · saleh'))), findsOneWidget,
        reason: 'its moment and who');
    expect(find.descendant(of: find.byKey(const Key('piece-history-1')), matching: find.text(isolateLatin('2026-12-11 10:00'))),
        findsOneWidget, reason: 'its document said in its words once, not again under them');
  });

  testWidgets("a piece's menu opens its history too", (tester) async {
    final api = _FakeApi(pieces: [_piece('KJ-000241', 'بنجرة حرير', 12.4, wage: 160, tag: 'T')]);
    await _mount(tester, PiecesScreen(api: api));
    await tester.tap(find.byKey(const Key('piece-actions-KJ-000241')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('سجل الحركة'));
    await tester.pumpAndSettle();
    expect(api.historyAsked, [241]);
    expect(find.byKey(const Key('piece-history')), findsOneWidget);
  });

  // ADR-115 م3: the other filters, a sold piece's invoice and customer, and the export
  testWidgets('weight from and to, the section and the weight\'s source ask the server, from the first page',
      (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api));
    await tester.enterText(find.byKey(const Key('pieces-weight-min')), '3');
    await tester.enterText(find.byKey(const Key('pieces-weight-max')), '5.5');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(api.askedMore.last, {'weight_min': '3', 'weight_max': '5.5'});
    await tester.tap(find.byKey(const Key('pieces-section')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('أساور').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pieces-weight-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('مكتوب باليد').last);
    await tester.pumpAndSettle();
    expect(api.askedMore.last, {'section_id': '4', 'weight_min': '3', 'weight_max': '5.5', 'weight_source': 'typed'});
    expect(api.asked.last['page'], 1);
  });

  testWidgets('«فلاتر أخرى»: origin, supplier and the days received, said on its button', (tester) async {
    final api = _FakeApi();
    await _mount(tester, PiecesScreen(api: api));
    await tester.tap(find.byKey(const Key('pieces-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('more-origin')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('استلام من مورد').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('more-supplier')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('المورد أ').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('more-apply')));
    await tester.pumpAndSettle();
    expect(api.askedMore.last, {'origin': 'receipt', 'supplier_id': '9'});
    expect(find.text('فلاتر أخرى (2)'), findsOneWidget);
  });

  testWidgets("a sold piece says its invoice and customer; every piece its weight's source", (tester) async {
    final api = _FakeApi(pieces: [
      _piece('KJ-000301', 'خاتم', 3.0, state: 'sold', place: null, weightSource: 'scale',
          leftDocument: {'invoice_id': 70, 'number': 'SELL-2026-2194', 'kind': 'بيع', 'party': 'عميل نقدي'}),
    ]);
    await _mount(tester, PiecesScreen(api: api));
    final cell = find.byKey(const Key('piece-count-301'));
    expect(find.descendant(of: cell, matching: find.text(isolateLatin('SELL-2026-2194 — عميل نقدي'))), findsOneWidget,
        reason: 'where its place was');
    await _mount(tester, PiecesScreen(api: api), size: const Size(390, 2000));
    await tester.tap(find.byKey(const ValueKey('piece-card-KJ-000301')));
    await tester.pumpAndSettle();
    final card = find.byKey(const Key('piece-card'));
    expect(find.descendant(of: card, matching: find.text('الميزان')), findsOneWidget, reason: "its weight's source");
    expect(find.descendant(of: card, matching: find.text(isolateLatin('SELL-2026-2194 — عميل نقدي'))), findsOneWidget);
  });

  testWidgets("«تصدير Excel»: the list's own query, every piece, written as a workbook", (tester) async {
    final api = _FakeApi();
    final saved = <(String, List<int>)>[];
    await _mount(tester, PiecesScreen(api: api, saveFile: (name, bytes) async => saved.add((name, bytes))));
    await tester.tap(find.byKey(const Key('pieces-count')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('لم تُرَ في أي جرد').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pieces-export')));
    await tester.pumpAndSettle();
    expect(api.exported.single['count'], 'never_seen', reason: 'the filters the list shows, no other');
    expect(api.exported.single['state'], 'in_stock');
    expect(saved.single.$1, 'pieces_20261215.xlsx');
    expect(saved.single.$2.take(2).toList(), [0x50, 0x4B], reason: 'a workbook: a zip file');
  });
}
