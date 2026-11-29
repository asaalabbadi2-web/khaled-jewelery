import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api_service.dart';
import 'package:frontend/models/payroll_run_models.dart';
import 'package:frontend/screens/payroll_runs_screen.dart';
import 'package:frontend/services/payroll_service.dart';
import 'package:frontend/theme/app_theme.dart';

/// PAYROLL-2 (the owner, 1 Nov 2026, «اودع وابدأ»): a month's payroll is one
/// document -- the draft says who is left out and why, a line takes its
/// additions and deductions with their reasons, the run is approved whole,
/// then paid in a batch by how each employee is paid; nothing is paid while
/// one line has no account to leave from.
class _Server extends PayrollService {
  _Server() : super(ApiService());

  String status = 'draft';
  List<Map<String, dynamic>> deductions = [];

  /// What the batch pay was sent: each line's (bank, cash), and the accounts.
  Map<int, ({double bank, double cash})>? paidWith;
  Map<int, ({int karat, double grams})>? goldWith;

  /// PAY-GOLD: مسعد owes 10 g of 21k, a gram at 400 today (the server's).
  bool goldOwed = false;

  /// مسعد's gold account in credit, as a server before 29 Nov 2026 sent it.
  bool goldHeld = false;

  /// The server's refusal of a line's edit, said in its words.
  String? refuseEdit;

  /// مسعد owes on his advance account, as the server says it on a draft line.
  bool owesAdvance = false;

  /// The accounts as the server sends them: each safe's type and default.
  bool typedAccounts = false;

  /// مسعد's month's installment of a planned advance, reckoned.
  bool installment = false;

  /// The payslip refused once, as a dropped connection would.
  bool payslipFails = false;

  /// The payslips read, by line.
  final slipsRead = <int>[];
  (int?, int?)? paidFrom;
  int? added;

  Map<String, dynamic> _line(
    int id,
    String name,
    String? method,
    double net,
  ) => {
    'id': id,
    'employee_id': id * 10,
    'basic_salary': net,
    'allowances': 0.0,
    'deductions': 0.0,
    'net_salary': net,
    'status': switch (status) {
      'draft' => 'pending',
      'approved' => 'approved',
      _ => 'paid',
    },
    'employee': {'name': name, 'payment_method': method},
    // the server's offer (PAY-SPLIT): his way, whole; none said, none offered
    if (status == 'approved')
      'offered': method == null
          ? <String, dynamic>{}
          : <String, dynamic>{method: net},
    if (status == 'paid') 'voucher': {'voucher_number': 'PAY-2041-04-000$id'},
    if (goldOwed && id == 1 && status == 'approved') ...{
      'gold_advance': {'21k': 10.0},
      'gold_rates': {'21k': 400.0},
    },
    if (status == 'draft') 'day_value': id == 1 ? 233.33 : 250.0,
    if (owesAdvance && id == 1 && status == 'draft')
      'advance': {'balance': 56371.0, 'unplanned': 50371.0, 'cap': 1250.0},
    if (goldHeld && id == 1 && status == 'approved') ...{
      'gold_advance': {'21k': -104.9},
      'gold_rates': {'21k': 400.0},
    },
    'breakdown': {
      'eos': id == 1
          ? {'days': 400, 'provision': 350.0}
          : {'reason': 'no_hire_date', 'provision': 0.0},
      'days': 30,
      'whole_month': true,
      'earned': {'basic': net},
      'additions': <dynamic>[],
      'deductions': id == 1
          ? [
              {'kind': 'contribution', 'label': 'المعاشات', 'amount': 360.0},
              if (installment)
                {'kind': 'advance', 'label': 'خصم من السلف', 'amount': 100.0},
              ...deductions,
            ]
          : <dynamic>[],
      'bonuses': id == 2
          ? [
              {
                'bonus_id': 55,
                'label': 'هدف الشهر',
                'amount': 500.0,
                'period_start': '2041-03-01',
                'period_end': '2041-03-31',
              },
            ]
          : <dynamic>[],
      if (id == 2)
        'bonus_books_cap': {'approved_unpaid': 2912.5, 'owed_in_books': 500.0},
      if (id == 1)
        'bonuses_held': {'approved_unpaid': 2512.5, 'owed_in_books': 0.0},
      'employer_contributions': id == 1
          ? [
              {'code': 'annuities', 'name': 'المعاشات', 'amount': 440.0},
            ]
          : <dynamic>[],
    },
  };

