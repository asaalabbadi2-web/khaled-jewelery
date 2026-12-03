"""A safe row says which voucher wrote it (VOUCHER-CANCEL-SAFE-1; the owner, 3 Dec 2026: «أوافق على إضافة
العمود voucher_id والترحيل», and his six required tests).

safe_box_transaction.ref_id is a voucher's id on the rows a voucher writes and a payment's id on the rows an
invoice writes for its payment; on a new database (2027's, ADR-044) the two coincide from the first day. Whose
row it is is safe_box_transaction.voucher_id: every writer for a voucher fills it, every reader of «this
voucher's rows» reads it, and the migration fills the old rows only where a voucher is proven to have
written them.

Run:
    python -m pytest tests/test_safe_row_voucher.py -v
"""
import importlib.util
import json
import os
import re
from datetime import datetime

import pytest
import sqlalchemy as sa

from app import app
from models import InvoicePayment, JournalEntry, JournalEntryLine, SafeBoxTransaction, Voucher, db
from tests.test_voucher_cancel_reverses_only_its_own import _account, _box, _cancel, _uid, _voucher

BACKEND = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def _migration():
    path = os.path.join(BACKEND, 'alembic', 'versions', '20261203_safe_row_voucher.py')
    spec = importlib.util.spec_from_file_location('safe_row_voucher_migration', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _same_number():
    """A number free as a voucher's id and as a payment's."""
    base = 900000 + int(_uid(), 16) % 90000
    while Voucher.query.get(base) or InvoicePayment.query.get(base):
        base += 1
    return base


def _invoice_payment(number, box, amount, *, source_voucher_id=None):
    """Another invoice's payment numbered *number*, with the payment-keyed row an invoice writes for it."""
    from tests.test_voucher_cancel_reverses_only_its_own import TestTheSafeBoxReversalTakesOnlyItsOwnRows
    ip = TestTheSafeBoxReversalTakesOnlyItsOwnRows()._unrelated_payment_numbered(number, box, amount)
    ip.source_voucher_id = source_voucher_id
    db.session.flush()
    return ip


def _voucher_on(box, amount, *, number=None, direction='in', reference_type='voucher'):
    """A voucher whose entry moves *amount* on *box*'s account, and the row its writer wrote."""
    v = _voucher(amount, voucher_id=number)
    je = JournalEntry(entry_number=f'JE-{_uid()}', date=datetime.now(), description='t',
                      reference_type=reference_type, reference_id=v.id, is_posted=True,
                      posted_at=datetime.now(), posted_by='t', created_by='t')
    db.session.add(je)
    db.session.flush()
    other = _account()                     # the other side is no safe: one row, on *box*
    side = {'cash_debit': amount} if direction == 'in' else {'cash_credit': amount}
    opposite = {'cash_credit': amount} if direction == 'in' else {'cash_debit': amount}
    db.session.add_all([JournalEntryLine(journal_entry_id=je.id, account_id=box.account_id, **side),
                        JournalEntryLine(journal_entry_id=je.id, account_id=other.id, **opposite)])
    v.journal_entry_id = je.id
    db.session.flush()
    return v


def _reversals(voucher_id):
    return sorted((t.direction, t.amount_cash, t.voucher_id) for t in
                  SafeBoxTransaction.query.filter_by(ref_type='voucher_reversal', ref_id=voucher_id))


# 1 -- «سند رقم 5 ودفعة رقم 5»

def test_voucher_n_and_payment_n_cancelling_the_voucher_leaves_the_payment_s_row():
    with app.app_context():
        number = _same_number()
        box = _box()
        ip = _invoice_payment(number, box, 30400.0)
        v = _voucher_on(box, 5000.0, number=number, direction='out')
        db.session.add(SafeBoxTransaction(safe_box_id=box.id, ref_type='voucher', ref_id=v.id, voucher_id=v.id,
                                          direction='out', amount_cash=5000.0, created_by='t'))
        db.session.commit()
        assert v.id == ip.id == number
        v_id = v.id

        assert _cancel(v_id).status_code == 200
        db.session.expire_all()
        assert _reversals(v_id) == [('in', 5000.0, v_id)], 'its own row alone -- not the 30,400 payment'
        assert SafeBoxTransaction.query.filter_by(ref_type='invoice_payment', ref_id=number).count() == 1


# 2 -- «إلغاء السند يعكس حركاته وحدها»

def test_cancelling_reverses_its_rows_alone_each_mirrored_once():
    with app.app_context():
        box, other_box = _box(), _box()
        v = _voucher_on(box, 700.0)
        stranger = _voucher_on(box, 900.0)
        db.session.add_all([
            SafeBoxTransaction(safe_box_id=box.id, ref_type='voucher', ref_id=v.id, voucher_id=v.id,
                               direction='in', amount_cash=700.0, created_by='t'),
            SafeBoxTransaction(safe_box_id=other_box.id, ref_type='voucher', ref_id=v.id, voucher_id=v.id,
                               direction='out', amount_cash=700.0, created_by='t'),
            SafeBoxTransaction(safe_box_id=box.id, ref_type='voucher', ref_id=stranger.id, voucher_id=stranger.id,
                               direction='in', amount_cash=900.0, created_by='t'),
        ])
        db.session.commit()
        v_id, stranger_id = v.id, stranger.id

        assert _cancel(v_id).status_code == 200
        db.session.expire_all()
        assert _reversals(v_id) == [('in', 700.0, v_id), ('out', 700.0, v_id)]
        assert _reversals(stranger_id) == []
        assert _cancel(v_id).status_code in (200, 400, 409)   # again: nothing more
        db.session.expire_all()
        assert _reversals(v_id) == [('in', 700.0, v_id), ('out', 700.0, v_id)]


# 3 -- «منع تكرار كتابة حركة السند يعمل بالعمود الجديد»

def test_the_voucher_s_rows_are_written_once_and_a_payment_sharing_its_number_does_not_stop_them():
    """The engine's guard asked «a row with ref_id = this voucher, of this invoice» -- a payment of the
    same invoice numbered as the voucher stopped the voucher's own rows being written at all."""
    from accounting.voucher_engine import _append_safe_transactions_for_voucher
    with app.app_context():
        number = _same_number()
        box = _box()
        ip = _invoice_payment(number, box, 250.0)
        v = _voucher_on(box, 400.0, number=number)
        v.reference_type, v.reference_id = 'invoice', ip.invoice_id   # the payment's invoice
        db.session.flush()

        first = _append_safe_transactions_for_voucher(v, created_by='t')
        db.session.flush()
        second = _append_safe_transactions_for_voucher(v, created_by='t')
        db.session.flush()

        own = SafeBoxTransaction.query.filter_by(voucher_id=v.id).all()
        assert [(t.direction, t.amount_cash, t.voucher_id) for t in own] == [('in', 400.0, v.id)]
        assert len(first) == 1 and second == []
        db.session.rollback()


# 4 -- «فحص التسويات قبل إلغاء سند الدفعة يعمل بصورة صحيحة»

def test_the_settlement_check_finds_the_payments_its_voucher_wrote_not_a_number_s_namesake():
    from models import SettlementLine
    from settlement_state_service import settlements_holding
    with app.app_context():
        number = _same_number()
        box = _box()
        stranger = _invoice_payment(number, box, 300.0)            # its row keyed by its own number
        v = _voucher_on(box, 120.0, number=number)
        own = _invoice_payment(_same_number(), box, 120.0)
        v.notes = json.dumps({'invoice_payment_id': own.id})     # a voucher names the payment it wrote for
        db.session.flush()
        db.session.add(SafeBoxTransaction(safe_box_id=box.id, ref_type='invoice_payment', ref_id=v.id,
                                          invoice_payment_id=own.id, voucher_id=v.id, direction='in',
                                          amount_cash=120.0, created_by='t'))
        settle_own, settle_stranger = _voucher(120.0), _voucher(300.0)
        db.session.add_all([
            SettlementLine(voucher_id=settle_own.id, invoice_payment_id=own.id, amount_settled=120.0),
            SettlementLine(voucher_id=settle_stranger.id, invoice_payment_id=stranger.id, amount_settled=300.0),
        ])
        db.session.flush()

        assert settlements_holding(v.id) == [settle_own.voucher_number]
        db.session.rollback()


# 5 -- «جميع الكتّاب يملؤون العمود»

_SOURCES = [os.path.join(BACKEND, p) for p in (
    'accounting/voucher_engine.py', 'routes/system.py', 'routes/safe_boxes.py', 'routes/vouchers.py',
)]


def _safe_rows_written(path):
    """Each SafeBoxTransaction(...) call in *path*: its text."""
    text = open(path, encoding='utf-8').read()
    calls = []
    for m in re.finditer(r'SafeBoxTransaction\(', text):
        depth, i = 1, m.end()
        while depth:
            depth += {'(': 1, ')': -1}.get(text[i], 0)
            i += 1
        calls.append(text[m.start():i])
    return calls


def test_every_writer_for_a_voucher_says_which_voucher():
    """A row written for a voucher -- its ref is the voucher's, or its type a voucher's -- names it."""
    import glob
    for_a_voucher = re.compile(r"ref_id=voucher\.id|ref_type='voucher(_reversal)?'")
    missing, seen = [], 0
    for path in sorted(glob.glob(os.path.join(BACKEND, '**', '*.py'), recursive=True)):
        if any(part in path for part in ('/tests/', '/venv/', '/alembic/')):
            continue
        for call in _safe_rows_written(path):
            if for_a_voucher.search(call):
                seen += 1
                if 'voucher_id=' not in call:
                    missing.append(f'{os.path.relpath(path, BACKEND)}: {call[:120]}')
    assert seen >= 7, 'the seven writers for a voucher (engine 2, melting 2, karat 2, reversal 1)'
    assert missing == [], 'a voucher\'s row that does not say whose:\n' + '\n'.join(missing)


def test_the_engine_s_rows_carry_their_voucher():
    from accounting.voucher_engine import _append_safe_transactions_for_voucher
    with app.app_context():
        box = _box()
        v = _voucher_on(box, 60.0)
        v.notes = None
        v.reference_type, v.reference_id = None, None    # no invoice: the row names none
        db.session.flush()
        rows = _append_safe_transactions_for_voucher(v, created_by='t')
        db.session.flush()
        assert rows and all(r.voucher_id == v.id for r in rows)
        db.session.rollback()


# 6 -- «الترحيل قابل لإعادة التشغيل بأمان» -- and fills what is proven alone

def test_the_migration_fills_what_is_proven_alone_and_again_changes_nothing():
    migration = _migration()
    with app.app_context():
        box = _box()
        # proven by its entry
        v = _voucher_on(box, 100.0)
        by_entry = SafeBoxTransaction(safe_box_id=box.id, ref_type='voucher', ref_id=v.id,
                                      direction='in', amount_cash=100.0, created_by='t')
        # a payment row keyed by its own number, its payment naming a voucher of that number: ambiguous
        number = _same_number()
        ip = _invoice_payment(number, box, 55.0)
        same = _voucher_on(box, 55.0, number=number)
        ip.source_voucher_id = same.id
        # a voucher row whose voucher's entry is on another safe, its note naming it: proven by its record
        elsewhere = _box()
        by_note = SafeBoxTransaction(safe_box_id=elsewhere.id, ref_type='voucher', ref_id=v.id,
                                     direction='in', amount_cash=100.0, created_by='t',
                                     notes=f'Voucher {v.voucher_number} - receipt')
        # a voucher row on another safe, nothing naming it: not proven
        bare = SafeBoxTransaction(safe_box_id=elsewhere.id, ref_type='voucher', ref_id=same.id,
                                  direction='out', amount_cash=55.0, created_by='t')
        db.session.add_all([by_entry, by_note, bare])
        db.session.flush()
        payment_row = SafeBoxTransaction.query.filter_by(ref_type='invoice_payment', ref_id=number).one()
        before = {t.id: (t.ref_type, t.ref_id, t.direction, t.amount_cash, t.weight_21k, t.invoice_payment_id)
                  for t in (by_entry, by_note, bare, payment_row)}

        bind = db.session.connection()
        first = migration.prove_voucher_rows(bind)
        second = migration.prove_voucher_rows(bind)
        db.session.expire_all()

        assert first['voucher'] >= 1 and first['voucher_by_its_note'] >= 1
        assert all(n == 0 for n in second.values()), second
        got = {t.id: t.voucher_id for t in SafeBoxTransaction.query.filter(SafeBoxTransaction.id.in_(list(before)))}
        assert got[by_entry.id] == v.id
        assert got[by_note.id] == v.id
        assert got[bare.id] is None, 'nothing proves it: left empty'
        assert got[payment_row.id] is None, 'ambiguous: left empty'
        after = {t.id: (t.ref_type, t.ref_id, t.direction, t.amount_cash, t.weight_21k, t.invoice_payment_id)
                 for t in SafeBoxTransaction.query.filter(SafeBoxTransaction.id.in_(list(before)))}
        assert after == before, 'no amount, weight, type or reference changed'
        db.session.rollback()
