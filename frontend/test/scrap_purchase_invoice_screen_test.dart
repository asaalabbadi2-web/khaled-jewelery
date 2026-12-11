import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/reader_sdk.dart';
import 'support/shots.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/settings_provider.dart';
import 'package:frontend/screens/scrap_purchase_invoice_screen.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:frontend/services/scale/scale_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_sales_api.dart';
import 'support/payload_witness.dart';
import 'support/dark_text.dart';
import 'support/fake_scale_link.dart';

/// SALES-UX-9 (the owner, 8 Oct 2026): the scrap purchase from a customer --
/// 776 of the 6 Oct copy's invoices, 3.9 a day -- records what was typed,
/// says what stands in the way of saving, and pays like the sales screen.
/// Opened in edit mode, which holds the same save flow with lines already in.
void main() {
  setUpAll(() async {
    final cairo = FontLoader('Cairo');
    for (final w in ['Regular', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$w.ttf'));
    }
    await cairo.load();
  });

  Map<String, dynamic> invoice({
    int? customerId,
    double total = 4000,
    List<Map<String, dynamic>> payments = const [],
  }) => {
    'customer_id': customerId,
    'branch_id': 1,
    'items': [
      {
        'name': 'كسر',
        'karat': 21,
        'standing_weight': 10.0,
        'stones_weight': 0.0,
        'weight': 10.0,
        'wage': 0,
        'quantity': 1,
        'price': total,
      },
    ],
    'payments': payments,
  };

  Map<String, dynamic> paid(double amount) => {
    'payment_method_id': 1,
    'payment_method_name': 'نقداً',
    'amount': amount,
    'commission_rate': 0,
    'commission_amount': 0,
    'commission_vat': 0,
    'net_amount': amount,
    'settlement_days': 0,
  };

  Future<void> open(
    WidgetTester tester, {
    required FakeSalesApi api,
    Map<String, dynamic>? editing,
    List<Map<String, dynamic>> customers = const [],
    ThemeData? theme,
    ScaleService? scale,
  }) async {
    SharedPreferences.setMockInitialValues({
      'app_settings': jsonEncode({'main_karat': 21}),
    });
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final settings = SettingsProvider();
    await settings.loadSettings(fetchRemote: false);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AuthProvider()),
          ChangeNotifierProvider.value(value: settings),
          if (scale != null) ChangeNotifierProvider<ScaleService>.value(value: scale),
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
                          child: ScrapPurchaseInvoiceScreen(
                            customers: List.of(customers),
                            apiService: api,
                            editInvoiceId: editing == null ? null : 5,
                            editInvoiceData: editing,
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
  }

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

  Future<void> payWith(WidgetTester tester, String amount) async {
    if (amount.isNotEmpty) {
      await tester.enterText(find.widgetWithText(TextField, 'المبلغ'), amount);
    }
    await tester.tap(find.byKey(const Key('quick-pay-1')));
    await tester.pumpAndSettle();
  }

  group('one way to pay (stage 4)', () {
    testWidgets('the old picker is gone and a method pays what remains', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), editing: invoice());

      expect(find.text('إضافة وسيلة دفع'), findsNothing);
      await payWith(tester, '');

      expect(find.textContaining('تم الدفع بالكامل'), findsWidgets);
    });

    testWidgets('an amount typed in Arabic digits is the amount, not the '
        'whole remainder', (tester) async {
      await open(tester, api: FakeSalesApi(), editing: invoice());

      await payWith(tester, '٥٠٠');

      expect(find.textContaining('المتبقي: 3,500.00'), findsWidgets);
    });

    testWidgets('more than remains is refused', (tester) async {
      await open(tester, api: FakeSalesApi(), editing: invoice());

      await payWith(tester, '9000');

      expect(find.textContaining('المتبقي: 4,000.00'), findsWidgets);
    });
  });

  group('ready, said and kept (stage 2)', () {
    testWidgets('paid in full it says it is ready', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(),
        editing: invoice(payments: [paid(4000)]),
      );
      expect(find.text('جاهز للحفظ'), findsOneWidget);
    });

    testWidgets('unpaid it says what remains', (tester) async {
      await open(tester, api: FakeSalesApi(), editing: invoice());
      expect(
        find.textContaining('غير جاهز للحفظ — أكمل الدفع: يتبقى 4,000.00'),
        findsOneWidget,
      );
    });

    testWidgets('Ctrl+S reviews a ready purchase, named for what it is', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        editing: invoice(payments: [paid(4000)]),
      );
      await pressCtrlS(tester);
      expect(find.text('مراجعة فاتورة شراء كسر'), findsOneWidget);
    });

    // ADR-060 ف٠: an invoice without notes is not a warning -- it buried the
    // ones that are.
    testWidgets('the review does not warn of an invoice without notes', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        editing: invoice(payments: [paid(4000)]),
      );
      await pressCtrlS(tester);
      expect(find.text('مراجعة فاتورة شراء كسر'), findsOneWidget);
      expect(find.textContaining('لا توجد ملاحظات'), findsNothing);
    });

    testWidgets('it is saved once, however often save is pressed', (
      tester,
    ) async {
      final api = FakeSalesApi()..hold = Completer<void>();
      await open(
        tester,
        api: api,
        editing: invoice(payments: [paid(4000)]),
      );

      await pressCtrlS(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      // A buyer whose account is no employee's is told where the gold goes.
      if (find.text('متابعة').evaluate().isNotEmpty) {
        await tester.tap(find.text('متابعة'));
        await settle(tester);
      }
      await pressCtrlS(tester);
      await pressCtrlS(tester);
      expect(api.updated, hasLength(1));
      api.hold!.complete();
      await settle(tester);
    });

    testWidgets('leaving with lines in the invoice asks first', (tester) async {
      await open(tester, api: FakeSalesApi(), editing: invoice());

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('فاتورة غير محفوظة'), findsOneWidget);

      await tester.tap(find.text('خروج دون حفظ'));
      await tester.pumpAndSettle();
      expect(find.byType(ScrapPurchaseInvoiceScreen), findsNothing);
    });
  });

  group('who is the cash customer (stage 1)', () {
    testWidgets('a name that merely contains «نقد» is a customer, and needs '
        'its identity', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(),
        editing: invoice(customerId: 30, payments: [paid(4000)]),
        customers: [
          {'id': 30, 'name': 'مؤسسة النقد للمجوهرات'},
        ],
      );

      expect(
        find.textContaining(
          'العميل «مؤسسة النقد للمجوهرات» بلا رقم هوية أو نسختها أو تاريخ ميلاد',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the walk-in customer needs none', (tester) async {
      await open(
        tester,
        api: FakeSalesApi(),
        editing: invoice(customerId: 8, payments: [paid(4000)]),
        customers: [
          {'id': 8, 'name': 'عميل نقدي'},
        ],
      );
      expect(find.text('جاهز للحفظ'), findsOneWidget);
    });

    testWidgets('a customer with their identity on file is ready', (
      tester,
    ) async {
      await open(
        tester,
        api: FakeSalesApi(),
        editing: invoice(customerId: 31, payments: [paid(4000)]),
        customers: [
          {
            'id': 31,
            'name': 'أحمد',
            'id_number': '1000000000',
            'id_version_number': '1',
            'birth_date': '1990-01-01',
          },
        ],
      );
      expect(find.text('جاهز للحفظ'), findsOneWidget);
    });
  });

  group('the invoice says what it is (stage 5)', () {
    testWidgets('the bar is the scrap purchase\'s', (tester) async {
      await open(tester, api: FakeSalesApi(), editing: invoice());
      final bar = tester.widget<AppBar>(find.byType(AppBar));
      expect(bar.backgroundColor, isNotNull);
    });

    testWidgets('a price over the live price is said before saving', (
      tester,
    ) async {
      // 10 g of 21k at 4,500: 450 a gram against a live 420.
      await open(
        tester,
        api: FakeSalesApi(),
        editing: invoice(total: 4500, payments: [paid(4500)]),
      );
      await pressCtrlS(tester);
      expect(find.textContaining('يُحجز لاعتماد المدير'), findsOneWidget);
    });

    testWidgets('the cost column is not shown to every buyer', (tester) async {
      await open(tester, api: FakeSalesApi(), editing: invoice());
      expect(find.text('التكلفة'), findsNothing);
    });
  });

  group('one summary, said once (stage 5)', () {
    testWidgets('the total, what is paid and what remains are one card', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), editing: invoice());

      expect(find.text('ملخص الفاتورة'), findsOneWidget);
      expect(find.text('الإجمالي الكلي'), findsNothing);
      expect(find.text('إجمالي الفاتورة:'), findsNothing);
      expect(find.text('توزيع تلقائي للمبلغ'), findsNothing);
    });

    testWidgets('a target amount typed in the summary is spread over the '
        'lines', (tester) async {
      // A line priced by hand keeps its price; this one is priced by weight.
      await open(tester, api: FakeSalesApi(), editing: invoice(total: 0));

      await tester.enterText(find.byKey(const Key('target-amount')), '٥٠٠٠');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(find.textContaining('5,000.00'), findsWidgets);
    });

    testWidgets('the line\'s actions are in view, not behind a scroll', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(), editing: invoice());

      final actions = tester.getTopLeft(find.byIcon(Icons.delete).first);
      expect(actions.dx, greaterThanOrEqualTo(0));
      expect(actions.dx, lessThan(1440));
    });
  });

  group('its methods are a setting (PAY-TYPES-1)', () {
    testWidgets('a method set for scrap purchases is offered, whatever its '
        'kind', (tester) async {
      final api = FakeSalesApi(
        methods: const [
          {
            'id': 1,
            'name': 'نقداً',
            'payment_type': 'cash',
            'commission_rate': 0,
            'applicable_invoice_types': ['بيع', 'شراء من عميل'],
          },
          {
            'id': 7,
            'name': 'STC Pay',
            'payment_type': 'stc_pay',
            'commission_rate': 0,
            'applicable_invoice_types': ['شراء من عميل'],
          },
          {
            'id': 10,
            'name': 'مدى',
            'payment_type': 'mada',
            'commission_rate': 0,
            'applicable_invoice_types': ['بيع'],
          },
        ],
      );
      await open(tester, api: api, editing: invoice());

      expect(api.activeAskedFor, contains('شراء من عميل'));
      expect(find.byKey(const Key('quick-pay-1')), findsOneWidget);
      expect(find.byKey(const Key('quick-pay-7')), findsOneWidget);
      expect(find.byKey(const Key('quick-pay-10')), findsNothing);
    });
  });

  group('lines typed in one row (SALES-UX-9, entry)', () {
    // scrap categories: the row offers no other (ADR-107 §5)
    const categories = [
      {'id': 1, 'name': 'كسر', 'karat': 21, 'is_scrap': true},
      {'id': 2, 'name': 'كسر مختلط', 'is_scrap': true},
    ];

    Future<void> pick(WidgetTester tester, String typed, String name) async {
      await tester.enterText(
        find.byKey(const Key('scrap-entry-category')),
        typed,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(name).last);
      await tester.pumpAndSettle();
    }

    Future<void> type(WidgetTester tester, String key, String text) =>
        tester.enterText(find.byKey(Key('scrap-entry-$key')), text);

    Future<void> enter(WidgetTester tester) async {
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    // The scale (ADR-106; the owner, 30 Nov 2026: «المحطة وشراء الكسر»): the gold on the pan is
    // written as the standing weight once stable; the next after the pan was empty again; each line
    // is sent with where its weight came from -- the scale's or the hand's.
    testWidgets('the scale writes the standing weight; each line sent with its source', (tester) async {
      final link = FakeScaleLink();
      final scale = ScaleService(link: link);
      final api = FakeSalesApi(categories: categories);
      await open(tester, api: api, editing: invoice(payments: [paid(4000)]), scale: scale);
      expect(find.byKey(const Key('scrap-scale')), findsOneWidget);
      // «كسر مختلط»: the invoice's own line is named «كسر», and a tap would land on it
      await pick(tester, 'مختلط', 'كسر مختلط');
      for (final (grams, stable) in [(0.0, true), (12.30, false), (12.34, true)]) {
        link.weighs(grams, stable: stable);
        await tester.pump();
        await tester.pump();
        if (stable) {
          // the scale says a stable figure on and on: again a second later -- held (ScaleCapture.hold)
          await tester.pump(const Duration(seconds: 1));
          link.weighs(grams);
          await tester.pump();
          await tester.pump();
        }
      }
      await type(tester, 'stones', '0');
      final standing = tester.widget<TextField>(find.byKey(const Key('scrap-entry-standing')));
      expect(standing.controller!.text, '12.34');
      await type(tester, 'amount', '4800');
      await enter(tester);
      // the table now has a «كسر مختلط» line too: the category taken by Enter, its first match
      await tester.enterText(find.byKey(const Key('scrap-entry-category')), 'مختلط');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      link.weighs(12.34); // the same gold still on the pan: not taken again
      await tester.pump();
      await tester.pump();
      expect(tester.widget<TextField>(find.byKey(const Key('scrap-entry-standing'))).controller!.text, isEmpty);
      await type(tester, 'standing', '5');
      await type(tester, 'amount', '1000');
      await enter(tester);
      await payWith(tester, '');
      await pressCtrlS(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      if (find.text('متابعة').evaluate().isNotEmpty) {
        await tester.tap(find.text('متابعة'));
        await settle(tester);
      }
      final lines = (api.updated.single['items'] as List).cast<Map<String, dynamic>>();
      expect([for (final l in lines) (l['standing_weight'], l['weight_source'])],
          [(10.0, null), (12.34, 'scale'), (5.0, 'typed')],
          reason: 'the line read before keeps none; the new ones say theirs');
      scale.dispose();
    });

    testWidgets('a line is typed and added with Enter, no dialog', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'كس', 'كسر');
      await type(tester, 'standing', '١٢٫٥');
      await type(tester, 'stones', '0.5');
      await type(tester, 'amount', '٤٨٠٠');
      await enter(tester);

      expect(find.byType(Dialog), findsNothing);
      expect(find.text('12.50'), findsOneWidget); // standing
      expect(find.text('12.00'), findsOneWidget); // net: standing - stones
      expect(find.textContaining('4,800.00'), findsWidgets);
      // Ready for the next category (the owner, 25 Oct 2026): every field
      // starts over, the cursor in the category.
      final standing = tester.widget<TextField>(
        find.byKey(const Key('scrap-entry-standing')),
      );
      expect(standing.controller!.text, isEmpty);
      final category = tester.widget<TextField>(
        find.byKey(const Key('scrap-entry-category')),
      );
      expect(category.controller!.text, isEmpty);
      expect(category.focusNode!.hasFocus, isTrue);
    });

    // The owner, 10 Nov 2026: «بلا سعر كالبيع» -- a line was the buy price
    // until the asked amount was spread, with Enter an iPhone has not.
    testWidgets('a line typed with its weight alone is without its price, and not saved', (tester) async {
      final api = FakeSalesApi(categories: categories);
      await open(tester, api: api);
      await pick(tester, 'كس', 'كسر');
      await type(tester, 'standing', '10');
      await tester.tap(find.byKey(const Key('scrap-entry-add')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('line-unpriced-0')), findsOneWidget);
      expect(find.textContaining('السطر 1 بلا سعر'), findsWidgets);
      await pressCtrlS(tester);
      await settle(tester);
      expect(find.byType(Dialog), findsNothing, reason: 'no review: not ready');
      expect(api.added, isEmpty);
    });

    testWidgets('on an iPhone the asked amount goes over the lines not written by hand, in whole riyals', (
      tester,
    ) async {
      final api = FakeSalesApi(categories: categories);
      await open(tester, api: api);
      await pick(tester, 'كس', 'كسر');
      await type(tester, 'standing', '10');
      await type(tester, 'amount', '1000');
      await enter(tester);
      await pick(tester, 'مخت', 'كسر مختلط');
      await type(tester, 'standing', '7.3');
      await tester.tap(find.byKey(const Key('scrap-entry-add')));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();

      final target = find.byKey(const Key('target-amount'));
      await tester.ensureVisible(target);
      await tester.enterText(target, '٣٣٣٣٫٥');   // no Enter: the pad has none
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('line-unpriced-1')), findsNothing);

      await payWith(tester, '');
      await pressCtrlS(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      if (find.text('متابعة').evaluate().isNotEmpty) {
        await tester.tap(find.text('متابعة'));
        await settle(tester);
      }
      final prices = [for (final i in (api.added.single['items'] as List).cast<Map>()) (i['price'] as num).toDouble()];
      expect(prices, [1000.0, 2333.5], reason: 'the hand\'s stays; the rest, its fraction on the heaviest');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a line with an amount and no weight is taken', (tester) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'كس', 'كسر');
      await type(tester, 'amount', '1500');
      await enter(tester);

      expect(find.textContaining('1,500.00'), findsWidgets);
    });

    testWidgets('stones heavier than the piece are refused', (tester) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'كس', 'كسر');
      await type(tester, 'standing', '5');
      await type(tester, 'stones', '6');
      await type(tester, 'amount', '2000');
      await enter(tester);

      expect(find.text('الأحجار أثقل من الوزن القائم'), findsOneWidget);
      expect(find.textContaining('2,000.00'), findsNothing);
    });

    testWidgets('without a category nothing is added, and it says so', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await type(tester, 'amount', '2000');
      await enter(tester);

      expect(find.text('اختر التصنيف'), findsOneWidget);
    });

    testWidgets('neither a weight nor an amount: nothing is added', (
      tester,
    ) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'كس', 'كسر');
      // Enter on the standing weight goes on to the stones; the line is
      // added from the amount, or by the button.
      await tester.tap(find.byKey(const Key('scrap-entry-add')));
      await tester.pumpAndSettle();

      expect(find.text('أدخل الوزن القائم أو المبلغ'), findsOneWidget);
      expect(find.byIcon(Icons.delete), findsNothing);
    });

    testWidgets('a category with a karat holds it', (tester) async {
      await open(tester, api: FakeSalesApi(categories: categories));

      await pick(tester, 'كس', 'كسر');

      expect(find.text('عيار التصنيف 21'), findsOneWidget);
    });
  });

  testWidgets('on an iPhone a scrap line is a card: its weights, its total and «حذف» in sight', (tester) async {
    // The table scrolled the total and «حذف» off an iPhone (9 Nov 2026).
    await open(tester, api: FakeSalesApi(), editing: invoice());
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('scrap-line-card-0'));
    expect(card, findsOneWidget);
    for (final label in ['الوزن القائم', 'وزن الأحجار', 'الإجمالي']) {
      expect(find.descendant(of: card, matching: find.text(label)), findsOneWidget);
    }
    expect(find.descendant(of: card, matching: find.byTooltip('حذف')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('on an iPhone a payment is one row, and the total by the save', (tester) async {
    // The payments' five columns are too narrow for an iPhone (9 Nov 2026).
    await open(tester, api: FakeSalesApi(), editing: invoice(payments: [paid(4000)]));
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('payment-phone-row-0'));
    await tester.ensureVisible(row);
    expect(find.descendant(of: row, matching: find.textContaining('4,000.00', findRichText: true)), findsWidgets);
    expect(find.descendant(of: row, matching: find.byTooltip('حذف')), findsOneWidget);
    final total = find.byKey(const Key('footer-total'));
    expect(tester.widget<Text>(total).data, contains('4,000.00'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a scrap purchase being written draws (SHOT_DIR)', (tester) async {
    await open(tester, api: FakeSalesApi(), editing: invoice(payments: [paid(1000)]));
    expect(tester.takeException(), isNull);
    await shotWidths(tester, 'scrap_purchase');
  });

  testWidgets('what a paid scrap purchase sends is what it sent (ADR-049)', (
    tester,
  ) async {
    final api = FakeSalesApi();
    await open(
      tester,
      api: api,
      editing: invoice(total: 4321.75, payments: [paid(4321.75)]),
    );
    await pressCtrlS(tester);
    await tester.tap(find.text('حفظ الفاتورة').last);
    await settle(tester);
    if (find.text('متابعة').evaluate().isNotEmpty) {
      await tester.tap(find.text('متابعة'));
      await settle(tester);
    }
    expectPayload('scrap_purchase_paid', api.updated.single);
  });

  testWidgets(
    'a scrap purchase reads in the dark theme: no text near-black on it '
    '(ADR-049)',
    (tester) async {
      await open(
        tester,
        api: FakeSalesApi(),
        editing: invoice(),
        theme: DarkTheme.theme,
      );
      expect(tester.takeException(), isNull);
      expectNoTextVanishesOnDark(tester);
    },
  );

  group('the photos and notes folded (the owner, 25 Oct 2026)', () {
    testWidgets('folded under the payment, opened by request', (tester) async {
      await open(tester, api: FakeSalesApi());

      final extras = find.byKey(const Key('scrap-extras'));
      expect(extras, findsOneWidget);
      expect(find.text('اختياري'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'ملاحظات إضافية'), findsNothing, reason: 'folded');
      expect(
        tester.getTopLeft(find.text('وسائل الدفع')).dy,
        lessThan(tester.getTopLeft(extras).dy),
        reason: 'the payment comes before them',
      );

      await tester.ensureVisible(find.text('صور الذهب وملاحظات الشراء'));
      await tester.tap(find.text('صور الذهب وملاحظات الشراء'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'ملاحظات إضافية'), findsOneWidget);
      expect(find.text('التقاط صورة'), findsOneWidget);
    });
  });

  // The owner (25 Oct 2026): the branch's field showed its icon twice, its
  // own and its chosen branch's.
  testWidgets('the branch\'s field wears its icon once', (tester) async {
    await open(tester, api: FakeSalesApi(), editing: invoice());
    final field = find.byType(DropdownButtonFormField<int>);
    expect(find.descendant(of: field, matching: find.text('الفرع الرئيسي')), findsOneWidget);
    expect(find.descendant(of: field, matching: find.byIcon(Icons.account_tree)), findsOneWidget);
  });

  // The owner, 29 Oct 2026: a purchase shows the market's buy price, a sale its
  // sell price (OFFICE-PRICE-1). The fake's 21k: 420 sell, 411.60 buy.
  testWidgets('the price strip of a purchase says the buy price', (tester) async {
    await open(tester, api: FakeSalesApi());
    await settle(tester);
    expect(find.textContaining('21k: 411.6'), findsOneWidget);
    expect(find.textContaining('21k: 420'), findsNothing);
  });

  // ADR-107 §4 (the owner, 30 Nov 2026: «الاثنان بقاعدة»): a piece we sold may
  // come back bought as scrap -- its number scanned is asked of the server and
  // the line names it; a piece held, or gone other than by a sale, is refused.
  group('a piece of ours scanned into a scrap purchase (ADR-107)', () {
    const sold = {
      'id': 41, 'item_code': 'KJ-000005', 'name': 'بنجرة الشمس', 'karat': 21, 'weight': 15.0,
      'stones_weight': 0.0, 'in_stock': false,
    };

    Future<void> scan(WidgetTester tester, String code) async {
      await tester.enterText(find.widgetWithText(TextField, 'امسح بطاقة القطعة أو اكتب رقمها'), code);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    testWidgets('a piece we sold comes in as scrap, its number on the line', (tester) async {
      final api = FakeSalesApi()
        ..piecesByTyped = {'5': sold}
        ..piecesOutByTyped = {'5': {'state': 'sold', 'words': 'ليست في المخزون — بيعت 2026-11-02'}};
      await open(tester, api: api);
      await scan(tester, '5');
      expect(api.piecesAsked, ['5'], reason: 'the server reads the number');
      expect(find.textContaining('KJ-000005'), findsWidgets, reason: 'the line names the piece');
    });

    testWidgets('the reader\'s label is taken as it comes, no Enter (4 Dec 2026)', (tester) async {
      final api = FakeSalesApi()
        ..piecesByTyped = {'KJ-000005': sold}
        ..piecesOutByTyped = {'KJ-000005': {'state': 'sold', 'words': 'ليست في المخزون — بيعت 2026-11-02'}};
      await open(tester, api: api);
      await tester.enterText(find.widgetWithText(TextField, 'امسح بطاقة القطعة أو اكتب رقمها'), 'KJ-000005');
      await tester.pumpAndSettle();
      expect(api.piecesAsked, ['KJ-000005']);
      expect(find.textContaining('KJ-000005 —'), findsWidgets, reason: 'the line names the piece');
    });

    // The reader app (ADR-111; the owner, 7 Dec 2026: «باقي المحطات ان وجد بها نفس الخلل»): it types nothing
    // into the field -- the screen heard nothing it read.
    testWidgets('the reader app: the nearest chip of a press is the piece we sold, on its line', (tester) async {
      final reader = ReaderSdk();
      await reader.install(tester);
      final api = FakeSalesApi()
        ..activeTags = {'4B4A00010000000000000005': 'KJ-000005'}
        ..piecesByTyped = {'KJ-000005': sold}
        ..piecesOutByTyped = {'KJ-000005': {'state': 'sold', 'words': 'ليست في المخزون — بيعت 2026-11-02'}};
      await open(tester, api: api);
      await reader.press(tester, [('4B4A00010000000000000005', -30)]);
      expect(api.piecesAsked, ['KJ-000005']);
      expect(find.textContaining('KJ-000005 —'), findsWidgets, reason: 'the line names the piece');
    });

    testWidgets('a name is not searched: a scrap purchase is never a catalogue item (4 Dec 2026)', (tester) async {
      final api = FakeSalesApi();
      await open(tester, api: api);
      expect(find.byTooltip('قائمة'), findsNothing, reason: 'no catalogue list');
      await scan(tester, 'خاتم');
      expect(api.piecesAsked, isEmpty);
      expect(find.textContaining('اكتب رقم القطعة التي بعناها'), findsOneWidget);
    });

    testWidgets('a label read on an Arabic keyboard is its code, and a refusal keeps the focus (5 Dec 2026)',
        (tester) async {
      final api = FakeSalesApi()..piecesByTyped = {'KJ-000005': {...sold, 'in_stock': true}};
      await open(tester, api: api);
      final field = find.widgetWithText(TextField, 'امسح بطاقة القطعة أو اكتب رقمها');
      await tester.enterText(field, '،ـ-٠٠٠٠٠٥');
      await tester.pumpAndSettle();
      expect(api.piecesAsked, ['KJ-000005'], reason: 'Shift+K, Shift+J and Arabic digits');
      expect(find.textContaining('القطعة KJ-000005 في المخزون'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      final editable = tester.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText)));
      expect(editable.focusNode.hasFocus, isTrue, reason: 'the reader\'s Enter after a refusal: the next label read');
    });

    testWidgets('a piece in the stock is not bought, and says why', (tester) async {
      final api = FakeSalesApi()..piecesByTyped = {'5': {...sold, 'in_stock': true}};
      await open(tester, api: api);
      await scan(tester, '5');
      expect(find.textContaining('القطعة KJ-000005 في المخزون'), findsOneWidget);
      expect(find.textContaining('KJ-000005 —'), findsNothing, reason: 'no line');
    });

    testWidgets('a piece gone other than by a sale is not bought, and says how it went', (tester) async {
      final api = FakeSalesApi()
        ..piecesByTyped = {'5': sold}
        ..piecesOutByTyped = {'5': {'state': 'split', 'words': 'ليست في المخزون — فُكِّكت 2026-11-20'}};
      await open(tester, api: api);
      await scan(tester, '5');
      expect(find.textContaining('فُكِّكت'), findsOneWidget);
      expect(find.textContaining('تُشترى كسرًا قطعة بعناها فقط'), findsOneWidget);
    });
  });

  // ADR-107 §5 (the owner, 1 Dec 2026: «تصنيفات الكسر مع امكانية اضافة وصف»): a scrap
  // purchase's line is its karat's «كسر» -- the worked categories were offered as a name
  // (48 of 62 lines since 15 Nov named «بنجرة ذهب 21» and the like, all booked on «كسر»);
  // what was bought is said in a description beside it.
  group('only the scrap categories, a description beside (ADR-107 §5)', () {
    const categories = [
      {'id': 1, 'name': 'بنجرة ذهب 21', 'karat': '21', 'is_active': true, 'is_scrap': false},
      {'id': 2, 'name': 'كسر 21', 'karat': '21', 'is_active': true, 'is_scrap': true},
      {'id': 3, 'name': 'كسر 18', 'karat': '18', 'is_active': false, 'is_scrap': true},
      {'id': 4, 'name': 'كسر 24', 'karat': '24', 'is_active': true, 'is_scrap': true},
    ];

    Future<void> enter(WidgetTester tester) async {
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    Future<List<Map<String, dynamic>>> save(WidgetTester tester, FakeSalesApi api) async {
      await payWith(tester, '');
      await pressCtrlS(tester);
      await tester.tap(find.text('حفظ الفاتورة').last);
      await settle(tester);
      if (find.text('متابعة').evaluate().isNotEmpty) {
        await tester.tap(find.text('متابعة'));
        await settle(tester);
      }
      return (api.added.single['items'] as List).cast<Map<String, dynamic>>();
    }

    testWidgets('the row offers the active scrap categories alone', (tester) async {
      await open(tester, api: FakeSalesApi(categories: categories));
      await tester.enterText(find.byKey(const Key('scrap-entry-category')), 'ر');
      await tester.pumpAndSettle();
      expect(find.text('كسر 21'), findsOneWidget);
      expect(find.text('كسر 24'), findsOneWidget);
      expect(find.text('بنجرة ذهب 21'), findsNothing, reason: 'a worked category is not scrap');
      expect(find.text('كسر 18'), findsNothing, reason: 'a stopped category is not offered');
    });

    testWidgets('a description typed is the line\'s, beside its category; none, the category alone', (
      tester,
    ) async {
      final api = FakeSalesApi(categories: categories);
      await open(tester, api: api);
      for (final (typed, description, amount) in [('21', 'بنجرة', '4000'), ('24', '', '2000')]) {
        await tester.enterText(find.byKey(const Key('scrap-entry-category')), typed);
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('scrap-entry-description')), description);
        await tester.enterText(find.byKey(const Key('scrap-entry-standing')), '10');
        await tester.enterText(find.byKey(const Key('scrap-entry-amount')), amount);
        await enter(tester);
      }
      expect(find.text('كسر 21 — بنجرة'), findsWidgets);
      final description = tester.widget<TextField>(find.byKey(const Key('scrap-entry-description')));
      expect(description.controller!.text, isEmpty, reason: 'the next line starts with none');
      final lines = await save(tester, api);
      expect([for (final l in lines) (l['name'], l['karat'])], [('كسر 21 — بنجرة', 21.0), ('كسر 24', 24.0)]);
    });

    testWidgets('«سطر تصنيف» offers the scrap categories alone, and takes a description', (tester) async {
      final api = FakeSalesApi(categories: categories);
      await open(tester, api: api);
      await tester.tap(find.byTooltip('سطر تصنيف'));
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      expect(find.descendant(of: dialog, matching: find.text('بنجرة ذهب 21')), findsNothing);
      expect(find.descendant(of: dialog, matching: find.text('كسر 18')), findsNothing);
      await tester.tap(find.descendant(of: dialog, matching: find.text('كسر 21')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('scrap-line-description')), 'خاتم');
      await tester.enterText(find.descendant(of: dialog, matching: find.widgetWithText(TextFormField, 'المبلغ (اختياري)')), '3000');
      await tester.tap(find.descendant(of: dialog, matching: find.text('إضافة')).last);
      await tester.pumpAndSettle();
      final lines = await save(tester, api);
      expect([for (final l in lines) l['name']], ['كسر 21 — خاتم']);
    });
  });
}
