"""The system template's chart (ADR-110; the owner, 4 Dec 2026: «اعتمد») -- and our move to it from 2026.

One source for two paths: a new shop's setup reads the chart; our move to 2027
reads it and the translation from 2026's chart beside it. This file holds both
as data and writes them:

    python tools/chart/template_2027.py
      -> backend/templates/system/chart.json           (the product's chart)
      -> backend/templates/transition/2026-2027.json   (our 2026 accounts' destinations)

Each account: its 2027 number, name, and
- TWIN: it has a weight twin numbered 7 + its number (only where gold can be:
  ADR-110 law 2); WEIGHT_ONLY: the twin alone, no cash account (a gold safe's
  parent); otherwise cash only;
- roles: the roles on it; twin_roles: the roles on its twin (a WEIGHT role);
- old: the 2026 accounts it receives (their twins follow by the twin rule);
- parties: the 2026 accounts whose parties' and safes' own accounts come under
  it, where that parent's destination is a group (a party's parent has 5
  digits) -- otherwise a party follows its parent's destination;
- made: the 2026 accounts made again under it as the code makes them (a payment
  method's pending commission VAT): not the product's, ours.

The laws (tests/test_template_chart_laws.py) hold the file: fixed lengths
1/2/3/5 and a party's 10, a child's number beginning with its parent's, every
live role on an account of its placement, no twin where no gold can be, every
root the code reads receiving exactly what it read in 2026, and every 2026
account given a destination or a reason it does not move.
"""
from __future__ import annotations

import json
import os

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
CHART = os.path.join(ROOT, 'templates', 'system', 'chart.json')
TRANSITION = os.path.join(ROOT, 'templates', 'transition', '2026-2027.json')

TWIN, WEIGHT_ONLY, CASH = 'twin', 'weight_only', 'cash'
PARTY_DIGITS = 5           # a party's account: its parent's 5 digits + 5 (99,999 a parent)


def A(number, name, *children, gold=CASH, roles=(), twin_roles=(), old=(), parties=(), made=(), note=None):
    return {'number': number, 'name': name, 'gold': gold, 'roles': list(roles), 'twin_roles': list(twin_roles),
            'old': list(old), 'parties': list(parties), 'made': list(made), 'note': note,
            'children': list(children)}


