import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/providers/settings_provider.dart';
import 'package:frontend/screens/reports/admin_dashboard_screen.dart';
import 'package:frontend/screens/reports/income_statement_report_screen.dart';
import 'package:frontend/screens/reports/weight_position_screen.dart';
import 'package:frontend/screens/reports/widgets/dashboard_kit.dart';
import 'package:frontend/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/shots.dart';

/// The admin dashboard says the server's figures (the owner, 11 Oct 2026).
///
/// Its «صافي الربح» was sales - purchases - every 5-account, computed in the
/// screen: a loss of 21 million for 2026 on the 10 Oct copy, stock counted
/// twice. And when a period read zero -- every morning before the first sale
/// -- the screen summed up to 1,000 invoices of each kind itself, by rules of
/// its own: three more requests on every load. The gram profit beside it is
/// the dashboard's profit; the card says the period's activity.

Map<String, dynamic> _period({double sales = 0, double purchases = 0, double expenses = 0,
        double scrap = 0, double settlements = 0}) => {
      'sales': {'total_value': sales, 'total_weight': sales > 0 ? 1234.5 : 0, 'docs': sales > 0 ? 3 : 0,
                'by_user': [], 'by_karat': []},
      'purchases': {'total_value': purchases, 'docs': 0, 'by_user': [], 'by_karat': []},
      'scrap_customers': {'total_value': scrap, 'total_weight': scrap > 0 ? 987.6 : 0, 'docs': scrap > 0 ? 9 : 0,
                          'by_user': [], 'by_karat': []},
      'office_settlements': {'total_value': settlements, 'total_weight': settlements > 0 ? 456.7 : 0,
                             'docs': settlements > 0 ? 2 : 0, 'by_user': [], 'by_karat': []},
      'expenses': {
        'total_value': expenses,
        'docs': expenses == 0 ? 0 : 41,
        'by_account': expenses == 0
            ? []
            : [
                {'account': 'رواتب الموظفين', 'value': expenses * 0.6},
                {'account': 'إيجار المعرض', 'value': expenses * 0.4},
              ],
      },
    };

final _dashboard = <String, dynamic>{
  'success': true,
  'global_snapshot': {'net_financial_position': 1000000.0, 'gold_price_24k': 505.0, 'gold_price_change_pct': 0.0},
  'kpis': {'gold_by_karat': {}, 'gold_equivalent_main_karat': 0.0},
  'liquidity': {'cash_available': 371561.53},
  'valuation': {},
  'series': {},
  'safe_boxes': [],
  'sales_purchases_summary': {
    'today': _period(),
    'month': _period(sales: 338940.10, purchases: 339579.02, expenses: 62074.22),
    'year': _period(sales: 11602016.09, purchases: 13552408.09, expenses: 776885.09,
        scrap: 7100000.0, settlements: 2400000.0),
  },
};

// DASH-10: where the business stands -- its own request, beside the dashboard's.
final _standing = <String, dynamic>{
  // DASH-4: the production copy's, 27 Oct 2026.
  'positions': {
    'customers': {'owe_us_cash': 0.0, 'we_owe_cash': 0.0, 'owe_us_gold': 0.0, 'we_owe_gold': 0.0},
    'suppliers': {'owe_us_cash': 474.05, 'we_owe_cash': 84471.39, 'owe_us_gold': 356.368, 'we_owe_gold': 505.874},
    'offices_gold': 396.404,
    'offices': [],
  },
  // DASH-5: the production copy's, 31 Oct 2026 -- by the scheduler's reading.
  'clearing': {
    'total': 75312.0,
    'total_net': 72100.0,
    'overdue': 1,
    'safes': [
      {'safe': 'مدى', 'amount': 12000.0, 'payments': 5, 'next_deposit': '2026-10-31', 'below_minimum': false,
       'overdue': true, 'overdue_since': '2026-10-31'},
      {'safe': 'تابي', 'amount': 35000.0, 'payments': 2, 'next_deposit': '2026-11-02', 'below_minimum': false,
       'overdue': false, 'overdue_since': null},
      {'safe': 'تمارا', 'amount': 28312.0, 'payments': 7, 'next_deposit': '2026-11-04', 'below_minimum': false,
       'overdue': false, 'overdue_since': null},
    ],
  },
  // DASH-6: one held invoice and one voucher.
  'approvals': {
    'invoices': {'count': 1, 'amount': 1500.0, 'oldest': '2026-10-29'},
    'vouchers': {'count': 2, 'amount': 400.0, 'oldest': '2026-10-28'},
    'bonuses': {'count': 0, 'amount': 0.0, 'oldest': null},
    'reservations': {'count': 0, 'amount': 0.0, 'oldest': null},
    'total': 3,
  },
  // DASH-7: the production copy's, 27 Oct 2026.
  'wrong_now': {
    'findings': [
      {'kind': 'SAFEBOX_GOLD_DRIFT', 'count': 1, 'since': '2026-10-27', 'title': 'ذهب الخزينة في حركاتها يخالف دفترها'},
    ],
    'negative_safes': [
      {'safe': 'خزينة ذهب الكسر مؤقتة', 'cash': null, 'grams': -446.672},
    ],
    // EMP-3: an employee's document near its end, one ended.
    'expiring_documents': [
      {'employee': 'مسعد المهري', 'kind': 'document', 'label': 'الإقامة', 'ends_on': '2026-10-29', 'days_left': -3},
      {'employee': 'يوسف الشعبي', 'kind': 'contract', 'label': 'نهاية العقد', 'ends_on': '2026-11-20',
          'days_left': 19},
    ],
    'total': 4,
  },
  // DASH-8: the production copy's, 30 Oct 2026 -- sales not charged from 2 May.
  'vat': {
    'quarter': {'start': '2026-10-01', 'end': '2026-10-30', 'output_vat': 0.0, 'input_vat': 2054.07, 'net': -2054.07},
    'last_quarter': {'start': '2026-07-01', 'end': '2026-09-30', 'output_vat': 0.0, 'input_vat': 8283.69,
        'net': -8283.69, 'filed': false},
    'owed': 0.0,
    'policy': {'sales_vat_charged': false, 'input_vat_recoverable': true},
  },
  // what the shop has less what it owes (15 Nov 2026)
  'net_position': {
    'net': 10700774.3, 'has': 11067279.78, 'owes': 366505.48, 'price': 413.2,
    'price_at': '2026-11-13T23:05:00', 'main_karat': 21, 'parts': {},
  },
  // is the system doing its own work (15 Nov 2026)
  'health': {
    'scheduler': {'last': '2026-11-15T09:00:00Z', 'alive': true, 'silent_minutes': 0},
    'nightly': {'last': '2026-11-15T00:00:00Z', 'late': false},
    'backup': {'last': '2026-11-14T14:09:00Z', 'auto': true},
  },
  // what will be paid soon (15 Nov 2026)
  'upcoming': {
    'period_expenses': [], 'salaries': {'amount': 0.0, 'count': 0}, 'suppliers': {'cash': 0.0, 'gold': 0.0, 'count': 0},
    'vat': 0.0, 'total_cash': 0.0,
  },
  // DASH-9: the month's losing invoices, by employee.
  'deficits': {
    'start': '2026-10-01', 'count': 2, 'loss_cash': -150.0,
    'employees': [
      {'id': 7, 'name': 'سارة', 'count': 2, 'loss_cash': -150.0},
    ],
  },
};

class _Api extends ApiService {
  _Api({this.gramProfit = const {}, this.standingGate, this.market});

  // PRICE-MARKET-1: the price answer's market, when a test sets it.
  final Map<String, dynamic>? market;

  final Map<String, dynamic> gramProfit;
  // Holds where the business stands until the test lets it come.
  final Future<void>? standingGate;
  int invoiceCalls = 0;

  // «التسكير الآن» has its own test (weight_position_summary_card_test.dart).
  @override
  Future<Map<String, dynamic>?> getWeightPositionSummary() async => null;

