"""Two purchases entered twice, the first retracted (the owner, 4 Dec 2026: «حساب شركة مصاغ سليم في رصيده»).

#32 stood in #52's place and #36 in #37's -- their entries deleted on 9 Feb
2026, left posted, live gold obligations the voucher's picker offered. The
tool retracts the first only where it is proven a duplicate: no posted entry,
its twin posted and booked, the same supplier and gold owed. Nothing else.

Run:
    python -m pytest tests/test_duplicate_purchases_retracted.py -v
"""
import uuid
from datetime import datetime

import pytest

from models import AuditLog, Invoice, InvoiceGoldObligation, JournalEntry, Supplier, db


@pytest.fixture(autouse=True)
def rollback_after_each(app, db_fence):
    yield


def _uid():
    return uuid.uuid4().hex[:6]


@pytest.fixture
def supplier():
    s = Supplier(supplier_code=f'S-{_uid()}', name=f'مورد {_uid()}')
    db.session.add(s)
    db.session.flush()
    return s


def _purchase(supplier, grams, *, booked, total=787128.39):
    inv = Invoice(invoice_type_id=int(_uid(), 16) % 900000 + 1, invoice_type='شراء', supplier_id=supplier.id,
                  date=datetime(2026, 2, 7), total=total, status='unpaid', amount_paid=0.0, is_posted=True)
    db.session.add(inv)
    db.session.flush()
    db.session.add(InvoiceGoldObligation(invoice_id=inv.id, karat=21, weight=grams))
    db.session.add(JournalEntry(entry_number=f'JE-T-{_uid()}', date=inv.date, description='شراء', entry_type='عادي',
                                is_posted=True, is_draft=False, is_deleted=not booked,
                                reference_type='invoice', reference_id=inv.id, created_by='t'))
    db.session.flush()
    return inv


def _retract(pairs, *, dry_run=False):
    from services.repair.duplicate_purchases import retract
    return retract(by='t', now=datetime(2026, 12, 4, 10), dry_run=dry_run, pairs=pairs)


def test_the_duplicate_is_retracted_and_its_twin_untouched(supplier):
    from services.books_invariants import check_posted_invoices_without_entry
    from services.gold_allocation_service import live_obligations_for_supplier
    dup = _purchase(supplier, 1406.17, booked=False)
    twin = _purchase(supplier, 1406.17, booked=True, total=798337.32)
    assert [o.invoice_id for o in live_obligations_for_supplier(supplier.id)] == [dup.id, twin.id]

    out = _retract({dup.id: twin.id})
    assert [r['invoice_id'] for r in out['retracted']] == [dup.id] and not out['skipped']
    db.session.refresh(dup)
    db.session.refresh(twin)
    assert (dup.is_posted, dup.status) == (False, 'rejected')
    assert (twin.is_posted, twin.status) == (True, 'unpaid')
    assert [o.invoice_id for o in live_obligations_for_supplier(supplier.id)] == [twin.id]
    assert f'invoice:{dup.id}' not in {f.subject_key for f in check_posted_invoices_without_entry()}
    audits = AuditLog.query.filter_by(action='duplicate_purchase_retracted', entity_id=dup.id).all()
    assert len(audits) == 1 and f'#{twin.invoice_type_id}' in audits[0].details
    assert InvoiceGoldObligation.query.filter_by(invoice_id=dup.id).count() == 1, 'the fixed record stays'

    again = _retract({dup.id: twin.id})
    assert not again['retracted'] and [d['invoice_id'] for d in again['done']] == [dup.id]


def test_a_dry_run_writes_nothing(supplier):
    dup = _purchase(supplier, 775.3, booked=False)
    twin = _purchase(supplier, 775.3, booked=True)
    out = _retract({dup.id: twin.id}, dry_run=True)
    assert [r['invoice_id'] for r in out['retracted']] == [dup.id]
    db.session.refresh(dup)
    assert (dup.is_posted, dup.status) == (True, 'unpaid')


@pytest.mark.parametrize('case', ['dup_booked', 'twin_unbooked', 'other_gold', 'other_supplier'])
def test_what_is_not_proven_is_said_and_left(supplier, case):
    other = Supplier(supplier_code=f'S-{_uid()}', name=f'مورد {_uid()}')
    db.session.add(other)
    db.session.flush()
    dup = _purchase(supplier, 1406.17, booked=(case == 'dup_booked'))
    twin = _purchase(other if case == 'other_supplier' else supplier,
                     1400.0 if case == 'other_gold' else 1406.17, booked=(case != 'twin_unbooked'))
    out = _retract({dup.id: twin.id})
    assert not out['retracted'] and [s['invoice_id'] for s in out['skipped']] == [dup.id]
    db.session.refresh(dup)
    assert dup.is_posted is True


def test_a_closed_month_does_not_refuse_it_its_deleted_entry_left_as_it_is(supplier):
    """The period lock guards entries: retracting writes none, and the duplicate's
    deleted entry -- in a closed month -- is not touched (refused on the 4 Dec copy
    before: «القيد JE-2026-00004 بتاريخ 2026-02-07 في فترة مقفلة»)."""
    from services import period_lock
    dup = _purchase(supplier, 1406.17, booked=False)
    twin = _purchase(supplier, 1406.17, booked=True)
    deleted = JournalEntry.query.filter_by(reference_type='invoice', reference_id=dup.id).one()
    period_lock.move(datetime(2026, 10, 31).date(), reason='t', by='t', now=datetime(2026, 12, 4))
    db.session.flush()
    out = _retract({dup.id: twin.id})
    assert [r['invoice_id'] for r in out['retracted']] == [dup.id]
    db.session.refresh(deleted)
    assert (deleted.is_posted, deleted.is_draft, deleted.is_deleted) == (True, False, True)