TREE = (
    A('1', 'الأصول',
      A('11', 'الأصول المتداولة',
        A('111', 'النقدية والبنوك',
          A('11101', 'الصناديق والعُهد النقدية', roles=['cash_root', 'employee_cash_custody_parent'],
            old=['1100', '1100001'], note='تحته كل صندوق نقدي وكل عهدة نقدية لموظف (دفتر فرعي)'),
          A('11102', 'البنوك', old=['1110'], note='تحته كل حساب بنكي (دفتر فرعي)'),
          old=['110']),
        A('113', 'مستحقات التحصيل',
          A('11301', 'وسائل الدفع تحت التحصيل', old=['1500'], note='تحته كل وسيلة (مدى، فيزا، تمارا، تابي…)'),
          old=['150']),
        A('114', 'العملاء',
          A('11401', 'حسابات العملاء', gold=TWIN, roles=['customer_accounts_parent', 'customers'], old=['1200']),
          gold=TWIN, roles=['customer_receivables_root'], old=['120']),
        A('115', 'ذمم مدينة أخرى',
          A('11501', 'حسابات الموظفين الشخصية والسلف', gold=TWIN, roles=['employee_personal_parent'], old=['1700']),
          A('11502', 'ذمم مدينة متنوعة', gold=TWIN, old=['1730']),
          A('11503', 'حسابات الشركاء', gold=TWIN, old=['1740']),
          A('11504', 'جسر إقفال الوزن', gold=TWIN, roles=['weight_closing_bridge'], old=['1710']),
          A('11505', 'وسيط تسوية الذهب', gold=TWIN, old=['1720']),
          gold=TWIN, old=['170']),
        A('116', 'المخزون',
          A('11601', 'الذهب المعروض للبيع', gold=TWIN, roles=['gold_inventory_new'], old=['1300'], parties=['130'],
            note='خزينة المعرض الذهبية تحت توأمه'),
          A('11602', 'الذهب الكسر', gold=TWIN, roles=['gold_inventory_scrap'], twin_roles=['employee_gold_custody_parent'],
            old=['1310', '1310001'],
            note='تحت توأمه خزائن الكسر وعُهد الذهب لدى الموظفين: العهدة كسر (COST_POOL_OF_LOCATION)، '
                 'وتكلفة الذهب وتقرير المخزون يقرآنها تحته كما في 2026 (الاستثناء SCRAP-TWIN-GROUP-1)'),
          A('11604', 'مخزون أجور المصنعية', gold=TWIN, roles=['manufacturing_wage_inventory'], old=['1320']),
          A('11605', 'ذهب مودع لدى المكاتب', gold=TWIN, twin_roles=['office_gold_deposit_parent'], old=['1330']),
          A('11606', 'مخزون غير الذهب', old=['1340'], note='الحلق الطبي والإكسسوار: لا ذهب فيه، فلا توأم'),
          gold=TWIN, roles=['gold_inventory_root'], old=['130']),
        A('117', 'الضرائب المدينة',
          A('11701', 'ضريبة المدخلات', roles=['vat_receivable'], old=['1400']),
          A('11702', 'ضريبة عمولات وسائل الدفع', roles=['commission_vat'], old=['1410']),
          old=['140'], made=['1420', '1430'],
          note='تحته حساب انتظار ضريبة العمولة لكل وسيلة تُصدر فاتورة ضريبية، يُنشأ عند ضبطها (ADR-101)'),
        A('118', 'المدفوعات المقدّمة',
          A('11801', 'مصروفات مقدّمة', roles=['prepaid_expenses'], old=['180']),
          A('11802', 'زكاة مدفوعة مقدّمًا', old=['190'])),
        gold=TWIN, old=['11']),
      gold=TWIN, roles=['assets_root'], old=['1']),

    A('2', 'الخصوم',
      A('21', 'الموردون',
        A('211', 'موردو الذهب',
          A('21101', 'حسابات الموردين', gold=TWIN, roles=['supplier_accounts_parent', 'suppliers'], old=['2100']),
          A('21102', 'حسابات مكاتب التسكير', gold=TWIN, roles=['office_accounts_parent'],
            note='المكاتب تُفصل عن الموردين تحت جذر موردي الذهب نفسه، فيبقى ذهبها في وعاء الكسر (ADR-110 §2)'),
          gold=TWIN, roles=['worked_gold_suppliers_root'], old=['210']),
        A('212', 'تحويل أعيرة الموردين',
          A('21201', 'تحويل أعيرة الموردين', gold=TWIN, twin_roles=['supplier_karat_conversion'], old=['290']),
          gold=TWIN),
        gold=TWIN, roles=['supplier_payables_root'], old=['21']),
      A('22', 'الضرائب والزكاة',
        A('221', 'الضرائب والزكاة المستحقة',
          A('22101', 'ضريبة المخرجات', roles=['vat_payable'], old=['2300']),
          A('22102', 'صافي الضريبة المستحقة للهيئة', roles=['vat_settlement'], old=['2301']),
          A('22103', 'الزكاة المستحقة', old=['235']),
          roles=['vat_settlement_parent'], old=['230']),
        old=['23']),
      A('23', 'مستحقات الموظفين',
        A('231', 'مستحقات الموظفين',
          A('23101', 'الرواتب المستحقة', roles=['employee_salary_payable_parent'], old=['2400']),
          A('23102', 'العمولات المستحقة', roles=['employee_commission_payable_parent'], old=['2410']),
          A('23103', 'المكافآت المستحقة', roles=['employee_bonus_payable_parent'], old=['2310']),
          A('23104', 'التأمينات الاجتماعية المستحقة', roles=['gosi_payable'], old=['270']),
          A('23105', 'الجزاءات المستحقة', roles=['payroll_penalties_payable'], old=['280']),
          A('23106', 'مخصص مكافأة نهاية الخدمة', roles=['employee_eos_payable_parent'], old=['2420', '2320']),
          old=['240']),
        old=['24']),
      A('24', 'المصروفات المستحقة',
        A('241', 'المصروفات المستحقة',
          A('24101', 'مصروفات مستحقة', roles=['accrued_expenses'], old=['26']))),
      A('25', 'أرصدة دائنة متنوعة',
        A('251', 'أرصدة دائنة متنوعة',
          A('25101', 'أرصدة دائنة متنوعة', old=['250'])),
        old=['25']),
      A('26', 'موردو المصروفات والخدمات',
        A('261', 'موردو المصروفات والخدمات',
          A('26101', 'حسابات موردي المصروفات', note='ADR-110 §4: خارج جذر الموردين، لا ذهب'))),
      gold=TWIN, roles=['liabilities_root'], old=['2']),

    A('3', 'حقوق الملكية',
      A('31', 'رأس المال',
        A('311', 'رأس المال',
          A('31101', 'رأس المال', gold=TWIN, old=['310']),
          gold=TWIN),
        gold=TWIN, old=['31']),
      A('32', 'الأرباح المحتجزة',
        A('321', 'الأرباح المحتجزة',
          A('32101', 'أرصدة افتتاحية وأرباح مبقاة', gold=TWIN, roles=['opening_balance_equity'],
            old=['32', '370', '340', '360']),
          gold=TWIN),
        gold=TWIN),
      A('33', 'فروقات تقييم الذهب',
        A('331', 'فروقات تقييم الذهب',
          A('33101', 'فروقات تقييم الذهب', gold=TWIN, roles=['valuation_equity'], old=['33']),
          gold=TWIN),
        gold=TWIN),
      gold=TWIN, roles=['equity_root'], old=['3']),

    A('4', 'الإيرادات',
      A('41', 'إيرادات النشاط',
        A('411', 'المبيعات',
          A('41101', 'مبيعات ذهب جديد', gold=TWIN, roles=['revenue', 'sales_gold_new'], old=['400']),
          A('41102', 'مبيعات ذهب كسر', gold=TWIN, roles=['sales_gold_scrap'], old=['401']),
          A('41103', 'مبيعات الأحجار', gold=TWIN, roles=['stones_sales'], old=['480']),
          A('41104', 'مردودات المبيعات', gold=TWIN, roles=['sales_returns'], old=['420']),
          gold=TWIN),
        A('412', 'خصومات الموردين',
          A('41201', 'خصم أجور', gold=TWIN, old=['4100']),
          A('41202', 'خصم السداد بعيار أعلى', gold=TWIN, roles=['karat_diff_revenue'], old=['4110']),
          A('41203', 'ربح تسوية الموردين', gold=TWIN,
            roles=['supplier_settlement_income', 'supplier_weight_settlement_income'], old=['4120']),
          gold=TWIN, old=['410']),
        A('413', 'مكاسب الذهب',
          A('41301', 'أحجار وفصوص التجديد', gold=TWIN, twin_roles=['renewal_stones_revenue'], old=['430']),
          A('41302', 'مكسب تصحيح العيار', gold=TWIN, twin_roles=['karat_correction_gain'], old=['460']),
          gold=TWIN),
        gold=TWIN, roles=['operating_revenue_root'], old=['41']),
      A('42', 'إيرادات أخرى',
        A('421', 'إيرادات أخرى',
          A('42101', 'فائض أجور المصنعية', gold=TWIN, old=['440']),
          A('42102', 'زيادة الجرد', gold=TWIN, roles=['inventory_count_surplus'], old=['450']),
          A('42103', 'ضريبة مستردة من الهيئة', gold=TWIN, old=['470']),
          gold=TWIN),
        gold=TWIN, old=['42']),
      gold=TWIN, roles=['revenue_root'], old=['4']),

    A('5', 'المصروفات',
      A('51', 'تكلفة المبيعات',
        A('511', 'تكلفة المبيعات',
          A('51101', 'مصروف أجور المصنعية', gold=TWIN, roles=['manufacturing_wage'], old=['510']),
          A('51102', 'تكلفة مبيعات الذهب', gold=TWIN, roles=['gold_cost_of_sales'],
            twin_roles=['gold_cost_of_sales_weight'], old=['521']),
          gold=TWIN),
        A('512', 'المشتريات من العملاء',
          A('51201', 'مشتريات ذهب جديد من العملاء', gold=TWIN, roles=['purchases_gold_new', 'purchases_gold'],
            old=['511']),
          A('51202', 'مشتريات ذهب كسر من العملاء', gold=TWIN, roles=['purchases_gold_scrap'], old=['512']),
          A('51203', 'مردودات المشتريات', gold=TWIN, roles=['purchase_returns'], old=['513']),
          gold=TWIN),
        gold=TWIN, roles=['cost_of_sales_root'], old=['51']),
      A('52', 'المصاريف التشغيلية',
        A('521', 'مصاريف الذهب والتصنيع',
          A('52101', 'أجور صياغة', gold=TWIN, old=['5200']),
          A('52102', 'صيانة وإصلاح الذهب', gold=TWIN, old=['5210']),
          A('52103', 'عجز الجرد والفقد', gold=TWIN, roles=['inventory_count_shortage'],
            twin_roles=['melting_stones_expense'], old=['5220']),
          A('52104', 'معايرة الذهب', gold=TWIN, old=['5230']),
          A('52105', 'رسوم السداد بعيار أقل', gold=TWIN, roles=['karat_diff_expense'], old=['5240']),
          A('52106', 'خسارة تسوية الموردين', gold=TWIN,
            roles=['supplier_settlement_expense', 'supplier_weight_settlement_expense'], old=['5250']),
          A('52107', 'فقد تصحيح العيار', gold=TWIN, twin_roles=['karat_correction_loss'], old=['5260']),
          gold=TWIN, old=['520']),
        A('522', 'مصاريف البيع',
          A('52201', 'العلب والتغليف', gold=TWIN, old=['5300']),
          A('52202', 'رسوم وسائل الدفع', gold=TWIN, roles=['commission'], old=['5320']),
          gold=TWIN, old=['530']),
        A('523', 'المصاريف الإدارية والعمومية',
          A('52301', 'إيجار المعرض', gold=TWIN, old=['5400']),
          A('52302', 'المكافآت والعمولات', gold=TWIN, roles=['bonus_expense'], old=['5401']),
          A('52303', 'ضريبة غير مستردة', gold=TWIN, roles=['vat_non_recoverable'], old=['5402']),
          A('52304', 'مكافأة نهاية الخدمة', gold=TWIN, roles=['eos_expense'], old=['5403']),
          A('52305', 'سكن العمال', gold=TWIN, old=['5404']),
          A('52306', 'ضريبة مدخلات مستردة من الإقرار', gold=TWIN, old=['5405']),
          A('52307', 'نقل وتوفير البضائع', gold=TWIN, old=['5406']),
          A('52308', 'رواتب الموظفين', gold=TWIN, roles=['salary_expense'], old=['5410']),
          A('52309', 'الكهرباء والهاتف والإنترنت', gold=TWIN, old=['5420']),
          A('52310', 'الضيافة', gold=TWIN, old=['5430']),
          A('52311', 'الرسوم الحكومية والتراخيص', gold=TWIN, old=['5440', '5440001']),
          A('52312', 'رسوم الإقامات ورخص العمل', gold=TWIN, old=['5440000']),
          A('52313', 'النظافة', gold=TWIN, old=['5450']),
          A('52314', 'مصاريف متنوعة', gold=TWIN, old=['5460']),
          A('52315', 'رواتب الإدارة والمحاسبة', gold=TWIN, old=['5470']),
          A('52316', 'التأمينات الاجتماعية', gold=TWIN, roles=['gosi_expense'], old=['5480']),
          A('52317', 'الصيانة والتجهيزات', gold=TWIN, old=['5490']),
          gold=TWIN, roles=['vat_non_recoverable_parent'], old=['540']),
        gold=TWIN, roles=['operating_expenses_root'], old=['52']),
      A('59', 'الزكاة',
        A('591', 'الزكاة',
          A('59101', 'مصروف الزكاة', gold=TWIN, old=['590']),
          gold=TWIN),
        gold=TWIN, old=['59']),
      gold=TWIN, roles=['expenses_root'], old=['5']),
)

