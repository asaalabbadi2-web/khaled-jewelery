"""A salary paid by its voucher -- one entry or a run's batch (PAYROLL-1 law 5, PAYROLL-2 M2b).

Moved from the mark-paid route as it was, so the run's batch pays by the same
hand: the voucher debits the employee's salary payable by the net and credits
the safe by what leaves it, and his advance by what is deducted from it; it is
born approved and posted (APPROVED-ENTRY-001). Only an approved entry is paid,
its accrual written first if it has none (services/payroll_laws).

Paid part by bank, part by cash, part kept (PAY-SPLIT; the owner, 2 Nov 2026:
«مبلغ ثابت، والباقي بالأخرى» and «أمانة في ذمته، تُصرف لاحقًا»): one voucher
still, a credit for each way money leaves; what is not paid is kept on his
salary payable, owed to him -- said on the line (`kept_owed`), never moved.
Nothing paid at all writes no voucher: the line is kept whole.

His gold advance taken in riyals (PAY-GOLD; the owner, 2 Nov 2026: «أ،ب معا»
and «سعر التسكير الآن»): grams of a karat he owes, no more, at the closing
price on the day paid -- frozen on his line (`gold_deduction`). Booked as the
shop books gold given for riyals, a purchase return (3 Nov 2026; not the
clearing 1720/71720, which holds 2025's opening residue): the voucher credits
513 by the riyals, debits its weight twin 7513 and credits his weight account
by the grams. No VAT: his gold is the scrap box's, bought from people without
it, and a return's VAT is its purchase's (the owner, 3 Nov). The weight close
reads it as a sale. Or he returns it in gold by a weight receipt voucher.
"""
from __future__ import annotations

import json

from models import Account, Employee, Voucher, VoucherAccountLine, db
from services.payroll_laws import PayrollRefused, ensure_accrual


def kept_owed(entry) -> float:
    """What of the line was kept on his salary payable at its payment."""
    try:
        return round(float(json.loads(entry.breakdown or '{}').get('kept_owed') or 0.0), 2)
    except (TypeError, ValueError):
        return 0.0


def settled(entry) -> bool:
    """Paid by its voucher, or kept whole on his salary payable."""
    return bool(entry.voucher_id) or (kept_owed(entry) > 0 and round(kept_owed(entry) - float(entry.net_salary or 0), 2) == 0)


GOLD_TAKEN = ('مرتجع شراء', 'purchase_returns')   # «مردودات مشتريات ذهب» (513 / 7513)


def gold_rates(employee, day) -> dict:
    """Each karat he owes in gold: its closing price per gram on *day* (the
    office's, ADR-048 decision 5) -- what a gram of it is taken at."""
    from pricing.gold_price_service import get_main_karat
    from services.payroll_advances import gold_owed
    from services.weight_position import office_prices
    owed = gold_owed(employee)
    if not owed:
        return {}
    price, _ = office_prices(day)(day)
    main = int(get_main_karat())
    return {key: round(price * int(key.rstrip('k')) / main, 4) for key in owed} if price else {}


def gold_deduction_of(employee, asked, day) -> dict | None:
    """The grams asked of a karat he owes, at its closing price on *day*:
    {'karat', 'grams', 'price', 'amount'} -- or None, none asked."""
    from services.payroll_advances import gold_owed
    if not asked:
        return None
    try:
        karat, grams = int(asked.get('karat')), round(float(asked.get('grams') or 0.0), 3)
    except (TypeError, ValueError, AttributeError):
        raise PayrollRefused('خصم سلفة الذهب: العيار والوزن رقمان') from None
    if grams < 0:
        raise PayrollRefused('خصم سلفة الذهب لا يكون سالبًا')
    if grams == 0:
        return None
    owed = gold_owed(employee).get(f'{karat}k', 0.0)
    if round(grams - owed, 3) > 0:
        raise PayrollRefused(f'خصم {grams:g} جم عيار {karat} يزيد على سلفة الذهب عليه ({owed:g} جم)',
                             'gold_beyond_owed')
    rate = gold_rates(employee, day).get(f'{karat}k')
    if not rate:
        raise PayrollRefused('لا سعر تسكير لهذا اليوم: لا يُخصم الذهب بالريال', 'no_closing_price')
    return {'karat': karat, 'grams': grams, 'price': rate, 'amount': round(grams * rate, 2)}


