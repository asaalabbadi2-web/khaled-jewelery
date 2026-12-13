"""A sale's return refunded by card is money out of the clearing box -- never a payment to collect.

INCIDENT, 13 Dec 2026 (production backup 22:24): sale 4247 paid 1,000 by Mada,
its return 4248 refunded 1,000 by Mada, the sale entered again as 4249 and
paid 1,000 by Mada. The books were right: Mada's account 1500000 held 15,900.
The clearing settlement read every payment of the method as money the bank
would bring -- the refund too: it listed «1,000» three times and waited for
17,900; the commission was taken on 17,900 (143.20 for 127.20). The scheduler
refused (the account held less than the deposit) until the next day's sales
passed 2,000 -- then it would have put 2,000 into the bank that never came.
The owner: «ظهرت في تسوية المقاصة مكرره ٣ مرات».

The law (services/payment_method_policy): a clearing method is a sale's and a
sale's return's only; a sale takes the money in, its return gives it back
through the processor. So a return's payment counts AGAINST its day's deposit,
in every reader of the clearing box:
  - the open payments the scheduler and the overdue alarm read;
  - the deposits by day (a day the refunds outweigh joins the next deposit);
  - the commission: a refund gives back the part the method's settings say is
    refunded (`commission_refundable_rate`, ADR-100) -- none unless set;
  - the due figure and the pending list the screens show;
  - the settlement's lines: a refund settled is a line below zero.

Run:
    python -m pytest tests/test_clearing_refund_is_money_out.py -v
"""
import uuid
from datetime import date, datetime

import pytest

from clearing_settlement_scheduler import method_dues, method_open_payments, settlement_charge
from models import Invoice, InvoicePayment, SettlementLine, Voucher, db
from tests.test_clearing_settlement_excludes_dead_payments import (  # noqa: F401
    _sale_paid_by,
    app,
    mada,
    rollback_after_each,
)

DAY = datetime(2026, 12, 13, 0, 0, 0)


def _uid():
    return uuid.uuid4().hex[:8]


def _return_refunded_by(pm, amount, *, of, at, voucher_status='approved'):
    """A sale's return and the card refund paid out on it, as the POS records
    one: a payment voucher (PV) and an InvoicePayment of the return."""
    inv = Invoice(invoice_type_id=int(_uid(), 16) % 900000 + 1, invoice_type='مرتجع بيع',
                  original_invoice_id=of.id, date=at, total=amount, status='paid',
                  amount_paid=amount, is_posted=True)
    db.session.add(inv)
    db.session.flush()
    v = Voucher(voucher_number=f'PV-{_uid()}', voucher_type='payment', date=at,
                reference_type='invoice', reference_id=inv.id, status=voucher_status,
                created_by='t', amount_cash=amount, created_at=at)
    db.session.add(v)
    db.session.flush()
    ip = InvoicePayment(invoice_id=inv.id, payment_method_id=pm.id, amount=amount,
                        net_amount=amount, source_voucher_id=v.id, created_at=at)
    db.session.add(ip)
    db.session.flush()
    return inv, ip


@pytest.fixture
def the_13th(app, mada):
    """13 Dec's Mada, in small: 2,500 paid; 1,000 paid, returned, paid again."""
    box, pm = mada
    pm.commission_rate = 0.8
    _, other = _sale_paid_by(pm, 2500.0, at=DAY.replace(hour=14, minute=44))
    wrong, first = _sale_paid_by(pm, 1000.0, at=DAY.replace(hour=17, minute=44))
    _, refund = _return_refunded_by(pm, 1000.0, of=wrong, at=DAY.replace(hour=17, minute=48))
    _, again = _sale_paid_by(pm, 1000.0, at=DAY.replace(hour=18, minute=2))
    db.session.flush()
    return box, pm, {'other': other, 'first': first, 'refund': refund, 'again': again}