# 2026 accounts that do not move, each with its reason (ADR-110 law 6; §3). A balance on any of
# them at the close refuses the move until it is settled or given a destination.
NOT_CARRIED = {
    '1310000': 'الجانب المالي لخزينة الكسر الرئيسية: لا نقد في خزينة كسر؛ تنتقل الخزينة بحسابها الوزني',
    '1310002': 'الجانب المالي لخزينة كسر ثانية: لا نقد في خزينة كسر؛ تنتقل الخزينة بحسابها الوزني',
    '34': 'مجموعة «تسويات وفروقات»: تصحيحات 2026، رصيد 340 إلى 32101',
    '550': 'نقل وتوفير البضاعة (تحت تكلفة المبيعات): لم يُقيَّد عليه قط؛ النقل في 52307',
    '71000': 'أرصدة ذهب العملاء (وزني بلا مالي): لم يُستعمل قط',
    '71100000': 'توأم الصندوق الرئيسي: الصندوق لا يحمل ذهبًا (ADR-091)؛ سطراه في 17 فبراير صافيهما صفر',
    '71600': 'دفتر التعامل الوزني: أسطره الثمانية (يونيو–يوليو) صافيها صفر، وماليه لم يُستعمل',
    '72300000': 'حساب وزني موقوف تحت توأم ضريبة المخرجات: لا سطر عليه، ولا ذهب في الضريبة',
    '160': 'دفتر التعامل: مجموعة فارغة لم تُستعمل',
    '1600': 'دفتر التعامل النقدي: لم يُستعمل قط',
    '220': 'موردو الذهب الخام ـ صافي: لم يُستعمل قط',
    '2200': 'مكرر 2100 بالاسم، لم يُستعمل قط',
    '2210': 'مكرر ضريبة المخرجات، موقوف',
    '260': 'ذمم الشركاء: لم يُستعمل قط',
    '320': 'رأس المال نقدًا: لم يُستعمل قط',
    '330': 'رأس المال أجور مصنعية: لم يُستعمل قط',
    '350': 'بدون اسم: لم يُستعمل قط',
    '5310': 'عمولات مبيعات: لم يُستعمل قط (العمولات في المكافآت والعمولات)',
}


