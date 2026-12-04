"""A supplier's statement closes on its balance (the owner, 4 Dec 2026: «التسوية لا تؤثر على رصيد كشف الحساب»).

A settlement adjustment (ADR-025) posts the supplier's own account against
«إيراد فروقات تسوية الموردين» and its karats against «تحويل أعيرة الموردين
وزني», every line tagged with the supplier. The balance reads a tagged line
only on the supplier's own accounts or the payables group
(services/party_live_balances._supplier_scope); the statement, whenever that
reading and a «relaxed» one -- every line tagged, on any account -- disagreed,
switched to the relaxed one, and took the offset lines with them: each
adjustment showed twice, debit and credit, and moved nothing. On the 4 Dec
copy 17 of 27 statements closed away from the balance, by the adjustments'
amounts: «بن شيهون ـ سوبرات» −485.50 (SAD-12's −193.93 and SAD-18's −291.57,
the second made because the first «did nothing») while its accounts stood at
zero. The statement reads the balance's one rule.

Run:
    python -m pytest tests/test_supplier_statement_is_its_balance.py -v
"""
import uuid
from datetime import datetime

import pytest

from app import app as flask_app
from models import Account, JournalEntry, JournalEntryLine, Supplier, db


@pytest.fixture(autouse=True)
def rollback_after_each(app, db_fence):
    yield


def _uid():
    return uuid.uuid4().hex[:6]


def _account(number, name, kind, **kw):
    a = Account(account_number=number, name=name, type=kind, **kw)
    db.session.add(a)
    db.session.flush()
    return a


@pytest.fixture
def supplier():
    memo = _account(f'72{_uid()}', 'مورد وزني', 'Liability', tracks_weight=True)
    own = _account(f'21{_uid()}', 'مورد', 'Liability', memo_account_id=memo.id)
    s = Supplier(supplier_code=f'S-{_uid()}', name=f'مورد {_uid()}', account_id=own.id)
    db.session.add(s)
    db.session.flush()
    return s, own, memo


def _entry(lines):
    je = JournalEntry(entry_number=f'JE-T-{_uid()}', date=datetime(2026, 11, 29), description='اختبار',
                      entry_type='عادي', is_posted=True, is_draft=False, created_by='t')
    db.session.add(je)
    db.session.flush()
    for account, sid, extra in lines:
        db.session.add(JournalEntryLine(journal_entry_id=je.id, account_id=account.id, supplier_id=sid,
                                        description='اختبار', **extra))
    db.session.flush()


def _statement(auth_headers, supplier_id):
    resp = flask_app.test_client().get(f'/api/suppliers/{supplier_id}/statement', headers=auth_headers)
    assert resp.status_code == 200, resp.get_data(as_text=True)[:300]
    return resp.get_json()


def test_a_settlement_adjustment_clears_the_statement_as_it_clears_the_balance(auth_headers, supplier):
    from services.party_live_balances import compute_live_supplier_balances
    s, own, memo = supplier
    revenue = _account(f'4{_uid()}', 'إيراد فروقات تسوية الموردين', 'Revenue')
    conversion = _account(f'79{_uid()}', 'تحويل أعيرة الموردين وزني', 'Revenue', tracks_weight=True)
    # what was owed: 291.57 riyals, and 258.4 g of 21k against 226.1 g of 24k
    _entry([(own, s.id, {'cash_credit': 291.57}), (revenue, None, {'cash_debit': 291.57})])
    _entry([(memo, s.id, {'credit_21k': 258.4}), (conversion, None, {'debit_21k': 258.4})])
    _entry([(memo, s.id, {'debit_24k': 226.1}), (conversion, None, {'credit_24k': 226.1})])
    # SAD-2026-00018: each offset line tagged with the supplier, as the adjustment writes it
    _entry([(own, s.id, {'cash_debit': 291.57}), (revenue, s.id, {'cash_credit': 291.57})])
    _entry([(memo, s.id, {'debit_21k': 258.4}), (conversion, s.id, {'credit_21k': 258.4})])
    _entry([(memo, s.id, {'credit_24k': 226.1}), (conversion, s.id, {'debit_24k': 226.1})])

    live = compute_live_supplier_balances([s])[s.id]
    statement = _statement(auth_headers, s.id)
    assert live['cash'] == pytest.approx(0.0) and live['21k'] == pytest.approx(0.0)
    assert statement['closing_balance_cash'] == pytest.approx(0.0), 'the adjustment cleared it'
    details = statement['closing_balance_gold_details']
    assert (details['21k'], details['24k']) == (pytest.approx(0.0), pytest.approx(0.0))
    assert not [l for l in statement['lines'] if l['description'] == 'اختبار'
                and (l.get('cash_credit') or 0) == pytest.approx(291.57) and l.get('running_cash_balance') is None]


def test_a_line_tagged_on_another_account_is_not_the_supplier_s(auth_headers, supplier):
    """A purchase's lines carry the supplier on stock and on VAT too: only its own
    accounts and the payables group are what is owed to it."""
    from services.party_live_balances import compute_live_supplier_balances
    s, own, _ = supplier
    stock = _account(f'1{_uid()}', 'مخزون', 'Asset')
    _entry([(own, s.id, {'cash_credit': 1000.0}), (stock, s.id, {'cash_debit': 1000.0})])
    live = compute_live_supplier_balances([s])[s.id]
    statement = _statement(auth_headers, s.id)
    assert live['cash'] == pytest.approx(-1000.0)
    assert statement['closing_balance_cash'] == pytest.approx(live['cash'])
    assert len([l for l in statement['lines'] if l['description'] == 'اختبار']) == 1