def test_the_refund_is_an_open_payment_below_zero(the_13th):
    box, pm, ips = the_13th
    open_ = {ip_id: amount for ip_id, _day, amount in method_open_payments(pm)}
    assert open_[ips['refund'].id] == -1000.0, 'a refund is money out, not a payment to collect'
    assert round(sum(open_.values()), 2) == 3500.0


def test_the_days_deposit_is_what_the_bank_brings(the_13th):
    box, pm, ips = the_13th
    dues = method_dues(pm, date(2026, 12, 14))
    assert [d.gross for d in dues] == [3500.0], 'not 5,500: the refund counted once, against its day'
    assert ips['refund'].id in [i for i, _ in dues[0].payments]


def test_the_commission_gives_back_only_the_refundable_part(the_13th):
    box, pm, ips = the_13th
    payments = [(i, a) for i, _d, a in method_open_payments(pm)]
    # Mada as set on production: nothing of a refund's commission comes back
    pm.commission_refundable_rate = 0.0
    assert settlement_charge(pm, payments) == (36.0, 5.4), '0.8% of the 4,500 taken, nothing back'
    # a method that gives its whole rate back on a refund: the commission of the 3,500 the bank brings
    pm.commission_refundable_rate = 0.8
    assert settlement_charge(pm, payments) == (28.0, 4.2)


def test_a_per_order_method_gives_back_its_refundable_part(app, mada):
    """Tabby's settings (ADR-100): 6.99% split 4.99 refundable + 2, and 1.50 an order."""
    box, pm = mada
    pm.commission_rate, pm.commission_fixed_amount = 6.99, 1.5
    pm.commission_refundable_rate, pm.commission_per_order = 4.99, True
    wrong, sale = _sale_paid_by(pm, 1000.0, at=DAY.replace(hour=12))
    _, refund = _return_refunded_by(pm, 1000.0, of=wrong, at=DAY.replace(hour=13))
    sale.commission_rate = refund.commission_rate = 6.99     # each payment keeps its plan's rate
    db.session.flush()
    # the order: 49.90 + 20.00 + 1.50 = 71.40, its VAT 7.49 + 3.00 + 0.23; the refund gives back 49.90 and 7.49
    assert settlement_charge(pm, [(sale.id, 1000.0), (refund.id, -1000.0)]) == (21.5, 3.23)


def test_the_due_figure_and_the_pending_list_read_it_below_zero(the_13th):
    box, pm, ips = the_13th
    # an approved voucher with no entry trips the commit guard (UNPOST-001): every
    # request refused -- the clearing rule reads only a cancelled one
    for ip in ips.values():
        db.session.get(Voucher, ip.source_voucher_id).status = 'pending'
    db.session.flush()
    from tests.test_count_return import _headers_for
    auth_headers = _headers_for('vouchers.create')
    from routes.clearing import clearing_due
    gross, _net = clearing_due(box.id)
    assert gross == 3500.0
    from app import app as flask_app
    resp = flask_app.test_client().get(
        f'/api/clearing/settlements/pending-transactions?clearing_safe_box_id={box.id}', headers=auth_headers)
    assert resp.status_code == 200, resp.get_data(as_text=True)[:300]
    body = resp.get_json()
    rows = {t['invoice_payment_id']: t for t in body['transactions']}
    assert rows[ips['refund'].id]['amount'] == -1000.0 and rows[ips['refund'].id]['refund'] is True
    assert rows[ips['first'].id]['refund'] is False
    assert body['due_amount'] == 3500.0
    assert round(sum(t['amount'] for t in body['transactions']), 2) == 3500.0, 'the screen sums what it shows'


