"""The owner apart from the system admin, and an auditor that reads only (ADR-110 §5; the owner, 4 Dec 2026).

- the owner holds everything, and alone: the financial settings, the period
  lock, the restore (law 7) and the granting of types; it approves what it made;
- the system admin is technical -- users up to its own type, the backup but not
  the restore, the general settings -- and grants no type above its own, nor a
  permission it does not hold (law 8): it cannot make anyone the owner, itself
  included;
- the auditor reads and prints, and writes nothing on any route (law 9);
- the legacy users table signs in no more: its admin bypassed every check.

Run:
    python -m pytest tests/test_user_types.py -v
"""
import uuid

import pytest

from app import app as flask_app
from models import AppUser, User, db
import permissions as P


@pytest.fixture(autouse=True)
def rollback_after_each(app, db_fence, monkeypatch):
    monkeypatch.setenv('BYPASS_AUTH_FOR_DEVELOPMENT', '0')
    yield


def _user(role, **kw):
    u = AppUser(username=f'{role}-{uuid.uuid4().hex[:6]}', full_name=role, role=role, is_active=True, **kw)
    u.set_password('x-Strong-123')
    db.session.add(u)
    db.session.flush()
    return u


def _headers(user):
    from auth_decorators import generate_token
    from flask import g
    g.pop('current_user', None)
    return {'Authorization': f'Bearer {generate_token(user)}'}


def _call(method, url, user, json=None):
    from flask import g
    g.pop('current_user', None)
    return getattr(flask_app.test_client(), method)(url, headers=_headers(user), json=json or {})


# ── the types ────────────────────────────────────────────────────────────────

def test_the_owner_holds_everything_and_the_system_admin_none_of_the_money():
    assert set(P.effective_permissions('owner', None)) == set(P.ALL_PERMISSIONS)
    admin = set(P.effective_permissions('system_admin', None))
    assert {'users.create', 'system.backup', 'system.settings'} <= admin
    assert not admin & {'system.financial_settings', 'accounting.period_lock', 'system.restore',
                        'vouchers.create', 'invoices.create', 'journal.create'}


def test_the_auditor_holds_readings_only():
    held = set(P.effective_permissions('auditor', None))
    assert {'invoices.view', 'invoices.view_others', 'reports.financial', 'journal.view'} <= held
    assert all(c.endswith(('.view', '.view_others')) or c.startswith(('reports.', 'print.')) or c == 'dashboard.admin'
               for c in held)
    assert not any(c.startswith('users.') for c in held)


def test_is_admin_is_the_owner():
    assert AppUser(role='owner').is_admin is True
    assert AppUser(role='system_admin').is_admin is False


# ── law 7 ────────────────────────────────────────────────────────────────────

def test_law7_the_restore_is_the_owner_s_alone():
    resp = _call('post', '/api/system/backup/restore', _user('system_admin'))
    assert resp.status_code == 403 and resp.get_json()['required_permission'] == 'system.restore'
    resp = _call('post', '/api/system/backup/restore', _user('owner'))
    assert resp.status_code != 403, 'the owner passes the permission (the restore itself refuses a missing file)'


# ── law 8 ────────────────────────────────────────────────────────────────────

def test_law8_no_one_grants_a_type_above_their_own():
    assert P.can_grant('owner', 'owner') and P.can_grant('system_admin', 'manager')
    assert not P.can_grant('system_admin', 'owner') and not P.can_grant('manager', 'system_admin')
    assert P.refuse_grant('system_admin', None, 'manager', 'owner', None)[0] == 'grant_above_own'
    assert P.refuse_grant('system_admin', None, 'owner', None, None)[0] == 'grant_above_own'
    assert P.refuse_grant('system_admin', None, 'employee', None, {'system.financial_settings': True})[0] \
        == 'grant_beyond_own'
    assert P.refuse_grant('owner', None, 'employee', 'system_admin', {'system.restore': True}) is None


def test_law8_the_system_admin_cannot_make_itself_the_owner():
    admin = _user('system_admin')
    resp = _call('put', f'/api/app-users/{admin.id}', admin, {'role': 'owner'})
    assert resp.status_code == 403 and resp.get_json()['error'] == 'grant_above_own'
    resp = _call('put', f'/api/users/{admin.id}/role', admin, {'role': 'owner'})
    assert resp.status_code == 403 and resp.get_json()['error'] == 'grant_above_own'
    db.session.refresh(admin)
    assert admin.role == 'system_admin'


def test_law8_the_system_admin_cannot_create_an_owner_nor_touch_one():
    admin, owner = _user('system_admin'), _user('owner')
    resp = _call('post', '/api/app-users', admin, {'username': f'o-{uuid.uuid4().hex[:6]}', 'password': 'x-Strong-123',
                                                   'full_name': 'م', 'role': 'owner'})
    assert resp.status_code == 403
    resp = _call('put', f'/api/app-users/{owner.id}', admin, {'full_name': 'غيره'})
    assert resp.status_code == 403 and resp.get_json()['error'] == 'grant_above_own'


def test_law8_no_one_grants_a_permission_they_do_not_hold():
    admin, seller = _user('system_admin'), _user('employee')
    resp = _call('put', f'/api/users/{seller.id}/permissions', admin, {'permissions': {'vouchers.create': True}})
    assert resp.status_code == 403 and resp.get_json()['error'] == 'grant_beyond_own'


# ── law 9 ────────────────────────────────────────────────────────────────────

def test_law9_the_auditor_writes_nothing():
    auditor = _user('auditor')
    for method, url in (('post', '/api/customers'), ('put', '/api/system-alerts/1/review'),
                        ('put', '/api/invoices/1/print-template'), ('delete', '/api/vouchers/1')):
        resp = _call(method, url, auditor)
        assert resp.status_code == 403 and resp.get_json()['error'] == 'auditor_reads_only', (method, url)
    assert _call('get', '/api/customers', auditor).status_code == 200, 'it reads'


def test_law9_its_own_sign_in_s_acts_are_named_and_real_routes():
    from api_auth_guard import AUDITOR_MAY_WRITE
    routes = {(r.rule, m) for r in flask_app.url_map.iter_rules() for m in r.methods}
    assert set(AUDITOR_MAY_WRITE) <= routes
    assert all(why for why in AUDITOR_MAY_WRITE.values())


# ── the legacy sign-in ──────────────────────────────────────────────────────

def test_the_legacy_users_table_signs_in_no_more():
    name = f'legacy-{uuid.uuid4().hex[:6]}'
    legacy = User(username=name, full_name='قديم', is_active=True, is_admin=True)
    legacy.set_password('x-Strong-123')
    db.session.add(legacy)
    db.session.flush()
    resp = flask_app.test_client().post('/api/auth/login', json={'username': name, 'password': 'x-Strong-123'})
    assert resp.status_code == 401
