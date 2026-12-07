"""Who the performance race shows, and to whom (ADR-113; the owner, 7 Dec 2026: «اريد لشخص ان يدخل في سباق الاداء
ولكن لا يظهر الا لمن يختاره المسؤول ان يظهر له ومبيعاته تُحسب في ملخص الفريق» -- «موافق على (أ) في الاثنين،
والمبيعات تُحسب دائمًا»).

Each employee is in the race visible (the default: everyone who sees the race sees them), hidden (ranked, but shown
only to the users the manager chose, to the employee themselves, and to the owner and whoever manages the race), or
out of it (never ranked, for anyone). The laws:
  - a hidden employee's name and figures never leave the server for a viewer not chosen;
  - to that viewer the ranks close up and the champion is the highest they see (the owner's (أ), both);
  - the team summary counts everyone -- the hidden and those out of the race -- always;
  - seeing the race at all takes «عرض سباق الأداء» (race.view);
  - each employee's place and viewers are set by who manages the race (system.settings).

Run:
    python -m pytest tests/test_race_participants.py -v
"""
import json
import uuid
from datetime import datetime

import pytest

from app import app as flask_app
from models import AppUser, Employee, Invoice, Settings, db


@pytest.fixture(scope='module')
def app():
    flask_app.config['TESTING'] = True
    with flask_app.app_context():
        yield flask_app


@pytest.fixture(autouse=True)
def rollback_after_each(app, db_fence, monkeypatch):
    monkeypatch.setenv('BYPASS_AUTH_FOR_DEVELOPMENT', '0')
    yield


@pytest.fixture
def race():
    """Points from riyals' profit, 100 a point; every figure shown to everyone."""
    settings = Settings.query.first()
    settings.sales_race_settings = json.dumps({'points_source': 'profit_cash', 'cash_amount_per_point': 100.0})
    db.session.flush()


def _employee(name, mode=None):
    e = Employee(employee_code=f'E-RP-{uuid.uuid4().hex[:6]}', name=f'{name} {uuid.uuid4().hex[:4]}', is_active=True)
    if mode:
        e.race_mode = mode
    db.session.add(e)
    db.session.flush()
    return e


def _sale(employee, total, profit):
    db.session.add(Invoice(invoice_type_id=uuid.uuid4().int % 10**8, invoice_type='بيع', employee_id=employee.id,
                           date=datetime.now(), total=total, is_posted=True, profit_cash=profit, profit_gold=0.0))
    db.session.flush()


def _user(role, employee=None):
    u = AppUser(username=f'{role}-{uuid.uuid4().hex[:6]}', full_name=role, role=role, is_active=True,
                password_hash='x', employee_id=employee.id if employee else None)
    db.session.add(u)
    db.session.flush()
    return u


def _headers(user):
    from auth_decorators import generate_token
    from flask import g
    g.pop('current_user', None)
    return {'Authorization': f'Bearer {generate_token(user)}'}


def _race(user):
    resp = flask_app.test_client().get('/api/home/leaderboard', headers=_headers(user),
                                       query_string={'period': 'today', 'metric': 'points'})
    assert resp.status_code == 200, resp.get_data(as_text=True)[:300]
    return resp.get_json()


def _ids(body):
    return [r['id'] for r in body['ranking']]


@pytest.fixture
def field(race):
    """A visible seller, a hidden one at the top, one out of the race; and who looks."""
    from models import RaceViewer
    shown, hidden, out = _employee('ظاهر'), _employee('مخفي', 'hidden'), _employee('خارج', 'out')
    _sale(hidden, 9000.0, 900.0)    # 9 points -- the top
    _sale(shown, 5000.0, 500.0)     # 5 points
    _sale(out, 3000.0, 300.0)       # 3 points
    chosen = _user('employee')
    db.session.add(RaceViewer(employee_id=hidden.id, app_user_id=chosen.id))
    db.session.flush()
    return {'shown': shown, 'hidden': hidden, 'out': out, 'chosen': chosen,
            'seller': _user('employee', shown), 'self': _user('employee', hidden), 'owner': _user('owner')}