def test_a_settlement_settles_the_refund_with_a_line_below_zero(the_13th):
    box, pm, ips = the_13th
    from allocation_service import AllocationService
    v = Voucher(voucher_number=f'AV-{_uid()}', voucher_type='adjustment', date=DAY,
                reference_type='clearing_settlement', status='approved', created_by='t',
                amount_cash=3500.0, created_at=DAY)
    db.session.add(v)
    db.session.flush()
    ids = [ip.id for ip in ips.values()]
    AllocationService().allocate(voucher=v, invoice_payment_ids=ids, gross_amount=3500.0,
                                 fee_amount=36.0, fee_vat=5.4)
    lines = {sl.invoice_payment_id: sl.amount_settled for sl in SettlementLine.query.filter_by(voucher_id=v.id)}
    assert lines == {ips['other'].id: 2500.0, ips['first'].id: 1000.0, ips['refund'].id: -1000.0,
                     ips['again'].id: 1000.0}
    assert method_open_payments(pm) == [], 'nothing left open -- the refund neither'


def test_a_day_the_refunds_outweigh_joins_the_next_deposit(app, mada):
    """A return refunded on a day with no card sale: the bank takes it from the next deposit."""
    box, pm = mada
    wrong, _ = _sale_paid_by(pm, 1000.0, at=datetime(2026, 12, 10, 12))
    db.session.flush()
    # the 10th settled already: its payment off the open ones
    first_open = method_open_payments(pm)
    assert [a for _i, _d, a in first_open] == [1000.0]
    v = Voucher(voucher_number=f'AV-{_uid()}', voucher_type='adjustment', date=DAY,
                reference_type='clearing_settlement', status='approved', created_by='t',
                amount_cash=1000.0, created_at=DAY)
    db.session.add(v)
    db.session.flush()
    from allocation_service import AllocationService
    AllocationService().allocate(voucher=v, invoice_payment_ids=[first_open[0][0]], gross_amount=1000.0)
    _return_refunded_by(pm, 400.0, of=wrong, at=datetime(2026, 12, 12, 12))   # the 12th: a refund alone
    _sale_paid_by(pm, 900.0, at=datetime(2026, 12, 13, 12))                    # the 13th: a sale
    db.session.flush()
    assert method_dues(pm, date(2026, 12, 12)) == [], 'the 12th alone is no deposit: the bank brings nothing'
    dues = method_dues(pm, date(2026, 12, 20))
    assert [d.gross for d in dues] == [500.0], "the 13th's 900 less the 12th's 400"


def test_only_a_refund_is_ever_below_zero(app, mada):
    """The rehearsal on the 13 Dec copy: Tamara's 711, a sale of 4,050 settled
    4,500 in March, came out open at -450 with the first version -- a payment
    settled past its amount is not open, and never settled again below zero."""
    box, pm = mada
    _, sale = _sale_paid_by(pm, 4050.0, at=datetime(2026, 3, 22, 12))
    _, later = _sale_paid_by(pm, 900.0, at=DAY.replace(hour=12))
    from allocation_service import AllocationService
    v = Voucher(voucher_number=f'AV-{_uid()}', voucher_type='adjustment', date=DAY,
                reference_type='clearing_settlement', status='approved', created_by='t',
                amount_cash=4500.0, created_at=DAY)
    db.session.add(v)
    db.session.flush()
    db.session.add(SettlementLine(voucher_id=v.id, invoice_payment_id=sale.id, amount_settled=4500.0))
    db.session.flush()
    assert [(i, a) for i, _d, a in method_open_payments(pm)] == [(later.id, 900.0)]
    w = Voucher(voucher_number=f'AV-{_uid()}', voucher_type='adjustment', date=DAY,
                reference_type='clearing_settlement', status='approved', created_by='t',
                amount_cash=900.0, created_at=DAY)
    db.session.add(w)
    db.session.flush()
    AllocationService().allocate(voucher=w, invoice_payment_ids=[sale.id, later.id], gross_amount=900.0)
    assert {sl.invoice_payment_id: sl.amount_settled for sl in SettlementLine.query.filter_by(voucher_id=w.id)} \
        == {later.id: 900.0}
