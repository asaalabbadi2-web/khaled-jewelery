"""The account's two buttons give one balance (10 Oct 2026).

The account card offers «كشف الحساب» and «دفتر الأستاذ». The ledger filtered
out deleted lines only, so it counted unposted and deleted entries the
statement leaves out: on the 10 Oct copy mada read 87,760.00 in the ledger and
0.00 in the statement, tamara 3,600.00 more, and the cash customer 2,500.00
more -- rejected invoice 3303's draft entry.

One definition of a line that counts (accounting/balances.counted_line_filters)
-- its entry posted, not a draft, not deleted, and the line not deleted -- read
by the ledger, the statement, the live balance and the stored balance.

Run:
    python -m pytest tests/test_ledger_and_statement_agree.py -v
"""
import uuid
from datetime import datetime

import pytest

from app import app as flask_app
from models import Account, JournalEntry, JournalEntryLine, db


@pytest.fixture(scope='module')
def app():
    flask_app.config['TESTING'] = True
    with flask_app.app_context():
        yield flask_app


@pytest.fixture(autouse=True)
def rollback_after_each(app, db_fence):
    yield


def _account():
    a = Account(account_number=f'9{uuid.uuid4().hex[:6]}', name=f'ح {uuid.uuid4().hex[:6]}', type='Asset')
    db.session.add(a)
    db.session.flush()
    return a


def _entry(account, other, amount, *, posted=True, draft=False, deleted=False, line_deleted=False):
    je = JournalEntry(entry_number=f'JE-T-{uuid.uuid4().hex[:8]}', date=datetime(2026, 10, 1),
                      description='اختبار', entry_type='عادي', is_posted=posted, is_draft=draft,
                      is_deleted=deleted, created_by='t')
    db.session.add(je)
    db.session.flush()
    db.session.add_all([
        JournalEntryLine(journal_entry_id=je.id, account_id=account.id, cash_debit=amount, cash_credit=0.0,
                         is_deleted=line_deleted, description='اختبار'),
        JournalEntryLine(journal_entry_id=je.id, account_id=other.id, cash_debit=0.0, cash_credit=amount,
                         is_deleted=line_deleted, description='اختبار'),
    ])
    db.session.flush()


@pytest.fixture
def books():
    account, other = _account(), _account()
    _entry(account, other, 100.0)                                # counts
    _entry(account, other, 500.0, posted=False, draft=True)      # a draft -- 3303's
    _entry(account, other, 700.0, posted=False)                  # unposted, not a draft
    _entry(account, other, 900.0, deleted=True)                  # its entry deleted
    _entry(account, other, 300.0, line_deleted=True)             # its line deleted
    return account


def test_the_ledger_counts_only_what_counts(auth_headers, books):
    resp = flask_app.test_client().get(f'/api/account_ledger/{books.id}', headers=auth_headers)
    assert resp.status_code == 200, resp.get_json()
    assert resp.get_json()['closing_balance']['cash'] == pytest.approx(100.0)


def test_the_ledger_with_a_start_date_opens_on_what_counts(auth_headers, books):
    resp = flask_app.test_client().get(f'/api/account_ledger/{books.id}?start_date=2026-10-02',
                                       headers=auth_headers)
    assert resp.status_code == 200, resp.get_json()
    assert resp.get_json()['opening_balance']['cash'] == pytest.approx(100.0)


def test_the_ledger_the_statement_and_the_balances_agree(auth_headers, books):
    from accounting.balances import _recalculate_account_balances_for_accounts
    from services.live_balances import live_balances_by_account_ids
    client = flask_app.test_client()
    ledger = client.get(f'/api/account_ledger/{books.id}', headers=auth_headers).get_json()
    statement = client.get(f'/api/accounts/{books.id}/statement', headers=auth_headers).get_json()
    _recalculate_account_balances_for_accounts([books.id])

    assert ledger['closing_balance']['cash'] \
        == pytest.approx(statement['closing_balance_cash']) \
        == pytest.approx(live_balances_by_account_ids([books.id])[books.id]['cash']) \
        == pytest.approx(db.session.get(Account, books.id).balance_cash) \
        == pytest.approx(100.0)