  // «القطع والمخزون» too (pieces_alert_card_test.dart): nothing to say here.
  @override
  Future<Map<String, dynamic>> getPiecesSummary({int pace = 90, int year = 365, int slowDays = 90}) async => {
        'id': 'pieces_summary', 'title': 'تحليل القطع والمخزون', 'basis': 'posted_entries',
        'period': {'start': null, 'end': null}, 'columns': [], 'rows': [],
        'totals': {'a_year': 0, 'short': 0}, 'checks': [], 'read_at': null,
      };

  @override
  Future<Map<String, dynamic>> getAdminDashboard() async =>
      jsonDecode(jsonEncode(_dashboard)) as Map<String, dynamic>;

  @override
  Future<Map<String, dynamic>> getAdminDashboardStanding() async {
    await standingGate;
    return jsonDecode(jsonEncode(_standing)) as Map<String, dynamic>;
  }

  // DASH-11: the live price, as /gold_price answers -- the main karat the settings'.
  @override
  Future<Map<String, dynamic>> getGoldPrice() async => {
        'main_karat': 21,
        'date': '2026-10-30T11:32:05Z',
        'price_usd_per_oz': 4012.5,
        'prices_per_gram': {
          '24': {'sell': 452.10, 'buy': 434.02},
          '22': {'sell': 414.40, 'buy': 397.82},
          '21': {'sell': 395.12, 'buy': 380.10},
          '18': {'sell': 339.08, 'buy': 325.52},
        },
        'opening_prices_per_gram': {
          '21': {'sell': 393.47, 'buy': 378.51},
        },
        'market': ?market,
      };

  // DASH-11: the day's move, as /gold_price/24h?day=today answers.
  @override
  Future<Map<String, dynamic>> getGoldPriceToday() async => {
        'main_karat': 21,
        'high_main_karat': 396.20,
        'low_main_karat': 392.10,
        'points': [
          {'price_main_karat': 393.47},
          {'price_main_karat': 392.10},
          {'price_main_karat': 396.20},
          {'price_main_karat': 395.12},
        ],
        'count': 4,
      };

  // DASH-9: the race's own reading.
  @override
  Future<Map<String, dynamic>> getHomeLeaderboard({String period = 'today', String metric = 'weight'}) async => {
        'ranking': [
          {'id': 3, 'name': 'خالد', 'score': 420},
          {'id': 7, 'name': 'سارة', 'score': 310},
          {'id': 9, 'name': 'منى', 'score': 150},
          {'id': 11, 'name': 'فهد', 'score': 90},
        ],
      };

  @override
  Future<Map<String, dynamic>> getGramProfitReport(
          {required DateTime startDate, required DateTime endDate, ApiCancelToken? cancel}) async =>
      gramProfit;

  @override
  Future<Map<String, dynamic>> getInvoices({int page = 1, int perPage = 50, String sortBy = 'date',
      String sortOrder = 'desc', String search = '', String searchType = 'all', String status = 'all',
      String? invoiceType, List<String>? invoiceTypes, String? invoiceGroup, String? party, String? creator,
      int? employeeId, String? karat, String? goldType, DateTime? dateFrom, DateTime? dateTo}) async {
    invoiceCalls++;
    return {'invoices': []};
  }
}

/// Holds each gram profit request, in the order asked, until the test answers it
/// -- by order, not by its dates: on a month's first day today and the month are one.
class _SlowGramApi extends _Api {
  final asked = <Completer<Map<String, dynamic>>>[];
  final tokens = <ApiCancelToken?>[];
  final starts = <DateTime>[];

  @override
  Future<Map<String, dynamic>> getGramProfitReport(
      {required DateTime startDate, required DateTime endDate, ApiCancelToken? cancel}) {
    tokens.add(cancel);
    starts.add(startDate);
    asked.add(Completer<Map<String, dynamic>>());
    return asked.last.future;
  }
}

