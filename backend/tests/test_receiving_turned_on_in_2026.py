"""Receiving turned on in 2026, from the settings (the owner, 7 Dec 2026: «تشغيله الآن في 2026»).

ADR-087 §8 built receiving to work from 2027's first day, the transition writing
Settings.receiving_from. The owner turns it on now: the manager's key «الاستلام
مفعَّل» (receiving_on) sets it to the server's day -- not the screen's -- and keeps
its first day if turned on again; a supplier's purchase dated before it posts as
it always has. Turned off, purchases post whole again -- refused while a receipt
waits for its invoice, which would be left with no way to its invoice's cash.

And the close: 2027 is a new database (ADR-044), so a receipt still waiting at
the close could never be invoiced -- its receipt stays in 2026's archive. The
transition refuses while one waits, naming it, as it refuses a stopped
employee's custody holding a balance: settled before the close.

Run:
    python -m pytest tests/test_receiving_turned_on_in_2026.py -v
"""
import uuid
from datetime import date, datetime, timedelta

import pytest
from flask import g

from app import app as flask_app
from models import Invoice, Settings, db
from services.receiving import coding_on, receiving_on, waiting_receipts


@pytest.fixture(scope='module')
def app():
    flask_app.config['TESTING'] = True
    with flask_app.app_context():
        yield flask_app


@pytest.fixture(autouse=True)
def fenced(app, db_fence):
    row = Settings.query.first()
    row.receiving_from, row.coding_from = None, None
    Invoice.query.filter(Invoice.invoice_type == 'شراء', Invoice.receiving_stage == 'received').update(
        {'receiving_stage': 'invoiced'}, synchronize_session=False)
    db.session.flush()
    yield


def _put(headers, body):
    g.pop('current_user', None)
    return flask_app.test_client().put('/api/settings', headers=headers,
                                       json={**body, 'reason': 'تشغيل الاستلام قبل الافتتاح'})


def _get(headers):
    g.pop('current_user', None)
    return flask_app.test_client().get('/api/settings', headers=headers).get_json()


def _receipt(stage='received'):
    inv = Invoice(invoice_type='شراء', invoice_type_id=uuid.uuid4().int % 10**8, date=datetime.now(),
                  total=0.0, receiving_stage=stage)
    db.session.add(inv)
    db.session.flush()
    return inv


def test_off_until_turned_on(app, auth_headers):
    assert receiving_on(datetime.now()) is False
    shown = _get(auth_headers)
    assert (shown['receiving_active'], shown['receiving_from']) == (False, None)


def test_turned_on_on_the_servers_day_a_purchase_before_it_posts_as_it_did(app, auth_headers):
    resp = _put(auth_headers, {'receiving_on': True})
    assert resp.status_code == 200, resp.get_data(as_text=True)[:300]
    assert db.session.get(Settings, Settings.query.first().id).receiving_from == date.today(), \
        "the server's day, not the screen's"
    shown = _get(auth_headers)
    assert (shown['receiving_active'], shown['receiving_from']) == (True, date.today().isoformat())
    assert receiving_on(datetime.now()) is True
    assert receiving_on(datetime.now() - timedelta(days=1)) is False, 'dated before its day: posted whole, as before'
    assert coding_on(datetime.now()) is True, 'receiving opens coding from stock, as it always did'


def test_turned_on_again_it_keeps_its_first_day(app, auth_headers):
    row = Settings.query.first()
    row.receiving_from = date(2026, 12, 7)
    db.session.flush()
    assert _put(auth_headers, {'receiving_on': True}).status_code == 200
    assert Settings.query.first().receiving_from == date(2026, 12, 7)