def test_the_supplier_statement_counts_only_what_counts(auth_headers):
    """STMT-SUPPLIER-RELAXED's witness, a law since 3 Dec 2026: an unposted entry
    left not-a-draft (the limbo the nightly check reports) does not move the
    supplier's statement -- it reads counted_line_filters, the one definition."""
    from models import Supplier
    supplier = Supplier(supplier_code=f'S-{uuid.uuid4().hex[:6]}', name=f'مورد {uuid.uuid4().hex[:6]}')
    db.session.add(supplier)
    db.session.flush()
    payable = Account(account_number=f'21{uuid.uuid4().hex[:5]}', name='دائنون', type='Liability')
    other = _account()
    db.session.add(payable)
    db.session.flush()
    supplier.account_id = payable.id   # its own account, as every supplier on production (27 of 27, 4 Dec 2026)
    db.session.flush()
    for amount, posted in ((100.0, True), (50.0, False)):
        je = JournalEntry(entry_number=f'JE-S-{uuid.uuid4().hex[:8]}', date=datetime(2026, 10, 1),
                          description='اختبار', entry_type='عادي', is_posted=posted, is_draft=False,
                          created_by='t')
        db.session.add(je)
        db.session.flush()
        db.session.add_all([
            JournalEntryLine(journal_entry_id=je.id, account_id=payable.id, supplier_id=supplier.id,
                             cash_credit=amount, description='اختبار'),
            JournalEntryLine(journal_entry_id=je.id, account_id=other.id, cash_debit=amount,
                             description='اختبار'),
        ])
    db.session.flush()
    statement = flask_app.test_client().get(f'/api/suppliers/{supplier.id}/statement',
                                            headers=auth_headers).get_json()
    assert abs(statement['closing_balance_cash']) == pytest.approx(100.0)


def test_each_statement_line_carries_the_balance_after_it(auth_headers, books):
    """The screen shows it and never recomputes it (a filter used to restart the
    balance from the lines it left). The last line's is the closing."""
    statement = flask_app.test_client().get(f'/api/accounts/{books.id}/statement',
                                            headers=auth_headers).get_json()
    lines = statement['lines']
    assert [l['running_cash_balance'] for l in lines] == [100.0]
    assert lines[-1]['running_cash_balance'] == pytest.approx(statement['closing_balance_cash'])
    assert lines[-1]['running_gold_balance'] == pytest.approx(statement['closing_balance_gold_normalized'])