def walk(nodes=TREE, parent=None):
    for n in nodes:
        yield n, parent
        yield from walk(n['children'], n)


def chart() -> dict:
    accounts = []
    for n, parent in walk():
        accounts.append({'number': n['number'], 'name': n['name'], 'parent': parent['number'] if parent else None,
                         'gold': n['gold'], 'roles': n['roles'], 'twin_roles': n['twin_roles'], 'note': n['note'],
                         'group': bool(n['children'])})
    return {'version': 'ADR-110', 'lengths': [1, 2, 3, 5], 'party_digits': PARTY_DIGITS,
            'twin_prefix': '7', 'accounts': accounts}


def transition() -> dict:
    to, parties, made = {}, {}, {}
    for n, _ in walk():
        for old in n['made']:
            made[old] = n['number']
        for old in n['old']:
            if old in to:
                raise ValueError(f'2026 account {old} given two destinations')
            to[old] = n['number']
        for old in n['parties']:
            parties[old] = n['number']
    return {'version': 'ADR-110', 'to': dict(sorted(to.items())), 'parties_under': dict(sorted(parties.items())),
            'made_under': dict(sorted(made.items())), 'not_carried': dict(sorted(NOT_CARRIED.items()))}


REVIEW = os.path.normpath(os.path.join(ROOT, '..', 'docs', 'chart', 'template-2027.md'))


