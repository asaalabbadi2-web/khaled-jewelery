import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/settings_provider.dart';
import 'package:frontend/screens/purchase_invoice_screen.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:frontend/utils/local_draft_store.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/signed_in.dart';
import 'support/fake_purchase_api.dart';
import 'support/payload_witness.dart';
import 'support/shots.dart';
import 'support/dark_text.dart';

/// PURCHASE-UX-1 (the owner, 6 Oct 2026): the purchase invoice screen says
/// «ready» only when the server would take the invoice; otherwise it names the
/// reason and sends nothing. One save at a time, Ctrl+S, and leaving with
/// work in it asks first.
void main() {
  // The app's own face: layout is measured as it is drawn, not in Ahem.
  setUpAll(() async {
    final cairo = FontLoader('Cairo');
    for (final w in ['Regular', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$w.ttf'));
    }
    await cairo.load();
  });

  final draftKey = LocalDraftStore.keyFor('yasargold_purchase_invoice_complete_later', testUserId);

  Map<String, dynamic> draft({
    int? supplierId = 1,
    String settlement = 'credit',
    String cashPaid = '0.00',
    List<Map<String, dynamic>> karatLines = const [],
    List<Map<String, dynamic>> goldSettlements = const [],
    bool withItem = true,
    bool manualPricing = false,
    Map<String, dynamic> stones = const {},
  }) => {
    'version': 1,
    'supplier_id': supplierId,
    'branch_id': 1,
    'settlement_mode': settlement,
    'cash_paid': cashPaid,
    'selected_payment_method_id': 1,
    'selected_gold_paid_karat': 21,
    'gold_settlements': goldSettlements,
    'karat_lines': karatLines,
    'manual_pricing': manualPricing,
    'inline_items': [
      if (withItem)
        {
          'name': 'خاتم',
          'karat': 21,
          'weight_grams': 12.5,
          'wage_per_gram': 18,
          // a supplier's purchase line is a category (8 Nov 2026)
          'entry_type': 'category',
          'category': 'سلسال 21',
          'category_id': 40,
          ...stones,
        },
    ],
  };

  /// Opens the screen from a home route on a wide window, restoring [saved]
  /// as the user's «complete later» invoice.
  /// The screen asks the server what the invoice does to the supplier a
  /// moment after the last change, and saves nothing before it answers
  /// (ADR-060 ف٣ س٤): a test waits for it, as the user does.
  Future<void> awaitPreview(WidgetTester tester) async {
    // A late rebuild (a field left with Enter, its number formatted) asks
    // again after the first wait: wait while the screen still says so.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      if (find.textContaining('يُحسب أثر الفاتورة').evaluate().isEmpty) break;
    }
  }

  Future<void> open(
    WidgetTester tester, {
    required FakePurchaseApi api,
    Map<String, dynamic>? saved,
    Map<String, dynamic>? appSettings,
    Map<String, Object> prefs = const {},
    Map<String, dynamic>? editing,
    Map<String, dynamic>? completing,
    bool supplierReturn = false,
    ThemeData? theme,
  }) async {
    SharedPreferences.setMockInitialValues({
      ...signedInAs(),
      if (saved != null) draftKey: jsonEncode(saved),
      if (appSettings != null) 'app_settings': jsonEncode(appSettings),
      ...prefs,
    });
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final auth = await signedInAuth();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: auth),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: theme ?? LightTheme.theme,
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
                          child: PurchaseInvoiceScreen(
                            apiService: api,
                            supplierReturnMode: supplierReturn,
                            editInvoiceId: editing == null ? null : 77,
                            editInvoiceData: editing,
                            completeReceiptId: completing == null ? null : 88,
                            completeReceiptData: completing,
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
    await awaitPreview(tester);
  }


  /// Frames enough for dialogs and the fake server; a save in flight spins,
  /// so pumpAndSettle would never return.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pressCtrlS(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
  }

  Finder footerSave() => find.ancestor(
    of: find.text('حفظ الفاتورة'),
    matching: find.byWidgetPredicate((w) => w is FilledButton),
  );

  testWidgets('without a supplier it is not ready, names the supplier, '
      'and saves nothing', (tester) async {
    final api = FakePurchaseApi();
    await open(tester, api: api, saved: draft(supplierId: null));

    expect(find.text('غير جاهز للحفظ — اختر المورد'), findsOneWidget);
    expect(find.text('اختر المورد'), findsOneWidget); // the field's label

    await tester.tap(footerSave());
    await tester.pumpAndSettle();

    expect(api.added, isEmpty);
    expect(find.text('مراجعة فاتورة شراء'), findsNothing);
    expect(find.text('اختر المورد'), findsNWidgets(2)); // and under it
  });

  testWidgets('a ready invoice is saved once, however often it is pressed', (
    tester,
  ) async {
    final api = FakePurchaseApi()..hold = Completer<void>();
    await open(tester, api: api, saved: draft());

    expect(find.text('جاهز للحفظ'), findsOneWidget);

    await tester.tap(footerSave());
    await settle(tester);
    expect(find.text('مراجعة فاتورة شراء'), findsOneWidget);
    // Reviewing is not saving; a second press opens nothing.
    expect(find.text('جارٍ الحفظ…'), findsNothing);
    await pressCtrlS(tester);
    expect(find.text('مراجعة فاتورة شراء'), findsOneWidget);

    await tester.tap(find.text('حفظ الفاتورة').last);
    await settle(tester);
    expect(find.text('جارٍ الحفظ…'), findsOneWidget);
    await pressCtrlS(tester);
    expect(api.added, hasLength(1));

    api.hold!.complete();
    await settle(tester);
    expect(api.added, hasLength(1));
    expect(find.byKey(const Key('invoice-saved')), findsOneWidget);
  });

  testWidgets('Ctrl+S saves a ready invoice', (tester) async {
    final api = FakePurchaseApi();
    await open(tester, api: api, saved: draft());

    await pressCtrlS(tester);
    expect(find.text('مراجعة فاتورة شراء'), findsOneWidget);
    await tester.tap(find.text('حفظ الفاتورة').last);
    await settle(tester);

    expect(api.added, hasLength(1));
    expect(api.added.single['supplier_id'], 1);
    expect(api.added.single['settlement_method'], 'credit');
  });

  testWidgets('Ctrl+S is still heard after a field is left with Enter', (
    tester,
  ) async {
    // A field done with Enter gave focus to the route, above the shortcuts.
    await open(tester, api: FakePurchaseApi(), saved: draft());

    await tester.enterText(find.widgetWithText(TextField, '18.00'), '20');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await awaitPreview(tester);

    await pressCtrlS(tester);
    expect(find.text('مراجعة فاتورة شراء'), findsOneWidget);
  });

  testWidgets('leaving with items in the invoice asks first', (tester) async {
    final api = FakePurchaseApi();
    await open(tester, api: api, saved: draft());

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('فاتورة غير محفوظة'), findsOneWidget);

    await tester.tap(find.text('متابعة التحرير'));
    await tester.pumpAndSettle();
    expect(find.byType(PurchaseInvoiceScreen), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('خروج دون حفظ'));
    await tester.pumpAndSettle();
    expect(find.byType(PurchaseInvoiceScreen), findsNothing);
    expect(api.added, isEmpty);
  });

  testWidgets('leaving an empty invoice does not ask', (tester) async {
    await open(tester, api: FakePurchaseApi());

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('فاتورة غير محفوظة'), findsNothing);
    expect(find.byType(PurchaseInvoiceScreen), findsNothing);
  });

  testWidgets('the wage treatment is the company\'s, shown and not chosen '
      '(ADR-039)', (tester) async {
    // The server's answer: a signed-in user's screen reads the settings
    // afresh, after what the device kept.
    await open(
      tester,
      api: FakePurchaseApi(settings: {'manufacturing_wage_mode': 'inventory'}),
      saved: draft(),
      appSettings: {'manufacturing_wage_mode': 'inventory'},
    );

    expect(find.text('رسملة في مخزون أجور المصنعية'), findsOneWidget);
    expect(
      find.text('حسب إعدادات الشركة، وتُغيَّر من شاشة الإعدادات.'),
      findsOneWidget,
    );
    expect(find.text('تحميل على المصروفات'), findsNothing); // no toggle
  });

  group(
    'VAT is decided on the invoice, from the supplier (PURCHASE-VAT-1)',
    () {
      Future<Map<String, dynamic>> save(
        WidgetTester tester,
        FakePurchaseApi api,
      ) async {
        await pressCtrlS(tester);
        await tester.tap(find.text('حفظ الفاتورة').last);
        await settle(tester);
        return api.added.single;
      }

      testWidgets('a supplier with a tax number starts with VAT', (
        tester,
      ) async {
        final api = FakePurchaseApi();
        await open(tester, api: api, saved: draft(supplierId: 1));

        expect(find.text('حسب المورد: له رقم ضريبي'), findsOneWidget);
        final sent = await save(tester, api);
        expect(sent['vat_applied'], isTrue);
        expect(sent['wage_tax_total'], greaterThan(0));
      });

      testWidgets('a supplier without one starts without', (tester) async {
        final api = FakePurchaseApi();
        await open(tester, api: api, saved: draft(supplierId: 2));

        expect(find.text('حسب المورد: ليس له رقم ضريبي'), findsOneWidget);
        final sent = await save(tester, api);
        expect(sent['vat_applied'], isFalse);
        expect(sent['wage_tax_total'], 0);
        expect(sent['total_tax'], 0);
      });

      testWidgets(
        'changed for one invoice, the review says it is an exception',
        (tester) async {
          final api = FakePurchaseApi();
          await open(tester, api: api, saved: draft(supplierId: 1));

          await tester.tap(find.text('بلا ضريبة'));
          await awaitPreview(tester);
          expect(find.text('غُيِّر لهذه الفاتورة'), findsOneWidget);

          await pressCtrlS(tester);
          expect(find.text('بلا ضريبة، والمورد له رقم ضريبي'), findsOneWidget);
          await tester.tap(find.text('حفظ الفاتورة').last);
          await settle(tester);
          expect(api.added.single['vat_applied'], isFalse);
          expect(api.added.single['wage_tax_total'], 0);
        },
      );

      testWidgets(
        'the old «no VAT» switch kept on the device decides nothing',
        (tester) async {
          final api = FakePurchaseApi();
          await open(
            tester,
            api: api,
            saved: draft(supplierId: 1),
            prefs: {'invoice_ui_settings_v1.purchase.disable_vat': true},
          );

          final sent = await save(tester, api);
          expect(sent['vat_applied'], isTrue);
          expect(sent['wage_tax_total'], greaterThan(0));
        },
      );
    },
  );

  group('weights are entered as items, in one place', () {
    testWidgets('the screen has no manual weights card and no manual pricing', (
      tester,
    ) async {
      await open(tester, api: FakePurchaseApi(), saved: draft());

      expect(find.text('الأوزان اليدوية (اختياري)'), findsNothing);
      expect(find.text('قيمة يدوية'), findsNothing);
      expect(find.text('الأصناف داخل الفاتورة'), findsOneWidget);
    });

    testWidgets('a draft kept with manual weights comes back as items, its '
        'wages kept', (tester) async {
      final api = FakePurchaseApi();
      await open(
        tester,
        api: api,
        saved: draft(
          withItem: false,
          manualPricing: true,
          karatLines: [
            {
              'karat': 21,
              'weight_grams': 10.0,
              'wage_per_gram': 0,
              'gold_value_override': 3000.0,
              'wage_cash_override': 100.0,
            },
          ],
        ),
      );

      // Its weight came back a line -- a category line now (8 Nov 2026),
      // which asks its category before it is saved, never an item.
      expect(find.textContaining('اختر تصنيف الصنف 1'), findsWidgets);
      expect(find.text('جاهز للحفظ'), findsNothing);
      await pressCtrlS(tester);
      await settle(tester);
      expect(api.added, isEmpty, reason: 'nothing saved without its category');
    });

    testWidgets('an invoice holding weights without items is not edited here, '
        'so they are not dropped', (tester) async {
      final api = FakePurchaseApi();
      await open(
        tester,
        api: api,
        editing: {
          'supplier_id': 1,
          'branch_id': 1,
          'settlement_method': 'credit',
          'items': <Map<String, dynamic>>[],
          'karat_lines': [
            {'karat': 21, 'weight_grams': 69.76, 'gold_value_cash': 35000.0},
          ],
        },
      );

      expect(
        find.text(
          'غير جاهز للحفظ — في هذه الفاتورة أوزان بلا أصناف لا تعرضها هذه '
          'الشاشة، فلا تُعدَّل منها',
        ),
        findsOneWidget,
      );
      await pressCtrlS(tester);
      expect(api.updated, isEmpty);
      expect(api.added, isEmpty);
    });
  });

  group('items typed in one row (PURCHASE-UX-5)', () {
    Future<Map<String, dynamic>> save(
      WidgetTester tester,
      FakePurchaseApi api,
    ) async {
      await awaitPreview(tester);
      await pressCtrlS(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      return api.added.single;
    }

    Future<void> typeWeight(WidgetTester tester, String weight) async {
      await tester.enterText(
        find.byKey(const Key('purchase-entry-weight')),
        weight,
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    Future<void> chooseCategory(WidgetTester tester, String name) async {
      await tester.tap(find.byKey(const Key('purchase-entry-category')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(name).last);
      await tester.pumpAndSettle();
    }

    testWidgets('three weights of one category are typed with Enter, no dialog', (
      tester,
    ) async {
      final api = FakePurchaseApi();
      await open(tester, api: api, saved: draft(withItem: false));

      await chooseCategory(tester, 'سلسال 21');
      await tester.enterText(
        find.byKey(const Key('purchase-entry-name')),
        'سلاسل حبل',
      );
      await tester.enterText(
        find.byKey(const Key('purchase-entry-wage')),
        '١٨',
      );
      for (final w in ['١٢٫٥', '3', '4.25']) {
        await typeWeight(tester, w);
        expect(find.byType(Dialog), findsNothing);
      }
      // The weight is cleared for the next one; the rest stays.
      final weightField = tester.widget<TextField>(
        find.byKey(const Key('purchase-entry-weight')),
      );
      expect(weightField.controller!.text, isEmpty);
      expect(weightField.focusNode!.hasFocus, isTrue);

      final items = (await save(tester, api))['items'] as List;
      expect(items.map((i) => (i as Map)['weight']), [12.5, 3.0, 4.25]);
      for (final i in items.cast<Map>()) {
        expect(i['name'], 'سلاسل حبل', reason: 'the description');
        expect(i['category_id'], 40);
        expect(i['karat'], 21);
        expect(i['wage_per_gram'], 18.0);
        expect(i.containsKey('create_inline'), isFalse, reason: 'a category, never an item');
      }
    });

    // What is written is kept as it is written (9 Nov 2026): an iPhone or an
    // iPad closes a page in the background without asking.
    testWidgets('what is written is kept on the device as it is written', (tester) async {
      final api = FakePurchaseApi();
      await open(tester, api: api);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(draftKey), isNull, reason: 'nothing written, nothing kept');

      await chooseCategory(tester, 'سلسال 21');
      await typeWeight(tester, '7.25');
      await tester.pump(const Duration(seconds: 4));
      final kept = prefs.getString(draftKey);
      expect(kept, isNotNull, reason: 'kept without «إكمال لاحقاً»');
      expect(kept, contains('7.25'));

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('خروج دون حفظ'));
      await tester.pumpAndSettle();
      expect(prefs.getString(draftKey), isNull, reason: 'left without saving: what was kept goes too');
    });

    testWidgets('the bar has no «إكمال لاحقاً»: leaving offers it', (tester) async {
      await open(tester, api: FakePurchaseApi(), saved: draft());
      expect(find.byTooltip('إكمال لاحقاً'), findsNothing);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('إكمال لاحقاً'), findsOneWidget);
    });

    testWidgets('the supplier list is the server\'s each time it is opened', (tester) async {
      final api = _CountingSuppliers();
      await open(tester, api: api, saved: draft());
      expect(find.text('تحديث قائمة الموردين'), findsNothing, reason: 'no button: the list is fresh');
      final before = api.calls;
      await tester.tap(find.text('مصنع الريّان للذهب').first);
      await tester.pumpAndSettle();
      expect(api.calls, before + 1);
    });

    testWidgets('a category is found by typing part of its name, as the sale\'s', (tester) async {
      // The owner, 9 Nov 2026: «فاتورة شراء لا تدعم البحث في قائمة التصنيفات مثل فاتورة البيع».
      final api = FakePurchaseApi()
        ..categories = [
          {'id': 40, 'name': 'سلسال 21', 'karat': '21', 'is_active': true},
          {'id': 44, 'name': 'بنجرة ذهب 21', 'karat': '21', 'is_active': true},
          {'id': 45, 'name': 'خاتم رجالي 21', 'karat': '21', 'is_active': true},
        ];
      await open(tester, api: api, saved: draft(withItem: false));
      await tester.enterText(find.byKey(const Key('purchase-entry-category')), 'بنج');
      await tester.pumpAndSettle();
      expect(find.text('بنجرة ذهب 21'), findsOneWidget, reason: 'the match');
      expect(find.text('خاتم رجالي 21'), findsNothing, reason: 'the rest narrowed away');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await typeWeight(tester, '9.5');
      final items = (await save(tester, api))['items'] as List;
      expect((items.single as Map)['category_id'], 44, reason: 'Enter took the match');
    });

    testWidgets('on an iPhone a line is typed as on the desk, one field a line', (tester) async {
      // The owner, 9 Nov 2026: the fields kept their desk widths on an
      // iPhone; now each is the screen's width, the wage and weight paired.
      final api = FakePurchaseApi();
      await open(tester, api: api, saved: draft(withItem: false));
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      final category = find.byKey(const Key('purchase-entry-category'));
      await tester.ensureVisible(category);
      await tester.pumpAndSettle();
      final add = find.ancestor(of: find.text('إضافة'), matching: find.byWidgetPredicate((w) => w is FilledButton));
      expect(tester.getSize(add).width, closeTo(tester.getSize(category).width, 1), reason: 'both the screen\'s width');
      final wage = find.byKey(const Key('purchase-entry-wage'));
      final weight = find.byKey(const Key('purchase-entry-weight'));
      expect(tester.getCenter(wage).dy, tester.getCenter(weight).dy, reason: 'side by side');

      await chooseCategory(tester, 'سلسال 21');
      await tester.enterText(wage, '18');
      await typeWeight(tester, '12.5');
      expect(find.byKey(const ValueKey('purchase-line-card-0')), findsOneWidget);
      final line = ((await save(tester, api))['items'] as List).single as Map;
      expect(line['weight'], 12.5);
      expect(line['category_id'], 40);
      expect(line['wage_per_gram'], 18.0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('on an iPhone «مورد جديد» is under its title, beside it on a desk', (tester) async {
      // Beside it the title was a word a line on an iPhone (9 Nov 2026).
      await open(tester, api: FakePurchaseApi(), saved: draft());
      double gap() =>
          tester.getTopLeft(find.text('مورد جديد')).dy - tester.getTopLeft(find.text('بيانات المورد')).dy;
      expect(gap(), lessThan(20), reason: 'a desk: one row');
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(gap(), greaterThan(40), reason: 'a phone: under the title');
      expect(tester.takeException(), isNull);
    });

    testWidgets('on an iPhone the weight and the wages are said by the save', (tester) async {
      // The summary is far above the save on an iPhone (9 Nov 2026).
      await open(tester, api: FakePurchaseApi(), saved: draft());
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      final total = find.byKey(const Key('footer-total'));
      expect(total, findsOneWidget);
      expect(tester.widget<Text>(total).data, contains('12.5'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('on a desk the bar says only whether it is ready', (tester) async {
      await open(tester, api: FakePurchaseApi(), saved: draft());
      expect(find.byKey(const Key('footer-total')), findsNothing);
    });

    testWidgets('on an iPhone a line is a card, every figure in sight, edited as in the table', (tester) async {
      // The owner, 9 Nov 2026: the invoices on an iPhone. The table scrolled
      // its wage and its total off the screen; a card shows them.
      final api = FakePurchaseApi();
      await open(tester, api: api, saved: draft());
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.byType(DataTable), findsNothing);
      final card = find.byKey(const ValueKey('purchase-line-card-0'));
      expect(card, findsOneWidget);
      for (final label in ['الوزن (جم)', 'أجرة/جرام', 'أجرة السطر']) {
        expect(find.descendant(of: card, matching: find.text(label)), findsWidgets);
      }
      await tester.ensureVisible(find.byKey(const ValueKey('wage-total-0')));
      await tester.enterText(
        find.descendant(of: find.byKey(const ValueKey('wage-total-0')), matching: find.byType(TextField)),
        '250',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      final line = ((await save(tester, api))['items'] as List).single as Map;
      expect(line['wage_per_gram'], 20.0, reason: '250 over 12.5 g, as in the table');
      expect(tester.takeException(), isNull);
    });

    testWidgets('the categories are the karat\'s, active, not scrap', (
      tester,
    ) async {
      await open(tester, api: FakePurchaseApi(), saved: draft(withItem: false));
      await tester.tap(find.byKey(const Key('purchase-entry-category')));
      await tester.pumpAndSettle();
      expect(find.text('سلسال 21'), findsWidgets);
      expect(find.text('طقم ذهب 18'), findsNothing, reason: 'of 18');
      expect(find.text('كسر 21'), findsNothing, reason: 'scrap');
      expect(find.text('بنجرة ذهب 21 (موقوف)'), findsNothing, reason: 'stopped');
    });

    testWidgets('the supplier\'s invoice number is sent when written, never empty', (
      tester,
    ) async {
      final api = FakePurchaseApi();
      await open(tester, api: api, saved: draft(withItem: false));
      await chooseCategory(tester, 'سلسال 21');
      await typeWeight(tester, '10');
      await tester.enterText(
        find.byKey(const Key('purchase-supplier-invoice-number')),
        ' F-77 ',
      );
      await tester.pumpAndSettle();
      expect((await save(tester, api))['supplier_invoice_number'], 'F-77');
    });

    testWidgets('without a category nothing is added, and it says so', (
      tester,
    ) async {
      await open(tester, api: FakePurchaseApi(), saved: draft(withItem: false));

      await typeWeight(tester, '5');
      expect(find.text('اختر التصنيف'), findsWidgets);
      expect(find.text('غير جاهز للحفظ — أضف أصناف الفاتورة'), findsNothing);
      expect(find.textContaining('أضف أصناف الفاتورة'), findsWidgets);
    });

    testWidgets('a weight is corrected in its own cell', (tester) async {
      final api = FakePurchaseApi();
      await open(tester, api: api, saved: draft());

      final cell = find.widgetWithText(TextField, '12.500');
      await tester.enterText(cell, '13');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final item = ((await save(tester, api))['items'] as List).single as Map;
      expect(item['weight'], 13.0);
      expect(item['wage_total'], closeTo(13 * 18, 0.001));
    });

    testWidgets('a removed line is gone at once and can be put back', (
      tester,
    ) async {
      await open(tester, api: FakePurchaseApi(), saved: draft());

      await tester.tap(find.byTooltip('حذف'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.widgetWithText(TextField, '12.500'), findsNothing);

      await tester.tap(find.text('تراجع'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, '12.500'), findsOneWidget);
    });
  });

  group('what we owe the supplier, said in words (stage 3)', () {
    testWidgets('the review says where we stand and what the save does', (
      tester,
    ) async {
      // Where we stand and after are the server's preview (ADR-060 ف٣ س٣).
      final api = FakePurchaseApi()
        ..preview = const {
          'now': {'cash': -1500.0, 'gold_main': -10.0},
          'after': {'cash': -1800.0, 'gold_main': -20.0},
        };
      await open(tester, api: api, saved: draft());

      await pressCtrlS(tester);
      expect(find.textContaining('علينا له 1,500.00'), findsOneWidget);
      expect(find.textContaining('علينا له 1,800.00'), findsOneWidget);
      expect(find.textContaining('(دائن)'), findsWidgets);
      expect(
        find.textContaining('سيزيد ما علينا للمورد نقدًا'),
        findsOneWidget,
      );
      expect(find.textContaining('سيزداد رصيد المورد'), findsNothing);
    });

    testWidgets('changing how it is settled asks before clearing the cash', (
      tester,
    ) async {
      await open(
        tester,
        api: FakePurchaseApi(),
        saved: draft(settlement: 'partial', cashPaid: '200.00'),
      );

      await tester.tap(find.text('آجل'));
      await tester.pumpAndSettle();
      expect(find.text('تغيير السداد إلى «آجل»'), findsOneWidget);
      expect(find.textContaining('المدفوع نقدًا'), findsWidgets);

      await tester.tap(find.text('إبقاء'));
      await tester.pumpAndSettle();
      expect(find.text('200.00'), findsOneWidget); // still there

      await tester.tap(find.text('آجل'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('تغيير ومسح'));
      await tester.pumpAndSettle();
      expect(find.text('200.00'), findsNothing);
    });

    testWidgets('a commission typed in Arabic digits is read', (tester) async {
      await open(
        tester,
        api: FakePurchaseApi(),
        saved: draft(
          settlement: 'partial',
          goldSettlements: [
            {'safe_box_id': 5, 'karat': 21, 'weight': '20.000'},
          ],
        ),
      );

      await tester.tap(find.text('عمولة'));
      await tester.pumpAndSettle();
      final field = find.ancestor(
        of: find.textContaining('/جم'),
        matching: find.byType(TextFormField),
      );
      await tester.enterText(field, '٢٫٥');
      await tester.pumpAndSettle();
      expect(find.textContaining('= 50.00'), findsOneWidget);
    });
  });

  group('one summary, said once (stage 4)', () {
    testWidgets('the dues and the totals are one card', (tester) async {
      await open(tester, api: FakePurchaseApi(), saved: draft());

      expect(find.text('علينا للمورد بهذه الفاتورة'), findsOneWidget);
      expect(find.text('ملخص الفاتورة'), findsNothing);
      expect(find.text('مستحقات المورد'), findsNothing);
      // The gold price is in the app bar, not in a card of its own too.
      expect(find.text('سعر الذهب'), findsNothing);
    });
  });

  group('the invoice says what it is (SALES-UX-8)', () {
    Color barColor(WidgetTester tester) =>
        tester.widget<AppBar>(find.byType(AppBar)).backgroundColor!;

    testWidgets('a purchase from a supplier has its own color', (tester) async {
      await open(tester, api: FakePurchaseApi(), saved: draft());
      expect(
        barColor(tester),
        AppSemanticColors.light.invoice(InvoiceKind.purchase).fg,
      );
    });

    testWidgets('a supplier return has the return color, not the purchase\'s', (
      tester,
    ) async {
      await open(tester, api: FakePurchaseApi(), supplierReturn: true);
      expect(
        barColor(tester),
        AppSemanticColors.light.invoice(InvoiceKind.returned).fg,
      );
    });

    testWidgets('the review names the type', (tester) async {
      await open(tester, api: FakePurchaseApi(), saved: draft());
      await pressCtrlS(tester);
      expect(find.text('مراجعة فاتورة شراء'), findsOneWidget);
    });
  });

  testWidgets('a purchase being written draws (SHOT_DIR)', (tester) async {
    await open(tester, api: FakePurchaseApi(), saved: draft());
    expect(tester.takeException(), isNull);
    await shotWidths(tester, 'purchase');
  });

  group('a receipt completed (ADR-087 R2)', () {
    Map<String, dynamic> receipt() => {
      'id': 88,
      'invoice_type': 'شراء',
      'supplier_id': 1,
      'branch_id': 1,
      'receiving_stage': 'received',
      'items': [
        {
          'name': 'بنجرة ذهب 21',
          'karat': 21,
          'weight': 12.5,
          'supplier_weight': 12.5,
          'category_id': 40,
          'category': 'سلسال 21',
          'entry_type': 'category',
        },
      ],
    };

    testWidgets('its lines are the receipt\'s: weights read, none added or removed', (
      tester,
    ) async {
      await open(tester, api: FakePurchaseApi(), completing: receipt());
      expect(find.text('استكمال فاتورة الاستلام'), findsWidgets);
      expect(find.byKey(const Key('purchase-entry-category')), findsNothing, reason: 'no line added');
      expect(find.byTooltip('حذف'), findsNothing, reason: 'none removed');
      expect(
        find.descendant(of: find.byKey(const ValueKey('weight-0')), matching: find.byType(TextField)),
        findsNothing,
        reason: 'the weight received is read, not edited',
      );
      expect(find.textContaining('فرق الوزن يُصحَّح من «تصحيح فاتورة»'), findsOneWidget);
    });

    testWidgets('saved, it completes the receipt with its wage', (tester) async {
      final api = FakePurchaseApi();
      await open(tester, api: api, completing: receipt());
      await tester.enterText(
        find.descendant(of: find.byKey(const ValueKey('wage-0')), matching: find.byType(TextField)),
        '18',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await awaitPreview(tester);
      await pressCtrlS(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      expect(api.added, isEmpty, reason: 'no new invoice');
      final (id, payload) = api.completed.single;
      expect(id, 88);
      final line = (payload['items'] as List).single as Map;
      expect((line['weight'], line['category_id'], line['wage_per_gram']), (12.5, 40, 18.0));
    });

    // The owner, 8 Dec 2026: «سبايك مختلف اوزانها واجورها» -- «مبلغ ثابت لكل سبيكة حسب حجمها». A receipt line
    // coded into bars of several sizes is offered its split; a line of one size takes the wage of one piece.
    Map<String, dynamic> bars(List<(int, double, int)> lines) => {
      ...receipt(),
      'items': [
        for (final (id, weight, count) in lines)
          {'id': id, 'name': 'سبايك ذهب عيار 24', 'karat': 24, 'weight': weight, 'quantity': count,
           'supplier_weight': weight, 'category_id': 62, 'category': 'سبايك ذهب عيار 24', 'entry_type': 'category'},
      ],
    };
    Map<String, dynamic> coded(Map<int, List<double>> lines) => {
      for (final MapEntry(:key, :value) in lines.entries)
        '$key': {'rest': 0.0, 'pieces': [for (final (i, w) in value.indexed) {'id': key * 100 + i, 'weight': w}]},
    };

    testWidgets('bars of several sizes on one line: its split offered, then each size its piece\'s wage', (tester) async {
      final api = FakePurchaseApi()
        ..codedLines = coded({501: [5.0, 5.0, 5.0, 2.5, 2.5]})
        ..receiptAfterSplit = bars([(501, 15.0, 3), (502, 5.0, 2)])
        ..codedLinesAfterSplit = coded({501: [5.0, 5.0, 5.0], 502: [2.5, 2.5]});
      await open(tester, api: api, completing: bars([(501, 20.0, 5)]));
      expect(find.textContaining('5 × 3، 2.5 × 2'), findsOneWidget);
      expect(find.byKey(const ValueKey('piece-wage-501')), findsNothing, reason: 'sizes mixed: no one piece\'s wage');
      await tester.ensureVisible(find.byKey(const Key('receipt-split-501')));
      await tester.tap(find.byKey(const Key('receipt-split-501')));
      await tester.pumpAndSettle();
      expect(api.splits, [501]);
      for (final (id, wage) in [(501, '40'), (502, '30')]) {
        final field = find.descendant(of: find.byKey(ValueKey('piece-wage-$id')), matching: find.byType(TextField));
        await tester.ensureVisible(field);
        await tester.enterText(field, wage);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
      }
      await awaitPreview(tester);
      await pressCtrlS(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      final lines = api.completed.single.$2['items'] as List;
      expect([for (final l in lines) (l['weight'], l['wage_per_gram'])], [(15.0, 8.0), (5.0, 12.0)],
          reason: '40 a 5 g bar, 30 a 2.5 g bar: the wage a gram of each line');
    });

    testWidgets('pieces each of its own weight -- bangles -- are offered no split', (tester) async {
      final api = FakePurchaseApi()..codedLines = coded({501: [5.12, 4.87, 6.2]});
      await open(tester, api: api, completing: bars([(501, 16.19, 3)]));
      expect(find.byKey(const Key('receipt-split-501')), findsNothing);
      expect(find.byKey(const ValueKey('piece-wage-501')), findsNothing);
    });

    testWidgets('bullion: the line\'s wage written whole is divided by its weight', (tester) async {
      // The wage is per gram, always (the owner, 9 Nov 2026): 12.5 g of bars,
      // 250 riyals for the line -- 20 a gram.
      final api = FakePurchaseApi();
      await open(tester, api: api, completing: receipt());
      await tester.enterText(
        find.descendant(of: find.byKey(const ValueKey('wage-total-0')), matching: find.byType(TextField)),
        '250',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await awaitPreview(tester);
      await pressCtrlS(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      final line = (api.completed.single.$2['items'] as List).single as Map;
      expect(line['wage_per_gram'], 20.0);
    });
  });

  testWidgets('what a purchase on credit sends is what it sent (ADR-049)', (
    tester,
  ) async {
    final api = FakePurchaseApi();
    await open(tester, api: api, saved: draft());
    await pressCtrlS(tester);
    await tester.tap(find.text('حفظ الفاتورة').last);
    await settle(tester);
    expectPayload('purchase_credit', api.added.single);
  });

  testWidgets('priced stones leave the gold and are owed in riyals (ت4)', (
    tester,
  ) async {
    // 12.5 g standing, 2.5 g of stones priced at 300: the gold is 10 g; the
    // stones' 300 joins what is owed. Counted as gold, the 12.5 g stays gold.
    final api = FakePurchaseApi();
    await open(
      tester,
      api: api,
      saved: draft(
        stones: {
          'has_stones': true,
          'stones_weight': 2.5,
          'stones_kind': 'priced',
          'stones_value': 300,
        },
      ),
    );
    await pressCtrlS(tester);
    await tester.tap(find.text('حفظ الفاتورة').last);
    await settle(tester);
    final sent = api.added.single;
    final line = (sent['items'] as List).single as Map;
    expect(line['weight'], 12.5, reason: 'the weight entered; the server takes the stones out');
    expect(line['stones_kind'], 'priced');
    expect(line['stones_value'], 300);
    expect(sent['supplier_gold_lines'], [
      {'karat': 21.0, 'weight': 10.0},
    ]);
    expect(sent['stones_subtotal'], 300);
    expect(sent['total'], greaterThanOrEqualTo(300));
  });

  testWidgets('stones counted as gold stay in the gold (ت4)', (tester) async {
    final api = FakePurchaseApi();
    await open(
      tester,
      api: api,
      saved: draft(
        stones: {
          'has_stones': true,
          'stones_weight': 2.5,
          'stones_kind': 'as_gold',
        },
      ),
    );
    await pressCtrlS(tester);
    await tester.tap(find.text('حفظ الفاتورة').last);
    await settle(tester);
    final sent = api.added.single;
    expect(((sent['items'] as List).single as Map)['stones_kind'], 'as_gold');
    expect(sent['supplier_gold_lines'], [
      {'karat': 21.0, 'weight': 12.5},
    ]);
    expect(sent.containsKey('stones_subtotal'), isFalse);
  });

  testWidgets('a purchase reads in the dark theme: no text near-black on it '
      '(ADR-049)', (tester) async {
    await open(
      tester,
      api: FakePurchaseApi(),
      saved: draft(),
      theme: DarkTheme.theme,
    );
    expect(tester.takeException(), isNull);
    expectNoTextVanishesOnDark(tester);
  });

  // ADR-060 ف١: what the save does to what we owe the supplier is said in
  // the supplier's box, not among the warnings.
  testWidgets('the review says the supplier\'s effect in its own box', (
    tester,
  ) async {
    await open(tester, api: FakePurchaseApi(), saved: draft());
    await tester.tap(footerSave());
    await settle(tester);
    expect(find.byKey(const Key('invoice-review')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('invoice-review-effects')),
        matching: find.textContaining('ما علينا للمورد'),
      ),
      findsWidgets,
    );
    expect(find.byKey(const Key('invoice-review-line-0')), findsOneWidget);
  });

  // ADR-060 ف٣ س٣: the purchase review's supplier effect is the server's
  // preview, asked with the save's own request -- the screen worked it out
  // itself (and a supplier flagged for a gold wage was owed it in gold:
  // ADR-061, now the server's law alone).
  testWidgets('the review asks the server what the save does to the supplier', (
    tester,
  ) async {
    final api = FakePurchaseApi()
      ..preview = const {
        'now': {'cash': -1000.0, 'gold_main': 0.0},
        'after': {'cash': -1250.0, 'gold_main': -12.5},
      };
    await open(tester, api: api, saved: draft());
    await tester.tap(footerSave());
    await settle(tester);

    // Asked while it is written, and again by the review: the save's request.
    expect(api.previewed, isNotEmpty);
    expect(api.previewed.last['supplier_id'], 1);
    expect(api.previewed.last['invoice_type'], 'شراء');
    Finder inEffects(Finder f) => find.descendant(
      of: find.byKey(const Key('invoice-review-effects')),
      matching: f,
    );
    expect(inEffects(find.textContaining('سيزيد ما علينا للمورد نقدًا بـ 250.00')),
        findsOneWidget);
    expect(inEffects(find.textContaining('12.500 جم')), findsWidgets);
    expect(inEffects(find.textContaining('علينا له 1,250.00')), findsOneWidget);
  });

  testWidgets('when the server cannot say it, the review says so -- not its own '
      'working-out', (tester) async {
    final api = FakePurchaseApi()
      ..previewRefusal = ApiException.text('العيار الرئيسي غير مضبوط في الإعدادات');
    await open(tester, api: api, saved: draft());
    await tester.tap(footerSave());
    await settle(tester);

    expect(find.byKey(const Key('invoice-review')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('invoice-review')),
        matching: find.textContaining('تعذّر حساب أثر الفاتورة على المورد من الخادم'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('invoice-review-effects')), findsNothing);
  });

  // ADR-060 ف٣ س٤: while the invoice is written, what it does to the supplier
  // is the server's -- asked a moment after the last change; nothing saved
  // before it answers; its refusal said, the save kept (the owner, 27 Oct).
  group('what the invoice does to the supplier, while it is written', () {
    Map<String, dynamic> answer(double cash, double gold) => {
      'invoice': {'cash': cash, 'gold_main': gold},
      'paid': {'cash': 0.0, 'gold_main': 0.0},
      'remaining': {'cash': cash, 'gold_main': gold},
      'now': {'cash': 0.0, 'gold_main': 0.0},
      'after': {'cash': -cash, 'gold_main': -gold},
    };

    Finder inOwed(Finder f) => find.descendant(
      of: find.byKey(const Key('purchase-owed-figures')),
      matching: f,
    );

    /// A wage typed in the line's cell and committed with Enter, as the user
    /// does -- the invoice takes a cell's value when it is committed.
    Future<void> typeWage(WidgetTester tester, Finder cell, String value) async {
      await tester.enterText(cell, value);
      await tester.testTextInput.receiveAction(TextInputAction.done);
    }

    /// The line's wage cell, found by its controller: its text changes.
    Finder wageCell(WidgetTester tester) {
      final controller = tester
          .widget<TextField>(find.widgetWithText(TextField, '18.00'))
          .controller;
      return find.byWidgetPredicate(
        (w) => w is TextField && w.controller == controller,
      );
    }

    testWidgets('the summary says the server\'s figures', (tester) async {
      final api = FakePurchaseApi()..preview = answer(777.0, 12.345);
      await open(tester, api: api, saved: draft());
      expect(inOwed(find.textContaining('777.00')), findsOneWidget);
      expect(inOwed(find.textContaining('12.345')), findsOneWidget);
    });

    testWidgets('it is asked once a moment after the typing, not per change', (
      tester,
    ) async {
      final api = FakePurchaseApi();
      await open(tester, api: api, saved: draft());
      final before = api.previewed.length;
      final wage = wageCell(tester);
      for (final value in ['19', '20', '21']) {
        await typeWage(tester, wage, value);
        await tester.pump(const Duration(milliseconds: 100));
      }
      await awaitPreview(tester);
      expect(api.previewed.length, before + 1);
    });

    testWidgets('an earlier answer that comes late does not undo a later one', (
      tester,
    ) async {
      final api = FakePurchaseApi()..preview = answer(100.0, 1.0);
      await open(tester, api: api, saved: draft());
      api.previewScript
        ..add((const Duration(seconds: 2), answer(111.0, 1.0)))
        ..add((Duration.zero, answer(222.0, 2.0)));
      final wage = wageCell(tester);
      await typeWage(tester, wage, '19');
      await tester.pump(const Duration(milliseconds: 400)); // the first asked
      await typeWage(tester, wage, '20');
      await tester.pump(const Duration(milliseconds: 400)); // the second asked
      await tester.pump(const Duration(seconds: 3)); // the first comes late
      await tester.pumpAndSettle();
      expect(inOwed(find.textContaining('222.00')), findsOneWidget);
      expect(inOwed(find.textContaining('111.00')), findsNothing);
    });

    testWidgets('nothing is saved before it answers', (tester) async {
      final api = FakePurchaseApi();
      await open(tester, api: api, saved: draft());
      api.previewScript.add((const Duration(seconds: 5), answer(100.0, 1.0)));
      await typeWage(tester, wageCell(tester), '20');
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('يُحسب أثر الفاتورة على المورد'), findsWidgets);
      expect(find.byKey(const Key('purchase-effect-note')), findsWidgets);

      await pressCtrlS(tester);
      expect(find.byKey(const Key('invoice-review')), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('when the server cannot say it, it is said and the save kept', (
      tester,
    ) async {
      final api = FakePurchaseApi()
        ..previewRefusal = ApiException.text('العيار الرئيسي غير مضبوط في الإعدادات');
      await open(tester, api: api, saved: draft());
      expect(inOwed(find.text('—')), findsWidgets);
      expect(
        find.textContaining('تعذّر حساب أثر الفاتورة على المورد من الخادم'),
        findsWidgets,
      );
      expect(find.text('جاهز للحفظ'), findsOneWidget);
    });

    testWidgets('a supplier return keeps its own reading', (tester) async {
      final api = FakePurchaseApi();
      await open(tester, api: api, saved: draft(), supplierReturn: true);
      expect(api.previewed, isEmpty);
    });
  });

  // ADR-062: what is paid with the purchase is held to what it owes and to
  // what we hold; the screen fills what is left from the server's figures.
  group('paying with the purchase', () {
    Map<String, dynamic> answer({
      double payable = 300.0,
      double invoiceCash = 300.0,
      double goldLeft = 12.5,
      Map<String, double> goldAt = const {'21': 12.5, '24': 10.938},
    }) => {
      'invoice': {'cash': invoiceCash, 'gold_main': 12.5},
      'payable': {'cash': payable},
      'paid': {'cash': 0.0, 'gold_main': 12.5 - goldLeft},
      'remaining': {
        'cash': invoiceCash,
        'gold_main': goldLeft,
        'gold_at_karat': goldAt,
      },
      'now': {'cash': 0.0, 'gold_main': 0.0},
      'after': {'cash': -invoiceCash, 'gold_main': -goldLeft},
    };

    testWidgets('the ways to settle say what they do', (tester) async {
      await open(tester, api: FakePurchaseApi(), saved: draft());
      expect(find.text('سداد ذهب'), findsOneWidget);
      expect(find.text('نقد وذهب'), findsOneWidget);
      expect(find.text('مقايضة'), findsNothing);
      expect(find.text('سداد الآن'), findsNothing);
    });

    testWidgets('the gold left is filled at the line\'s karat, as the server '
        'says it', (tester) async {
      final api = FakePurchaseApi()..preview = answer();
      await open(
        tester,
        api: api,
        saved: draft(
          settlement: 'barter',
          goldSettlements: [
            {'safe_box_id': 5, 'karat': 21, 'weight': '0.000'},
          ],
        ),
      );
      await tester.tap(find.byKey(const Key('purchase-settle-gold-left')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextFormField, '12.500'), findsOneWidget);
    });

    testWidgets('nothing is left to fill when the gold is paid', (tester) async {
      final api = FakePurchaseApi()..preview = answer(goldLeft: 0, goldAt: const {});
      await open(tester, api: api, saved: draft(settlement: 'barter'));
      expect(find.byKey(const Key('purchase-settle-gold-left')), findsNothing);
    });

    testWidgets('the cash is paid in full with one press: what the save takes', (
      tester,
    ) async {
      final api = FakePurchaseApi()..preview = answer();
      await open(tester, api: api, saved: draft(settlement: 'partial'));
      await tester.tap(find.byKey(const Key('purchase-pay-cash-in-full')));
      await tester.pumpAndSettle();
      expect(find.text('300.00'), findsWidgets);
      expect(find.widgetWithText(TextFormField, '300.00'), findsOneWidget);
    });

    testWidgets('a stock safe says what it holds, and gives no more', (
      tester,
    ) async {
      final api = FakePurchaseApi()
        ..goldSafeHolds = 3.0
        ..preview = answer();
      await open(
        tester,
        api: api,
        saved: draft(
          settlement: 'barter',
          goldSettlements: [
            {'safe_box_id': 5, 'karat': 21, 'weight': '5.000'},
          ],
        ),
      );
      expect(find.textContaining('متاح 3.000'), findsWidgets);
      expect(
        find.textContaining('لا يكفي ذهب عيار 21 في خزينة سطر السداد 1'),
        findsWidgets,
      );
    });

    testWidgets('a safe whose balance is not sent says none', (tester) async {
      final api = FakePurchaseApi()..preview = answer();
      await open(
        tester,
        api: api,
        saved: draft(
          settlement: 'barter',
          goldSettlements: [
            {'safe_box_id': 5, 'karat': 21, 'weight': '5.000'},
          ],
        ),
      );
      expect(find.textContaining('متاح'), findsNothing);
    });

    testWidgets('gold beyond what is owed is not saved', (tester) async {
      final api = FakePurchaseApi()..preview = answer(goldLeft: -7.5);
      await open(
        tester,
        api: api,
        saved: draft(
          settlement: 'barter',
          goldSettlements: [
            {'safe_box_id': 5, 'karat': 21, 'weight': '20.000'},
          ],
        ),
      );
      expect(
        find.textContaining('الذهب المسدَّد أكبر من الذهب المستحق بـ 7.500'),
        findsWidgets,
      );
    });
  });

  // ADR-060 ف٠: after the save, what the server saved -- its number, what was
  // paid and its payment state; the summary said the total and the weight.
  testWidgets('after the save: the number, what was paid, and what is owed', (
    tester,
  ) async {
    final api = FakePurchaseApi()
      ..saveAnswer = {
        'invoice_number': 'PUR-2026-031',
        'amount_paid': 0.0,
        'cash_obligation': 300.0,
        'status': 'unpaid',
      };
    await open(tester, api: api, saved: draft());
    await tester.tap(footerSave());
    await settle(tester);
    await tester.tap(find.text('حفظ الفاتورة').last);
    await settle(tester);

    Finder inSummary(Finder f) => find.descendant(
      of: find.byKey(const Key('invoice-saved')),
      matching: f,
    );
    expect(find.byKey(const Key('invoice-saved')), findsOneWidget);
    expect(inSummary(find.text('PUR-2026-031')), findsOneWidget);
    expect(inSummary(find.textContaining('#901')), findsNothing);
    expect(inSummary(find.text('المدفوع')), findsOneWidget);
    expect(inSummary(find.textContaining('غير مسدَّدة')), findsOneWidget);
    expect(inSummary(find.textContaining('متبقي 300.00')), findsOneWidget);
  });
}

class _CountingSuppliers extends FakePurchaseApi {
  int calls = 0;

  @override
  Future<List<dynamic>> getSuppliers() {
    calls++;
    return super.getSuppliers();
  }
}