def test_a_hidden_employee_never_reaches_a_viewer_not_chosen(field):
    body = _race(field['seller'])
    assert field['hidden'].id not in _ids(body)
    assert field['hidden'].name not in json.dumps(body, ensure_ascii=False), 'not even the name'


def test_to_that_viewer_the_ranks_close_up_and_the_champion_is_the_highest_they_see(field):
    body = _race(field['seller'])
    mine = [i for i in _ids(body) if i in (field['shown'].id, field['hidden'].id, field['out'].id)]
    assert mine == [field['shown'].id]
    assert body['champion']['id'] == body['ranking'][0]['id'] != field['hidden'].id


def test_the_chosen_the_employee_and_the_owner_see_the_hidden_one(field):
    for who in ('chosen', 'self', 'owner'):
        body = _race(field[who])
        assert field['hidden'].id in _ids(body), who
        assert body['champion']['id'] == field['hidden'].id, who


def test_out_of_the_race_is_ranked_for_no_one(field):
    for who in ('seller', 'chosen', 'self', 'owner'):
        assert field['out'].id not in _ids(_race(field[who])), who


def test_the_team_summary_counts_everyone_always(field):
    from models import RaceViewer
    seen = _race(field['owner'])
    unseen = _race(field['seller'])
    assert seen['admin_summary']['total_sales_amount'] == unseen['admin_summary']['total_sales_amount']
    assert seen['admin_summary']['total_points'] == unseen['admin_summary']['total_points']
    # the hidden and the out are in it: taken out of the race altogether, the totals would not move
    RaceViewer.query.filter_by(employee_id=field['hidden'].id).delete()
    field['hidden'].race_mode = 'out'
    db.session.flush()
    again = _race(field['seller'])
    assert again['admin_summary']['total_points'] == unseen['admin_summary']['total_points']


def test_seeing_the_race_takes_its_permission(race):
    resp = flask_app.test_client().get('/api/home/leaderboard', headers=_headers(_user('auditor')))
    assert resp.status_code == 403 and resp.get_json()['required_permission'] == 'race.view'


def test_who_manages_the_race_sets_each_employees_place_and_viewers(race):
    e = _employee('موظف')
    viewer = _user('employee')
    admin = _user('system_admin')
    resp = flask_app.test_client().put(f'/api/sales-race/participants/{e.id}', headers=_headers(admin),
                                       json={'mode': 'hidden', 'viewers': [viewer.id]})
    assert resp.status_code == 200, resp.get_json()
    listed = flask_app.test_client().get('/api/sales-race/participants', headers=_headers(admin)).get_json()
    row = next(p for p in listed['participants'] if p['employee_id'] == e.id)
    assert (row['mode'], row['viewers']) == ('hidden', [viewer.id])

    resp = flask_app.test_client().put(f'/api/sales-race/participants/{e.id}', headers=_headers(admin),
                                       json={'mode': 'visible'})
    assert resp.status_code == 200
    listed = flask_app.test_client().get('/api/sales-race/participants', headers=_headers(admin)).get_json()
    row = next(p for p in listed['participants'] if p['employee_id'] == e.id)
    assert (row['mode'], row['viewers']) == ('visible', []), 'visible to all: no list kept'


def test_a_seller_sets_nothing_and_a_wrong_place_is_refused(race):
    e = _employee('موظف')
    resp = flask_app.test_client().put(f'/api/sales-race/participants/{e.id}', headers=_headers(_user('employee')),
                                       json={'mode': 'out'})
    assert resp.status_code == 403
    resp = flask_app.test_client().put(f'/api/sales-race/participants/{e.id}', headers=_headers(_user('owner')),
                                       json={'mode': 'somewhere'})
    assert resp.status_code == 400 and resp.get_json()['error'] == 'race_mode_invalid'