def review() -> str:
    """The chart as the owner reads it: number, name, twin, roles by their names, what 2026 gives it."""
    import sys
    if ROOT not in sys.path:
        sys.path.insert(0, ROOT)
    from accounting.role_registry import ROLES
    tr = transition()
    gives = {}
    for old, new in tr['to'].items():
        gives.setdefault(new, []).append(old)
    for old, new in tr['parties_under'].items():
        gives.setdefault(new, []).append(f'أطراف {old}')
    for old, new in tr['made_under'].items():
        gives.setdefault(new, []).append(f'{old} يُنشأ تحته')
    out = ['# شجرة 2027 — قالب النظام (ADR-110)', '',
           'مولَّدة من `backend/tools/chart/template_2027.py`؛ تجتاز القوانين ق1–ق3 وق5–ق6 '
           '(`tests/test_template_chart_laws.py`). ⚖ له توأم وزني (7 + رقمه)؛ ⚖ وحده: الوزني فقط.', '',
           '| الرقم | الحساب | ⚖ | الأدوار | من 2026 |', '|---|---|---|---|---|']
    for n, _ in walk():
        depth = {1: 0, 2: 1, 3: 2, 5: 3}[len(n['number'])]
        name = ('\u2003' * depth) + (f"**{n['name']}**" if n['children'] else n['name'])
        twin = {'twin': '⚖', 'weight_only': '⚖ وحده', 'cash': ''}[n['gold']]
        roles = '، '.join([ROLES[r].label for r in n['roles']]
                         + [ROLES[r].label if 'وزني' in ROLES[r].label else ROLES[r].label + ' (وزني)'
                            for r in n['twin_roles']])
        src = '، '.join(gives.get(n['number'], [])) or ('جديد — ' + n['note'] if n['note'] and not n['children'] else '')
        out.append(f"| {n['number']} | {name} | {twin} | {roles} | {src} |")
    out += ['', '## ما لا ينتقل من 2026', '', '| الحساب | السبب |', '|---|---|']
    out += [f'| {k} | {v} |' for k, v in tr['not_carried'].items()]
    out += ['', 'وما لم يُذكر هنا من 2026: كل حساب وزني يتبع حسابه المالي، وكل حساب طرف أو خزينة يتبع أباه.', '']
    return '\n'.join(out)


def write():
    with open(REVIEW, 'w', encoding='utf-8') as fh:
        fh.write(review())
    print(REVIEW)
    for path, data in ((CHART, chart()), (TRANSITION, transition())):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w', encoding='utf-8') as fh:
            json.dump(data, fh, ensure_ascii=False, indent=1)
            fh.write('\n')
        print(path)


if __name__ == '__main__':
    write()