def test_not_turned_off_while_a_receipt_waits_for_its_invoice(app, auth_headers):
    Settings.query.first().receiving_from = date(2026, 12, 7)
    waiting = _receipt()
    _receipt(stage='invoiced')
    _receipt(stage='cancelled')
    assert waiting_receipts(db.session.connection()) == [waiting.invoice_number], 'received, not invoiced nor cancelled'
    resp = _put(auth_headers, {'receiving_on': False})
    assert resp.status_code == 400
    body = resp.get_json()
    assert body['error'] == 'receiving_receipts_waiting'
    assert waiting.invoice_number in body['message'], 'said by its number'
    assert Settings.query.first().receiving_from == date(2026, 12, 7), 'nothing written'

    waiting.receiving_stage = 'invoiced'
    db.session.flush()
    assert _put(auth_headers, {'receiving_on': False}).status_code == 200
    assert Settings.query.first().receiving_from is None
    assert receiving_on(datetime.now()) is False


def test_not_a_boolean_is_refused(app, auth_headers):
    resp = _put(auth_headers, {'receiving_on': 'yes'})
    assert resp.status_code == 400
    assert resp.get_json()['error'] == 'invalid_receiving_on'


def test_it_changes_the_books_so_its_reason_is_asked():
    from services.settings_policy import level
    assert level('receiving_on') == 3
    assert level('receiving_from') == 3, 'the column it is versioned and judged by'


def test_the_close_refuses_while_a_receipt_waits_naming_it(app):
    from services.transition_2027 import TransitionRefused, _excluded
    waiting = _receipt()
    with pytest.raises(TransitionRefused) as refused:
        _excluded(db.session.connection())
    assert waiting.invoice_number in str(refused.value)
    waiting.receiving_stage = 'invoiced'
    db.session.flush()
    _excluded(db.session.connection())          # none waits: the close goes on


# ── who turns it on (the owner, 7 Dec 2026: «تشغيل الاستلام يغيّر طريقة قيد المشتريات، فهو إعداد مالي من
# المستوى 3 للمالك وحده (ADR-103، system.financial_settings). يلزم التأكّد من ذلك باختبار») ──────────────

def _user(role, overrides=None):
    from models import AppUser
    u = AppUser(username=f'{role}-{uuid.uuid4().hex[:6]}', role=role, is_active=True, password_hash='x',
                permissions=overrides)
    db.session.add(u)
    db.session.flush()
    return u


def _as(user, method, path, body):
    from auth_decorators import generate_token
    g.pop('current_user', None)
    return getattr(flask_app.test_client(), method)(path, headers={'Authorization': f'Bearer {generate_token(user)}'},
                                                    json=body)


def test_a_manager_of_the_settings_without_the_financial_permission_does_not_turn_it(app):
    clerk = _user('manager', {'system.settings': True})
    put = _as(clerk, 'put', '/api/settings', {'receiving_on': True, 'reason': 'تشغيل'})
    assert put.status_code == 403, put.get_data(as_text=True)[:300]
    assert put.get_json()['error'] == 'financial_settings_permission'
    seen = _as(clerk, 'get', '/api/settings/versions', None).get_json()['versions'].get('receiving_from', 0)
    patch = _as(clerk, 'patch', '/api/settings', {'changes': {'receiving_on': True},
                                                  'versions': {'receiving_on': seen}, 'reason': 'تشغيل'})
    assert patch.status_code == 403, patch.get_data(as_text=True)[:300]
    assert patch.get_json()['error'] == 'financial_settings_permission'
    db.session.expire_all()
    assert Settings.query.first().receiving_from is None, 'nothing written'


def test_the_owner_turns_it_with_a_reason_and_none_without(app):
    owner = _user('owner')
    seen = _as(owner, 'get', '/api/settings/versions', None).get_json()['versions'].get('receiving_from', 0)
    bare = _as(owner, 'patch', '/api/settings', {'changes': {'receiving_on': True}, 'versions': {'receiving_on': seen}})
    assert bare.status_code == 400 and bare.get_json()['error'] == 'reason_required'
    ok = _as(owner, 'patch', '/api/settings', {'changes': {'receiving_on': True}, 'versions': {'receiving_on': seen},
                                               'reason': 'تشغيل الاستلام قبل الافتتاح'})
    assert ok.status_code == 200, ok.get_data(as_text=True)[:300]
    db.session.expire_all()
    assert Settings.query.first().receiving_from == date.today()
