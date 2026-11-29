import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/pdf/payslip_pdf_builder.dart';
import 'package:frontend/utils/payslip_words.dart';

/// HR-UX ر3: the payslip on paper -- what the server says, laid out.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a payslip is a PDF of its lines', () async {
    final bytes = await buildPayslipPdf({
      'entry': {
        'month': 10,
        'year': 2026,
        'basic_salary': 5185.19,
        'net_salary': 7000.0,
        'voucher': {'voucher_number': 'PAY-2026-10-0002'},
      },
      'employee': {
        'name': 'مسعد المهري',
        'employee_code': 'EMP-2026-0002',
        'payment_method': 'bank',
        'iban': 'SA0380000000608010167519',
      },
      'breakdown': {
        'earned': {
          'basic': 5185.19,
          'housing': 1296.30,
          'transport': 518.51,
          'other_allowances': 0,
        },
        'days': 30,
        'divisor': 30,
        'whole_month': true,
        'additions': <dynamic>[],
        'bonuses': <dynamic>[],
        'deductions': [
          {'kind': 'absence', 'label': 'غياب يوم', 'amount': 200.0},
        ],
      },
    });
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    expect(bytes.length, greaterThan(1000));
  });

  test('how a payslip was paid, said: each way and its account, the gold '
      'taken, what stayed owed (the owner, 29 Nov 2026)', () {
    final rows = paidWays({
      'paid_by': [
        {'way': 'bank', 'account': 'بنك الرياض', 'amount': 5000.0},
        {'way': 'cash', 'account': 'الصندوق', 'amount': 2100.0},
      ],
      'gold_deduction': {'karat': 21, 'grams': 4.0, 'amount': 1600.0},
      'kept_owed': 500.0,
    }, isAr: true);
    expect(rows.map((r) => r.$2), [5000.0, 2100.0, 1600.0, 500.0]);
    expect(rows[0].$1, allOf(contains('تحويل'), contains('بنك الرياض')));
    expect(rows[1].$1, allOf(contains('نقد'), contains('الصندوق')));
    expect(rows[2].$1, contains('ذهب'));
    expect(rows[3].$1, contains('في ذمته'));
    expect(paidWays(null, isAr: true), isEmpty, reason: 'before it is paid');
  });

  test('a paid run\'s payslips are one PDF, a page each', () async {
    Map<String, dynamic> slip(String name) => {
      'entry': {'month': 10, 'year': 2026, 'net_salary': 7000.0},
      'employee': {'name': name, 'employee_code': 'EMP'},
      'breakdown': {
        'earned': {'basic': 7000.0, 'housing': 0.0, 'transport': 0.0},
        'bonuses': [
          {
            'label': 'الهدف الشهري',
            'amount': 300.0,
            'period_start': '2026-09-01',
            'period_end': '2026-09-30',
          },
        ],
        'paid_by': [
          {'way': 'bank', 'account': 'بنك الرياض', 'amount': 7000.0},
        ],
      },
    };
    final one = await buildPayslipsPdf([slip('مسعد')]);
    final two = await buildPayslipsPdf([slip('مسعد'), slip('مبارك')]);
    expect(String.fromCharCodes(two.take(4)), '%PDF');
    expect(two.length, greaterThan(one.length), reason: 'a page each');
  });
}