  PayrollRun get _run {
    final cut = deductions.fold<double>(
      0,
      (s, d) => s + ((d['amount'] as num?) ?? 0),
    );
    return PayrollRun.fromJson({
      'id': 9,
      'month': 4,
      'year': 2041,
      'status': status,
      'entries': [
        _line(1, 'مسعد', 'bank', 7000 - cut),
        _line(2, 'مبارك', null, 7500),
      ],
      'left_out': [
        {'employee_id': 30, 'name': 'يوسف', 'reason': 'no_structure'},
      ],
      'totals': {'net_salary': 14500 - cut},
    });
  }

  @override
  Future<PayrollRun> getRun(int id) async => _run;

  @override
  Future<PayrollRun> editLine(
    int runId,
    int lineId, {
    required List<PayrollLabelledAmount> additions,
    required List<PayrollLabelledAmount> deductions,
    List<int>? keptBonuses,
    String? notes,
  }) async {
    if (refuseEdit case final words?) {
      throw PayrollApiException(words, statusCode: 409);
    }
    this.deductions = deductions.map((d) => d.toJson()).toList();
    return _run;
  }

  @override
  Future<PayrollRun> addLine(int runId, int employeeId) async {
    added = employeeId;
    return _run;
  }

  @override
  Future<PayrollRun> approve(int runId) async {
    status = 'approved';
    return _run;
  }

  @override
  Future<Map<String, dynamic>> payslip(int lineId) async {
    if (payslipFails) {
      payslipFails = false;
      throw const PayrollApiException('تعذّر الاتصال', statusCode: 503);
    }
    slipsRead.add(lineId);
    return {
      'entry': {'month': 4, 'year': 2041, 'net_salary': 6640.0},
      'employee': {'name': 'مسعد'},
      'breakdown': {
        'earned': {'basic': 7000.0, 'housing': 0.0, 'transport': 0.0},
        'deductions': [
          {'label': 'المعاشات', 'amount': 360.0},
        ],
        if (status == 'paid') ...{
          'paid_by': [
            {'way': 'bank', 'account': 'بنك الرياض', 'amount': 6140.0},
          ],
          'kept_owed': 500.0,
        },
      },
    };
  }

  @override
  Future<List<Map<String, dynamic>>> paymentAccounts() async => typedAccounts
      ? [
          {'id': 1, 'name': 'بنك الرياض', 'type': 'bank', 'is_default': true},
          {'id': 2, 'name': 'الصندوق', 'type': 'cash', 'is_default': true},
          {'id': 3, 'name': 'بنك مؤقت', 'type': 'bank', 'is_default': false},
          {'id': 4, 'name': 'صندوق مؤقت', 'type': 'cash', 'is_default': false},
        ]
      : [
          {'id': 1, 'name': 'بنك الرياض'},
          {'id': 2, 'name': 'الصندوق'},
        ];