@pytest.mark.parametrize('route', ['/api/customers/{customer}/statement', '/api/suppliers/{supplier}/statement'])
def test_customer_and_supplier_statements_carry_it_too(auth_headers, route):
    from models import Customer, Supplier
    customer = Customer(name=f'عميل {uuid.uuid4().hex[:6]}', customer_code=f'C-{uuid.uuid4().hex[:6]}')
    supplier = Supplier(supplier_code=f'S-{uuid.uuid4().hex[:6]}', name=f'مورد {uuid.uuid4().hex[:6]}')
    db.session.add_all([customer, supplier])
    db.session.flush()
    # Under the receivables and payables groups, as on production (CHART-002: by the tree).
    from accounting.chart_tree import CUSTOMER_RECEIVABLES_ROOT, SUPPLIER_PAYABLES_ROOT
    from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE, require_account
    receivable = Account(account_number=f'12{uuid.uuid4().hex[:5]}', name='مدينون', type='Asset',
                         parent_id=require_account(DEFAULT_MAPPING_OPERATION_TYPE, CUSTOMER_RECEIVABLES_ROOT))
    payable = Account(account_number=f'21{uuid.uuid4().hex[:5]}', name='دائنون', type='Liability',
                      parent_id=require_account(DEFAULT_MAPPING_OPERATION_TYPE, SUPPLIER_PAYABLES_ROOT))
    other = _account()
    db.session.add_all([receivable, payable])
    db.session.flush()
    for amount in (100.0, 250.0):
        je = JournalEntry(entry_number=f'JE-R-{uuid.uuid4().hex[:8]}', date=datetime(2026, 10, 1),
                          description='اختبار', entry_type='عادي', is_posted=True, is_draft=False, created_by='t')
        db.session.add(je)
        db.session.flush()
        db.session.add_all([
            JournalEntryLine(journal_entry_id=je.id, account_id=receivable.id, customer_id=customer.id,
                             cash_debit=amount, description='اختبار'),
            JournalEntryLine(journal_entry_id=je.id, account_id=payable.id, supplier_id=supplier.id,
                             cash_credit=amount, description='اختبار'),
            JournalEntryLine(journal_entry_id=je.id, account_id=other.id, cash_debit=0.0, description='اختبار'),
        ])
    db.session.flush()
    statement = flask_app.test_client().get(route.format(customer=customer.id, supplier=supplier.id),
                                            headers=auth_headers).get_json()
    lines = statement['lines']
    assert len(lines) == 2
    assert abs(lines[0]['running_cash_balance']) == pytest.approx(100.0)
    assert lines[-1]['running_cash_balance'] == pytest.approx(statement['closing_balance_cash'])


def test_the_supplier_ledger_answers(auth_headers):
    """«كشف الحركة» of a supplier (12 Oct 2026): every supplier's answered 500 on
    production. The statement speed-up (f94b9477) loaded each line's entry from
    the join (contains_eager) while the page query still asked to load it
    again (joinedload) -- SQLAlchemy refuses the two together. Its old test sat
    outside pytest.ini's testpaths and never ran."""
    from models import Supplier
    supplier = Supplier(supplier_code=f'S-{uuid.uuid4().hex[:6]}', name=f'مورد {uuid.uuid4().hex[:6]}')
    db.session.add(supplier)
    db.session.flush()
    payable = Account(account_number=f'21{uuid.uuid4().hex[:5]}', name='دائنون', type='Liability')
    other = _account()
    db.session.add(payable)
    db.session.flush()
    supplier.account_id = payable.id   # its own account, as every supplier on production (27 of 27, 4 Dec 2026)
    db.session.flush()
    je = JournalEntry(entry_number=f'JE-L-{uuid.uuid4().hex[:8]}', date=datetime(2026, 10, 1),
                      description='اختبار', entry_type='عادي', is_posted=True, is_draft=False, created_by='t')
    db.session.add(je)
    db.session.flush()
    db.session.add_all([
        JournalEntryLine(journal_entry_id=je.id, account_id=payable.id, supplier_id=supplier.id,
                         cash_credit=100.0, description='اختبار'),
        JournalEntryLine(journal_entry_id=je.id, account_id=other.id, cash_debit=100.0, description='اختبار'),
    ])
    db.session.flush()
    resp = flask_app.test_client().get(f'/api/suppliers/{supplier.id}/ledger?page=1&per_page=50',
                                       headers=auth_headers)
    assert resp.status_code == 200, resp.get_data(as_text=True)[:300]
    movements = resp.get_json()['movements']
    assert [m['entry_number'] for m in movements] == [je.entry_number]