def _mark_gold(entry, taken: dict | None) -> None:
    breakdown = json.loads(entry.breakdown or '{}')
    if taken:
        breakdown['gold_deduction'] = taken
    else:
        breakdown.pop('gold_deduction', None)
    entry.breakdown = json.dumps(breakdown, ensure_ascii=False)


def _mark_paid_by(entry, ways: list[dict] | None) -> None:
    """Each way his pay left by -- 'bank' or 'cash' (None: one account named
    for the line), the account's name, the amount -- kept on his line for his
    payslip; None, not paid by any (the owner, 29 Nov 2026: «ذكر طريقة الصرف
    في القسيمة»)."""
    breakdown = json.loads(entry.breakdown or '{}')
    if ways:
        breakdown['paid_by'] = ways
    elif 'paid_by' not in breakdown:
        return
    else:
        breakdown.pop('paid_by')
    entry.breakdown = json.dumps(breakdown, ensure_ascii=False)


def _safe_name(account) -> str:
    """The name the pay dialog offered the account by -- its safe's -- else its own."""
    from models import SafeBox
    safe = SafeBox.query.filter_by(account_id=account.id).order_by(SafeBox.id).first()
    return safe.name if safe is not None and safe.name else account.name


def _mark_kept(entry, amount: float) -> None:
    if amount <= 0 and not entry.breakdown:
        return                                       # an entry before the runs keeps its none
    breakdown = json.loads(entry.breakdown or '{}')
    if amount > 0:
        breakdown['kept_owed'] = round(amount, 2)
    else:
        breakdown.pop('kept_owed', None)
    entry.breakdown = json.dumps(breakdown, ensure_ascii=False)


def _gold_lines(voucher, employee, taken: dict) -> None:
    """The riyals to the purchase returns, the grams from his weight account to its twin."""
    from accounting.mappings import AccountNotMapped, require_account
    try:
        returns = db.session.get(Account, require_account(*GOLD_TAKEN))
    except AccountNotMapped as missing:
        raise PayrollRefused(str(missing), 'purchase_returns_not_mapped') from None
    his = db.session.get(Account, employee.account_id) if employee.account_id else None
    if not getattr(returns, 'memo_account_id', None) or not getattr(his, 'memo_account_id', None):
        raise PayrollRefused(f'لا حساب وزني لمردودات المشتريات أو لسلف {employee.name}', 'gold_account_missing')
    words = f"خصم سلفة ذهب {taken['grams']:g} جم عيار {taken['karat']} من راتب {employee.name}"
    for account_id, side, kind, amount, karat in (
            (returns.id, 'credit', 'cash', taken['amount'], None),
            (returns.memo_account_id, 'debit', 'gold', taken['grams'], taken['karat']),
            (his.memo_account_id, 'credit', 'gold', taken['grams'], taken['karat'])):
        db.session.add(VoucherAccountLine(voucher_id=voucher.id, account_id=account_id, line_type=side,
                                          amount_type=kind, amount=amount, karat=karat, description=words))


