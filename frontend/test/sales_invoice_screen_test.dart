import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/sales_race_refresh_provider.dart';
import 'package:frontend/models/safe_box_model.dart';
import 'package:frontend/providers/settings_provider.dart';
import 'package:frontend/services/scale/scale_service.dart';
import 'package:frontend/screens/piece_model_form_screen.dart' show ModelImage;
import 'package:frontend/screens/invoices_list_screen.dart';
import 'package:frontend/screens/sales_invoice_screen_v2.dart';
import 'package:frontend/utils/scan_feedback.dart';
import 'package:frontend/widgets/card_header_row.dart';
import 'package:frontend/widgets/inline_number_cell.dart';
import 'package:frontend/widgets/piece_split_dialog.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:frontend/utils/local_draft_store.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_scale_link.dart';
import 'support/reader_sdk.dart';
import 'support/signed_in.dart';
import 'support/fake_sales_api.dart';
import 'support/gold_price_answer.dart';
import 'support/payload_witness.dart';
import 'support/shots.dart';
import 'support/dark_text.dart';

/// SALES-UX-1 (the owner, 7 Oct 2026): the sales screen records what was
/// typed and sold -- no amount, weight or customer the seller did not mean.
/// Measured on the 6 Oct production copy: 2575 of 2576 sale lines are manual
/// or category lines; 21 «عميل نقدي» customers where there is to be one.
void main() {
  // the reader 2 trial, 15 Dec 2026 (the owner: «في الفواتير هل لا زال هناك تأثير؟» -- a chip read on the sale in the
  // reader app: «لم تضف»): the app is no browser, so the sale took it for a computer -- the search field focused, its
  // keyboard open, the reader heard nowhere. On the reader app the sale is the phone's: its panel, the reader heard.
  test("the reader's panel by the device: the phone's browser, and the reader app -- not a computer", () {
    expect(SalesInvoiceScreenV2.readerPanelOn(web: true, platform: TargetPlatform.android), isTrue);
    expect(SalesInvoiceScreenV2.readerPanelOn(web: true, platform: TargetPlatform.iOS), isTrue);
    expect(SalesInvoiceScreenV2.readerPanelOn(web: false, platform: TargetPlatform.android), isTrue,
        reason: 'the reader app: the reader types nothing, it is heard through the panel or not at all');
    expect(SalesInvoiceScreenV2.readerPanelOn(web: true, platform: TargetPlatform.windows), isFalse);
    expect(SalesInvoiceScreenV2.readerPanelOn(web: false, platform: TargetPlatform.macOS), isFalse);
  });

  setUpAll(() async {
    final cairo = FontLoader('Cairo');
    for (final w in ['Regular', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$w.ttf'));
    }
    await cairo.load();
  });

  final draftKey = LocalDraftStore.keyFor('yasargold_sales_invoice_complete_later_v2', testUserId);

  /// One manual line of 10 g of 21k sold at [total] (1,000.00) in all.
  Map<String, dynamic> draft({
    double total = 1000.0,
    int? customerId,
    String customAmount = '',
    int? paymentMethodId = 1,
    List<Map<String, dynamic>> payments = const [],
  }) => {
    'version': 1,
    'branch_id': 1,
    'customer_id': customerId,
    'custom_amount': customAmount,
    'selected_payment_method_id': paymentMethodId,
    'payments': payments,
    'items': [
      {
        'name': 'سلسال',
        'karat': 21,
        'weight': 10.0,
        'wage': 0,
        'count': 1,
        'tax_rate': 0,
        'has_manual_total': true,
        'manual_total': total,
      },
    ],
  };

  const paidInFull = [
    {
      'payment_method_id': 1,
      'payment_method_name': 'نقداً',
      'amount': 1000.0,
      'commission_rate': 0,
      'commission_amount': 0,
      'commission_vat': 0,
      'net_amount': 1000.0,
      'settlement_days': 0,
    },
  ];

  Future<void> open(
    WidgetTester tester, {
    required FakeSalesApi api,
    Map<String, dynamic>? saved,
    Map<String, dynamic> appSettings = const {},
    List<Map<String, dynamic>> items = const [],
    List<Map<String, dynamic>> customers = const [],
    bool scrap = false,
    int? editId,
    Map<String, dynamic>? editData,
    ThemeData? theme,
    bool readerPanel = false,
    AuthProvider? auth,
    ScaleService? scale,
  }) async {
    SharedPreferences.setMockInitialValues({
      ...signedInAs(),
      if (saved != null) draftKey: jsonEncode(saved),
      'app_settings': jsonEncode({
        'sales_vat_enabled': false,
        'main_karat': 21,
        ...appSettings,
      }),
    });
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // The screen reads the settings it is given; the app loads them at start.
    final settings = SettingsProvider();
    await settings.loadSettings(fetchRemote: false);
    final user = auth ?? await signedInAuth();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: user),
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider(create: (_) => SalesRaceRefreshProvider()),
          if (scale != null) ChangeNotifierProvider<ScaleService>.value(value: scale),
        ],
        child: MaterialApp(
          theme: theme ?? LightTheme.theme,
          // the app's language, as main.dart sets it: Arabic, right to left -- its dialogs too, drawn on the
          // app's layer, not the screen's (the owner, 9 Dec 2026: «العناصر جهة اليسار وليس اليمين»)
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => Directionality(
                          textDirection: TextDirection.rtl,
                          child: SalesInvoiceScreenV2(
                            // The app hands copies it may add to.
                            items: List.of(items),
                            customers: List.of(customers),
                            apiService: api,
                            scrap: scrap,
                            editInvoiceId: editId,
                            editInvoiceData: editData,
                            readerPanel: readerPanel,
                          ),
                        ),
                      ),
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (find.text('استعادة').evaluate().isNotEmpty) {
      await tester.tap(find.text('استعادة'));
      await tester.pumpAndSettle();
    }
  }

  /// A save in flight spins; pumpAndSettle would not return.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// The screen's own save button (its label says what is due when unpaid).
  Finder saveButton() => find.ancestor(
    of: find.byIcon(Icons.check_circle_outline),
    matching: find.byWidgetPredicate((w) => w is FilledButton),
  );

  /// Paying is a method's button: it takes the amount typed, or what remains.
  Finder addPaymentButton() => find.byKey(const Key('quick-pay-1'));

  group('money as typed (stage 1)', () {
    testWidgets('an amount typed in Arabic digits is the amount paid, not '
        'the whole remainder', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(customAmount: '٥٠٠'),
      );

      await tester.tap(addPaymentButton());
      await tester.pumpAndSettle();

      expect(find.textContaining('المتبقي: 500.00'), findsOneWidget);
    });

    testWidgets('an amount typed with a thousands comma is read too', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), saved: draft(total: 2500));

      await tester.enterText(find.widgetWithText(TextField, 'المبلغ'), '1,000');
      await tester.tap(addPaymentButton());
      await tester.pumpAndSettle();

      expect(find.textContaining('المتبقي: 1,500.00'), findsOneWidget);
    });

    testWidgets('an amount it cannot read adds nothing, and says so', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(customAmount: '5o0'),
      );

      await tester.tap(addPaymentButton());
      await tester.pumpAndSettle();

      expect(find.textContaining('المتبقي: 1,000.00'), findsOneWidget);
      expect(find.textContaining('لم يُقرأ المبلغ'), findsOneWidget);
    });

    testWidgets('a sale is saved once, however often save is pressed', (
      tester,
    ) async {
      final api = FakeSalesApi()..hold = Completer<void>();
      await open(
        tester,
        api: api,
        saved: draft(payments: paidInFull),
      );

      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      expect(api.added, hasLength(1));

      await tester.tap(saveButton(), warnIfMissed: false);
      await settle(tester);
      expect(find.text('مراجعة فاتورة بيع'), findsNothing);
      expect(api.added, hasLength(1));
      api.hold!.complete();
      await settle(tester);
    });
  });

  group('a sale on credit (stage 1)', () {
    testWidgets('with partial payments on, an unpaid sale can be saved', (
      tester,
    ) async {
      final api = FakeSalesApi();
      await open(
        tester,
        api: api,
        saved: draft(customerId: 30),
        customers: [
          {'id': 30, 'name': 'مؤسسة الأمل'},
        ],
        appSettings: {'allow_partial_invoice_payments': true},
      );

      final button = tester.widget<FilledButton>(saveButton());
      expect(button.onPressed, isNotNull);
      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      expect(api.added.single['amount_paid'], 0);
      expect(api.added.single['customer_id'], 30);
    });

    testWidgets('with them off, it is paid in full first', (tester) async {
      await open(tester, api: FakeSalesApi(), saved: draft());

      final button = tester.widget<FilledButton>(saveButton());
      expect(button.onPressed, isNull);
    });
  });

  group('each piece is unique (stage 1)', () {
    const piece = {
      'id': 5,
      'name': 'خاتم سوليتير',
      'barcode': 'YAS000005',
      'karat': 21,
      'weight': 4.25,
      'wage': 0,
    };

    Future<void> scan(WidgetTester tester, String code) async {
      await tester.enterText(
        find.widgetWithText(TextField, 'امسح الباركود أو ابحث...'),
        code,
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    // The owner, 18 Nov 2026: «لم يتم تطبيق أجور الفاتورة على القطعة في
    // فاتورة البيع، ظهرت 0». A piece's wage is its invoice's (ADR-087 §6),
    // sent by the server per gram: its own, locked, no category's default
    // over it; its invoice not completed, it is not added, and says why.
    const coded = {
      'id': 41, 'item_code': 'KJ-000005', 'barcode': 'KJ-000005', 'name': 'بنجرة الشمس', 'karat': 21,
      'weight': 15.0, 'wage': 15.0, 'is_piece': true, 'wage_known': true, 'category_id': 1,
    };

    testWidgets('a coded piece takes its invoice\'s wage, locked, over the category\'s', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(categories: const [{'id': 1, 'name': 'بنجرة ذهب 21', 'karat': 21, 'default_wage': 30}])
          ..stockItems = [coded],
        items: [coded],
      );
      await scan(tester, 'KJ-000005');
      expect(find.text('1 صنف'), findsWidgets);
      expect(find.text('15.00'), findsWidgets, reason: 'its invoice\'s 15 a gram, not 0 nor the category\'s 30');
      expect(find.text('30.00'), findsNothing);
      expect(find.byIcon(Icons.lock), findsWidgets);
    });

    // the owner, 9 Dec 2026: «ديالوج قائمة الاصناف» -- 82 pieces named «بنجرة ذهب 21»: told apart by their model
    // and size; one on the invoice, or one whose receipt's invoice is not completed, said before the tap
    testWidgets('«اختر صنف»: each piece by its model and size, its letters searched as one, the unsellable said',
        (tester) async {
      Map<String, dynamic> bangle(int id, {String? model, String? size, bool known = true}) => {
            'id': id, 'item_code': 'KJ-0000$id', 'barcode': 'KJ-0000$id', 'name': 'بنجرة ذهب 21', 'karat': 21,
            'weight': 10.0 + id / 100, 'wage': 15.0, 'is_piece': true, 'wage_known': known, 'category_id': 1,
            'model_name': model, 'size_label': size,
          };
      final pieces = [
        bangle(51, model: 'بنجرة الشمس', size: '18'),
        bangle(52, model: 'بنجرة القمر', size: '19'),
        bangle(53, known: false),
      ];
      await open(
        tester,
        api: FakeSalesApi(categories: const [{'id': 1, 'name': 'بنجرة ذهب 21', 'karat': 21, 'default_wage': 30}])
          ..stockItems = pieces,
        items: pieces,
      );
      await scan(tester, 'KJ-000051');
      await scan(tester, 'بنجره ذهب');                  // ه for ة: the three found, the list offered
      expect(find.byKey(const ValueKey('sale-item-choice-52')), findsOneWidget);
      expect(find.text('بنجرة القمر · مقاس 19 · KJ-000052'), findsOneWidget, reason: 'its model and size, its number once');
      expect(find.text('مضافة في الفاتورة'), findsOneWidget);
      expect(find.textContaining('بانتظار فاتورة الاستلام'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('sale-item-choice-51')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sale-item-choice-52')), findsOneWidget, reason: 'the one added: no tap');
      await tester.tap(find.byKey(const ValueKey('sale-item-choice-52')));
      await tester.pumpAndSettle();
      expect(find.text('2 صنف'), findsWidgets, reason: 'the other one added');
    });

    // the owner, 9 Dec 2026: «ابدأ» -- the list of one kind only: its category, then a model of it
    testWidgets('«اختر صنف» opened from «قائمة»: by its category, then a model of it', (tester) async {
      Map<String, dynamic> piece(int id, int category, String categoryName, String model) => {
            'id': id, 'item_code': 'KJ-0000$id', 'barcode': 'KJ-0000$id', 'name': categoryName, 'karat': 21,
            'weight': 10.0 + id / 100, 'wage': 15.0, 'is_piece': true, 'wage_known': true,
            'category_id': category, 'category_name': categoryName, 'model_name': model, 'size_label': null,
          };
      final pieces = [
        piece(61, 1, 'بنجرة ذهب 21', 'بنجرة الشمس'),
        piece(62, 1, 'بنجرة ذهب 21', 'بنجرة القمر'),
        piece(63, 2, 'خاتم ذهب 21', 'خاتم الوردة'),
      ];
      await open(
        tester,
        api: FakeSalesApi(categories: const [{'id': 1, 'name': 'بنجرة ذهب 21', 'karat': 21, 'default_wage': 30}])
          ..stockItems = pieces,
        items: pieces,
      );
      await tester.tap(find.byTooltip('قائمة'));
      await tester.pumpAndSettle();
      for (final id in [61, 62, 63]) {
        expect(find.byKey(ValueKey('sale-item-choice-$id')), findsOneWidget, reason: 'all, before any filter');
      }
      await shotWidths(tester, 'sale_items_dialog');
      await tester.tap(find.byKey(const Key('sale-items-category')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('خاتم ذهب 21').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sale-item-choice-63')), findsOneWidget);
      expect(find.byKey(const ValueKey('sale-item-choice-61')), findsNothing, reason: 'another category');
      await tester.tap(find.byKey(const Key('sale-items-category')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('بنجرة ذهب 21').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sale-items-model-1')));
      await tester.pumpAndSettle();
      expect(find.text('خاتم الوردة'), findsNothing, reason: 'only the models of its category');
      await tester.tap(find.text('بنجرة القمر').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sale-item-choice-62')), findsOneWidget);
      expect(find.byKey(const ValueKey('sale-item-choice-61')), findsNothing, reason: 'another model');
      expect(find.text('المعروض: 1 من 3'), findsOneWidget, reason: 'what it holds counted');
      // the order a menu, not a row of its own: the lightest first
      await tester.tap(find.byKey(const ValueKey('sale-items-model-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('كل الموديلات').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('sale-items-sort')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('الوزن: الأقل أولًا').last);
      await tester.pumpAndSettle();
      final top = tester.getTopLeft(find.byKey(const ValueKey('sale-item-choice-61'))).dy;
      expect(top, lessThan(tester.getTopLeft(find.byKey(const ValueKey('sale-item-choice-62'))).dy),
          reason: '10.61 above 10.62');
    });

    // the owner, 10 Dec 2026: «اضفت صوره لموديل ولكن قطعه في الفواتير لم تظهر بصورة الموديل» -- the home
    // screen hands the list it read when the app opened; the server's list read now is what the piece is
    testWidgets('a piece as the server says it now, not as the list handed from the app\'s opening', (tester) async {
      final handed = {...coded, 'wage_known': false, 'wage': null};            // read before the photo, the invoice
      final now = {...coded, 'model_thumbnail_id': 5, 'model_photo_id': 6, 'model_name': 'بنجرة الشمس'};
      await open(tester, api: FakeSalesApi()..stockItems = [now], items: [handed]);
      await scan(tester, 'KJ-000005');
      expect(find.textContaining('لم تُستكمل فاتورة استلامها'), findsNothing, reason: 'its invoice completed since');
      final photo = tester.widget<ModelImage>(find.byKey(const Key('sale-line-photo-41')).first);
      expect((photo.attachmentId, photo.fullId), (5, 6), reason: 'its model\'s photo added since');
    });

    // The owner, 1 Dec 2026: a piece read on the sale shows what it looks like -- its model's photo, the
    // seller sees the piece in hand is the one the label names; kept with the draft
    testWidgets('a piece read: its model\'s photo small beside its name, opened whole on a tap; kept in the draft',
        (tester) async {
      final shown = {...coded, 'model_thumbnail_id': 5, 'model_photo_id': 6};
      await open(tester, api: FakeSalesApi()..stockItems = [shown], items: [shown]);
      await scan(tester, 'KJ-000005');
      final photo = tester.widget<ModelImage>(find.byKey(const Key('sale-line-photo-41')).first);
      expect((photo.attachmentId, photo.fullId), (5, 6));
      await tester.pump(const Duration(seconds: 4));
      final kept = jsonEncode(jsonDecode((await SharedPreferences.getInstance()).getString(draftKey)!));
      expect(kept, contains('"model_thumbnail_id":5'));
      expect(kept, contains('"model_photo_id":6'));
    });

    testWidgets('a piece with no model\'s photo: its name alone, no empty box', (tester) async {
      await open(tester, api: FakeSalesApi()..stockItems = [coded], items: [coded]);
      await scan(tester, 'KJ-000005');
      expect(find.byType(ModelImage), findsNothing);
    });

    testWidgets('from the pools\' day a catalogue item costs its pool\'s wage; a coded piece its own', (tester) async {
      final weighed = <String, dynamic>{...piece, 'category_id': 1, 'wage': 9.0};
      final api = FakeSalesApi(categories: const [{'id': 1, 'name': 'بنجرة ذهب 21', 'karat': 21, 'default_wage': 30}])
        ..poolCosts = {1: 20.0}
        ..stockItems = [weighed, coded];
      await open(tester, api: api, items: [weighed, coded], appSettings: const {'wage_pools_active': true});
      await scan(tester, 'YAS000005');
      expect(api.poolAsked, [1]);
      expect(find.text('20.00'), findsWidgets, reason: 'its pool\'s, not its 9 nor the category\'s 30');
      await scan(tester, 'KJ-000005');
      expect(api.poolAsked, [1], reason: 'a piece is not asked of the pool');
      expect(find.text('15.00'), findsWidgets, reason: 'its own');
    });

    // «بيع جزء منه» (ADR-099; the owner, 23 Nov 2026): a set with one tag, the
    // customer buys a part -- the set split, its line gone, the parts chosen added
    // as any: a part by weight as its category's line, a part that is a piece by
    // its new number. Only for whoever is given «تفكيك قطعة».
    const set = {
      'id': 42, 'item_code': 'KJ-000123', 'barcode': 'KJ-000123', 'name': 'طقم ذهب 21', 'karat': 21,
      'weight': 40.0, 'wage': 30.0, 'is_piece': true, 'wage_known': true, 'category_id': 2,
    };
    const bracelet = {
      'id': 99, 'item_code': 'KJ-000456', 'barcode': 'KJ-000456', 'name': 'اساور 21', 'karat': 21,
      'weight': 10.0, 'wage': 30.0, 'is_piece': true, 'wage_known': true, 'category_id': 3,
    };
    const shopCategories = [
      {'id': 1, 'name': 'عقد ذهب 21', 'karat': 21, 'tracking': 'weight'},
      {'id': 2, 'name': 'طقم ذهب 21', 'karat': 21, 'tracking': 'piece'},
      {'id': 3, 'name': 'اساور 21', 'karat': 21, 'tracking': 'piece'},
    ];

    // ADR-114 س3 (the owner, 14 Dec 2026: «٤ استندات حلق صغير»): a stand's label read in the sale
    Map<String, dynamic> stand(int id, int categoryId, String categoryName, {bool active = true}) => {
          'id': id, 'code': 'KJS-${id.toString().padLeft(6, '0')}', 'name': 'ستاند $id', 'is_active': active,
          'category': {'id': categoryId, 'name': categoryName, 'karat': 21},
          'safe_box': {'id': 30, 'name': 'الذهب المعروض'}, 'tare_grams': 182.4, 'tare_source': 'scale',
        };

    testWidgets('a stand\'s label read: its category in the row, the cursor in the weight, the line as any category\'s',
        (tester) async {
      final api = FakeSalesApi(categories: shopCategories)..standsByCode = {'KJS-000003': stand(3, 1, 'عقد ذهب 21')};
      await open(tester, api: api);
      // as the reader does: the code and its Enter at once, the server's answer after them
      api.standHold = Completer<void>();
      await scan(tester, 'KJS-000003');
      api.standHold!.complete();
      await tester.pumpAndSettle();
      expect(api.standsAsked, ['KJS-000003']);
      expect(api.piecesAsked, isEmpty, reason: 'a stand is not a piece');
      final category = tester.widget<TextField>(find.byKey(const Key('sales-entry-category')));
      expect(category.controller!.text, 'عقد ذهب 21');
      final weight = tester.widget<TextField>(find.byKey(const Key('sales-entry-weight')));
      expect(weight.focusNode!.hasFocus, isTrue, reason: 'the weight sold is what is typed next');
      // the weight, Enter to the amount, Enter adds the line -- as any category's
      await tester.enterText(find.byKey(const Key('sales-entry-weight')), '3.25');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byKey(const Key('sales-entry-category'))).controller!.text, isEmpty,
          reason: 'the row starts over once its line is added');
      expect(find.text('عقد ذهب 21'), findsWidgets, reason: 'the line, named by its category');
      expect(find.textContaining('3.25'), findsWidgets, reason: 'its weight');
    });

    testWidgets('a stand stopped, unknown, or of a category the row does not offer: said, nothing chosen',
        (tester) async {
      final api = FakeSalesApi(categories: shopCategories)
        ..standsByCode = {'KJS-000004': stand(4, 1, 'عقد ذهب 21', active: false), 'KJS-000005': stand(5, 2, 'طقم ذهب 21')};
      await open(tester, api: api);
      await scan(tester, 'KJS-000004');
      expect(find.textContaining('موقوف'), findsWidgets);
      await scan(tester, 'KJS-000009');
      expect(find.textContaining('لا ستاند بالرمز'), findsWidgets);
      await scan(tester, 'KJS-000005');
      expect(find.textContaining('لا يُباع من صف التصنيف'), findsWidgets, reason: 'one by the piece is sold by its pieces');
      final category = tester.widget<TextField>(find.byKey(const Key('sales-entry-category')));
      expect(category.controller!.text, isEmpty);
    });

    testWidgets('the row offers the categories sold by weight, never one by the piece (4 Dec 2026)',
        (tester) async {
      await open(tester, api: FakeSalesApi(categories: shopCategories));
      await tester.enterText(find.byKey(const Key('sales-entry-category')), 'ذهب');
      await tester.pumpAndSettle();
      expect(find.text('عقد ذهب 21'), findsWidgets);
      expect(find.text('طقم ذهب 21'), findsNothing, reason: 'sold by its pieces: scan them');
    });

    testWidgets('a piece line sells a part of it only for whoever may split', (tester) async {
      await open(tester, api: FakeSalesApi(categories: shopCategories)..stockItems = [set], items: [set]);
      await scan(tester, 'KJ-000123');
      expect(find.byKey(const ValueKey('sale-line-split-0')), findsNothing);
    });

    testWidgets('«بيع جزء منه»: the set split, its line gone, the parts chosen added', (tester) async {
      final api = FakeSalesApi(categories: shopCategories)
        ..stockItems = [set]
        ..stockAfterSplit = [bracelet]
        ..piecesByTyped = {'KJ-000456': bracelet}
        ..splitAnswer = {
          'id': 1, 'item_code': 'KJ-000123', 'entry_number': 'JE-2026-08000', 'difference': 0.0,
          'parts': [
            {'category_id': 1, 'category_name': 'عقد ذهب 21', 'weight': 30.0, 'wage': 900.0, 'item_code': null},
            {'category_id': 3, 'category_name': 'اساور 21', 'weight': 10.0, 'wage': 300.0, 'item_code': 'KJ-000456'},
          ],
        };
      await open(tester, api: api, items: [set], auth: _Splitter());
      await scan(tester, 'KJ-000123');
      await tester.tap(find.byKey(const ValueKey('sale-line-split-0')));
      await tester.pumpAndSettle();
      for (final (n, name, weight) in [(0, 'عقد ذهب 21', '30'), (1, 'اساور 21', '10')]) {
        await tester.tap(find.byKey(Key('split-part-category-$n')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(name).last);
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(Key('split-part-weight-$n')), weight);
        await tester.pump(PieceSplitDialog.askAfter);
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byKey(const Key('split-reason')), 'الزبون يريد العقد والإسوارة');
      await tester.pump();
      await tester.tap(find.byKey(const Key('split-confirm')));
      await tester.pumpAndSettle();
      expect(api.splitsMade.single['piece_id'], 42);
      await tester.tap(find.byKey(const Key('split-choose-0')));
      await tester.tap(find.byKey(const Key('split-choose-1')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('split-add-chosen')));
      await tester.pumpAndSettle();
      expect(find.text('طقم ذهب 21'), findsNothing, reason: 'the set is not sold: its line is gone');
      expect(find.text('عقد ذهب 21'), findsWidgets, reason: 'the necklace, its category\'s line');
      expect(api.piecesAsked, contains('KJ-000456'), reason: 'the bracelet, by its new number');
      expect(find.text('اساور 21'), findsWidgets);
      expect(find.text('2 صنف'), findsWidgets);

      // saved untaxed, as the settings say (the owner, 23 Nov 2026: «الفاتورة احتسبت ضريبة والضريبة غير مفعله»)
      final target = find.byKey(const Key('target-amount'));
      await tester.ensureVisible(target);
      await tester.enterText(target, '20000');
      await tester.pumpAndSettle();
      await tester.ensureVisible(addPaymentButton());
      await tester.tap(addPaymentButton());
      await tester.pumpAndSettle();
      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      final lines = (api.added.single['items'] as List).cast<Map>();
      expect([for (final l in lines) l['tax']], everyElement(0), reason: '$lines');
    });

    testWidgets('a piece line offers no weight nor wage to change', (tester) async {
      await open(tester, api: FakeSalesApi()..stockItems = [coded], items: [coded]);
      await scan(tester, 'KJ-000005');
      expect(find.byKey(const Key('sale-weight-locked-0')), findsOneWidget);
      expect(find.widgetWithText(InlineNumberCell, '15.000'), findsNothing);
      expect(find.byIcon(Icons.lock), findsNWidgets(2), reason: 'its weight and its wage');
    });

    testWidgets('a piece sold since the list was handed is not offered', (tester) async {
      final api = FakeSalesApi()..stockItems = const [];
      await open(tester, api: api, items: [coded, piece]);
      expect(api.itemsAskedInStock, contains(true), reason: 'asked of the server, in stock only');
      await scan(tester, 'KJ-000005');
      expect(find.text('لم تتم إضافة أصناف بعد'), findsOneWidget);
      await scan(tester, 'YAS000005');
      expect(find.text('1 صنف'), findsWidgets, reason: 'a catalogue item stays as it was offered');
    });

    testWidgets('a piece whose invoice is not completed is not added, and says why', (tester) async {
      final waiting = {...coded, 'wage': null, 'wage_known': false};
      await open(tester, api: FakeSalesApi()..stockItems = [waiting], items: [waiting]);
      await scan(tester, 'KJ-000005');
      expect(find.text('لم تتم إضافة أصناف بعد'), findsOneWidget);
      expect(find.textContaining('لم تُستكمل فاتورة استلامها'), findsOneWidget);
    });

    // The owner, 21 Nov 2026: «رمز بادئة رقم الصنف اختياري ... يتم كتابة
    // الرقم ١ فيتم التعرف على القطعة». A number alone is a piece's number,
    // read by the server; never a name searched.
    testWidgets('a number alone is a piece\'s number: «5» or «٥» is KJ-000005, asked of the server', (tester) async {
      final api = FakeSalesApi()
        ..stockItems = [coded]
        ..piecesByTyped = {'5': coded, '٥': coded};
      await open(tester, api: api, items: [coded]);
      await scan(tester, '5');
      expect(api.piecesAsked, ['5'], reason: 'the server reads the number, the screen builds no code');
      expect(find.text('1 صنف'), findsWidgets);
      await scan(tester, '٥');
      expect(find.textContaining('مضافة في الفاتورة'), findsOneWidget, reason: 'the same piece, in Arabic digits');
    });

    testWidgets('a number is never a name searched: «21» is no «بنجرة ذهب 21»', (tester) async {
      final api = FakeSalesApi()..stockItems = [coded];
      await open(tester, api: api, items: [coded]);
      await scan(tester, '21');
      expect(api.piecesAsked, ['21']);
      expect(find.text('لم تتم إضافة أصناف بعد'), findsOneWidget);
      expect(find.text('لا قطعة بالرقم 21'), findsOneWidget, reason: 'the server\'s words, no list of names');
    });

    testWidgets('a piece the server knows but this sale does not offer is said so', (tester) async {
      final api = FakeSalesApi()
        ..stockItems = [piece]
        ..piecesByTyped = {'5': {...coded, 'in_stock': false}};
      await open(tester, api: api, items: [piece]);
      await scan(tester, '5');
      expect(find.text('القطعة KJ-000005 ليست في المخزون'), findsOneWidget);
    });

    // The owner, 22 Nov 2026: «القارئ أثناء توجيهه إلى الرمز يكتب الرمز في الحقل ولا يضيف القطعة».
    // The handheld reader types the printed code into the field and its Enter never reaches it
    // (as on «جرد بالمسح», ADR-085 ت2): a whole printed code is taken as it comes.
    testWidgets('the reader\'s printed code is added as it comes, no Enter; held on its label, once', (tester) async {
      final other = {...coded, 'id': 42, 'item_code': 'KJ-000006', 'barcode': 'KJ-000006'};
      await open(tester, api: FakeSalesApi()..stockItems = [coded, other], items: [coded, other]);
      final field = find.widgetWithText(TextField, 'امسح الباركود أو ابحث...');
      await tester.enterText(field, 'KJ-000005');
      await tester.pumpAndSettle();
      expect(find.text('1 صنف'), findsWidgets, reason: 'added with no Enter');
      expect(tester.widget<TextField>(field).controller!.text, isEmpty, reason: 'emptied for the next code');
      await tester.enterText(field, 'KJ-000005');
      await tester.pumpAndSettle();
      expect(find.textContaining('مضافة في الفاتورة'), findsNothing, reason: 'the button held on one label: read again, said once');
      await tester.enterText(field, 'kj-000006');
      await tester.pumpAndSettle();
      expect(find.text('2 صنف'), findsWidgets, reason: 'the next label');
    });

    // The owner, 22 Nov 2026: on the reader a touch on the screen left no field focused and the reader's
    // code went nowhere, its beep saying read. On a phone or the reader the sale shows «استقبال القارئ»:
    // the focus is its whenever nothing holds it, never the search field's after a line -- whose keyboard
    // would open after every scan -- and never taken from the field typed in.
    group('on a phone or the reader', () {
      EditableText editable(WidgetTester tester, Finder field) =>
          tester.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)));
      final search = find.widgetWithText(TextField, 'امسح الباركود أو ابحث...');
      final panel = find.byKey(const Key('sale-reader-field'));

      testWidgets('the reader\'s code comes in by its panel, and the panel keeps the focus', (tester) async {
        await open(tester, api: FakeSalesApi()..stockItems = [coded], items: [coded], readerPanel: true);
        expect(editable(tester, panel).focusNode.hasFocus, isTrue, reason: 'the reader\'s door on opening');
        await tester.enterText(panel, 'KJ-000005');
        await tester.pumpAndSettle();
        expect(find.text('1 صنف'), findsWidgets);
        expect(editable(tester, panel).focusNode.hasFocus, isTrue, reason: 'back to the panel, no keyboard opened');
        expect(editable(tester, search).focusNode.hasFocus, isFalse);
      });

      testWidgets('a piece typed by hand: the search field keeps its focus while typed in, then the panel', (tester) async {
        final api = FakeSalesApi()
          ..stockItems = [coded]
          ..piecesByTyped = {'5': coded};
        await open(tester, api: api, items: [coded], readerPanel: true);
        await tester.tap(search);
        await tester.pump(const Duration(milliseconds: 400));
        expect(editable(tester, search).focusNode.hasFocus, isTrue, reason: 'never taken from the field typed in');
        await tester.enterText(search, '5');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.text('1 صنف'), findsWidgets);
        expect(editable(tester, panel).focusNode.hasFocus, isTrue, reason: 'the line added: the reader\'s again');
      });

      // The owner, 22 Nov 2026: «الصوت الصادر من القارئ يوهمنا أن القطعة مضافة»: the system says what it did.
      testWidgets('the system\'s tone: added, refused, and nothing for a label held', (tester) async {
        final said = <bool>[];
        final before = ScanFeedback.say;
        ScanFeedback.say = said.add;
        addTearDown(() => ScanFeedback.say = before);
        await open(tester, api: FakeSalesApi()..stockItems = [coded], items: [coded], readerPanel: true);
        await tester.enterText(panel, 'KJ-000005');
        await tester.pumpAndSettle();
        expect(said, [true], reason: 'added');
        await tester.enterText(panel, 'KJ-000005');
        await tester.pumpAndSettle();
        expect(said, [true], reason: 'the button held on its label: nothing more said');
        await tester.enterText(panel, 'KJ-000099');
        await tester.pumpAndSettle();
        expect(said, [true, false], reason: 'no such piece: refused');
      });

      testWidgets('it is one icon, in the quick entry card\'s top-left corner', (tester) async {
        await open(tester, api: FakeSalesApi()..stockItems = [coded], items: [coded], readerPanel: true);
        final icon = find.byKey(const Key('reader-receiver'));
        expect(tester.getSize(icon).width, lessThanOrEqualTo(48), reason: 'an icon, not a panel');
        final card = find.ancestor(of: find.text('إدخال سريع'), matching: find.byType(CardHeaderRow)).first;
        expect(find.descendant(of: card, matching: icon), findsOneWidget, reason: 'in the quick entry card');
        final buttons = find.descendant(of: card, matching: find.byIcon(Icons.camera_alt));
        expect(tester.getCenter(icon).dx, lessThan(tester.getCenter(buttons).dx), reason: 'to the left of its buttons');
        expect(find.descendant(of: find.byType(AppBar), matching: icon), findsNothing, reason: 'not in the bar');
      });

      // The reader app (ADR-111 ب3; the owner, 7 Dec 2026: «باقي المحطات ان وجد بها نفس الخلل»): the library
      // sends chips, not printed codes -- the sale took printed codes alone, and a chip read added nothing.
      testWidgets('the reader app: the nearest chip of a press is its piece, added', (tester) async {
        final reader = ReaderSdk();
        await reader.install(tester);
        final api = FakeSalesApi()
          ..stockItems = [coded]
          ..activeTags = {'4B4A00010000000000000005': 'KJ-000005'};
        await open(tester, api: api, items: [coded], readerPanel: true);
        await reader.press(tester, [('4B4A00010000000000000005', -30)]);
        expect(find.text('1 صنف'), findsWidgets);
        await reader.press(tester, [('4B4A00010000000000000077', -30)]);
        expect(find.textContaining('رقاقة غير معروفة'), findsWidgets, reason: 'a chip not held active: said');
        expect(find.text('1 صنف'), findsWidgets);
      });

      testWidgets('on a computer there is no panel', (tester) async {
        await open(tester, api: FakeSalesApi()..stockItems = [coded], items: [coded]);
        expect(panel, findsNothing);
      });
    });

    // The owner, 5 Dec 2026, a 2D reader on the shop's computer: «عندما تكون اللغه والارقام عربية تكتب
    // عربية ولا يتعرف عليها النظام». The reader types keys; the keyboard's language says what they write.
    testWidgets('a label read on an Arabic keyboard is its code: «،ـ-٠٠٠٠٠٥» and «نت-000006» (5 Dec 2026)',
        (tester) async {
      final other = {...coded, 'id': 42, 'item_code': 'KJ-000006', 'barcode': 'KJ-000006'};
      await open(tester, api: FakeSalesApi()..stockItems = [coded, other], items: [coded, other]);
      final field = find.widgetWithText(TextField, 'امسح الباركود أو ابحث...');
      await tester.enterText(field, '،ـ-٠٠٠٠٠٥');
      await tester.pumpAndSettle();
      expect(find.text('1 صنف'), findsWidgets, reason: 'Shift+K, Shift+J and Arabic digits: KJ-000005');
      await tester.enterText(field, 'نت-000006');
      await tester.pumpAndSettle();
      expect(find.text('2 صنف'), findsWidgets, reason: 'k and j unshifted: KJ-000006');
    });

    // The owner, 5 Dec 2026: «عند قرائة بطاقة خاطئة او ظهور رسالة خطأ يفقد حقل كتابة الصنف التركيز».
    testWidgets('the reader\'s Enter after a refusal leaves the focus in the field (5 Dec 2026)', (tester) async {
      final api = FakeSalesApi()..stockItems = [coded];
      await open(tester, api: api, items: [coded]);
      await scan(tester, '21');
      expect(find.text('لا قطعة بالرقم 21'), findsOneWidget);
      final field = find.widgetWithText(TextField, 'امسح الباركود أو ابحث...');
      final editable = tester.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)));
      expect(editable.focusNode.hasFocus, isTrue, reason: 'the next label read with no touch');
    });

    testWidgets('a printed code not added still empties the field: the next read is not glued to it', (tester) async {
      await open(tester, api: FakeSalesApi()..stockItems = [coded], items: [coded]);
      final field = find.widgetWithText(TextField, 'امسح الباركود أو ابحث...');
      await tester.enterText(field, 'KJ-000099');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      await tester.enterText(field, 'KJ-000005');
      await tester.pumpAndSettle();
      expect(find.text('1 صنف'), findsWidgets);
    });

    testWidgets('a piece scanned twice is in the invoice once', (tester) async {
      await open(tester, api: FakeSalesApi(), items: [piece]);

      await scan(tester, 'YAS000005');
      await scan(tester, 'YAS000005');

      expect(find.text('1 صنف'), findsWidgets);
      expect(find.textContaining('مضافة في الفاتورة'), findsOneWidget);
    });

    testWidgets('a piece without a weight is not sold at an invented one', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        items: [
          {...piece, 'weight': 0},
        ],
      );

      await scan(tester, 'YAS000005');

      expect(find.text('لم تتم إضافة أصناف بعد'), findsOneWidget);
      expect(find.textContaining('بلا وزن'), findsOneWidget);
    });

    testWidgets('part of a name shared by several pieces asks which', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        items: [
          piece,
          {...piece, 'id': 6, 'name': 'خاتم توينز', 'barcode': 'YAS000006'},
        ],
      );

      await scan(tester, 'خاتم');

      expect(find.text('اختر صنف'), findsOneWidget);
      expect(find.text('لم تتم إضافة أصناف بعد'), findsOneWidget);
    });
  });

  group('the cash customer is one (stage 1)', () {
    testWidgets('a sale without a customer goes to the first «عميل نقدي», '
        'and none is created', (tester) async {
      final api = FakeSalesApi();
      await open(
        tester,
        api: api,
        saved: draft(payments: paidInFull),
        customers: [
          {'id': 30, 'name': 'مؤسسة النقد للمجوهرات'},
          {'id': 13, 'name': 'عميل نقدي'},
          {'id': 8, 'name': 'عميل نقدي'},
        ],
      );

      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);

      expect(api.added.single['customer_id'], 8);
      expect(api.customersAdded, isEmpty);
    });
  });

  group('lines edited as typed (stage 1)', () {
    testWidgets('a weight typed in Arabic digits is taken, in its cell', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), saved: draft());

      await tester.enterText(find.widgetWithText(TextField, '10.000'), '١٢٫٥');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(find.text('12.500'), findsOneWidget);
    });

    testWidgets('a karat other than 18, 21, 22 or 24 is refused', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), saved: draft());

      await tester.tap(find.text('21').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '25');
      await tester.tap(find.widgetWithText(ElevatedButton, 'حفظ'));
      await tester.pumpAndSettle();

      expect(find.textContaining('18 أو 21 أو 22 أو 24'), findsOneWidget);
      await tester.tap(find.text('إلغاء'));
      await tester.pumpAndSettle();
      expect(find.text('25'), findsNothing);
      expect(find.text('21'), findsWidgets);
    });

    testWidgets('no manual item nor category dialog: the row is the sale\'s, its setting gone '
        '(4 Dec 2026)', (tester) async {
      // the old setting said off: it hid the row with the manual item -- no longer read
      await open(tester,
          api: FakeSalesApi(categories: const [{'id': 1, 'name': 'عقد ذهب 21', 'karat': 21}]),
          appSettings: const {'allow_manual_invoice_items': false});
      expect(find.byTooltip('إضافة صنف يدوي'), findsNothing);
      expect(find.byTooltip('سطر تصنيف'), findsNothing);
      expect(find.byTooltip('فعّل من الإعدادات لإضافة صنف يدوي'), findsNothing);
      expect(find.byKey(const Key('sales-entry-category')), findsOneWidget,
          reason: 'the row, whatever a setting says');
    });
  });

  group('ready, said and kept (stage 2)', () {
    Future<void> pressCtrlS(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
    }

    testWidgets('a sale paid in full says it is ready', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(payments: paidInFull),
      );
      expect(find.text('جاهز للحفظ'), findsOneWidget);
    });

    testWidgets('an unpaid sale says what remains', (tester) async {
      await open(tester, api: FakeSalesApi(), saved: draft());
      expect(
        find.textContaining('غير جاهز للحفظ — أكمل الدفع: يتبقى 1,000.00'),
        findsOneWidget,
      );
    });

    testWidgets('a credit sale to the cash customer says it needs a name', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(),
        appSettings: {'allow_partial_invoice_payments': true},
      );
      expect(
        find.textContaining(
          'غير جاهز للحفظ — البيع الآجل يحتاج عميلًا مسمّى، يتبقى 1,000.00',
        ),
        findsOneWidget,
      );
    });

    testWidgets('an empty invoice says to add lines', (tester) async {
      await open(tester, api: FakeSalesApi());
      expect(find.text('أضف أصناف الفاتورة'), findsWidgets);
    });

    testWidgets('Ctrl+S opens the review of a ready sale, and does nothing '
        'for one that is not', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(payments: paidInFull),
      );
      await pressCtrlS(tester);
      expect(find.text('مراجعة فاتورة بيع'), findsOneWidget);
    });

    testWidgets('Ctrl+S is still heard after a field is left with Enter', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(payments: paidInFull),
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'امسح الباركود أو ابحث...'),
        'لا شيء',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      await pressCtrlS(tester);
      expect(find.text('مراجعة فاتورة بيع'), findsOneWidget);
    });

    testWidgets('the review says what was sold, to whom and what is owed', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(customerId: 30),
        customers: [
          {'id': 30, 'name': 'مؤسسة الأمل'},
        ],
        appSettings: {'allow_partial_invoice_payments': true},
      );
      await pressCtrlS(tester);

      expect(find.text('مراجعة فاتورة بيع'), findsOneWidget);
      expect(find.textContaining('سلسال'), findsWidgets); // the line
      expect(find.textContaining('مؤسسة الأمل'), findsWidgets);
      expect(find.textContaining('آجل على «مؤسسة الأمل»'), findsOneWidget);
    });

    testWidgets('a price far from the market is flagged in the review', (
      tester,
    ) async {
      // 10 g at 100,000: 10,000 a gram against a market of 480 (24k).
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(
          total: 100000,
          payments: [
            {...paidInFull.first, 'amount': 100000.0, 'net_amount': 100000.0},
          ],
        ),
      );
      await pressCtrlS(tester);

      expect(find.textContaining('أعلى بكثير من سعر السوق'), findsOneWidget);
    });

    testWidgets('leaving with items in the invoice asks first', (tester) async {
      final api = FakeSalesApi();
      await open(tester, api: api, saved: draft());

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('فاتورة غير محفوظة'), findsOneWidget);

      await tester.tap(find.text('متابعة التحرير'));
      await tester.pumpAndSettle();
      expect(find.byType(SalesInvoiceScreenV2), findsOneWidget);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('خروج دون حفظ'));
      await tester.pumpAndSettle();
      expect(find.byType(SalesInvoiceScreenV2), findsNothing);
      expect(api.added, isEmpty);
    });

    testWidgets('left without saving, what was kept goes too -- and no «إكمال لاحقاً» in the bar', (
      tester,
    ) async {
      // Kept as it is written (9 Nov 2026); the leave question offers «إكمال لاحقاً».
      await open(tester, api: FakeSalesApi(), saved: draft());
      expect(find.byTooltip('إكمال لاحقاً'), findsNothing);
      await tester.pump(const Duration(seconds: 4));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(draftKey), isNotNull);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('خروج دون حفظ'));
      await tester.pumpAndSettle();
      expect(prefs.getString(draftKey), isNull);
    });

    testWidgets('on an iPhone a line is a card: its total and its actions in sight', (tester) async {
      // The table scrolled the total and «حذف» off an iPhone (9 Nov 2026).
      await open(tester, api: FakeSalesApi(), saved: draft());
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('sale-line-card-0'));
      expect(card, findsOneWidget);
      expect(find.descendant(of: card, matching: find.textContaining('1,000.00')), findsWidgets);
      expect(find.descendant(of: card, matching: find.byTooltip('حذف')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('on an iPhone a payment is one row, its amount whole, the total by the save', (tester) async {
      // The payments' five columns wrapped «1,000.0 / 0 ر.س» on an iPhone (9 Nov 2026).
      await open(tester, api: FakeSalesApi(), saved: draft(payments: paidInFull));
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('payment-phone-row-0'));
      await tester.ensureVisible(row);
      expect(find.descendant(of: row, matching: find.textContaining('1,000.00', findRichText: true)), findsWidgets);
      expect(find.descendant(of: row, matching: find.byTooltip('حذف')), findsOneWidget);
      expect(find.textContaining('عمولة'), findsNothing, reason: 'no header of columns on a phone');
      expect(find.byKey(const Key('footer-total')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('footer-total'))).data, contains('1,000.00'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('leaving an empty invoice does not ask', (tester) async {
      await open(tester, api: FakeSalesApi());

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('فاتورة غير محفوظة'), findsNothing);
      expect(find.byType(SalesInvoiceScreenV2), findsNothing);
    });
  });

  group('category lines typed in one row (stage 3)', () {
    const categories = [
      {'id': 1, 'name': 'بناجر', 'karat': 21, 'default_wage': 15},
      {'id': 2, 'name': 'سلاسل'},
      {'id': 3, 'name': 'خواتم', 'karat': 18},
    ];

    Future<void> pick(WidgetTester tester, String typed, String name) async {
      await tester.enterText(
        find.byKey(const Key('sales-entry-category')),
        typed,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(name).last);
      await tester.pumpAndSettle();
    }

    /// The weight, Enter to the amount, Enter adds the line.
    Future<void> weigh(WidgetTester tester, String weight) async {
      await tester.enterText(
        find.byKey(const Key('sales-entry-weight')),
        weight,
      );
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    // ADR-096 ت2 (the owner, 19 Nov 2026): from the wages' pools' day the
    // cost is the pool's, the server's -- the category's typed wage is no cost.
    testWidgets('from the pools\' day a line costs its pool\'s wage, locked, not the category\'s', (tester) async {
      final api = FakeSalesApi(categories: categories)..poolCosts = {1: 20.0};
      await open(tester, api: api, appSettings: const {'wage_pools_active': true});
      await pick(tester, 'بنا', 'بناجر');
      expect(find.text('التكلفة من الوعاء'), findsOneWidget, reason: 'the row says whose the wage is');
      await weigh(tester, '2');
      expect(api.poolAsked, [1]);
      expect(find.text('20.00'), findsWidgets, reason: 'its pool\'s 20 a gram');
      expect(find.text('15.00'), findsNothing, reason: 'not the category\'s 15');
      expect(find.byIcon(Icons.lock), findsWidgets);
    });

    // the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف»
    testWidgets('a category found however its letters are typed', (tester) async {
      final api = FakeSalesApi(categories: const [
        {'id': 1, 'name': 'أساور', 'karat': 21, 'default_wage': 15},
        {'id': 2, 'name': 'سلسلة'},
      ]);
      await open(tester, api: api);
      await pick(tester, 'اساور', 'أساور');
      await pick(tester, 'سلسله', 'سلسلة');
      expect(tester.widget<TextField>(find.byKey(const Key('sales-entry-category'))).controller!.text, 'سلسلة');
    });

    testWidgets('before the pools\' day a line takes the category\'s wage, as it did', (tester) async {
      final api = FakeSalesApi(categories: categories)..poolCosts = {1: 20.0};
      await open(tester, api: api);
      await pick(tester, 'بنا', 'بناجر');
      await weigh(tester, '2');
      expect(api.poolAsked, isEmpty);
      expect(find.text('15.00'), findsWidgets);
    });

    testWidgets('a line is typed and added with Enter, no dialog', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'سل', 'سلاسل');
      await weigh(tester, '٥٫٢٥');

      expect(find.byType(Dialog), findsNothing);
      expect(
        find.widgetWithText(TextField, '5.250'),
        findsOneWidget,
      ); // in the table
      expect(find.text('1 صنف'), findsWidgets);
      // Every field starts over for the next category (the owner, 25 Oct
      // 2026), the cursor in the category.
      final weightField = tester.widget<TextField>(
        find.byKey(const Key('sales-entry-weight')),
      );
      expect(weightField.controller!.text, isEmpty);
      final categoryField = tester.widget<TextField>(
        find.byKey(const Key('sales-entry-category')),
      );
      expect(categoryField.controller!.text, isEmpty);
      expect(categoryField.focusNode!.hasFocus, isTrue);
      expect(
        tester.widget<TextField>(find.byKey(const Key('sales-entry-count'))).controller!.text,
        '1',
      );
    });

    // The owner, 10 Nov 2026: a line was its cost until the asked amount was
    // spread -- with Enter, which an iPhone's number pad has none of -- and
    // sales were saved at cost.
    testWidgets('a line typed without its amount is without its price, and not saved', (tester) async {
      final api = FakeSalesApi(categories: categories);
      await open(tester, api: api);
      await pick(tester, 'سل', 'سلاسل');
      await weigh(tester, '5.25');
      expect(find.byKey(const ValueKey('line-unpriced-0')), findsOneWidget);
      expect(find.textContaining('السطر 1 بلا سعر'), findsWidgets);
      await tester.tap(saveButton(), warnIfMissed: false);
      await settle(tester);
      expect(api.added, isEmpty);
    });

    testWidgets('on an iPhone the asked amount is spread as it is typed, in whole riyals', (tester) async {
      final api = FakeSalesApi(categories: categories);
      await open(tester, api: api);
      await pick(tester, 'سل', 'سلاسل');
      await weigh(tester, '5.25');
      await pick(tester, 'بن', 'بناجر');
      await weigh(tester, '3.4');
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();

      final target = find.byKey(const Key('target-amount'));
      await tester.ensureVisible(target);
      await tester.enterText(target, '٣٣٣٣');   // no Enter: the pad has none
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('line-unpriced-0')), findsNothing);
      expect(find.byKey(const ValueKey('line-unpriced-1')), findsNothing);

      await tester.ensureVisible(addPaymentButton());
      await tester.tap(addPaymentButton());
      await tester.pumpAndSettle();
      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      final prices = [for (final i in (api.added.single['items'] as List).cast<Map>()) (i['price'] as num).toDouble()];
      expect(prices.fold<double>(0, (a, b) => a + b), closeTo(3333, 0.001));
      for (final p in prices) {
        expect(p, p.roundToDouble(), reason: 'whole riyals: $prices');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('a line added while an amount is asked is spread over again', (tester) async {
      await open(tester, api: FakeSalesApi(categories: categories));
      await pick(tester, 'سل', 'سلاسل');
      await weigh(tester, '5');
      await tester.enterText(find.byKey(const Key('target-amount')), '2000');
      await tester.pumpAndSettle();
      await pick(tester, 'بن', 'بناجر');
      await weigh(tester, '5');
      expect(find.byKey(const ValueKey('line-unpriced-1')), findsNothing, reason: 'spread over it too');
      expect(find.textContaining('السطر 2 بلا سعر'), findsNothing);
    });

    testWidgets('the asked amount wiped, the lines are without their price again', (tester) async {
      await open(tester, api: FakeSalesApi(categories: categories));
      await pick(tester, 'سل', 'سلاسل');
      await weigh(tester, '5');
      await tester.enterText(find.byKey(const Key('target-amount')), '2000');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('line-unpriced-0')), findsNothing);
      await tester.enterText(find.byKey(const Key('target-amount')), '');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('line-unpriced-0')), findsOneWidget);
    });

    testWidgets('Enter on the weight goes on to the amount, not past it', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'سل', 'سلاسل');
      await tester.enterText(find.byKey(const Key('sales-entry-weight')), '5');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();

      expect(find.text('لم تتم إضافة أصناف بعد'), findsOneWidget, reason: 'not added yet');
      final amount = tester.widget<TextField>(find.byKey(const Key('sales-entry-amount')));
      expect(amount.focusNode!.hasFocus, isTrue);
    });

    testWidgets('a category\'s wage and karat do not stay for the next line', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'بنا', 'بناجر');
      await weigh(tester, '30');

      expect(find.text('الأجرة من التصنيف'), findsNothing);
      expect(find.text('عيار التصنيف 21'), findsNothing);
    });

    testWidgets('a category with a karat holds it, and one with a wage', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'بنا', 'بناجر');

      expect(find.text('الأجرة من التصنيف'), findsOneWidget);
      expect(find.text('عيار التصنيف 21'), findsOneWidget);
      await weigh(tester, '30');
      expect(find.text('15.00'), findsWidgets); // the category's wage
    });

    testWidgets('the weight is the line\'s and the count a note', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'سل', 'سلاسل');
      await tester.enterText(find.byKey(const Key('sales-entry-count')), '6');
      await weigh(tester, '63.4');

      expect(find.widgetWithText(TextField, '63.400'), findsOneWidget);
      expect(find.text('العدد'), findsWidgets);
    });

    testWidgets('without a category nothing is added, and it says so', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await weigh(tester, '5');

      expect(find.text('اختر التصنيف'), findsOneWidget);
      expect(find.text('لم تتم إضافة أصناف بعد'), findsOneWidget);
    });

    testWidgets('an amount typed fixes the line\'s total', (tester) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'سل', 'سلاسل');
      await tester.enterText(
        find.byKey(const Key('sales-entry-amount')),
        '٢٬٥٠٠',
      );
      await weigh(tester, '5');

      expect(find.textContaining('2,500.00'), findsWidgets);
    });

    testWidgets('a removed line goes at once and can be put back', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), saved: draft());

      await tester.tap(find.byTooltip('حذف'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('لم تتم إضافة أصناف بعد'), findsOneWidget);

      await tester.tap(find.text('تراجع'));
      await tester.pumpAndSettle();
      expect(find.text('لم تتم إضافة أصناف بعد'), findsNothing);
    });
  });

  group('paying with one tap (stage 4)', () {
    testWidgets('a method pays what remains, in one press', (tester) async {
      await open(tester, api: FakeSalesApi(), saved: draft());

      await tester.tap(find.byKey(const Key('quick-pay-1')));
      await tester.pumpAndSettle();

      expect(find.textContaining('جاهز للحفظ'), findsOneWidget);
      expect(find.textContaining('تم الدفع بالكامل'), findsOneWidget);
      expect(find.byKey(const Key('quick-pay-1')), findsNothing);
    });

    testWidgets('with an amount typed, the method pays that amount', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), saved: draft());

      await tester.enterText(find.widgetWithText(TextField, 'المبلغ'), '٤٠٠');
      await tester.tap(find.byKey(const Key('quick-pay-1')));
      await tester.pumpAndSettle();

      expect(find.textContaining('المتبقي: 600.00'), findsWidgets);
      // And what remains can be paid the same way.
      expect(find.byKey(const Key('quick-pay-1')), findsOneWidget);
    });

    testWidgets('a paid sale offers no method to pay with', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(payments: paidInFull),
      );
      expect(find.byKey(const Key('quick-pay-1')), findsNothing);
    });

    testWidgets('an empty invoice offers none either', (tester) async {
      await open(tester, api: FakeSalesApi());
      expect(find.byKey(const Key('quick-pay-1')), findsNothing);
    });
  });

  group('one summary, said once (stage 5)', () {
    testWidgets('the total, what is paid and what remains are one card', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), saved: draft());

      expect(find.text('ملخص الفاتورة'), findsOneWidget);
      // The total is said once in the side column, not in three places.
      expect(find.textContaining('1,000.00 ر.س'), findsWidgets);
      expect(find.text('إجمالي الفاتورة:'), findsNothing);
      expect(find.text('الإجمالي الكلي'), findsNothing);
      expect(find.textContaining('الإجمالي: 1,000.00'), findsNothing);
    });

    testWidgets('the cost card is gone', (tester) async {
      await open(tester, api: FakeSalesApi(), saved: draft());
      expect(find.text('معلومات التكلفة والتسعير'), findsNothing);
    });

    testWidgets('a target amount typed in the summary is spread over the '
        'lines', (tester) async {
      await open(tester, api: FakeSalesApi(), saved: draft());

      expect(find.text('توزيع تلقائي للمبلغ'), findsNothing); // no big button
      await tester.enterText(find.byKey(const Key('target-amount')), '٢٠٠٠');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(find.textContaining('2,000.00 ر.س'), findsWidgets);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('the customer is said once', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(customerId: 30),
        customers: [
          {'id': 30, 'name': 'مؤسسة الأمل', 'phone': '0500000000'},
        ],
      );
      expect(find.textContaining('مؤسسة الأمل'), findsOneWidget);
    });
  });

  group('one way to pay, any number of methods (stage 4b)', () {
    const methods = [
      {
        'id': 1,
        'name': 'نقداً',
        'payment_type': 'cash',
        'commission_rate': 0,
        'display_order': 1,
      },
      {
        'id': 2,
        'name': 'مدى',
        'payment_type': 'mada',
        'commission_rate': 0,
        'display_order': 2,
      },
      {
        'id': 3,
        'name': 'تمارا',
        'payment_type': 'tamara',
        'commission_rate': 0,
        'display_order': 5,
      },
      {
        'id': 4,
        'name': 'تحويل',
        'payment_type': 'bank_transfer',
        'commission_rate': 0,
        'display_order': 999,
      },
    ];

    Future<void> pay(WidgetTester tester, String amount, int method) async {
      if (amount.isNotEmpty) {
        await tester.enterText(
          find.widgetWithText(TextField, 'المبلغ'),
          amount,
        );
      }
      await tester.tap(find.byKey(Key('quick-pay-$method')));
      await tester.pumpAndSettle();
    }

    testWidgets('the old picker and its add button are gone', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(methods: methods),
        saved: draft(),
      );

      expect(find.text('إضافة وسيلة دفع'), findsNothing);
      expect(find.text('اختر وسيلة الدفع'), findsNothing);
      expect(
        find.byType(DropdownButtonFormField<int>),
        findsOneWidget,
      ); // the branch
    });

    testWidgets('three methods: two amounts typed, the last takes the rest', (
      tester,
    ) async {
      final api = FakeSalesApi(methods: methods);
      await open(tester, api: api, saved: draft(total: 10000));

      await pay(tester, '3000', 1);
      expect(find.textContaining('المتبقي: 7,000.00'), findsOneWidget);
      await pay(tester, '٤٠٠٠', 2);
      await pay(tester, '', 3);

      expect(find.textContaining('تم الدفع بالكامل'), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      final paid = (api.added.single['payments'] as List)
          .map((p) => [(p as Map)['payment_method_id'], p['amount']])
          .toList();
      expect(paid, [
        [1, 3000.0],
        [2, 4000.0],
        [3, 3000.0],
      ]);
    });

    testWidgets('the same method twice is two payments', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(methods: methods),
        saved: draft(),
      );

      await pay(tester, '600', 2);
      await pay(tester, '', 2);

      expect(find.textContaining('تم الدفع بالكامل'), findsOneWidget);
    });

    testWidgets('more than what remains is refused', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(methods: methods),
        saved: draft(),
      );

      await pay(tester, '2000', 1);

      expect(find.textContaining('أكبر من المتبقي'), findsOneWidget);
      expect(find.textContaining('المتبقي: 1,000.00'), findsOneWidget);
    });

    testWidgets('the field shows what remains while it is empty', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(methods: methods),
        saved: draft(),
      );
      await pay(tester, '250', 1);

      final field = tester.widget<TextField>(
        find.widgetWithText(TextField, 'المبلغ'),
      );
      expect(field.controller!.text, isEmpty);
      expect(field.decoration!.hintText, '750.00');
    });

    testWidgets('Alt+1 pays with the first method', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(methods: methods),
        saved: draft(),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();

      expect(find.textContaining('تم الدفع بالكامل'), findsOneWidget);
      expect(find.textContaining('نقداً'), findsWidgets);
    });

    testWidgets('the first two in the settings\' order stand out', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(methods: methods.reversed.toList()),
        saved: draft(),
      );

      bool filled(int id) =>
          tester.widget(find.byKey(Key('quick-pay-$id'))) is FilledButton;
      expect(filled(1), isTrue);
      expect(filled(2), isTrue);
      expect(filled(3), isFalse);
      expect(filled(4), isFalse);
    });

    testWidgets('a payment\'s safe is its method\'s default, and is changed '
        'on its line', (tester) async {
      final api = FakeSalesApi(
        methods: methods,
        safes: [
          SafeBoxModel(
            id: 7,
            name: 'صندوق الفرع',
            safeType: 'cash',
            accountId: 70,
            isDefault: true,
          ),
          SafeBoxModel(
            id: 8,
            name: 'صندوق الموظف',
            safeType: 'cash',
            accountId: 80,
          ),
        ],
      );
      await open(tester, api: api, saved: draft(customerId: null));

      await pay(tester, '', 1);
      expect(find.text('صندوق الفرع'), findsOneWidget);

      await tester.tap(find.text('صندوق الفرع'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('صندوق الموظف').last);
      await tester.pumpAndSettle();
      expect(find.text('صندوق الموظف'), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      expect((api.added.single['payments'] as List).single['safe_box_id'], 8);
    });
  });

  group('a scrap sale is this screen, in its mode (SALES-UX-7)', () {
    final scrapSafe = SafeBoxModel(
      id: 31,
      name: 'خزينة الكسر الرئيسية',
      safeType: 'gold',
      accountId: 310,
    );
    final goldSafe = SafeBoxModel(
      id: 32,
      name: 'خزينة الذهب',
      safeType: 'gold',
      accountId: 320,
    );

    Future<Map<String, dynamic>> save(
      WidgetTester tester,
      FakeSalesApi api,
    ) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      return api.added.single;
    }

    testWidgets('it says it is a scrap sale', (tester) async {
      await open(tester, api: FakeSalesApi(), scrap: true);
      expect(find.text('فاتورة بيع الكسر'), findsOneWidget);
    });

    testWidgets('it sends a scrap sale out of the main scrap safe', (
      tester,
    ) async {
      final api = FakeSalesApi(
        settings: {'main_scrap_gold_safe_box_id': 31},
        scrapSafe: scrapSafe,
        goldSafe: goldSafe,
      );
      await open(
        tester,
        api: api,
        saved: draft(payments: paidInFull),
        scrap: true,
      );

      final sent = await save(tester, api);
      expect(sent['gold_type'], 'scrap');
      expect(sent['invoice_type'], 'بيع');
      expect(sent['safe_box_id'], 31);
    });

    testWidgets('with no main scrap safe set, the default gold safe', (
      tester,
    ) async {
      final api = FakeSalesApi(goldSafe: goldSafe);
      await open(
        tester,
        api: api,
        saved: draft(payments: paidInFull),
        scrap: true,
      );

      final sent = await save(tester, api);
      expect(sent['safe_box_id'], 32);
    });

    testWidgets('a sale of new gold sends neither a kind nor that safe', (
      tester,
    ) async {
      final api = FakeSalesApi(
        settings: {'main_scrap_gold_safe_box_id': 31},
        scrapSafe: scrapSafe,
      );
      await open(
        tester,
        api: api,
        saved: draft(payments: paidInFull),
      );

      final sent = await save(tester, api);
      expect(sent.containsKey('gold_type'), isFalse);
      expect(sent.containsKey('safe_box_id'), isFalse);
    });

    testWidgets('a scrap sale offers no barter: barter buys scrap in', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), saved: draft(), scrap: true);
      expect(find.text('مقايضة ذهب كسر'), findsNothing);
    });

    testWidgets('a sale of new gold still offers it', (tester) async {
      await open(tester, api: FakeSalesApi(), saved: draft());
      expect(find.text('مقايضة ذهب كسر'), findsOneWidget);
    });

    testWidgets('editing keeps its kind, its safe and its lines\' totals', (
      tester,
    ) async {
      final api = FakeSalesApi(goldSafe: goldSafe);
      await open(
        tester,
        api: api,
        scrap: true,
        editId: 1540,
        editData: {
          'customer_id': 8,
          'branch_id': 1,
          'gold_type': 'scrap',
          'safe_box_id': 31,
          'items': [
            {
              'name': 'كسر',
              'karat': 21,
              'weight': 3.0,
              'wage': 0,
              'quantity': 1,
              'net': 1200.0,
              'tax': 0.0,
              'price': 1200.0,
            },
          ],
          'payments': [
            {
              'payment_method_id': 1,
              'payment_method_name': 'نقداً',
              'amount': 1200.0,
              'commission_rate': 0,
              'commission_amount': 0,
              'commission_vat': 0,
              'net_amount': 1200.0,
              'settlement_days': 0,
            },
          ],
        },
        customers: [
          {'id': 8, 'name': 'عميل نقدي'},
        ],
      );
      expect(find.text('تعديل فاتورة بيع الكسر'), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);

      expect(api.added, isEmpty);
      final sent = api.updated.single;
      expect(sent['gold_type'], 'scrap');
      expect(sent['safe_box_id'], 31); // the invoice's own, not today's default
      expect(sent['total'], 1200.0);
    });
  });

  group('the invoice says what it is (SALES-UX-8)', () {
    Color barColor(WidgetTester tester) =>
        tester.widget<AppBar>(find.byType(AppBar)).backgroundColor!;

    Future<void> review(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
    }

    testWidgets('a sale has the sale color and names itself in its review', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(payments: paidInFull),
      );
      expect(
        barColor(tester),
        AppSemanticColors.light.invoice(InvoiceKind.sale).fg,
      );
      await review(tester);
      expect(find.text('مراجعة فاتورة بيع'), findsOneWidget);
    });

    testWidgets('a scrap sale has its own, and says «بيع كسر»', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(payments: paidInFull),
        scrap: true,
      );
      expect(
        barColor(tester),
        AppSemanticColors.light.invoice(InvoiceKind.saleScrap).fg,
      );
      await review(tester);
      expect(find.text('مراجعة فاتورة بيع كسر'), findsOneWidget);
    });
  });

  testWidgets('a sale being written draws (SHOT_DIR)', (tester) async {
    await open(tester, api: FakeSalesApi(), saved: draft(total: 2500));
    expect(tester.takeException(), isNull);
    await shotWidths(tester, 'sales');
  });

  testWidgets('what a sale on credit sends is what it sent (ADR-049)', (
    tester,
  ) async {
    final api = FakeSalesApi();
    await open(
      tester,
      api: api,
      saved: draft(total: 1234.5, customerId: 30),
      customers: [
        {'id': 30, 'name': 'مؤسسة الأمل'},
      ],
      appSettings: {'allow_partial_invoice_payments': true},
    );
    await tester.tap(saveButton());
    await tester.pumpAndSettle();
    await tester.tap(find.text('حفظ الفاتورة').last);
    await settle(tester);
    expectPayload('sales_credit', api.added.single);
  });

  testWidgets('a sale reads in the dark theme: no text near-black on it '
      '(ADR-049)', (tester) async {
    await open(
      tester,
      api: FakeSalesApi(),
      saved: draft(total: 2500),
      theme: DarkTheme.theme,
    );
    expect(tester.takeException(), isNull);
    expectNoTextVanishesOnDark(tester);
    await shotWidths(tester, 'sales_dark');
  });

  // the owner, 14 Dec 2026: «الميزان في فاتورة البيع» -- the weight sold from the scale on the sale's device
  group('the scale in the sale', () {
    Future<void> says(WidgetTester tester, FakeScaleLink link, double grams) async {
      link.weighs(grams);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      link.weighs(grams);
      await tester.pump();
      await tester.pump();
    }

    testWidgets('a category chosen, the weight on the pan written once stable, the line sent «من الميزان»',
        (tester) async {
      final link = FakeScaleLink();
      final scale = ScaleService(link: link);
      final api = FakeSalesApi(categories: const [
        {'id': 1, 'name': 'عقد ذهب 21', 'karat': 21, 'tracking': 'weight'},
      ]);
      await open(tester, api: api, saved: {...draft(payments: paidInFull), 'items': const []}, scale: scale);
      expect(find.byKey(const Key('sales-entry-scale')), findsOneWidget, reason: 'the scale\'s device: its strip');

      await says(tester, link, 3.25);
      expect(tester.widget<TextField>(find.byKey(const Key('sales-entry-weight'))).controller!.text, isEmpty,
          reason: 'no category chosen: nothing taken');
      await says(tester, link, 0);
      await tester.enterText(find.byKey(const Key('sales-entry-category')), 'عقد');
      await tester.pumpAndSettle();
      await tester.tap(find.text('عقد ذهب 21').last);
      await tester.pumpAndSettle();
      await says(tester, link, 3.25);
      expect(tester.widget<TextField>(find.byKey(const Key('sales-entry-weight'))).controller!.text, '3.25');
      expect(find.byKey(const Key('sales-entry-weight-from-scale')), findsOneWidget);

      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('sales-entry-amount')), '1000');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      final line = (api.added.single['items'] as List).single as Map;
      expect((line['weight'], line['weight_source']), (3.25, 'scale'));
      scale.dispose();
    });

    testWidgets('the earrings put on the pan before their stand is read: taken once the category is chosen',
        (tester) async {
      final link = FakeScaleLink();
      final scale = ScaleService(link: link);
      await open(tester, api: FakeSalesApi(categories: const [
        {'id': 1, 'name': 'عقد ذهب 21', 'karat': 21, 'tracking': 'weight'},
      ]), saved: {...draft(payments: paidInFull), 'items': const []}, scale: scale);
      await says(tester, link, 0);
      await says(tester, link, 4.10);                      // on the pan, no category yet
      await tester.enterText(find.byKey(const Key('sales-entry-category')), 'عقد');
      await tester.pumpAndSettle();
      await tester.tap(find.text('عقد ذهب 21').last);
      await tester.pumpAndSettle();
      await says(tester, link, 4.10);                      // the scale goes on saying it
      expect(tester.widget<TextField>(find.byKey(const Key('sales-entry-weight'))).controller!.text, '4.10');
      scale.dispose();
    });

    testWidgets('a weight typed: never overwritten by the scale, sent «typed»', (tester) async {
      final link = FakeScaleLink();
      final scale = ScaleService(link: link);
      final api = FakeSalesApi(categories: const [
        {'id': 1, 'name': 'عقد ذهب 21', 'karat': 21, 'tracking': 'weight'},
      ]);
      await open(tester, api: api, saved: {...draft(payments: paidInFull), 'items': const []}, scale: scale);
      await tester.enterText(find.byKey(const Key('sales-entry-category')), 'عقد');
      await tester.pumpAndSettle();
      await tester.tap(find.text('عقد ذهب 21').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('sales-entry-weight')), '2.5');
      await tester.pump();
      await says(tester, link, 0);
      await says(tester, link, 9.9);
      expect(tester.widget<TextField>(find.byKey(const Key('sales-entry-weight'))).controller!.text, '2.5');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('sales-entry-amount')), '1000');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      final line = (api.added.single['items'] as List).single as Map;
      expect((line['weight'], line['weight_source']), (2.5, 'typed'));
      scale.dispose();
    });
  });

  // ت6ج (ADR-050): a piece renewed with its stones as stones -- on the
  // showroom's counter -- is sold as gold plus their value (the owner, 23 Oct
  // 2026: «تُباع ذهبًا + قيمة أحجار»). The line's weight is its gold; its
  // stones and their value are said on it, inside its price.
  group('stones sold by their value', () {
    testWidgets('a line says its stones and their value, inside its price', (
      tester,
    ) async {
      final api = FakeSalesApi();
      await open(tester, api: api, saved: draft(payments: paidInFull));

      await tester.tap(find.byTooltip('أحجار تُباع بقيمتها'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('stones-weight')), '2.5');
      await tester.enterText(find.byKey(const Key('stones-value')), '300');
      await tester.tap(
        find.descendant(of: find.byType(AlertDialog), matching: find.text('حفظ')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('أحجار 2.500'), findsOneWidget);

      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      final line = (api.added.single['items'] as List).single as Map;
      expect(line['stones_kind'], 'priced');
      expect(line['stones_weight'], 2.5);
      expect(line['stones_value'], 300.0);
      expect(line['weight'], 10.0, reason: 'the gold, not the standing weight');
      expect(line['price'], closeTo(1000.0, 0.01), reason: 'inside the price');
    });

    testWidgets('a value that leaves the gold nothing is refused', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), saved: draft());
      await tester.tap(find.byTooltip('أحجار تُباع بقيمتها'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('stones-weight')), '2.5');
      await tester.enterText(find.byKey(const Key('stones-value')), '1000');
      await tester.tap(
        find.descendant(of: find.byType(AlertDialog), matching: find.text('حفظ')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('لا تترك للذهب'), findsOneWidget);
    });
  });

  // ADR-060 ف٠: the review says each thing once and truly; the summary after
  // the save is the server's.
  group('the review and the summary after the save', () {
    testWidgets('the credit is said once, and what was paid is not «نقدي»', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        saved: draft(customerId: 30),
        customers: [
          {'id': 30, 'name': 'مؤسسة الأمل'},
        ],
        appSettings: {'allow_partial_invoice_payments': true},
      );
      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      expect(find.text('مراجعة فاتورة بيع'), findsOneWidget);
      Finder inReview(Finder f) => find.descendant(
        of: find.byKey(const Key('invoice-review')),
        matching: f,
      );
      expect(inReview(find.textContaining('آجل')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('invoice-review-due')),
          matching: find.text('آجل على «مؤسسة الأمل»'),
        ),
        findsOneWidget,
      );
      expect(inReview(find.text('المتبقي')), findsNothing);
      expect(inReview(find.text('المدفوع (نقدي)')), findsNothing);
    });

    // ف١: a receipt -- each line numbered in a table; Enter saves, Esc
    // goes back to the invoice.
    testWidgets('the review lists each line in its table', (tester) async {
      await open(tester, api: FakeSalesApi(), saved: draft(payments: paidInFull));
      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('invoice-review-line-0')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('invoice-review-line-0')),
          matching: find.textContaining('سلسال'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('Enter saves from the review; Esc goes back unsaved', (
      tester,
    ) async {
      final api = FakeSalesApi();
      await open(tester, api: api, saved: draft(payments: paidInFull));
      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.byKey(const Key('invoice-review')), findsNothing);
      expect(api.added, isEmpty);

      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(api.added, hasLength(1));
    });

    Future<FakeSalesApi> saveOne(
      WidgetTester tester,
      Map<String, dynamic> answer,
    ) async {
      final api = FakeSalesApi()..saveAnswer = answer;
      await open(tester, api: api, saved: draft(payments: paidInFull));
      await tester.tap(saveButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      return api;
    }

    testWidgets('after the save: the invoice\'s number, not the row\'s', (
      tester,
    ) async {
      await saveOne(tester, {'invoice_number': 'SELL-2026-412', 'status': 'paid'});
      expect(find.byKey(const Key('invoice-saved')), findsOneWidget);
      expect(find.text('SELL-2026-412'), findsOneWidget);
      expect(find.text('#701'), findsNothing);
      expect(find.text('مسدَّدة بالكامل'), findsOneWidget);
    });

    // ف٢: short, the server's; N starts the next invoice.
    testWidgets('after the save: where it stands is the server\'s', (
      tester,
    ) async {
      await saveOne(tester, {
        'invoice_number': 'SELL-2026-414',
        'status': 'paid',
        'is_posted': true,
      });
      expect(
        find.descendant(
          of: find.byKey(const Key('invoice-saved-stand')),
          matching: find.text('مرحَّلة'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('N after the save starts a new invoice', (tester) async {
      await saveOne(tester, {'invoice_number': 'SELL-2026-415'});
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await settle(tester);
      expect(find.byKey(const Key('invoice-saved')), findsNothing);
      expect(find.text('أضف أصناف الفاتورة'), findsWidgets);
    });

    testWidgets('V after the save opens the invoice among the invoices', (
      tester,
    ) async {
      await saveOne(tester, {'invoice_number': 'SELL-2026-416'});
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final list = tester.widget<InvoicesListScreen>(
        find.byType(InvoicesListScreen),
      );
      expect(list.openInvoiceId, 701);
    });

    testWidgets('an approval needed is said once, in the summary', (
      tester,
    ) async {
      await saveOne(tester, {
        'invoice_number': 'SELL-2026-413',
        'approval_required': true,
        'approval_reasons': ['below_cost'],
      });
      expect(find.byKey(const Key('invoice-saved')), findsOneWidget);
      expect(find.textContaining('بيع تحت التكلفة'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  // The owner (25 Oct 2026): the branch's field showed its icon twice, its
  // own and its chosen branch's.
  testWidgets('the branch\'s field wears its icon once', (tester) async {
    await open(tester, api: FakeSalesApi());
    final field = find.byType(DropdownButtonFormField<int>);
    expect(find.descendant(of: field, matching: find.text('الفرع الرئيسي')), findsOneWidget);
    expect(find.descendant(of: field, matching: find.byIcon(Icons.account_tree)), findsOneWidget);
  });

  // PRICE-LIVE-1 (the owner, 29 Oct 2026: «الخيار الأول»): the price strip
  // above the invoice moves at the server's interval, without a reload; the
  // lines keep the price they were added at.
  testWidgets('the price strip moves by itself, every 15 seconds', (tester) async {
    final api = _MovingPriceApi();
    await open(tester, api: api, appSettings: const {
      'gold_price_auto_update_enabled': true,
      'gold_price_auto_update_mode': 'interval',
      'gold_price_auto_update_interval_seconds': 15,
    });
    expect(find.textContaining('21k: 420'), findsOneWidget);
    api.price24k = 504.0;                       // 21k 441
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(find.textContaining('21k: 441'), findsOneWidget);
    expect(find.textContaining('21k: 420'), findsNothing);
  });

  // ADR-107 §5 (the owner, 30 Nov 2026: «سلوك يمنع الخلط»): each screen offers
  // its own kind of gold. Measured on the 27 Nov copy: every scrap sale line
  // since 13 Oct chose «بنجرة كسر» or «خاتم كسر» -- worked categories named
  // scrap -- the sale screen offering every category to both.
  group('each screen its own kind of gold (ADR-107)', () {
    const categories = [
      {'id': 1, 'name': 'بناجر', 'karat': 21, 'is_scrap': false},
      {'id': 4, 'name': 'كسر 21', 'karat': 21, 'is_scrap': true},
    ];

    Future<void> typeCategory(WidgetTester tester, String typed) async {
      await tester.enterText(find.byKey(const Key('sales-entry-category')), typed);
      await tester.pumpAndSettle();
    }

    testWidgets('a sale offers worked categories, never scrap', (tester) async {
      await open(tester, api: FakeSalesApi(categories: categories));
      await typeCategory(tester, 'كسر');
      expect(find.text('كسر 21'), findsNothing, reason: 'scrap is sold by «بيع الكسر»');
      await typeCategory(tester, 'بنا');
      expect(find.text('بناجر'), findsWidgets);
    });

    testWidgets('a scrap sale offers its karat\'s scrap, never a worked category', (tester) async {
      await open(tester, api: FakeSalesApi(categories: categories), scrap: true);
      await typeCategory(tester, 'بنا');
      expect(find.text('بناجر'), findsNothing, reason: 'worked gold is sold by «فاتورة البيع»');
      await typeCategory(tester, 'كسر');
      expect(find.text('كسر 21'), findsWidgets);
    });

    testWidgets('a scrap sale takes no piece nor item: scrap is sold by its weight', (tester) async {
      const coded = {
        'id': 41, 'item_code': 'KJ-000005', 'barcode': 'KJ-000005', 'name': 'بنجرة الشمس', 'karat': 21,
        'weight': 15.0, 'wage': 15.0, 'is_piece': true, 'wage_known': true, 'category_id': 1,
      };
      final api = FakeSalesApi(categories: categories)
        ..stockItems = [coded]
        ..piecesByTyped = {'5': coded};
      await open(tester, api: api, items: [coded], scrap: true);
      expect(find.widgetWithText(TextField, 'امسح الباركود أو ابحث...'), findsNothing,
          reason: 'no field to scan a piece into');
      expect(api.piecesAsked, isEmpty);
      expect(find.text('لم تتم إضافة أصناف بعد'), findsOneWidget);
    });
  });
}

class _MovingPriceApi extends FakeSalesApi {
  double price24k = 480.0;

  @override
  Future<Map<String, dynamic>> getGoldPrice() async => goldPriceAnswer(price24k);
}


/// Whoever is given «تفكيك قطعة» (ADR-099).
class _Splitter extends AuthProvider {
  @override
  bool hasPermission(String key) => key == 'items.split';

}
