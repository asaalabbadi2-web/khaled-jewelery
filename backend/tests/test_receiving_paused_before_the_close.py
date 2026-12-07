"""Receiving paused before the year's close (the owner, 7 Dec 2026: «تشغيل الآن، ووقف الاستلام آخر الشهر»
-- «24 ديسمبر» -- «تعليق الاستلام وحده»).

A receipt still waiting at the close is refused by the transition (2027 is a new database, ADR-044):
so from the year's last days no new receipt is taken. Settings.receiving_pause_days -- POLICY, the
owner's, level 3 -- names how many: 8, from 24 Dec to 31 Dec. In them a supplier's new gold is posted
whole with its invoice, as before receiving (law 1 stands aside), and a receipt is refused; what was
received before them is completed or cancelled as ever. Receiving itself stays on: its pieces, the
coding station, the catalogue's items refused. Each year's close, its own last days; 0: no pause.

Paused on the document's day or on the server's: a receipt dated before the pause but written in it
would wait at the close all the same.

Run:
    python -m pytest tests/test_receiving_paused_before_the_close.py -v
"""
from datetime import date, datetime

import pytest
from flask import g

from app import app as flask_app
from models import Invoice, Settings, db
from services.receiving import receipts_taken, receiving_on, receiving_paused, receiving_paused_from
from tests.test_purchase_receipts_api import _receipt
from tests.test_receiving_parts_are_the_whole import _screen
from tests.test_supplier_purchase_effect import app, rollback_after_each, world  # noqa: F401
from tests.test_supplier_purchase_effect import _vat  # noqa: F401

YEAR = date.today().year
IN_THE_PAUSE = datetime(YEAR, 12, 28, 10, 0)


def _post(headers, url, body):
    g.pop('current_user', None)
    resp = flask_app.test_client().post(url, headers=headers, json=body)
    return resp.status_code, resp.get_json()


def _put(headers, body):
    g.pop('current_user', None)
    return flask_app.test_client().put('/api/settings', headers=headers,
                                       json={**body, 'reason': 'وقف الاستلام قبل الإقفال'})


@pytest.fixture
def on_from_the_years_start():
    row = Settings.query.first()
    row.receiving_from, row.receiving_pause_days = date(YEAR, 1, 1), 8
    db.session.flush()


def test_the_owners_days_by_default():
    assert Settings.__table__.c.receiving_pause_days.default.arg == 8, '24 Dec to 31 Dec (the owner, 7 Dec 2026)'


def test_eight_days_pause_from_the_24th_to_the_close(app, on_from_the_years_start):
    assert receiving_paused_from(2026) == date(2026, 12, 24)
    assert receiving_paused(date(2026, 12, 23)) is False
    assert receiving_paused(date(2026, 12, 24)) is True
    assert receiving_paused(datetime(2026, 12, 31, 23, 0)) is True
    assert receiving_paused(date(2027, 1, 1)) is False, "each year's close, its own days"
    assert receiving_paused_from(2027) == date(2027, 12, 24)


def test_none_paused_with_no_days(app, on_from_the_years_start):
    Settings.query.first().receiving_pause_days = 0
    db.session.flush()
    assert receiving_paused_from(2026) is None
    assert receiving_paused(date(2026, 12, 31)) is False


def test_taken_neither_on_the_documents_day_nor_the_servers_in_the_pause(app, on_from_the_years_start):
    before, inside = date(YEAR, 12, 20), date(YEAR, 12, 26)
    assert receipts_taken(before, before) is True
    assert receipts_taken(inside, inside) is False, 'in the pause'
    assert receipts_taken(before, inside) is False, 'dated before it, written in it: it would wait at the close'
    assert receiving_on(inside) is True, 'receiving stays on: its pieces, its station, no catalogue item'
    Settings.query.first().receiving_from = None
    db.session.flush()
    assert receipts_taken(before, before) is False, 'receiving off: none taken'


def test_a_receipt_in_the_pause_is_refused_naming_its_day(auth_headers, world, on_from_the_years_start):
    status, body = _post(auth_headers, '/api/purchase-receipts', {**_receipt(world), 'date': IN_THE_PAUSE.isoformat()})
    assert status == 400 and body['error'] == 'receiving_paused', body
    assert f'{YEAR}-12-24' in body['message']
    assert not Invoice.query.filter_by(request_key='r-1').count(), 'nothing written'


def test_in_the_pause_a_suppliers_gold_is_posted_whole_with_its_invoice(auth_headers, world, on_from_the_years_start):
    status, body = _post(auth_headers, '/api/invoices', {**_screen(world), 'date': IN_THE_PAUSE.isoformat()})
    assert status in (200, 201), body
    saved = db.session.get(Invoice, (body.get('invoice') or body)['id'])
    assert saved.receiving_stage is None, 'posted whole, as before receiving'
    # before the pause: received first, as receiving has it (law 1)
    status, body = _post(auth_headers, '/api/invoices', {**_screen(world), 'date': datetime(YEAR, 12, 20).isoformat()})
    assert status == 400 and body['error'] == 'receiving_first'


def test_what_was_received_before_it_is_completed_in_it(auth_headers, world, on_from_the_years_start):
    status, body = _post(auth_headers, '/api/purchase-receipts', _receipt(world, key='before-the-pause'))
    assert status == 201, body
    receipt = body['invoice']['id']
    Settings.query.first().receiving_pause_days = 31          # today, whatever it is in December: paused
    db.session.flush()
    status, done = _post(auth_headers, f'/api/purchase-receipts/{receipt}/complete', _screen(world))
    assert status in (200, 201), done
    assert db.session.get(Invoice, receipt).receiving_stage == 'invoiced'


def test_the_settings_say_the_pause_and_whether_a_receipt_is_taken(auth_headers, on_from_the_years_start):
    g.pop('current_user', None)
    shown = flask_app.test_client().get('/api/settings', headers=auth_headers).get_json()
    assert shown['receiving_pause_days'] == 8
    assert shown['receiving_paused_from'] == f'{YEAR}-12-24'
    assert shown['receipts_taken'] == receipts_taken(date.today(), date.today())
    assert shown['receiving_active'] is True


def test_the_owner_names_the_days_and_nothing_else_is_taken(auth_headers, on_from_the_years_start):
    assert _put(auth_headers, {'receiving_pause_days': 5}).status_code == 200
    assert Settings.query.first().receiving_pause_days == 5
    for bad in (-1, 32, 'x', True, None, 2.5):
        resp = _put(auth_headers, {'receiving_pause_days': bad})
        assert resp.status_code == 400 and resp.get_json()['error'] == 'invalid_receiving_pause_days', bad
    assert Settings.query.first().receiving_pause_days == 5, 'nothing written'


def test_it_changes_how_a_purchase_posts_so_its_reason_is_asked():
    from services.settings_policy import level
    assert level('receiving_pause_days') == 3