def pay(entry, *, payment_account_id=None, parts=None, paid_date, advance_deduction=0.0, gold_deduction=None,
        by: str, now) -> None:
    """Paid by its voucher; a paid entry is left as it is. Caller commits.

    `parts`: [(account_id, amount[, way])] -- each way money leaves, 'bank' or
    'cash' where the run says it; absent, the whole (net less the advances)
    from `payment_account_id` (or the mapped cash).
    `gold_deduction`: {'karat', 'grams'} of his gold advance, taken in riyals."""
    if settled(entry):
        return
    ensure_accrual(entry, by=by)
    employee = db.session.get(Employee, entry.employee_id)
    if employee is None:
        raise PayrollRefused('الموظف غير موجود')
    try:
        advance_deduction = float(advance_deduction or 0.0)
    except (TypeError, ValueError):
        raise PayrollRefused('خصم السلفة رقم') from None
    net = float(entry.net_salary or 0.0)
    if advance_deduction < 0:
        raise PayrollRefused('خصم السلفة لا يكون سالبًا')
    if round(advance_deduction - net, 2) > 0:
        raise PayrollRefused('خصم السلفة يزيد على صافي الراتب')
    if round(advance_deduction, 2) > 0 and not employee.account_id:
        raise PayrollRefused(f'لا يمكن خصم السلفة: الموظف «{employee.name}» ليس له حساب سلف مرتبط. '
                             'اربطه من شاشة الموظفين، أو اترك خصم السلفة صفرًا.')
    taken = gold_deduction_of(employee, gold_deduction, paid_date)
    gold_amount = taken['amount'] if taken else 0.0
    if round(advance_deduction + gold_amount - net, 2) > 0:
        raise PayrollRefused(f'خصم سلفة الذهب ({gold_amount:,.2f}) مع سلفته يزيد على صافي راتب {employee.name}',
                             'pay_beyond_net')

    from accounting.mappings import AccountNotMapped, get_account_id_for_mapping
    from accounting.voucher_engine import _append_safe_transactions_for_voucher, post_entry_of_approved_voucher
    from services.employee_accounts import ensure_payable_account
    try:
        salary_account_id = int(ensure_payable_account(employee, 'salary_payable', by=by).id)
    except AccountNotMapped as missing:
        raise PayrollRefused(str(missing)) from None
    payable = round(max(0.0, net - advance_deduction - gold_amount), 2)
    if parts is None:
        if payment_account_id:
            payment_account = db.session.get(Account, int(payment_account_id))
            if payment_account is None:
                raise PayrollRefused(f'حساب الدفع غير موجود (ID: {payment_account_id})')
        else:
            # The cash role, mapped -- the first account whose number began with
            # 100 or whose name held «صندوق» was the scrap box (1310002) on the
            # production copy (CHART-002).
            cash_id = get_account_id_for_mapping('افتراضي', 'cash')
            payment_account = db.session.get(Account, cash_id) if cash_id else None
            if payment_account is None:
                raise PayrollRefused('لا حساب نقدية مربوط (افتراضي / cash) ولا حساب دفع محدد')
        legs = [(payment_account, payable, None)]
    else:
        legs = []
        for account_id, amount, *way in parts:
            try:
                amount = round(float(amount or 0.0), 2)
            except (TypeError, ValueError):
                raise PayrollRefused('مبلغ الصرف رقم') from None
            if amount < 0:
                raise PayrollRefused('مبلغ الصرف لا يكون سالبًا')
            if amount == 0:
                continue
            account = db.session.get(Account, int(account_id)) if account_id else None
            if account is None:
                raise PayrollRefused(f'حساب الصرف غير محدد لمبلغ {amount:,.2f} من راتب {employee.name}')
            legs.append((account, amount, way[0] if way else None))
    paid = round(sum(amount for _, amount, _ in legs), 2)
    if round(paid - payable, 2) > 0:
        raise PayrollRefused(f'ما يُصرف لـ {employee.name} ({paid:,.2f}) يزيد على صافيه ({payable:,.2f})',
                             'pay_beyond_net')
    kept = round(payable - paid, 2)
    if paid == 0 and round(advance_deduction, 2) == 0 and not taken:
        _mark_kept(entry, kept)                      # nothing leaves: kept whole, no voucher
        return

    voucher = Voucher(voucher_number=_next_number(entry), voucher_type='payment', date=paid_date,
                      description=f'صرف راتب {employee.name} - {entry.month}/{entry.year}',
                      status='pending', created_by=by, party_type='other', party_name=employee.name,
                      reference_type='payroll', reference_id=int(entry.id),
                      reference_number=f'{entry.year}-{entry.month:02d}',
                      # its whole, as the vouchers' list reads it (the owner, 2 Nov 2026:
                      # «مبلغ سند صرف الرواتب لا يظهر») -- what left and what was deducted
                      employee_id=int(employee.id), amount_cash=round(paid + advance_deduction + gold_amount, 2))
    db.session.add(voucher)
    db.session.flush()

    for account, amount, _ in legs:
        db.session.add(VoucherAccountLine(voucher_id=voucher.id, account_id=account.id,
                                          line_type='credit', amount_type='cash', amount=amount,
                                          description=f'صرف راتب {employee.name} - {account.name}'))
    db.session.add(VoucherAccountLine(voucher_id=voucher.id, account_id=salary_account_id, line_type='debit',
                                      amount_type='cash', amount=round(paid + advance_deduction + gold_amount, 2),
                                      description=f'راتب {entry.month}/{entry.year}'))
    if round(advance_deduction, 2) > 0:
        db.session.add(VoucherAccountLine(voucher_id=voucher.id, account_id=int(employee.account_id),
                                          line_type='credit', amount_type='cash', amount=advance_deduction,
                                          description=f'خصم سلفة من راتب {employee.name}'))
    if taken:
        _gold_lines(voucher, employee, taken)

    journal_entry = post_entry_of_approved_voucher(voucher, posted_by=by)
    voucher.status = 'approved'
    voucher.approved_at = now
    voucher.approved_by = by
    voucher.journal_entry_id = journal_entry.id
    _append_safe_transactions_for_voucher(voucher, created_by=by)

    entry.voucher_id = voucher.id
    entry.paid_date = paid_date
    entry.status = 'paid'
    _mark_kept(entry, kept)
    _mark_gold(entry, taken)
    _mark_paid_by(entry, [{'way': way, 'account': _safe_name(account), 'amount': amount}
                          for account, amount, way in legs if amount > 0])
    # its bonuses, moved into its net by the run's accrual, are paid by it (PAYROLL-4)
    from models import EmployeeBonus
    for bonus in EmployeeBonus.query.filter_by(payroll_id=entry.id, status='approved'):
        bonus.status, bonus.paid_at, bonus.paid_by = 'paid', now, by
        bonus.payment_reference = voucher.voucher_number


