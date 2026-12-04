"""A posted invoice with no posted entry (the owner, 4 Dec 2026: «موافق حسب توصياتك»).

The monthly «gold acquisition reconciliation» compared a month's purchases
with the net of their entries' lines -- and a balanced entry nets to nothing,
so it alerted minus every month's purchases (Nov 2026: −1,721,835.30 «فواتير
بلا قيود مُرحَّلة»), every month, whatever the books held. It is deleted. What
it meant to catch is asked here, the right way: an invoice that counts as
posted while no posted entry books it. On the 4 Dec 2026 copy: purchases
#32 (787,128.39) and #36 (425,867.61), their entries deleted on 9 Feb by the
old delete path while they stayed posted (#36 re-entered as #37), and #511
and #570, their reservation entries deleted on 30 Jul for one manual entry
(JE-2026-04561) that names neither.

An invoice is booked by an entry that names it, or -- a purchase made by an
office reservation's settlement -- by its reservation's entry. A retracted
invoice books nothing, by design (RETRACTED_INVOICE_POSTED asks the other way).

Run:
    python -m pytest tests/test_posted_invoice_without_entry.py -v
"""
import uuid
from datetime import datetime

import pytest

from models import Invoice, JournalEntry, Office, OfficeReservation, db


@pytest.fixture(autouse=True)
def rollback_after_each(app, db_fence):
    yield


def _uid():
    return uuid.uuid4().hex[:8]


def _invoice(*, posted=True, status='unpaid', total=1000.0):
    inv = Invoice(invoice_type_id=int(_uid(), 16) % 900000 + 1, invoice_type='شراء', date=datetime.now(),
                  total=total, status=status, amount_paid=0.0, is_posted=posted)
    db.session.add(inv)
    db.session.flush()
    return inv


def _entry(reference_type, reference_id, *, posted=True, deleted=False):
    je = JournalEntry(entry_number=f'JE-T-{_uid()}', date=datetime.now(), description='اختبار',
                      entry_type='عادي', is_posted=posted, is_draft=False, is_deleted=deleted,
                      reference_type=reference_type, reference_id=reference_id, created_by='t')
    db.session.add(je)
    db.session.flush()
    return je


def _reservation(invoice):
    office = Office(name=f'مكتب {_uid()}', office_code=f'O-{_uid()}')
    db.session.add(office)
    db.session.flush()
    res = OfficeReservation(office_id=office.id, reservation_code=f'RES-{_uid()}', reservation_date=datetime.now(),
                            karat=21, weight_grams=10.0, weight_main_karat=10.0, price_per_gram=300.0, execution_price_per_gram=300.0,
                            total_amount=3000.0, paid_amount=0.0, purchase_invoice_id=invoice.id)
    db.session.add(res)
    db.session.flush()
    return res


def _facts():
    from services.books_invariants import check_posted_invoices_without_entry
    return {f.subject_key: f for f in check_posted_invoices_without_entry()}


def test_a_posted_invoice_whose_entry_was_deleted_is_found():
    inv = _invoice(total=787128.39)
    _entry('invoice', inv.id, deleted=True)
    fact = _facts()[f'invoice:{inv.id}']
    assert fact.metric == pytest.approx(787128.39)
    assert fact.detail['invoice_type'] == 'شراء' and fact.detail['number'] == inv.invoice_type_id


def test_an_invoice_booked_by_its_entry_is_not():
    inv = _invoice()
    _entry('invoice', inv.id)
    assert f'invoice:{inv.id}' not in _facts()


def test_an_unposted_entry_does_not_book_it():
    inv = _invoice()
    _entry('invoice', inv.id, posted=False)
    assert f'invoice:{inv.id}' in _facts()


def test_a_settlement_purchase_is_booked_by_its_reservation():
    inv = _invoice()
    res = _reservation(inv)
    assert f'invoice:{inv.id}' in _facts(), 'no entry yet: found'
    _entry('office_reservation', res.id)
    assert f'invoice:{inv.id}' not in _facts(), 'the reservation entry books it'


@pytest.mark.parametrize('posted,status', [(False, 'unpaid'), (True, 'rejected'), (True, 'cancelled')])
def test_an_unposted_or_retracted_invoice_is_not_asked(posted, status):
    inv = _invoice(posted=posted, status=status)
    assert f'invoice:{inv.id}' not in _facts()


def test_the_kind_is_a_nightly_check_with_its_words():
    from services.books_invariants import CHECKS, KINDS, POSTED_INVOICE_WITHOUT_ENTRY
    from services.finding_kinds import KIND_INFO
    assert POSTED_INVOICE_WITHOUT_ENTRY in KINDS and POSTED_INVOICE_WITHOUT_ENTRY in CHECKS
    assert KIND_INFO[POSTED_INVOICE_WITHOUT_ENTRY]['title_ar']


def test_the_broken_monthly_comparison_is_gone():
    import importlib.util
    import schedulers
    assert importlib.util.find_spec('services.gold_acquisition_reconciliation') is None
    assert importlib.util.find_spec('gold_acquisition_reconciliation_scheduler') is None
    assert 'gold_acquisition_reconciliation' not in schedulers._SCHEDULER_STARTERS