void main() {
  Future<_Api> mount(WidgetTester tester, _Api api,
      {double width = 1440, ThemeData? theme, Widget Function(Widget dashboard)? around, VoidCallback? onBack}) async {
    final cairo = FontLoader('Cairo');
    for (final f in ['Regular', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$f.ttf'));
    }
    await cairo.load();
    SharedPreferences.setMockInitialValues({'app_settings': jsonEncode({'main_karat': 21})});
    tester.view.physicalSize = Size(width, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = SettingsProvider();
    await settings.loadSettings(fetchRemote: false);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: settings,
      child: MaterialApp(
        theme: theme ?? LightTheme.theme,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: (around ?? (d) => Scaffold(body: d))(AdminDashboardScreen(api: api, onBack: onBack)),
        ),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    return api;
  }

  Future<_Api> open(WidgetTester tester,
          {double width = 1440, ThemeData? theme, Map<String, dynamic> gramProfit = const {}}) =>
      mount(tester, _Api(gramProfit: gramProfit), width: width, theme: theme);

  testWidgets('a quiet morning asks the server once -- the screen sums no invoices', (tester) async {
    final api = await open(tester);
    expect(api.invoiceCalls, 0, reason: 'three requests of up to 1,000 invoices each, every load');
    expect(find.text('لا توجد عمليات بعد'), findsWidgets);
  });

  testWidgets('the period\'s activity, nothing subtracted: no profit, no loss of millions', (tester) async {
    await open(tester);
    await tester.ensureVisible(find.text('هذه السنة'));
    await tester.tap(find.text('هذه السنة'));
    await tester.pump(const Duration(seconds: 1));

    final card = find.byKey(const Key('dashboard-period-movement'));
    expect(card, findsOneWidget);
    for (final word in ['صافي الربح', 'خسارة', 'ربح']) {
      expect(find.descendant(of: card, matching: find.textContaining(word)), findsNothing, reason: word);
    }
    expect(find.descendant(of: card, matching: find.textContaining('حركة السنة')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('776,885.09')), findsOneWidget,
        reason: 'the operating expenses, as the server says them');
    expect(find.descendant(of: card, matching: find.textContaining('20,')), findsNothing,
        reason: 'not 11.6M - 13.6M - expenses');
  });

  // ── DASH-2: the theme's colours, sizes that do not grow with the screen ──

  double fontOf(WidgetTester tester, Finder text) =>
      tester.renderObject<RenderParagraph>(text.first).text.style!.fontSize!;

  testWidgets('the dark theme lays out wide and narrow', (tester) async {
    // The colours' witness is test/theme_raw_color_ratchet_test.dart: this file
    // held 118 fixed colours and is held at none.
    for (final width in [1440.0, 390.0]) {
      await open(tester, width: width, theme: DarkTheme.theme);
      expect(tester.takeException(), isNull, reason: 'no overflow at $width');
      expect(find.byKey(const Key('dashboard-period-movement')), findsOneWidget);
    }
  });

  testWidgets('a wider screen shows more, it does not make the text bigger', (tester) async {
    await open(tester, width: 1440);
    final wide = fontOf(tester, find.text('صافي المركز المالي'));
    await open(tester, width: 390);
    final narrow = fontOf(tester, find.text('صافي المركز المالي'));
    expect(wide, narrow, reason: 'the size grew by up to 1.2 with the width');
  });

  testWidgets('each amount of the period says its currency once', (tester) async {
    // The owner (12 Oct 2026): «هناك تكرار لرمز العملة في حركة اليوم» -- the
    // row added the symbol to an amount _formatCurrency had already given it.
    await open(tester);
    await tester.ensureVisible(find.text('هذه السنة'));
    await tester.tap(find.text('هذه السنة'));
    await tester.pump(const Duration(seconds: 1));
    final card = find.byKey(const Key('dashboard-period-movement'));
    final amount = find.descendant(of: card, matching: find.textContaining('776,885.09'));
    final text = tester.renderObject<RenderParagraph>(amount.first).text.toPlainText();
    expect('ر.س'.allMatches(text).length, 1, reason: text);
  });

  testWidgets('the expenses tab shows where they went, and counts entries', (tester) async {
    // The owner (12 Oct 2026): «المصروفات أيضًا في تبويبها ليس هناك تفاصيل لها»
    // -- the server sent no count and the tab read empty.
    await open(tester);
    await tester.ensureVisible(find.text('هذه السنة'));
    await tester.tap(find.text('هذه السنة'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('المصروفات').first);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('رواتب الموظفين'), findsOneWidget);
    expect(find.text('إيجار المعرض'), findsOneWidget);
    expect(find.text('القيود'), findsOneWidget, reason: 'entries, not invoices');
  });

  testWidgets('each account in the summary reads as one row: its name and amount in one band', (tester) async {
    // The owner (12 Oct 2026): «في ملخص العمليات يصعب تحديد المبلغ لكل حساب
    // لعدم وجود تمييز بين كل صف وآخر» -- the name sat at one edge, the amount
    // at the other, nothing between them.
    await open(tester);
    await tester.ensureVisible(find.text('هذه السنة'));
    await tester.tap(find.text('هذه السنة'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('المصروفات').first);
    await tester.pump(const Duration(seconds: 1));

    // The accounts are one table (DASH-12): each row its band, its name on its amount's line.
    final table = tester.widget<Table>(
        find.descendant(of: find.byKey(const Key('summary-accounts')), matching: find.byType(Table)));
    Color? bandOf(int i) => (table.children[i].decoration as BoxDecoration?)?.color;
    for (final (i, name, amount) in [(0, 'رواتب الموظفين', '466,131.05'), (1, 'إيجار المعرض', '310,754.04')]) {
      expect(bandOf(i), isNotNull, reason: 'row $i has its band');
      final nameY = tester.getCenter(find.text(name)).dy;
      final amountY = tester.getCenter(find.textContaining(amount, findRichText: true).first).dy;
      expect((nameY - amountY).abs(), lessThan(2), reason: '$name and its amount share the band');
    }
    expect(bandOf(0), isNot(bandOf(1)), reason: 'neighbouring rows are told apart');
  });

  // DASH-3 (the owner, 30 Oct 2026): the period's card says the three purchases
  // apart -- a supplier's new gold, a customer's scrap, an office's settlement --
  // and each line its weight beside its amount.
  testWidgets('the period says each purchase, and the weight beside the amount', (tester) async {
    await open(tester);
    await tester.ensureVisible(find.text('هذه السنة'));
    await tester.tap(find.text('هذه السنة'));
    await tester.pump(const Duration(seconds: 1));
    final card = find.byKey(const Key('dashboard-period-movement'));
    for (final name in ['شراء جديد (موردون)', 'شراء كسر (عملاء)', 'تسكيرات (مكاتب)']) {
      expect(find.descendant(of: card, matching: find.text(name)), findsOneWidget, reason: name);
    }
    expect(find.descendant(of: card, matching: find.textContaining('7,100,000.00')), findsOneWidget);
    for (final grams in ['1,234.5', '987.6', '456.7']) {
      expect(find.descendant(of: card, matching: find.textContaining(grams)), findsOneWidget, reason: grams);
    }
    // The owner, 30-31 Oct 2026: «فاصل بين الوزن والمبلغ ... الأوزان بعدت عن
    // المبالغ ... المسافة بين كلمة "جرام" وأكبر مبلغ إلى الفاصل بنفس المسافة».
    final dividers = find.descendant(of: card, matching: find.byKey(const Key('weight-amount-divider')));
    expect(dividers, findsNWidgets(3), reason: 'one hairline for each weight');
    final xs = [for (final d in dividers.evaluate()) tester.getCenter(find.byWidget(d.widget)).dx];
    expect(xs.every((x) => (x - xs.first).abs() < 0.5), isTrue, reason: 'the hairlines in one column: $xs');
    // The widest amount (the sales) and its weight, either side of its hairline, right to left.
    final word = tester.getRect(find.descendant(of: card, matching: find.textContaining('1,234.5')));
    final line = tester.getRect(dividers.first);
    final widest = tester.getRect(
        find.descendant(of: card, matching: find.textContaining('11,602,016.09', findRichText: true)).first);
    final toWord = word.left - line.right;
    final toAmount = line.left - widest.right;
    expect(toWord, moreOrLessEquals(toAmount, epsilon: 1), reason: 'word $toWord, amount $toAmount');
    expect(toAmount, lessThan(24), reason: 'the weight near its amount');
  });

  // DASH-4 (the owner, 30 Oct 2026): what is ours and what we owe, in riyals and
  // grams -- the suppliers', the customers' and our gold at the offices.
  // The owner (14 Nov 2026): «شارت توزيع العيارات ... جهة اليسار واكبر ... وعلى كل لون عيارة
  // والبيانات التي بجانبها تقوى قليلا».
  testWidgets('the karat mix: a bar a karat, the largest first, its «24K», its grams and share', (tester) async {
    final saved = jsonDecode(jsonEncode(_dashboard)) as Map<String, dynamic>;
    addTearDown(() => _dashboard..clear()..addAll(saved));
    _dashboard['kpis'] = {
      'gold_equivalent_main_karat': 26200.137,
      'gold_by_karat': {'18k': 12363.72, '21k': 14385.836, '22k': 51.1, '24k': 1017.882},
    };
    await open(tester);
    expect(find.byKey(const Key('karat-mix-chart')), findsOneWidget);
    // the largest first: 21K, 18K, 24K, 22K
    final rows = [for (final k in [21, 18, 24, 22]) find.byKey(Key('karat-bar-$k'))];
    final tops = [for (final r in rows) tester.getTopLeft(r).dy];
    expect([...tops]..sort(), tops, reason: 'the largest first');
    // each says its karat, its grams and its share; a sliver is a whole line still
    final sliver = rows.last;
    expect(find.descendant(of: sliver, matching: find.text('22K')), findsOneWidget);
    expect(find.descendant(of: sliver, matching: find.textContaining('51.100')), findsOneWidget);
    expect(find.descendant(of: sliver, matching: find.textContaining('0.2%')), findsOneWidget, reason: 'not 0%');
    expect(find.descendant(of: rows.first, matching: find.textContaining('52%')), findsOneWidget);
    // a bar as long as its share of the whole: 21K's 52% against 18K's 44%; 22K's sliver still seen
    double fill(int k) => tester.getSize(find.byKey(Key('karat-bar-fill-$k'))).width;
    expect(fill(21) / fill(18), closeTo(14385.836 / 12363.72, 0.01));
    expect(fill(22), greaterThanOrEqualTo(3), reason: 'a karat held a sliver is seen');
    final grams = tester.widget<RichText>(find.descendant(
        of: rows.first, matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('14,385.836'))));
    expect(grams.text.style?.fontWeight, FontWeight.w600, reason: 'the figures a little stronger than the 11 px they were');
  });

  // «بطاقة مركز السيوله ... مالها وما عليها؟» -- «طبق توصيتك» (the owner, 14 Nov 2026)
  testWidgets('the liquidity: the whole on its head, the safes, the banks and what is on its way, net', (tester) async {
    final saved = jsonDecode(jsonEncode(_dashboard)) as Map<String, dynamic>;
    addTearDown(() => _dashboard..clear()..addAll(saved));
    _dashboard['liquidity'] = {'cash_available': 241019.85, 'cash_in_hand': 147903.05, 'cash_in_banks': 93116.8};
    await open(tester);
    final card = find.byKey(const Key('dashboard-liquidity'));
    expect(card, findsOneWidget);
    String said(Finder f) => tester
        .widgetList<RichText>(find.descendant(of: f, matching: find.byType(RichText)))
        .map((r) => r.text.toPlainText())
        .join(' | ');
    // «في الطريق يكون صافي» (14 Nov 2026): 72,100.00 of the 75,312.00 waiting -- the commissions off
    expect(said(card), contains('313,119.85'), reason: 'the whole: the safes, the banks and the net on its way');
    final rows = [for (final id in ['safes', 'banks', 'transit']) find.byKey(Key('liquidity-$id'))];
    expect(said(rows[0]), allOf(contains('الصناديق'), contains('147,903.05'), contains('47%')));
    expect(said(rows[1]), allOf(contains('البنوك'), contains('93,116.80'), contains('30%')));
    expect(said(rows[2]), allOf(contains('في الطريق'), contains('72,100.00'), contains('23%')));
    expect(said(card), isNot(contains('75,312.00')), reason: 'not the gross: the commissions never arrive');
    expect(find.descendant(of: card, matching: find.textContaining('ذمم')), findsNothing,
        reason: "the customers' debts are «لنا وعلينا»'s, not money in hand");
    expect(tester.widget<DashboardPanel>(card).onTap, isNotNull, reason: 'a tap opens the safes: no dead end');
    // «وطابق السيوله في الرأس»: every place that says «السيولة» says this whole
    expect(find.textContaining('313,119.85'), findsNWidgets(3), reason: 'the head, the card and the period card');
    // the awaiting deposit stays gross -- what the bank is matched against -- and says its net
    expect(said(find.byKey(const Key('dashboard-clearing'))), contains('75,312.00'));
    expect(said(find.byKey(const Key('dashboard-clearing-net'))), contains('72,100.00'));
  });

  testWidgets('the liquidity not read says so, never a quiet zero', (tester) async {
    final saved = jsonDecode(jsonEncode(_dashboard)) as Map<String, dynamic>;
    addTearDown(() => _dashboard..clear()..addAll(saved));
    _dashboard['liquidity'] = {'cash_available': 0.0, 'cash_in_hand': null, 'cash_in_banks': null};
    await open(tester);
    final card = find.byKey(const Key('dashboard-liquidity'));
    expect(find.descendant(of: card, matching: find.text('غير متاح')), findsNWidgets(3),
        reason: 'the whole, the safes and the banks; not 0.00');
    expect(find.textContaining('غير متاح'), findsNWidgets(5), reason: 'and the head and the period card with them');
  });

  testWidgets('the dashboard says what is ours and what we owe', (tester) async {
    await open(tester);
    final card = find.byKey(const Key('dashboard-positions'));
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('الموردون')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('84,471.39')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('505.874')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('ذهبنا لدى المكاتب')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('396.404')), findsOneWidget);
  });

  // DASH-5: what the banks and the instalment companies still owe us, and the late one.
  testWidgets('the dashboard says what waits for its deposit, and the late one', (tester) async {
    await open(tester);
    final card = find.byKey(const Key('dashboard-clearing'));
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('75,312.00')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('تمارا')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('متأخر', findRichText: true)), findsOneWidget,
        reason: 'Mada only, as the alarm says');
    expect(find.descendant(of: card, matching: find.textContaining('الإيداع 2026-11-04', findRichText: true)),
        findsOneWidget, reason: "Tamara's next deposit, by its schedule");
  });

  // The 31 Oct copy: what waits below its method's minimum is not late -- it waits.
  testWidgets('what waits below its minimum is said so, not late', (tester) async {
    final saved = jsonDecode(jsonEncode(_standing)) as Map<String, dynamic>;
    addTearDown(() => _standing..clear()..addAll(saved));
    ((_standing['clearing'] as Map)['safes'] as List)[2] = {
      'safe': 'تمارا', 'amount': 2392.0, 'payments': 2, 'next_deposit': null, 'below_minimum': true,
      'overdue': false, 'overdue_since': null,
    };
    await open(tester);
    final card = find.byKey(const Key('dashboard-clearing'));
    expect(find.descendant(of: card, matching: find.textContaining('دون الحد الأدنى للإيداع', findRichText: true)),
        findsOneWidget);
  });

  // DASH-6/10: what waits for the manager -- a pill; its rows when opened, only the queues that wait.
  testWidgets('the dashboard says what waits for the manager', (tester) async {
    await open(tester);
    final pill = find.byKey(const Key('dashboard-approvals'));
    expect(pill, findsOneWidget);
    expect(find.descendant(of: pill, matching: find.text('3')), findsOneWidget);
    expect(find.byKey(const Key('dashboard-attention-detail')), findsNothing, reason: 'closed until asked');
    await tester.tap(pill);
    await tester.pump(const Duration(milliseconds: 300));
    final detail = find.byKey(const Key('dashboard-attention-detail'));
    expect(find.descendant(of: detail, matching: find.text('1 فواتير')), findsOneWidget);
    expect(find.descendant(of: detail, matching: find.text('2 سندات')), findsOneWidget);
    expect(find.descendant(of: detail, matching: find.textContaining('مكافآت')), findsNothing, reason: 'none waits');
  });

  // The owner, 30 Oct 2026: the gram profit card opened the weight close -- it
  // has its own card. Its details are the income statement's gram profit, on
  // the period the card says.
  testWidgets('the gram profit card opens its details on its own period', (tester) async {
    await open(tester, gramProfit: {
      'net_profit': 1200.0, 'net_profit_weight': 3.2, 'weight_sold': 50.0,
      'avg_sell_per_gram': 400.0, 'avg_buy_per_gram': 375.0, 'margin_per_gram': 25.0,
    });
    await tester.ensureVisible(find.byKey(const ValueKey('gram-profit-card')));
    await tester.tap(find.byKey(const ValueKey('gram-profit-card')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final report = tester.widget<IncomeStatementReportScreen>(find.byType(IncomeStatementReportScreen));
    final now = DateTime.now();
    expect(report.initialRange?.start, DateTime(now.year, now.month, now.day), reason: 'today, as the card says');
    expect(find.byType(WeightPositionScreen), findsNothing);
  });

  // The owner, 2 Nov 2026: ⑤ was named the price's, but most of it was the
  // profit of sales still waiting -- the card says the two apart.
  testWidgets('the gram profit card says what still waits in its two parts', (tester) async {
    await open(tester, gramProfit: {
      'net_profit': 1200.0, 'net_profit_weight': 537.26, 'weight_sold': 50.0,
      'avg_sell_per_gram': 400.0, 'avg_buy_per_gram': 375.0, 'margin_per_gram': 25.0,
      'price_effect_weight': 123.82, 'price_effect_waiting_sales_weight': 94.54, 'price_effect_price_weight': 29.27,
    });
    final line = tester.widget<Text>(find.byKey(const ValueKey('gram-profit-price-effect'))).data!;
    expect(line, contains('ربح مبيعات تنتظر'));
    expect(line, contains('94.54'));
    expect(line, contains('وأثر السعر'));
    expect(line, contains('29.27'));
    expect(line, isNot(contains('مركز التسكير')), reason: 'the card opens the income statement');
  });

  // The owner, 15 Nov 2026: the card's chips were the old averages -- sell,
  // buy and margin a gram, the weight sold -- that no reader could add up to
  // its headline. It says the layers the headline is, and their sum is it.
  testWidgets('the gram profit card says the layers its headline adds up to', (tester) async {
    await open(tester, gramProfit: {
      'net_profit': 1139864.83, 'net_profit_weight': 2758.6, 'net_margin_pct': 8.54, 'weight_sold': 22536.943,
      'avg_sell_per_gram': 592.40, 'avg_buy_per_gram': 461.62, 'margin_per_gram': 130.78,
      'trading_profit_weight': 6306.4, 'total_extra_revenue_weight': 284.4,
      'expense_weight_direct': 1000.0, 'expense_cash_as_weight': 2894.5, 'price_effect_weight': 62.3,
    });
    final card = find.byKey(const ValueKey('gram-profit-card'));
    String layer(String key) => tester.widget<Text>(find.descendant(
        of: find.byKey(ValueKey('gram-layer-$key')), matching: find.byKey(const ValueKey('value')))).data!;
    expect(layer('trading'), contains('6,306.4'));
    expect(layer('expenses'), allOf(contains('3,894.5'), contains('−')), reason: 'both expense layers, as a cost');
    expect(layer('revenue'), contains('284.4'));
    expect(layer('price_effect'), contains('62.3'));
    for (final gone in ['بيع/جم', 'شراء/جم', 'فارق/جم', 'المباع']) {
      expect(find.descendant(of: card, matching: find.text(gone)), findsNothing, reason: gone);
    }
  });

  // DASH-7/10: what is wrong now -- a pill, not a block; named, and the safe below zero in its grams.
  testWidgets('the dashboard says what is wrong now', (tester) async {
    await open(tester, theme: DarkTheme.theme);
    final pill = find.byKey(const Key('dashboard-wrong-now'));
    expect(pill, findsOneWidget);
    expect(tester.getSize(pill).height, lessThan(48), reason: 'a line, not a card (the owner)');
    await tester.tap(pill);
    await tester.pump(const Duration(milliseconds: 300));
    final detail = find.byKey(const Key('dashboard-attention-detail'));
    expect(find.descendant(of: detail, matching: find.text('ذهب الخزينة في حركاتها يخالف دفترها')), findsOneWidget);
    expect(find.descendant(of: detail, matching: find.text('خزينة ذهب الكسر مؤقتة تحت الصفر')), findsOneWidget);
    expect(find.descendant(of: detail, matching: find.text('-446.672 جم')), findsOneWidget);
    expect(find.descendant(of: detail, matching: find.text('الإقامة — مسعد المهري')), findsOneWidget);
    expect(find.descendant(of: detail, matching: find.text('منتهية')), findsOneWidget);
    expect(find.descendant(of: detail, matching: find.text('بعد 19 يومًا')), findsOneWidget);
  });

  testWidgets('nothing needing the manager is one quiet pill', (tester) async {
    final saved = jsonDecode(jsonEncode(_standing)) as Map<String, dynamic>;
    addTearDown(() => _standing..clear()..addAll(saved));
    _standing['wrong_now'] = {'findings': [], 'negative_safes': [], 'total': 0};
    _standing['approvals'] = {'total': 0};
    await open(tester);
    expect(find.byKey(const Key('dashboard-all-clear')), findsOneWidget);
    expect(find.byKey(const Key('dashboard-wrong-now')), findsNothing);
  });

  // DASH-8: the VAT by its direction, the unfiled quarter, and why no output.
  testWidgets('the dashboard says the VAT, and the quarter not filed', (tester) async {
    await open(tester);
    final card = find.byKey(const Key('dashboard-vat'));
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('8,283.69')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('لكم')), findsNWidgets(2), reason: 'due back, both quarters');
    expect(find.descendant(of: card, matching: find.text('لم يُقدَّم إقراره')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('المبيعات لا تُحمَّل ضريبة حسب السياسة السارية')),
        findsOneWidget);
  });

  // 15 Nov 2026: a filed quarter said 0 / 0, and this one «لكم 5,692.68» with no output in the books.
  testWidgets('the VAT: a filed quarter says its return, this one leaves its output to the return', (tester) async {
    final saved = jsonDecode(jsonEncode(_standing)) as Map<String, dynamic>;
    addTearDown(() => _standing..clear()..addAll(saved));
    _standing['vat'] = {
      'quarter': {'start': '2026-10-01', 'end': '2026-11-15', 'output_vat': null, 'input_vat': 5692.68, 'net': null,
          'output_at_filing': true},
      'last_quarter': {'start': '2026-07-01', 'end': '2026-09-30', 'output_vat': 22286.79, 'input_vat': 18149.11,
          'net': 4137.68, 'filed': true, 'source': 'return'},
      'owed': 1.12,
      'policy': {'sales_vat_charged': false, 'input_vat_recoverable': true},
    };
    await open(tester);
    final card = find.byKey(const Key('dashboard-vat'));
    expect(find.descendant(of: card, matching: find.textContaining('4,137.68')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('من الإقرار:')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('22,286.79')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('5,692.68')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('مدخلات حتى اليوم')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('المخرجات تُحسب عند الإقرار')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('لكم')), findsNothing, reason: 'not due back: unknown yet');
  });

  // 15 Nov 2026: each period beside the one before it; the seven days the server summed and no one saw;
  // the price the position stands on; and what could not be read, said.
  testWidgets('the period against the one before it, the seven days, the price the position stands on',
      (tester) async {
    final saved = jsonDecode(jsonEncode(_dashboard)) as Map<String, dynamic>;
    addTearDown(() => _dashboard..clear()..addAll(saved));
    final today = _period(sales: 12000, scrap: 3000);
    today['previous'] = {
      'sales': {'total_value': 10000.0}, 'purchases': {'total_value': 0.0}, 'scrap_customers': {'total_value': 4000.0},
      'office_settlements': {'total_value': 0.0}, 'expenses': {'total_value': 0.0}, 'revenues': {'total_value': 0.0},
    };
    (_dashboard['sales_purchases_summary'] as Map)['today'] = today;
    _dashboard['valuation'] = {'spot_price_24k_per_gram': 473.15, 'spot_price_timestamp': '2026-11-13T23:05:00'};
    _dashboard['series'] = {
      'daily': [
        for (var i = 9; i <= 15; i++) {'day': '2026-11-${i.toString().padLeft(2, '0')}', 'sales': i * 1000.0,
            'scrap_customers': 500.0},
      ],
    };
    await open(tester);
    String said(Key key) => tester.widget<Text>(find.byKey(key)).data ?? '';
    expect(said(const Key('dashboard-against-sales')), allOf(contains('▲ 20%'), contains('أمس')));
    expect(said(const Key('dashboard-against-scrap_customers')), contains('▼ 25%'));
    expect(find.byKey(const Key('dashboard-against-purchases')), findsNothing, reason: 'nothing then, nothing now');
    final week = find.byKey(const Key('dashboard-week'));
    expect(week, findsOneWidget);
    expect(find.descendant(of: week, matching: find.byKey(const Key('dashboard-week-2026-11-15'))), findsOneWidget);
    expect(find.byTooltip('الأحد 15/11: مبيعات 15,000.00 ر.س · كسر 500.00 ر.س'), findsOneWidget);
    expect(said(const Key('dashboard-net-valued-at')),
        allOf(contains('عيار 21'), contains('413.20'), contains('13/11 23:05')));
  });

  testWidgets('what the server could not read is said, not drawn as zero', (tester) async {
    final saved = jsonDecode(jsonEncode(_dashboard)) as Map<String, dynamic>;
    addTearDown(() => _dashboard..clear()..addAll(saved));
    final savedS = jsonDecode(jsonEncode(_standing)) as Map<String, dynamic>;
    addTearDown(() => _standing..clear()..addAll(savedS));
    _standing['net_position'] = null;
    _dashboard['kpis'] = {'gold_by_karat': null, 'gold_equivalent_main_karat': null};
    _dashboard['unavailable'] = ['safes', 'summary_today'];
    (_dashboard['sales_purchases_summary'] as Map).remove('today');
    await open(tester);
    expect(find.descendant(of: find.byKey(const Key('dashboard-net-position')), matching: find.text('غير متاح')),
        findsNWidgets(3), reason: 'the position, the liquidity and the gold weight: not 0.00');
    expect(find.text('لا يوجد ذهب'), findsNothing, reason: 'not read is not «no gold»');
    expect(find.textContaining('غير متاح: تعذّرت قراءة الفترة'), findsOneWidget);
    expect(find.text('لا توجد عمليات بعد'), findsNothing);
  });

  // 15 Nov 2026: what is about to leave, beside what is held.
  testWidgets('the coming payments: each with what is left and by when, their riyals together', (tester) async {
    final saved = jsonDecode(jsonEncode(_standing)) as Map<String, dynamic>;
    addTearDown(() => _standing..clear()..addAll(saved));
    _standing['upcoming'] = {
      'period_expenses': [
        {'id': 16, 'name': 'إيجار المعرض يوليو–ديسمبر 2026', 'to_pay': 63000.0, 'owed_now': 42000.0, 'by': '2026-12-31'},
      ],
      'salaries': {'amount': 21035.0, 'count': 2},
      'suppliers': {'cash': 187260.01, 'gold': 281.24, 'count': 12},
      'vat': 1.12,
      'total_cash': 271296.13,
    };
    await open(tester);
    final card = find.byKey(const Key('dashboard-upcoming'));
    expect(card, findsOneWidget);
    String said(Finder f) => tester
        .widgetList<RichText>(find.descendant(of: f, matching: find.byType(RichText)))
        .map((r) => r.text.toPlainText())
        .join(' | ');
    expect(said(card), allOf(contains('271,296.13'), contains('63,000.00'), contains('21,035.00'),
        contains('187,260.01'), contains('281.240'), contains('1.12')));
    expect(said(find.byKey(const Key('dashboard-upcoming-expense-16'))),
        allOf(contains('31/12/2026'), contains('42,000.00')), reason: 'by when, and what of it is owed now');
    expect(said(find.byKey(const Key('dashboard-upcoming-salaries'))), contains('رواتب مستحقة (2)'));
  });

  testWidgets('the coming payments not read say so', (tester) async {
    final saved = jsonDecode(jsonEncode(_standing)) as Map<String, dynamic>;
    addTearDown(() => _standing..clear()..addAll(saved));
    _standing['upcoming'] = null;
    await open(tester);
    final card = find.byKey(const Key('dashboard-upcoming'));
    expect(find.descendant(of: card, matching: find.text('غير متاح')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('تعذّرت قراءتها')), findsOneWidget);
  });

  // 15 Nov 2026: 20 safes, more than half empty, pushed the ones holding something aside.
  testWidgets('the safes holding nothing wait behind a tap', (tester) async {
    final saved = jsonDecode(jsonEncode(_dashboard)) as Map<String, dynamic>;
    addTearDown(() => _dashboard..clear()..addAll(saved));
    Map<String, dynamic> safe(int id, String name, double cash, double grams) => {
          'id': id, 'name': name, 'safe_type': grams > 0 ? 'gold' : 'cash', 'balance_cash': cash,
          'balance_gold_21k': grams, 'weight_balance': {'18k': 0.0, '21k': grams, '22k': 0.0, '24k': 0.0},
          'total_weight_main_karat': grams, 'main_karat': 21, 'has_recent_activity': false,
        };
    _dashboard['safe_boxes'] = [
      safe(1, 'خزينة النقدية الرئيسية', 147903.05, 0),
      safe(2, 'صندوق نقدية مؤقت', 0, 0),
      safe(3, 'عهدة ذهب صالح العبادي', 0, 0),
      safe(4, 'الذهب المعروض', 0, 25278.9),
    ];
    await open(tester);
    final toggle = find.byKey(const Key('dashboard-vaults-empty-toggle'));
    await tester.ensureVisible(toggle);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('الذهب المعروض'), findsOneWidget);
    expect(find.text('صندوق نقدية مؤقت'), findsNothing, reason: 'empty: behind the tap');
    expect(find.descendant(of: toggle, matching: find.text('إظهار الفارغة (2)')), findsOneWidget);
    await tester.tap(toggle);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('صندوق نقدية مؤقت'), findsOneWidget);
    expect(find.descendant(of: toggle, matching: find.text('إخفاء الفارغة')), findsOneWidget);
  });

  // «الخزائن يفضل ان تكون ذي اطار الشاشه وليس تمرير افقي» (the owner, 15 Nov 2026)
  testWidgets('the safes sit within the screen, a line after a line, not a strip to scroll', (tester) async {
    final saved = jsonDecode(jsonEncode(_dashboard)) as Map<String, dynamic>;
    addTearDown(() => _dashboard..clear()..addAll(saved));
    _dashboard['safe_boxes'] = [
      for (var i = 1; i <= 6; i++)
        {'id': i, 'name': 'خزينة $i', 'safe_type': 'cash', 'balance_cash': 1000.0 * i, 'balance_gold_21k': 0.0,
            'weight_balance': {'18k': 0.0, '21k': 0.0, '22k': 0.0, '24k': 0.0}, 'total_weight_main_karat': 0.0,
            'main_karat': 21, 'has_recent_activity': false},
    ];
    await mount(tester, _Api(), width: 390);
    final grid = find.byKey(const Key('dashboard-vaults-grid'));
    await tester.scrollUntilVisible(grid, 600,
        scrollable: find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first);
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
    final names = [for (var i = 1; i <= 6; i++) find.text('خزينة $i')];
    for (final n in names) {
      expect(n, findsOneWidget, reason: 'every safe drawn, none waiting off the screen');
      final box = tester.getRect(n);
      expect(box.left >= 0 && box.right <= 390, isTrue, reason: 'within the screen: ${box.left}..${box.right}');
    }
    final rows = {for (final n in names) tester.getTopLeft(n).dy.round()};
    expect(rows.length, greaterThan(1), reason: 'a line after a line');
    expect(find.descendant(of: grid, matching: find.byType(ListView)), findsNothing, reason: 'no strip to scroll');
  });

  // «احذف وطبق الترتيب التلقائي» (the owner, 15 Nov 2026): one order, the same every time.
  testWidgets('the safes in one order: the cash first, the largest first; then the gold, the most grams first',
      (tester) async {
    final saved = jsonDecode(jsonEncode(_dashboard)) as Map<String, dynamic>;
    addTearDown(() => _dashboard..clear()..addAll(saved));
    Map<String, dynamic> safe(int id, String name, String type, double cash, double grams) => {
          'id': id, 'name': name, 'safe_type': type, 'balance_cash': cash, 'balance_gold_21k': grams,
          'weight_balance': {'18k': 0.0, '21k': grams, '22k': 0.0, '24k': 0.0}, 'total_weight_main_karat': grams,
          'main_karat': 21, 'has_recent_activity': false,
        };
    _dashboard['safe_boxes'] = [
      safe(1, 'عهدة ذهب مسعد', 'gold', 0, 64.1),
      safe(2, 'خزينة بنك الرياض', 'bank', 93116.8, 0),
      safe(3, 'الذهب المعروض', 'gold', 0, 25278.9),
      safe(4, 'صندوق نقدية مؤقت', 'cash', 500, 0),
      safe(5, 'خزينة النقدية الرئيسية', 'cash', 147903.05, 0),
    ];
    await mount(tester, _Api(), width: 1920);
    final grid = find.byKey(const Key('dashboard-vaults-grid'));
    await tester.scrollUntilVisible(grid, 600,
        scrollable: find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first);
    await tester.pump(const Duration(milliseconds: 600));
    final order = ['خزينة النقدية الرئيسية', 'صندوق نقدية مؤقت', 'خزينة بنك الرياض', 'الذهب المعروض', 'عهدة ذهب مسعد'];
    final xs = [for (final n in order) tester.getTopRight(find.text(n)).dx];
    expect([...xs]..sort((a, b) => b.compareTo(a)), xs, reason: 'right to left, in that order');
    expect(find.byIcon(Icons.swap_horiz), findsNothing, reason: 'no hand-kept order to set');
  });

  // 15 Nov 2026: is the system doing its own work -- in words and an icon, not a colour alone.
  testWidgets('the system health: the scheduler, the nightly check, the backup', (tester) async {
    final saved = jsonDecode(jsonEncode(_standing)) as Map<String, dynamic>;
    addTearDown(() => _standing..clear()..addAll(saved));
    _standing['health'] = {
      'scheduler': {'last': '2026-11-15T08:20:00Z', 'alive': false, 'silent_minutes': 40},
      'nightly': {'last': '2026-11-13T00:00:00Z', 'late': true},
      'backup': {'last': null, 'auto': false},
    };
    await open(tester);
    String said(String key) => tester
        .widgetList<Text>(find.descendant(of: find.byKey(Key('dashboard-health-$key')), matching: find.byType(Text)))
        .map((t) => t.data ?? '')
        .join(' | ');
    expect(said('scheduler'), contains('صامتة منذ 40 دقيقة'));
    expect(said('nightly'), contains('متأخر'));
    expect(said('backup'), contains('لا نسخة على الخادم'));
    expect(find.text('النسخ التلقائي على الخادم غير مفعّل'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('dashboard-health-scheduler')),
        matching: find.byIcon(Icons.warning_amber_rounded)), findsOneWidget, reason: 'an icon, not a colour alone');
  });

  // ADR-098 (22 Nov 2026): the shop name's certificate -- its expiry and last renewal when well, and a
  // warning in words when the last renewal failed, the days run low, the tool is silent or wrote nothing.
  group('the system health: the HTTPS certificate', () {
    Future<String?> certificateSaid(WidgetTester tester, Map<String, dynamic>? certificate, {IconData? icon}) async {
      final saved = jsonDecode(jsonEncode(_standing)) as Map<String, dynamic>;
      addTearDown(() => _standing..clear()..addAll(saved));
      _standing['health'] = {...(saved['health'] as Map<String, dynamic>), 'certificate': certificate};
      await open(tester);
      final row = find.byKey(const Key('dashboard-health-certificate'));
      if (row.evaluate().isEmpty) return null;
      if (icon != null) {
        expect(find.descendant(of: row, matching: find.byIcon(icon)), findsOneWidget, reason: 'an icon, not a colour alone');
      }
      return tester.widgetList<Text>(find.descendant(of: row, matching: find.byType(Text))).map((t) => t.data ?? '').join(' | ');
    }

    testWidgets('not configured, or HTTPS not yet on: not said', (tester) async {
      expect(await certificateSaid(tester, null), isNull);
    });

    testWidgets('no HTTPS yet: nothing to alarm', (tester) async {
      expect(await certificateSaid(tester, {'state': 'disabled', 'reasons': []}), isNull);
    });

    testWidgets('well: its expiry and its last renewal', (tester) async {
      final said = await certificateSaid(tester, {
        'state': 'ok', 'reasons': [], 'host': 'pos.khaledjewels.com', 'expires_at': '2027-02-10T08:00:00Z',
        'days_left': 80, 'last_renewed_at': '2026-11-12T08:00:00Z', 'result': 'not_due', 'error': null,
      }, icon: Icons.check_circle_outline_rounded);
      expect(said, allOf(contains('شهادة HTTPS'), contains('تنتهي بعد 80 يومًا'), contains('آخر تجديد')));
    });

    testWidgets('the last renewal failed: said with its reason, whatever the days left', (tester) async {
      final said = await certificateSaid(tester, {
        'state': 'alert', 'reasons': ['failed', 'expiring'], 'host': 'pos.khaledjewels.com',
        'expires_at': '2026-12-08T08:00:00Z', 'days_left': 15, 'last_renewed_at': '2026-09-09T08:00:00Z',
        'result': 'failed', 'error': 'Error determining zone_id: 9109 Invalid access token',
      }, icon: Icons.warning_amber_rounded);
      expect(said, allOf(contains('فشل آخر تجديد'), contains('Invalid access token'), contains('تنتهي بعد 15 يومًا')));
    });

    testWidgets('the tool silent, no status written, a staging certificate', (tester) async {
      expect(await certificateSaid(tester, {'state': 'alert', 'reasons': ['stale'], 'days_left': 60,
        'attempt_at': '2026-11-20T08:00:00Z', 'expires_at': '2027-01-21T08:00:00Z'}, icon: Icons.warning_amber_rounded),
          contains('أداة التجديد صامتة'));
    });

    testWidgets('no status written', (tester) async {
      expect(await certificateSaid(tester, {'state': 'alert', 'reasons': ['missing']}), contains('لم تكتب أداة الشهادة حالتها'));
    });

    testWidgets('a staging certificate', (tester) async {
      expect(await certificateSaid(tester, {'state': 'alert', 'reasons': ['staging'], 'days_left': 89,
        'expires_at': '2027-02-19T08:00:00Z'}), contains('شهادة تجربة'));
    });
  });

  // «صافي المركز المالي» was the cash and the gold with nothing owed taken off (15 Nov 2026).
  testWidgets('the net position is what we have less what we owe, and says both', (tester) async {
    await open(tester);
    final card = find.byKey(const Key('dashboard-net-position'));
    String said(Finder f) => tester
        .widgetList<RichText>(find.descendant(of: f, matching: find.byType(RichText)))
        .map((r) => r.text.toPlainText())
        .join(' | ');
    expect(said(card), contains('10,700,774.30'));
    expect(said(card), isNot(contains('1,000,000.00')), reason: "the dashboard's old gross is not read");
    expect(find.descendant(of: card, matching: find.text('ما نملك − ما علينا')), findsOneWidget);
    expect(said(find.byKey(const Key('dashboard-net-breakdown'))),
        allOf(contains('11,067,279.78'), contains('366,505.48')));
  });

  // DASH-9: the month's three leaders, and its losses by employee.
  testWidgets('the dashboard says who leads the month, and its losses', (tester) async {
    await open(tester);
    final card = find.byKey(const Key('dashboard-employees'));
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('خالد')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('فهد')), findsNothing, reason: 'three lead');
    expect(find.descendant(of: card, matching: find.text('2 فاتورة')), findsOneWidget);
  });

  // DASH-10 (the owner, 30 Oct 2026): «تعتمد حلقة الانتظار بدل الشكل الذي اعتمدناه
  // في الثيم» -- the first load is the page's shape in grey, not a spinner; and
  // the screen does not wait for where the business stands.
  testWidgets('the first load is the page\'s shape, and the standing does not hold it', (tester) async {
    final gate = Completer<void>();
    await mount(tester, _Api(standingGate: gate.future));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const Key('dashboard-period-movement')), findsOneWidget,
        reason: 'the dashboard is drawn while the standing is on its way');
    expect(find.byType(DashboardPanelSkeleton), findsWidgets, reason: 'its panels wait in grey');
    gate.complete();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('dashboard-positions')), findsOneWidget);
  });

  // The owner, 30 Oct 2026: «الآن ثم بعده مباشرة الأداء ثم البقية، والخزائن تكون
  // أسفل الصفحة».
  testWidgets('now, the performance straight after it, the month and quarter, the safes at the foot', (tester) async {
    final saved = jsonDecode(jsonEncode(_dashboard)) as Map<String, dynamic>;
    addTearDown(() => _dashboard..clear()..addAll(saved));
    _dashboard['safe_boxes'] = [
      {'id': 1, 'name': 'الصندوق الرئيسي', 'safe_type': 'cash', 'balance_cash': 1200.0,
       'weight_balance': {}, 'total_weight_main_karat': 0.0, 'main_karat': 21},
    ];
    await open(tester);
    final now = tester.getTopLeft(find.text('الآن')).dy;
    final performance = tester.getTopLeft(find.text('الأداء')).dy;
    final period = tester.getTopLeft(find.byKey(const Key('dashboard-period'))).dy;
    final month = tester.getTopLeft(find.text('هذا الشهر وهذا الربع')).dy;
    final safes = tester.getTopLeft(find.text('توزيع العهد والخزائن')).dy;
    expect(now, lessThan(performance));
    expect((period - performance).abs(), lessThan(60), reason: 'the period sits on its section');
    expect(performance, lessThan(month));
    expect(month, lessThan(safes), reason: 'the safes at the foot');
  });

  // The owner, 15 Nov 2026: «ازرار فترات الاداء اليس من الافضل ان تكون جهة العنوان وليس بالمنتصف»
  // (on 30 Oct they had been drawn to the screen's middle).
  testWidgets('the period\'s buttons sit beside the title, wide; under it at its side, narrow', (tester) async {
    await open(tester, width: 1440);
    final title = tester.getRect(find.text('الأداء'));
    final selector = tester.getRect(find.byKey(const Key('dashboard-period')));
    expect((selector.center.dy - title.center.dy).abs(), lessThan(12), reason: 'on the title\'s line');
    expect(selector.right, lessThan(title.left), reason: 'after the title, right to left');
    expect(selector.center.dx, greaterThan(1440 / 2), reason: 'on the title\'s side, not the middle');
    await open(tester, width: 390);
    final narrow = tester.getRect(find.byKey(const Key('dashboard-period')));
    expect(narrow.top, greaterThan(tester.getRect(find.text('الأداء')).bottom), reason: 'under the title');
    expect(390 - narrow.right, lessThan(40), reason: 'at the title\'s side, not centred');
  });

  // «تغيير الفترة ... ينهي طلب الفترة السابقة فورا ويبدا بمهمته» (the owner, 15 Nov 2026).
  // The owner, 16 Nov 2026: «تبديل الفترات صار يأخذ وقت اطول» -- the card
  // emptied on every switch to wait for its period. Each period is read once,
  // the others after the first, one at a time; a period read shows at once
  // when chosen again, and is read anew behind it.
  testWidgets('a period read once shows at once when chosen again; the others are read after the first, one at a time',
      (tester) async {
    final api = _SlowGramApi();
    await mount(tester, api);
    final now = DateTime.now();
    String net() => tester.widget<Text>(find.descendant(
        of: find.byKey(const ValueKey('gram-layer-net')), matching: find.byKey(const ValueKey('value')))).data!;
    Future<void> answer(int i, double grams) async {
      api.asked[i].complete({'net_profit_weight': grams, 'weight_sold': 1.0, 'main_karat': 21});
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(api.starts, [DateTime(now.year, now.month, now.day)], reason: 'today first, alone');
    await answer(0, 1.111);
    expect(api.starts.skip(1), [DateTime(now.year, now.month, 1)], reason: 'then the month, one at a time');
    await answer(1, 2.222);
    expect(api.starts.skip(2), [DateTime(now.year, 1, 1)], reason: 'then the year');
    await answer(2, 3.333);
    expect(api.asked, hasLength(3), reason: 'each read once');

    await tester.ensureVisible(find.text('هذا الشهر').first);
    await tester.tap(find.text('هذا الشهر').first);
    await tester.pump();
    expect(net(), contains('2.222'), reason: 'the month at once, not an empty card');
    expect(api.asked, hasLength(4), reason: 'and read anew behind it');
    await answer(3, 2.5);
    expect(net(), contains('2.500'));
  });

  testWidgets('a new period ends the last one\'s request at once, and its late answer changes nothing',
      (tester) async {
    final api = _SlowGramApi();
    await mount(tester, api);
    expect(api.asked, hasLength(1), reason: 'today\'s, on opening');
    await tester.ensureVisible(find.text('هذا الشهر').first);
    await tester.tap(find.text('هذا الشهر').first);
    await tester.pump();
    expect(api.asked, hasLength(2), reason: 'the month\'s, started');
    expect(api.tokens[0]!.isCancelled, isTrue, reason: 'the last period\'s request ended at once');
    expect(api.tokens[1]!.isCancelled, isFalse);
    expect(find.byKey(const ValueKey('gram-profit-card')), findsNothing, reason: 'the new period\'s shape, not old figures');
    api.asked[1].complete({'net_profit_weight': 211.793, 'weight_sold': 1282.393, 'main_karat': 21});
    await tester.pump(const Duration(milliseconds: 100));
    String net() => tester.widget<Text>(find.descendant(
        of: find.byKey(const ValueKey('gram-layer-net')), matching: find.byKey(const ValueKey('value')))).data!;
    expect(net(), contains('211.793'));
    api.asked[0].complete({'net_profit_weight': 9.999, 'weight_sold': 1.0, 'main_karat': 21});
    await tester.pump(const Duration(milliseconds: 100));
    expect(net(), contains('211.793'), reason: 'the late answer of a period left changes nothing');
    expect(find.textContaining('9.999'), findsNothing);
  });

  // DASH-10: the screen drawn, for looking at (SHOT_DIR; nothing without it).
  testWidgets('the dashboard drawn, light and dark, wide and narrow', (tester) async {
    for (final (name, theme) in [('light', LightTheme.theme), ('dark', DarkTheme.theme)]) {
      await open(tester, theme: theme);
      await shot(tester, 'dashboard_${name}_desktop');
      await tester.tap(find.byKey(const Key('dashboard-wrong-now')));
      await tester.pump(const Duration(milliseconds: 300));
      await shot(tester, 'dashboard_${name}_alerts_open');
      await tester.ensureVisible(find.text('هذه السنة').first);
      await tester.tap(find.text('هذه السنة').first);
      await tester.pump(const Duration(seconds: 1));
      await shot(tester, 'dashboard_${name}_year');
      await open(tester, theme: theme, width: 390);
      await shot(tester, 'dashboard_${name}_phone');
    }
  });

  // DASH-11 (the owner, 30 Oct 2026): «بطاقة سعر الذهب ارتفاعها أكبر من بطاقة المركز
  // المالي ... ما الذي ينقصها لنكتفي به من سعر الذهب» -- the main karat selling
  // and buying, live with its time, the day's move, the ounce; one height.
  testWidgets('the gold price card says enough, at the financial position\'s height', (tester) async {
    await open(tester);
    final card = find.byKey(const Key('dashboard-gold-price'));
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('عيار 21')), findsOneWidget, reason: 'the main karat');
    expect(find.descendant(of: card, matching: find.textContaining('395.12')), findsOneWidget, reason: 'selling');
    expect(find.descendant(of: card, matching: find.textContaining('380.10')), findsOneWidget, reason: 'buying');
    expect(find.descendant(of: card, matching: find.byKey(const Key('dashboard-gold-price-at'))), findsOneWidget);
    final move = find.descendant(of: card, matching: find.byKey(const Key('dashboard-gold-price-move')));
    expect(find.descendant(of: move, matching: find.textContaining('0.42%')), findsOneWidget,
        reason: '395.12 against the opening 393.47');
    expect(find.descendant(of: card, matching: find.textContaining('396.20')), findsOneWidget, reason: 'the high');
    expect(find.descendant(of: card, matching: find.textContaining('4,012.50')), findsOneWidget, reason: 'the ounce');
    expect(tester.getSize(card).height,
        moreOrLessEquals(tester.getSize(find.byKey(const Key('dashboard-net-position'))).height, epsilon: 0.5));
  });

  // PRICE-MARKET-1 (the owner, 31 Oct 2026): a closed market's card says so, not «حيّ».
  testWidgets('a closed market\'s gold price says closed, not live', (tester) async {
    await mount(tester, _Api(market: {
      'open': false, 'last_quote_at': '2026-10-30T21:55:00Z', 'unavailable': false,
    }));
    final card = find.byKey(const Key('dashboard-gold-price'));
    expect(find.descendant(of: card, matching: find.byKey(const Key('gold-market-tag'))), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('السوق مغلق')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.byKey(const Key('dashboard-gold-price-at'))), findsNothing);
  });

  // The owner, 31 Oct 2026: «زر العودة في شاشة لوحة تحكم المدير لا يقوم بدور صحيح
  // أثناء الدخول من القائمة الجانبية والسفلية» -- a tab has no screen behind it.
  testWidgets('as a tab, «رجوع» goes where the home screen says, popping nothing', (tester) async {
    var backs = 0;
    await mount(tester, _Api(), onBack: () => backs++);
    await tester.tap(find.byKey(const Key('dashboard-back')));
    await tester.pump();
    expect(backs, 1);
    expect(find.byType(AdminDashboardScreen), findsOneWidget, reason: 'the home screen moves its tab, not a pop');
  });

  testWidgets('opened as a screen of its own, «رجوع» closes it', (tester) async {
    await mount(tester, _Api(), around: (dashboard) => Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => Scaffold(body: dashboard))),
              child: const Text('التقارير'),
            ),
          ),
        ));
    await tester.tap(find.text('التقارير'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(AdminDashboardScreen), findsOneWidget);
    await tester.tap(find.byKey(const Key('dashboard-back')));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));     // the route's closing, frame by frame
    }
    expect(find.byType(AdminDashboardScreen), findsNothing);
    expect(find.text('التقارير'), findsOneWidget);
  });
}