def _next_number(entry) -> str:
    prefix = f'PAY-{entry.year}-{entry.month:02d}'
    latest = (Voucher.query.filter(Voucher.voucher_number.like(f'{prefix}%'))
              .order_by(Voucher.voucher_number.desc()).first())
    try:
        sequence = int(latest.voucher_number.split('-')[-1]) + 1 if latest else 1
    except (ValueError, IndexError):
        sequence = 1
    return f'{prefix}-{sequence:04d}'


def owed_salary(employee) -> float:
    """What his salary payable holds for him in the books (PAY-SPLIT)."""
    from services.employee_accounts import employee_account
    from services.employee_termination import _credit
    account = employee_account(employee, 'salary_payable')
    return _credit(account.id) if account is not None else 0.0


def advance_room(employee, day) -> dict:
    """What of his advance may be taken from what is owed to him: what no plan
    holds of his advance account, and the policy's cap on his salary in force
    (else his latest) -- above it, with his consent (art. 92)."""
    from services.payroll_advances import cap_of, unplanned
    from services.payroll_policy import structure_on
    free = round(max(unplanned(employee), 0.0), 2) if employee.account_id else 0.0
    from models import SalaryStructure
    structure = structure_on(employee.id, day) or (SalaryStructure.query.filter_by(employee_id=employee.id)
                                                   .order_by(SalaryStructure.effective_from.desc()).first())
    try:
        cap = cap_of(structure.gross) if structure is not None else 0.0
    except PayrollRefused:
        cap = 0.0                                        # the cap not set: every deduction needs his consent
    return {'free': free, 'cap': cap}


PAYMENT_SAFE_TYPES = ('cash', 'bank', 'check')   # what «يُصرف من» offers (/payroll/payment-accounts)


