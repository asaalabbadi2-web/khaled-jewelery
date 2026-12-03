"""A supplier paid in another karat: the commission on the payment voucher (the owner, 3 Dec 2026: «عمولة السداد
بعيار اعلى ورسوم السداد بعيار اقل مهمه جدا»).

On the 1 Dec 2026 production copy 19 payment vouchers carried it (6,256.34 earned, June to 29 Nov) and two
purchases; the purchase's is guarded (test_invoice_posting_commission_entries,
test_karat_diff_commission_one_writer) -- the voucher's was not. Its one writer is
accounting/karat_diff_commission.write_karat_diff_commission, called by both approvals of a voucher:

- paid in a higher karat, the shop earns it: Dr the supplier / Cr «خصم السداد بعيار أعلى» (karat_diff_revenue);
- paid in a lower karat, the shop pays it: Dr «رسوم السداد بعيار أقل» (karat_diff_expense) / Cr the supplier;
- one entry each, posted, keyed to the voucher -- approved at its creation or later, approved again or not.

Kept when the 24k net-gold settlement was retired (GOLD24K-001): that was another path, and this one stays.

Run:
    python -m pytest tests/test_karat_diff_voucher.py -v
"""
import pytest

from app import app as flask_app
from models import JournalEntry, JournalEntryLine, Voucher, db
from tests.voucher_world import auto_post, payload, vworld  # noqa: F401 (fixture)


@pytest.fixture(scope='module')
def app():
    flask_app.config['TESTING'] = True
    with flask_app.app_context():
        yield flask_app


@pytest.fixture(autouse=True)
def rollback_after_each(app, db_fence):
    yield


def _role(role):
    from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE, require_account
    return require_account(DEFAULT_MAPPING_OPERATION_TYPE, role)


def _voucher(headers, w, *, earn=0.0, pay=0.0, posted=True):
    """A supplier paid 10 g of 21k, with the karat difference written on it as the screen sends it."""
    auto_post(posted)
    body = {**payload(w, 'gold_payment', 1000.0), 'karat_diff_settlement': True,
            'karat_diff_owed_karat': 21, 'karat_diff_paid_karat': 24 if earn else 18, 'karat_diff_weight': 10.0,
            'karat_diff_earn_total': earn, 'karat_diff_pay_total': pay}
    resp = flask_app.test_client().post('/api/vouchers', headers=headers, json=body)
    assert resp.status_code == 201, resp.get_data(as_text=True)[:300]
    return resp.get_json()['id']


def _commission(voucher_id, title):
    """[(posted, {(account, debit, credit)})] of the voucher's entries titled *title*."""
    entries = (JournalEntry.query.filter(JournalEntry.reference_type == 'voucher',
                                         JournalEntry.reference_id == voucher_id,
                                         JournalEntry.is_deleted.is_(False),
                                         JournalEntry.description.like(f'{title}%')).all())
    return [(e.is_posted, {(l.account_id, round(float(l.cash_debit or 0), 2), round(float(l.cash_credit or 0), 2))
                           for l in e.lines if not l.is_deleted}) for e in entries]


def test_paid_in_a_higher_karat_the_shop_earns_its_commission(auth_headers, vworld):
    voucher_id = _voucher(auth_headers, vworld, earn=150.0)
    assert db.session.get(Voucher, voucher_id).status == 'approved'
    assert _commission(voucher_id, 'عمولة فرق العيار') == [
        (True, {(vworld['supplier_acc'], 150.0, 0.0), (_role('karat_diff_revenue'), 0.0, 150.0)})]
    assert _commission(voucher_id, 'رسوم فرق العيار') == []


def test_paid_in_a_lower_karat_the_shop_pays_its_fee(auth_headers, vworld):
    voucher_id = _voucher(auth_headers, vworld, pay=80.0)
    assert _commission(voucher_id, 'رسوم فرق العيار') == [
        (True, {(_role('karat_diff_expense'), 80.0, 0.0), (vworld['supplier_acc'], 0.0, 80.0)})]
    assert _commission(voucher_id, 'عمولة فرق العيار') == []


def test_approved_later_it_carries_its_commission_once(auth_headers, vworld):
    voucher_id = _voucher(auth_headers, vworld, earn=60.0, posted=False)
    assert db.session.get(Voucher, voucher_id).status != 'approved'
    assert _commission(voucher_id, 'عمولة فرق العيار') == [], 'written at its approval, not before'

    client = flask_app.test_client()
    resp = client.post(f'/api/vouchers/{voucher_id}/approve', headers=auth_headers, json={})
    assert resp.status_code == 200, resp.get_data(as_text=True)[:300]
    client.post(f'/api/vouchers/{voucher_id}/approve', headers=auth_headers, json={})   # again
    db.session.expire_all()
    assert _commission(voucher_id, 'عمولة فرق العيار') == [
        (True, {(vworld['supplier_acc'], 60.0, 0.0), (_role('karat_diff_revenue'), 0.0, 60.0)})]


def test_a_voucher_with_neither_gets_no_such_entry(auth_headers, vworld):
    voucher_id = _voucher(auth_headers, vworld)
    assert _commission(voucher_id, 'عمولة فرق العيار') == _commission(voucher_id, 'رسوم فرق العيار') == []