@pytest.fixture
def parties():
    """A supplier and a customer, each with a line in every state an entry has: one that counts (100)
    and five that do not -- a draft (500), unposted not a draft (700), posted but left a draft (1100),
    its entry deleted (900), its line deleted (300)."""
    from models import Customer, Supplier
    from accounting.chart_tree import CUSTOMER_RECEIVABLES_ROOT, SUPPLIER_PAYABLES_ROOT
    from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE, require_account
    customer = Customer(name=f'عميل {uuid.uuid4().hex[:6]}', customer_code=f'C-{uuid.uuid4().hex[:6]}')
    supplier = Supplier(supplier_code=f'S-{uuid.uuid4().hex[:6]}', name=f'مورد {uuid.uuid4().hex[:6]}')
    db.session.add_all([customer, supplier])
    db.session.flush()
    receivable = Account(account_number=f'12{uuid.uuid4().hex[:5]}', name='مدينون', type='Asset',
                         parent_id=require_account(DEFAULT_MAPPING_OPERATION_TYPE, CUSTOMER_RECEIVABLES_ROOT))
    payable = Account(account_number=f'21{uuid.uuid4().hex[:5]}', name='دائنون', type='Liability',
                      parent_id=require_account(DEFAULT_MAPPING_OPERATION_TYPE, SUPPLIER_PAYABLES_ROOT))
    other = _account()
    db.session.add_all([receivable, payable])
    db.session.flush()
    states = [
        (100.0, dict(is_posted=True, is_draft=False), False),
        (500.0, dict(is_posted=False, is_draft=True), False),
        (700.0, dict(is_posted=False, is_draft=False), False),
        (1100.0, dict(is_posted=True, is_draft=True), False),
        (900.0, dict(is_posted=True, is_draft=False, is_deleted=True), False),
        (300.0, dict(is_posted=True, is_draft=False), True),
    ]
    for amount, entry, line_deleted in states:
        je = JournalEntry(entry_number=f'JE-P-{uuid.uuid4().hex[:8]}', date=datetime(2026, 10, 1),
                          description='اختبار', entry_type='عادي', created_by='t', **entry)
        db.session.add(je)
        db.session.flush()
        db.session.add_all([
            JournalEntryLine(journal_entry_id=je.id, account_id=receivable.id, customer_id=customer.id,
                             cash_debit=amount, is_deleted=line_deleted, description='اختبار'),
            JournalEntryLine(journal_entry_id=je.id, account_id=payable.id, supplier_id=supplier.id,
                             cash_credit=amount, is_deleted=line_deleted, description='اختبار'),
            JournalEntryLine(journal_entry_id=je.id, account_id=other.id, cash_debit=0.0,
                             is_deleted=line_deleted, description='اختبار'),
        ])
    db.session.flush()
    return supplier, customer


def _supplier_statement(client, headers, s, c):
    return abs(client.get(f'/api/suppliers/{s.id}/statement', headers=headers).get_json()['closing_balance_cash'])


def _supplier_movements(client, headers, s, c):
    movements = client.get(f'/api/suppliers/{s.id}/ledger', headers=headers).get_json()['movements']
    return abs(sum(m['cash_credit'] - m['cash_debit'] for m in movements))


def _supplier_live(client, headers, s, c):
    from services.party_live_balances import compute_live_supplier_balances
    return abs(compute_live_supplier_balances([s])[s.id]['cash'])


def _customer_statement(client, headers, s, c):
    return abs(client.get(f'/api/customers/{c.id}/statement', headers=headers).get_json()['closing_balance_cash'])


def _customer_live(client, headers, s, c):
    from services.party_live_balances import compute_live_customer_balances
    return abs(compute_live_customer_balances([c])[c.id]['cash'])


@pytest.mark.parametrize('read', [_supplier_statement, _supplier_movements, _supplier_live,
                                  _customer_statement, _customer_live],
                         ids=['supplier statement', 'supplier movements', 'supplier balance',
                              'customer statement', 'customer balance'])
def test_every_party_reader_counts_only_what_counts(auth_headers, parties, read):
    """STMT-SUPPLIER-RELAXED closed (3 Dec 2026): a party's statement, movements and live balance
    read the one definition (counted_line_filters) the ledger, the account statement and the stored
    balance read -- not «posted OR not a draft», which counted an unposted entry left not-a-draft and
    a posted one left a draft; nor «posted» alone. Only the 100 counts."""
    supplier, customer = parties
    assert read(flask_app.test_client(), auth_headers, supplier, customer) == pytest.approx(100.0)