def pay_owed(employee, *, amount=0.0, payment_account_id=None, advance=0.0, consent=False,
             paid_date, by: str, now, reason=None):
    """What was kept owed to him, paid -- all or part, by its voucher -- and/or
    taken against his advance, no money leaving (the owner, 2 Nov 2026: «نعم
    ابنه»): never beyond what his salary payable holds; the advance no more
    than what no plan holds, and within the cap unless he consented (art. 92).
    One voucher for both. Caller commits.

    And (the owner, 3 Dec 2026: «لا يكتب سبب ولا تحقق»): its reason, written on the voucher
    (reason_required); paid from a cash or bank safe in use, as the screen offers -- the server took any
    account (payment_account_not_a_safe); never dated ahead (paid_date_in_future)."""
    from accounting.voucher_engine import _append_safe_transactions_for_voucher, post_entry_of_approved_voucher
    from services.employee_accounts import employee_account
    try:
        amount = round(float(amount or 0.0), 2)
        advance = round(float(advance or 0.0), 2)
    except (TypeError, ValueError):
        raise PayrollRefused('المبلغ رقم') from None
    if amount < 0 or advance < 0 or amount + advance <= 0:
        raise PayrollRefused('المبلغ موجب')
    reason = str(reason or '').strip()
    if not reason:
        raise PayrollRefused('اكتب سبب الصرف', 'reason_required')
    if paid_date > now.date():
        raise PayrollRefused('لا يُصرف بتاريخ لم يأتِ بعد', 'paid_date_in_future')
    owed = owed_salary(employee)
    if round(amount + advance, 2) > owed:
        raise PayrollRefused(f'المستحق له في ذمة رواتبه {owed:,.2f}: لا يُصرف ولا يُخصم أكثر منه', 'pay_beyond_owed')
    account = None
    if amount > 0:
        account = db.session.get(Account, int(payment_account_id)) if payment_account_id else None
        if account is None:
            raise PayrollRefused('حساب الصرف مطلوب')
        from models import SafeBox
        if not SafeBox.query.filter(SafeBox.account_id == account.id, SafeBox.is_active.is_(True),
                                    SafeBox.safe_type.in_(PAYMENT_SAFE_TYPES)).first():
            raise PayrollRefused(f'«{account.name}» ليس خزينة نقد أو بنك في الخدمة: يُصرف من خزينة',
                                 'payment_account_not_a_safe')
    if advance > 0:
        if not employee.account_id:
            raise PayrollRefused(f'لا حساب سلف مربوط لـ {employee.name}', 'advance_account_missing')
        room = advance_room(employee, paid_date)
        if advance > room['free']:
            raise PayrollRefused(f'خصم السلفة {advance:,.2f} يزيد على غير المجدول من سلفه ({room["free"]:,.2f})',
                                 'advance_beyond_balance')
        if not consent and advance > room['cap']:
            raise PayrollRefused(f'خصم السلفة يزيد على {room["cap"]:,.2f} (حد السياسة من أجره): '
                                 'يُخصم أقل، أو يُؤشَّر «بموافقة الموظف» (المادة 92)', 'advance_over_cap')
    salary_account = employee_account(employee, 'salary_payable')
    prefix = f'PAYK-{paid_date.year}'
    latest = (Voucher.query.filter(Voucher.voucher_number.like(f'{prefix}-%'))
              .order_by(Voucher.voucher_number.desc()).first())
    try:
        sequence = int(latest.voucher_number.split('-')[-1]) + 1 if latest else 1
    except (ValueError, IndexError):
        sequence = 1
    voucher = Voucher(voucher_number=f'{prefix}-{sequence:04d}', voucher_type='payment', date=paid_date,
                      description=(f'مستحق رواتب {employee.name}: صرف وخصم سلفة' if amount and advance
                                   else (f'خصم سلفة من مستحق رواتب {employee.name}' if advance
                                         else f'صرف مستحق رواتب {employee.name}')) + f' — {reason}',
                      notes=reason,
                      status='pending', created_by=by, party_type='other', party_name=employee.name,
                      reference_type='salary_owed', reference_id=int(employee.id),
                      employee_id=int(employee.id), amount_cash=round(amount + advance, 2))
    db.session.add(voucher)
    db.session.flush()
    if amount > 0:
        db.session.add(VoucherAccountLine(voucher_id=voucher.id, account_id=account.id, line_type='credit',
                                          amount_type='cash', amount=amount,
                                          description=f'صرف مستحق رواتب {employee.name} - {account.name}'))
    if advance > 0:
        db.session.add(VoucherAccountLine(voucher_id=voucher.id, account_id=int(employee.account_id),
                                          line_type='credit', amount_type='cash', amount=advance,
                                          description=f'خصم سلفة من مستحق رواتب {employee.name}'))
    db.session.add(VoucherAccountLine(voucher_id=voucher.id, account_id=salary_account.id, line_type='debit',
                                      amount_type='cash', amount=round(amount + advance, 2),
                                      description='مستحق رواتب لم يُصرف'))
    journal_entry = post_entry_of_approved_voucher(voucher, posted_by=by)
    voucher.status, voucher.approved_at, voucher.approved_by = 'approved', now, by
    voucher.journal_entry_id = journal_entry.id
    _append_safe_transactions_for_voucher(voucher, created_by=by)
    return voucher

