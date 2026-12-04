"""A customer's return names its customer (ADR-110 §7; the owner, 4 Dec 2026: «ابدأ بإصدار رفض المرتجع بلا عميل»).

A sale return and a customer's scrap-purchase return post on the customer's
own account. Without a customer they fell back to the role «customers» --
1200 on production, 45 customer accounts under it, a group ADR-095 refuses a
line on -- or to the cash safe. On the 4 Dec 2026 copy all 28 returns of the
year (21 sale, 7 purchase) carry their customer, so there is nothing to route:
a return without one is refused in words, before anything is written, and the
fallback is gone.

Run:
    python -m pytest tests/test_a_return_needs_its_customer.py -v
"""
from datetime import datetime

import pytest

from app import app as flask_app
from models import Invoice, JournalEntry
from tests.retraction_world import _create, world  # noqa: F401 (fixture)


@pytest.fixture(autouse=True)
def rollback_after_each(app, db_fence):
    yield


@pytest.mark.parametrize('shape,invoice_type', [('sale_on_credit', 'مرتجع بيع'),
                                                ('scrap_purchase_unpaid', 'مرتجع شراء')])
@pytest.mark.parametrize('customer_id', [None, -1, 999999999])
def test_a_return_without_its_customer_is_refused_before_anything_is_written(auth_headers, world, shape,
                                                                            invoice_type, customer_id):
    original = _create(auth_headers, world, shape, held=False)
    invoices, entries = Invoice.query.count(), JournalEntry.query.count()
    line = original['items'][0]
    body = {'invoice_type': invoice_type, 'original_invoice_id': original['id'],
            'gold_type': 'scrap' if invoice_type == 'مرتجع شراء' else 'new', 'employee_id': world['holder'].id,
            'date': datetime.now().isoformat(), 'total': float(original['total']), 'amount_paid': 0.0,
            'total_weight': float(line.get('weight') or 0), 'payments': [],
            'items': [{**{k: line.get(k) for k in ('name', 'karat', 'weight', 'price', 'net', 'quantity')},
                       'original_invoice_item_id': line.get('id')}]}
    if customer_id is not None:
        body['customer_id'] = customer_id
    resp = flask_app.test_client().post('/api/invoices', headers=auth_headers, json=body)
    assert resp.status_code == 400, resp.get_data(as_text=True)[:300]
    assert resp.get_json()['error'] == 'return_needs_customer'
    assert 'العميل' in resp.get_json()['message']
    assert (Invoice.query.count(), JournalEntry.query.count()) == (invoices, entries)


def test_the_customers_fallback_is_gone_from_the_returns():
    """The role «customers» is read by no return: the customer's own account, or nothing."""
    import pathlib
    source = (pathlib.Path(__file__).resolve().parents[1] / 'routes' / 'invoices.py').read_text(encoding='utf-8')
    for kind in ('مرتجع بيع', 'مرتجع شراء'):
        assert f"get_account_id_for_mapping('{kind}', 'customers')" not in source