  @override
  Future<PayrollRun> pay(
    int runId, {
    required int? bankAccountId,
    required int? cashAccountId,
    required Map<int, ({double bank, double cash})> amountsByLine,
    Map<int, ({int karat, double grams})> goldByLine = const {},
    required String paidDate,
  }) async {
    paidWith = amountsByLine;
    goldWith = goldByLine;
    paidFrom = (bankAccountId, cashAccountId);
    status = 'paid';
    return _run;
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _choose(WidgetTester tester, String key, String item) async {
  await tester.tap(find.byKey(ValueKey(key)));
  await _settle(tester);
  await tester.tap(find.text(item).last);
  await _settle(tester);
}

void main() {
  testWidgets(
    'a run is reviewed, approved whole, then paid by how each is paid',
    (tester) async {
      tester.view.physicalSize = const Size(
        800,
        2000,
      ); // cards: a narrow screen's
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server();
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);

      // the draft: its lines, and who is left out, with why
      expect(find.byKey(const ValueKey('payroll-line-10')), findsOneWidget);
      expect(find.textContaining('لا هيكل راتب له'), findsOneWidget);

      // HR-UX ط1: one put right is added to the draft, not drafted again
      await tester.tap(find.byKey(const ValueKey('payroll-left-out-add-30')));
      await _settle(tester);
      expect(server.added, 30);
      expect(
        find.byKey(const ValueKey('payroll-run-pay')),
        findsNothing,
        reason: 'a draft is approved first',
      );

      // a deduction, with its reason
      await tester.tap(find.byKey(const ValueKey('payroll-line-edit-10')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('deduction-add')));
      await _settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('deduction-label-0')),
        'غياب يوم',
      );
      await tester.enterText(
        find.byKey(const ValueKey('deduction-amount-0')),
        '٢٠٠',
      );
      await _choose(tester, 'deduction-kind-0', 'جزاء');
      await tester.tap(find.byKey(const ValueKey('payroll-line-save')));
      await _settle(tester);
      expect(
        server.deductions,
        [
          {'label': 'غياب يوم', 'amount': 200.0, 'kind': 'penalty'},
        ],
        reason: 'the reckoned contribution is not sent back as keyed',
      );
      expect(find.textContaining('(اشتراك)'), findsOneWidget);
      expect(find.textContaining('حصة المنشأة من الاشتراكات'), findsOneWidget);
      expect(find.textContaining('(مكافأة،'), findsOneWidget);
      expect(find.textContaining('لم تدخل: الدفاتر تقول'), findsOneWidget);
      expect(find.textContaining('تُصرف بما تقوله الدفاتر'), findsOneWidget);
      expect(find.textContaining('مخصص نهاية الخدمة للشهر'), findsOneWidget);
      expect(find.textContaining('لا تاريخ تعيين'), findsOneWidget);
      expect(find.textContaining('غياب يوم'), findsOneWidget);

      // approved whole
      await tester.tap(find.byKey(const ValueKey('payroll-run-approve')));
      await _settle(tester);
      expect(find.textContaining('قيد استحقاق واحد بصافي'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('payroll-run-confirm')));
      await _settle(tester);
      expect(server.status, 'approved');
      expect(
        find.byKey(const ValueKey('payroll-line-edit-10')),
        findsNothing,
        reason: 'approved is kept',
      );

      // paid: not while مبارك has no way to be paid
      await tester.tap(find.byKey(const ValueKey('payroll-run-pay')));
      await _settle(tester);
      await _choose(tester, 'payroll-pay-bank', 'بنك الرياض');
      FilledButton confirm() => tester.widget<FilledButton>(
        find.byKey(const ValueKey('payroll-pay-confirm')),
      );
      expect(confirm().onPressed, isNull, reason: 'none, not some');
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('payroll-pay-method-2')),
          matching: find.text('نقد'),
        ),
      );
      await _settle(tester);
      expect(confirm().onPressed, isNull, reason: 'cash, but from which safe');
      await _choose(tester, 'payroll-pay-cash', 'الصندوق');
      await tester.tap(find.byKey(const ValueKey('payroll-pay-confirm')));
      await _settle(tester);
      expect(server.paidWith, {
        1: (bank: 6800.0, cash: 0.0),
        2: (bank: 0.0, cash: 7500.0),
      });
      expect(server.paidFrom, (1, 2));
      expect(find.textContaining('PAY-2041-04-0001'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('payroll-run-cancel')),
        findsNothing,
        reason: 'a paid run is not cancelled',
      );
    },
  );

  testWidgets(
    'on a wide screen: its stages, its totals, a table whose row opens its line',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(
            api: ApiService(),
            runId: 9,
            service: _Server(),
          ),
        ),
      );
      await _settle(tester);
      expect(find.byKey(const ValueKey('payroll-stage-1')), findsOneWidget);
      expect(
        find.textContaining('المراجعة'),
        findsOneWidget,
        reason: 'a draft is at its review',
      );
      expect(find.byKey(const ValueKey('payroll-run-totals')), findsOneWidget);
      expect(find.byKey(const ValueKey('payroll-lines-table')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('payroll-line-10')),
        findsNothing,
        reason: 'rows, not cards',
      );
      await tester.tap(find.text('مسعد'));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('payroll-line-10')),
        findsOneWidget,
        reason: 'its line in its sheet',
      );
      expect(
        find.byKey(const ValueKey('payroll-line-edit-10')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'in Arabic, each figure stands under its column\'s title, its decimals '
    'aligned (the owner, 2 Nov 2026: «الأرقام ليست بمحاذاة عناوينها»)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          builder: (context, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: PayrollRunScreen(
            api: ApiService(),
            runId: 9,
            service: _Server(),
          ),
        ),
      );
      await _settle(tester);
      // where its letters are drawn -- not its box, which fills the column
      // whichever edge the text keeps to
      double inkRight(String key) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(RichText),
            matchRoot: true,
          ),
        );
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(
            baseOffset: 0,
            extentOffset: paragraph.text.toPlainText().length,
          ),
        );
        final right = boxes.map((b) => b.right).reduce((a, b) => a > b ? a : b);
        return paragraph.localToGlobal(Offset(right, 0)).dx;
      }

      for (final column in ['basic', 'allowances', 'net']) {
        final head = inkRight('payroll-head-$column');
        for (final employee in [10, 20]) {
          final cell = inkRight('payroll-cell-$employee-$column');
          expect(
            (cell - head).abs(),
            lessThan(1),
            reason: '$column of $employee: under its title, not beside it',
          );
        }
      }
    },
  );

  testWidgets(
    'an advance not planned is keyed in the draft, with his consent above '
    'the cap (the owner, 2 Nov 2026)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server();
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-line-edit-10')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('deduction-add')));
      await _settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('deduction-label-0')),
        'سلفة نقدية',
      );
      await tester.enterText(
        find.byKey(const ValueKey('deduction-amount-0')),
        '2000',
      );
      await _choose(tester, 'deduction-kind-0', 'سلفة');
      await tester.tap(find.byKey(const ValueKey('deduction-consent-0')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-line-save')));
      await _settle(tester);
      expect(server.deductions, [
        {
          'label': 'سلفة نقدية',
          'amount': 2000.0,
          'kind': 'advance_keyed',
          'consent': true,
        },
      ]);
    },
  );

  testWidgets(
    'PAY-SPLIT: one paid part by bank part by cash, one keeps it all with the '
    'shop -- what is not paid said as kept owed to him',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server()..status = 'approved';
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-run-pay')));
      await _settle(tester);
      await _choose(tester, 'payroll-pay-bank', 'بنك الرياض');
      await _choose(tester, 'payroll-pay-cash', 'الصندوق');
      Future<void> mode(int id, String word) async {
        await tester.tap(
          find.descendant(
            of: find.byKey(ValueKey('payroll-pay-method-$id')),
            matching: find.text(word),
          ),
        );
        await _settle(tester);
      }

      await mode(1, 'تحويل ونقد');
      await tester.enterText(
        find.byKey(const ValueKey('payroll-pay-bank-amount-1')),
        '5000',
      );
      await tester.enterText(
        find.byKey(const ValueKey('payroll-pay-cash-amount-1')),
        '1000',
      );
      await _settle(tester);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('payroll-pay-kept-1')))
            .data,
        allOf(contains('يبقى في ذمته'), contains('1,000.00')),
      );
      await mode(2, 'يُؤجَّل');
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('payroll-pay-kept-2')))
            .data,
        allOf(contains('يبقى في ذمته'), contains('7,500.00')),
      );
      await tester.tap(find.byKey(const ValueKey('payroll-pay-confirm')));
      await _settle(tester);
      expect(server.paidWith, {
        1: (bank: 5000.0, cash: 1000.0),
        2: (bank: 0.0, cash: 0.0),
      });
    },
  );

  testWidgets(
    'PAY-GOLD: his gold advance taken in riyals at the closing price -- what '
    'he is paid is his net less it, never more grams than he owes',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server()
        ..status = 'approved'
        ..goldOwed = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-run-pay')));
      await _settle(tester);
      await _choose(tester, 'payroll-pay-bank', 'بنك الرياض');
      await _choose(tester, 'payroll-pay-cash', 'الصندوق');
      expect(
        find.byKey(const ValueKey('payroll-pay-gold-2')),
        findsNothing,
        reason: 'he owes no gold',
      );
      String said() => tester
          .widget<Text>(find.byKey(const ValueKey('payroll-pay-gold-said-1')))
          .data!;
      expect(said(), contains('10'), reason: 'what he owes, said');

      await tester.enterText(
        find.byKey(const ValueKey('payroll-pay-gold-1')),
        '11',
      );
      await _settle(tester);
      expect(said(), contains('يزيد على'));
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('payroll-pay-confirm')),
            )
            .onPressed,
        isNull,
        reason: 'not more than he owes',
      );

      await tester.enterText(
        find.byKey(const ValueKey('payroll-pay-gold-1')),
        '4',
      );
      await _settle(tester);
      expect(said(), allOf(contains('1,600.00'), contains('سعر التسكير')));
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('payroll-pay-method-2')),
          matching: find.text('نقد'),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-pay-confirm')));
      await _settle(tester);
      expect(server.paidWith?[1], (
        bank: 5400.0,
        cash: 0.0,
      ), reason: 'his net less the gold taken');
      expect(server.goldWith, {1: (karat: 21, grams: 4.0)});
    },
  );

  testWidgets(
    'a gold account in credit stops nobody\'s pay: an empty field is never '
    'more than he owes (29 Nov 2026: صالح\'s −104.900 g kept «اصرف» grey)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server()
        ..status = 'approved'
        ..goldHeld = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-run-pay')));
      await _settle(tester);
      await _choose(tester, 'payroll-pay-bank', 'بنك الرياض');
      await _choose(tester, 'payroll-pay-cash', 'الصندوق');
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('payroll-pay-method-2')),
          matching: find.text('نقد'),
        ),
      );
      await _settle(tester);
      expect(find.textContaining('يزيد على سلفة الذهب'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('payroll-pay-confirm')));
      await _settle(tester);
      expect(server.paidWith, {
        1: (bank: 7000.0, cash: 0.0),
        2: (bank: 0.0, cash: 7500.0),
      });
      expect(server.goldWith, isEmpty);
    },
  );

  testWidgets(
    'on a wide screen a line\'s sheet shows what was just saved on it, not '
    'what it was opened with (29 Nov 2026)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server();
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('مسعد'));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-line-edit-10')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('deduction-add')));
      await _settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('deduction-label-0')),
        'غياب يوم',
      );
      await tester.enterText(
        find.byKey(const ValueKey('deduction-amount-0')),
        '200',
      );
      await _choose(tester, 'deduction-kind-0', 'جزاء');
      await tester.tap(find.byKey(const ValueKey('payroll-line-save')));
      await _settle(tester);
      final sheet = find.byKey(const ValueKey('payroll-line-10'));
      expect(sheet, findsOneWidget, reason: 'the sheet stays open');
      expect(
        find.descendant(of: sheet, matching: find.textContaining('غياب يوم')),
        findsOneWidget,
        reason: 'the deduction just saved, on the sheet',
      );
      expect(
        find.descendant(of: sheet, matching: find.text('6,800.00')),
        findsOneWidget,
        reason: 'its net as the server says it now',
      );
    },
  );

  testWidgets(
    'a refused edit keeps the dialog and what was typed in it, the refusal '
    'said there (29 Nov 2026)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server()
        ..refuseEdit = 'خصم السلفة 50,000.00 يزيد على غير المجدول من سلفه';
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-line-edit-10')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('deduction-add')));
      await _settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('deduction-label-0')),
        'سلفة نوفمبر',
      );
      await tester.enterText(
        find.byKey(const ValueKey('deduction-amount-0')),
        '50000',
      );
      await _choose(tester, 'deduction-kind-0', 'سلفة');
      await tester.tap(find.byKey(const ValueKey('payroll-line-save')));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('payroll-line-save')),
        findsOneWidget,
        reason: 'the dialog is still open',
      );
      expect(find.text('سلفة نوفمبر'), findsOneWidget, reason: 'kept');
      expect(
        find.byKey(const ValueKey('payroll-line-refused')),
        findsOneWidget,
        reason: 'the refusal said in the dialog',
      );
      expect(find.textContaining('غير المجدول من سلفه'), findsWidgets);

      // put right, it saves and closes
      server.refuseEdit = null;
      await tester.enterText(
        find.byKey(const ValueKey('deduction-amount-0')),
        '500',
      );
      await tester.tap(find.byKey(const ValueKey('payroll-line-save')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('payroll-line-save')), findsNothing);
      expect(server.deductions.single['amount'], 500.0);
    },
  );

  testWidgets(
    'the pay dialog: each list its own safes, each default chosen, what '
    'leaves by each said, and why «اصرف» waits (29 Nov 2026)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server()
        ..status = 'approved'
        ..typedAccounts = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-run-pay')));
      await _settle(tester);
      String why() => tester
          .widget<Text>(find.byKey(const ValueKey('payroll-pay-why')))
          .data!;
      expect(
        why(),
        contains('مبارك'),
        reason: 'the button waits on مبارك, who has no way chosen',
      );

      // the bank list has the banks only, its default chosen
      await tester.tap(find.byKey(const ValueKey('payroll-pay-bank')));
      await _settle(tester);
      expect(find.text('بنك مؤقت'), findsWidgets);
      expect(find.text('صندوق مؤقت'), findsNothing, reason: 'no cash safe');
      await tester.tap(find.text('بنك الرياض').last);
      await _settle(tester);

      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('payroll-pay-method-2')),
          matching: find.text('نقد'),
        ),
      );
      await _settle(tester);
      expect(find.byKey(const ValueKey('payroll-pay-why')), findsNothing);
      final summary = tester
          .widget<Text>(find.byKey(const ValueKey('payroll-pay-summary')))
          .data!;
      expect(summary, allOf(contains('7,000.00'), contains('7,500.00')));
      await tester.tap(find.byKey(const ValueKey('payroll-pay-confirm')));
      await _settle(tester);
      expect(server.paidFrom, (1, 2), reason: 'each default, unchosen');
    },
  );

  testWidgets(
    'on a wide screen a draft\'s row has its own buttons, the table its '
    'total, and no voucher column before there are vouchers (29 Nov 2026)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server();
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      expect(find.byKey(const ValueKey('payroll-head-voucher')), findsNothing);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('payroll-total-net')))
            .data,
        '14,500.00',
        reason: 'the run\'s net, under its column',
      );
      expect(
        find.byKey(const ValueKey('payroll-row-remove-10')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('payroll-row-edit-10')));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('payroll-line-save')),
        findsOneWidget,
        reason: 'straight to its additions and deductions',
      );
      await tester.tap(find.text('إلغاء'));
      await _settle(tester);

      // approved: nothing to edit; paid: its vouchers
      server.status = 'paid';
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(
            key: const ValueKey('paid'),
            api: ApiService(),
            runId: 9,
            service: server,
          ),
        ),
      );
      await _settle(tester);
      expect(find.byKey(const ValueKey('payroll-row-edit-10')), findsNothing);
      expect(
        find.byKey(const ValueKey('payroll-head-voucher')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'a draft line says his advance before it is approved, and the deduction '
    'dialog what may be taken of it (29 Nov 2026)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server()..owesAdvance = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      final card = find.byKey(const ValueKey('payroll-line-10'));
      expect(
        find.descendant(of: card, matching: find.textContaining('56,371.00')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('payroll-line-20')),
          matching: find.textContaining('عليه سلفة'),
        ),
        findsNothing,
        reason: 'one who owes none',
      );
      await tester.tap(find.byKey(const ValueKey('payroll-line-edit-10')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('deduction-add')));
      await _settle(tester);
      await _choose(tester, 'deduction-kind-0', 'سلفة');
      final room = tester
          .widget<Text>(find.byKey(const ValueKey('deduction-room-0')))
          .data!;
      expect(room, allOf(contains('50,371.00'), contains('1,250.00')));
    },
  );

  testWidgets(
    'absence is keyed in days, a day\'s worth said, the riyals the server\'s '
    '(the owner, 29 Nov 2026: «بالأيام»)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server();
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-line-edit-10')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('deduction-add')));
      await _settle(tester);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('deduction-day-0'))).data,
        contains('233.33'),
        reason: 'a day of his month, the server\'s',
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('deduction-amount-0')),
          matching: find.text('الأيام'),
        ),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('deduction-label-0')),
        'غياب',
      );
      await tester.enterText(
        find.byKey(const ValueKey('deduction-amount-0')),
        '٢',
      );
      await tester.tap(find.byKey(const ValueKey('payroll-line-save')));
      await _settle(tester);
      expect(server.deductions, [
        {'label': 'غياب', 'kind': 'absence', 'days': 2.0},
      ], reason: 'the days, not riyals');
    },
  );

  testWidgets(
    'a paid run says its month by name, «صُرف», and what was paid -- not '
    '«الصافي للصرف» (29 Nov 2026, review items 12-14)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server()..status = 'paid';
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      expect(find.textContaining('أبريل'), findsWidgets);
      expect(find.textContaining('4/2041'), findsNothing);
      expect(find.text('صُرف'), findsOneWidget);
      expect(find.text('مصروف'), findsNothing);
      expect(find.text('الصافي المصروف'), findsOneWidget);
      expect(find.text('الصافي للصرف'), findsNothing);
    },
  );

  testWidgets(
    'the approval says what it does, and a missing hire date is said once '
    'for the run, not under each line (29 Nov 2026, items 16-17)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server();
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      final note = find.byKey(const ValueKey('payroll-run-eos-note'));
      expect(note, findsOneWidget);
      expect(
        find.descendant(of: note, matching: find.textContaining('مبارك')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('payroll-line-20')),
          matching: find.textContaining('لا تاريخ تعيين'),
        ),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('payroll-run-approve')));
      await _settle(tester);
      expect(find.text('اعتمد واكتب القيد'), findsOneWidget);
    },
  );

  testWidgets(
    'a line\'s details: a bonus says its month, allowances and bonuses named '
    'so, an installment not said twice (29 Nov 2026, item 10)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server()..installment = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('payroll-line-20')),
          matching: find.textContaining('مارس'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('بدلات ومكافآت'), findsWidgets);
      expect(find.textContaining('خصم من السلف'), findsOneWidget);
      expect(find.textContaining('(قسط سلفة)'), findsNothing);
    },
  );

  testWidgets(
    'on a wide screen a line\'s sheet closes by its own button, its payslip '
    'opens alone, hides empty allowances, and is read again on a failure '
    '(29 Nov 2026, items 10, 11, 26)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server()..payslipFails = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('مسعد'));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-sheet-close')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('payroll-line-10')), findsNothing);

      await tester.tap(find.text('مسعد'));
      await _settle(tester);
      await tester.tap(find.text('القسيمة'));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('payroll-line-10')),
        findsNothing,
        reason: 'the payslip alone, not over the sheet',
      );
      expect(find.text('تعذّر الاتصال'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('payslip-retry')));
      await _settle(tester);
      final slip = find.byType(AlertDialog);
      expect(
        find.descendant(of: slip, matching: find.text('الأساسي')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: slip, matching: find.text('السكن')),
        findsNothing,
        reason: 'none earned',
      );
      expect(
        find.descendant(of: slip, matching: find.text('النقل')),
        findsNothing,
      );
    },
  );

  testWidgets(
    '«المسيرات السابقة»: each run by its month, its net and how many it '
    'pays; a cancelled one without them (29 Nov 2026, items 12, 18)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunsScreen(api: ApiService(), service: _Listed()),
        ),
      );
      await _settle(tester);
      final paid = find.byKey(const ValueKey('payroll-run-11'));
      expect(
        find.descendant(of: paid, matching: find.textContaining('أكتوبر')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: paid, matching: find.textContaining('48,535.00')),
        findsOneWidget,
      );
      expect(find.textContaining('مسير رقم'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('payroll-run-3')),
          matching: find.textContaining('الصافي'),
        ),
        findsNothing,
        reason: 'a cancelled run pays nothing',
      );
    },
  );

  testWidgets(
    'on a phone: the stages in one row, cancelling in the menu -- not beside '
    'the money, the deduction\'s amount wide enough to read, the pay dialog '
    'the screen\'s width (29 Nov 2026, items 19-22)',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server();
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(api: ApiService(), runId: 9, service: server),
        ),
      );
      await _settle(tester);
      expect(tester.takeException(), isNull);
      double top(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
      expect(
        top('payroll-stage-3'),
        top('payroll-stage-0'),
        reason: 'the four stages in one row',
      );
      expect(
        find.byKey(const ValueKey('payroll-run-cancel')),
        findsNothing,
        reason: 'not beside approving',
      );
      await tester.tap(find.byKey(const ValueKey('payroll-run-more')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('payroll-run-cancel')), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);

      await tester.ensureVisible(
        find.byKey(const ValueKey('payroll-line-edit-10')),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-line-edit-10')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('deduction-add')));
      await _settle(tester);
      expect(
        tester.getSize(find.byKey(const ValueKey('deduction-amount-0'))).width,
        greaterThanOrEqualTo(120),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('إلغاء'));
      await _settle(tester);

      server.status = 'approved';
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(
            key: const ValueKey('approved'),
            api: ApiService(),
            runId: 9,
            service: server,
          ),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('payroll-run-pay')));
      await _settle(tester);
      expect(
        tester.getSize(find.byType(AlertDialog)).width,
        greaterThanOrEqualTo(360),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'on a wide screen the main button keeps a reading width, not the screen\'s '
    '(29 Nov 2026, item 27)',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(
            api: ApiService(),
            runId: 9,
            service: _Server(),
          ),
        ),
      );
      await _settle(tester);
      expect(
        tester.getSize(find.byKey(const ValueKey('payroll-run-approve'))).width,
        lessThanOrEqualTo(600),
      );
    },
  );

  testWidgets(
    'a paid run: its payslip says how it was paid, and all its payslips print '
    'as one (the owner, 29 Nov 2026)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final server = _Server()..status = 'paid';
      String? printedName;
      List<int>? printed;
      await tester.pumpWidget(
        MaterialApp(
          theme: LightTheme.theme,
          home: PayrollRunScreen(
            api: ApiService(),
            runId: 9,
            service: server,
            printer: (name, build) async {
              printedName = name;
              printed = await build();
            },
          ),
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('القسيمة').first);
      await _settle(tester);
      final slip = find.byKey(const ValueKey('payslip-paid-by'));
      expect(slip, findsOneWidget);
      expect(
        find.descendant(of: slip, matching: find.textContaining('بنك الرياض')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: slip, matching: find.textContaining('في ذمته')),
        findsOneWidget,
      );
      await tester.tap(find.text('إغلاق'));
      await _settle(tester);

      server.slipsRead.clear();
      await tester.tap(find.byKey(const ValueKey('payroll-print-all')));
      await tester.runAsync(() async {
        for (var i = 0; i < 50 && printed == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      });
      await _settle(tester);
      expect(server.slipsRead, [1, 2], reason: 'each line\'s payslip');
      expect(printedName, contains('2041'));
      expect(String.fromCharCodes(printed!.take(4)), '%PDF');
    },
  );
}

class _Listed extends PayrollService {
  _Listed() : super(ApiService());

  @override
  Future<List<PayrollRunSummary>> listRuns() async => [
    PayrollRunSummary.fromJson({
      'id': 11,
      'month': 10,
      'year': 2026,
      'status': 'paid',
      'net_salary': 48535.0,
      'line_count': 5,
    }),
    PayrollRunSummary.fromJson({
      'id': 3,
      'month': 10,
      'year': 2026,
      'status': 'cancelled',
      'net_salary': 45000.0,
      'line_count': 5,
    }),
  ];
}
