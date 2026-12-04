"""Three write routes no permission guarded take theirs (OPEN-WRITE-1; the owner, 4 Dec 2026: «ابنِ إصدار المسارات الأربعة»).

Found building ADR-110 law 9: any signed-in user -- a seller too -- created an
office (and with it a supplier account), created a branch, or held a PDF on the
server. Editing and deleting an office or a branch were already
`business.setup`'s («إعداد وسائل الدفع والفروع والمكاتب»); creating one is now too.
The PDF held for direct printing takes a printing permission -- a seller prints
invoices -- and the auditor, who prints, may hold one. The fourth route found,
a goal check, refuses another's goals inside (refuse_unless_self): its own.

Run:
    python -m pytest tests/test_open_writes_closed.py -v
"""
import uuid

import pytest

from app import app as flask_app
from models import AppUser, db


@pytest.fixture(autouse=True)
def rollback_after_each(app, db_fence, monkeypatch):
    monkeypatch.setenv('BYPASS_AUTH_FOR_DEVELOPMENT', '0')
    yield


def _user(role, **overrides):
    u = AppUser(username=f'{role}-{uuid.uuid4().hex[:6]}', full_name=role, role=role, is_active=True,
                password_hash='x', permissions=overrides or None)
    db.session.add(u)
    db.session.flush()
    return u


def _post(url, user, **kw):
    from auth_decorators import generate_token
    from flask import g
    g.pop('current_user', None)
    return flask_app.test_client().post(url, headers={'Authorization': f'Bearer {generate_token(user)}'}, **kw)


@pytest.mark.parametrize('url', ['/api/offices', '/api/branches'])
def test_a_seller_creates_no_office_and_no_branch(url):
    resp = _post(url, _user('employee'), json={'name': 'لا'})
    assert resp.status_code == 403 and resp.get_json()['required_permission'] == 'business.setup'


@pytest.mark.parametrize('url', ['/api/offices', '/api/branches'])
def test_who_sets_the_business_up_passes(url):
    resp = _post(url, _user('accountant'), json={})
    assert resp.status_code != 403, 'past the permission (the body is refused on its own)'


def test_the_pdf_held_for_printing_takes_a_printing_permission():
    resp = _post('/api/temp-pdf', _user('storekeeper', **{'print.reports': False}), data=b'%PDF-1.4')
    assert resp.status_code == 403
    resp = _post('/api/temp-pdf', _user('employee'), data=b'%PDF-1.4')
    assert resp.status_code != 403, 'a seller prints its invoices'


def test_the_auditor_holds_a_pdf_it_prints():
    from api_auth_guard import AUDITOR_MAY_WRITE
    assert ('/api/temp-pdf', 'POST') in AUDITOR_MAY_WRITE
