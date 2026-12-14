"""A stand is a label and its empty weight -- its gold is its category's (ADR-114, the owner, 14 Dec 2026).

«في بعض التصنيفات من الصعب ترميز كل قطعه لوحدها»: four stands of small
earrings, one karat, the earrings hung on the stand itself. Coding each pair
is not worth it; selling a category by weight is slow from a list, and a count
weighs the stands with the earrings on them. A stand of a weight-tracked
category gets a label (KJS-000001) and its empty weight:
  1. it belongs to an active weight-tracked category of one karat -- not one by
     the piece, nor the scrap -- in a place of worked gold (ADR-107 §3);
  2. its empty weight, more than nothing, is taken when it is set up (the
     scale's or typed, said which); changed only with a reason, each kept;
  3. its label read names it: its category, karat, place and empty weight, and
     the category's grams in that place, said as the stock screen says them --
     a balance once the place was counted, else a movement (ADR-086); a
     stopped one is refused;
  4. a category with a stand at work is not turned to «by the piece».
It holds no balance of its own: what is sold from it is its category's.

Run:
    python -m pytest tests/test_stock_stands.py -v
"""
import uuid
from datetime import datetime

import pytest

from models import Account, Category, SafeBox, db
from tests.test_clearing_settlement_excludes_dead_payments import app, rollback_after_each  # noqa: F401

NOW = datetime(2026, 12, 14, 18, 0)


def _uid():
    return uuid.uuid4().hex[:8]


def _safe(location):
    acc = Account(account_number=f'7{_uid()[:6]}', name=f'خزينة {_uid()}', type='Asset')
    db.session.add(acc)
    db.session.flush()
    box = SafeBox(name=f'{location} {_uid()}', safe_type='gold', account_id=acc.id, is_active=True,
                  stock_location=location, created_at=NOW, updated_at=NOW)
    db.session.add(box)
    db.session.flush()
    return box


def _category(tracking='weight', *, karat='21', active=True, scrap=False):
    c = Category(name=f'حلق صغير {_uid()}', karat=karat, tracking=tracking, is_active=active, is_scrap=scrap)
    db.session.add(c)
    db.session.flush()
    return c


@pytest.fixture
def floor(app):
    return {'showroom': _safe('showroom'), 'scrap': _safe('scrap'), 'earrings': _category()}


def _new(floor, **over):
    from services.stands import create_stand
    args = dict(category_id=floor['earrings'].id, safe_box_id=floor['showroom'].id, name='ستاند 1',
                tare=182.4, tare_source='scale', by='t', now=NOW)
    args.update(over)
    return create_stand(**args)


def _refused(code, call):
    from services.stands import StandRefused
    with pytest.raises(StandRefused) as refused:
        call()
    assert refused.value.code == code, refused.value.message


def test_a_stand_of_a_weight_category_in_a_worked_place_is_given_its_label(floor):
    first = _new(floor)
    second = _new(floor, name='ستاند 2', tare=176.05, tare_source='typed')
    assert first.code.startswith('KJS-') and len(first.code) == 10
    assert int(second.code[4:]) == int(first.code[4:]) + 1, 'numbered one after another'
    assert (first.tare_grams, first.tare_source, first.is_active) == (182.4, 'scale', True)


def test_a_stand_belongs_only_to_an_active_weight_category_of_worked_gold(floor):
    _refused('stand_category_by_piece', lambda: _new(floor, category_id=_category('piece').id))
    _refused('stand_category_invalid', lambda: _new(floor, category_id=_category(scrap=True).id))
    _refused('stand_category_invalid', lambda: _new(floor, category_id=_category(active=False).id))
    _refused('stand_category_invalid', lambda: _new(floor, category_id=_category(karat=None).id))
    _refused('stand_place_invalid', lambda: _new(floor, safe_box_id=floor['scrap'].id))
    _refused('stand_name_needed', lambda: _new(floor, name='  '))
    _new(floor)
    _refused('stand_name_taken', lambda: _new(floor))


def test_its_empty_weight_is_more_than_nothing_and_said_where_from(floor):
    _refused('stand_tare_invalid', lambda: _new(floor, tare=0))
    _refused('stand_tare_invalid', lambda: _new(floor, tare='x'))
    _refused('stand_tare_invalid', lambda: _new(floor, tare_source='guess'))


def test_its_empty_weight_changes_only_with_a_reason_each_change_kept(floor):
    from models import StockStandTare
    from services.stands import set_tare
    stand = _new(floor)
    _refused('stand_reason_needed', lambda: set_tare(stand, tare=190.0, source='scale', reason=' ', by='t', now=NOW))
    set_tare(stand, tare=190.0, source='scale', reason='استُبدلت قاعدته', by='t', now=NOW)
    assert (stand.tare_grams, stand.tare_source) == (190.0, 'scale')
    kept = [(t.tare_grams, t.reason) for t in StockStandTare.query.filter_by(stand_id=stand.id).order_by(StockStandTare.id)]
    assert kept == [(182.4, None), (190.0, 'استُبدلت قاعدته')]


def test_its_label_read_names_it_and_its_categorys_grams_there(floor):
    from services.stands import stand_by_code, stand_view
    stand = _new(floor)
    for typed in (stand.code, stand.code.lower(), f' {stand.code.replace("-", "")} '):
        assert stand_by_code(typed) is stand, typed
    assert stand_by_code('KJ-000001') is None and stand_by_code('') is None
    view = stand_view(stand)
    assert view['code'] == stand.code and view['tare_grams'] == 182.4
    assert view['category'] == {'id': floor['earrings'].id, 'name': floor['earrings'].name, 'karat': 21}
    assert view['safe_box'] == {'id': floor['showroom'].id, 'name': floor['showroom'].name}
    assert view['category_grams'] == {'grams': 0.0, 'is_balance': False}, (
        "its category's grams in its place -- it holds none of its own; a movement until the place is counted")


def test_a_category_with_a_stand_at_work_is_not_turned_to_by_the_piece(floor):
    from services.pieces import PieceRefused, set_tracking
    from services.stands import set_active
    stand = _new(floor)
    with pytest.raises(PieceRefused) as refused:
        set_tracking(floor['earrings'], tracking='piece')
    assert refused.value.code == 'category_has_stands'
    set_active(stand, False, by='t', now=NOW)
    set_tracking(floor['earrings'], tracking='piece')
    assert floor['earrings'].tracking == 'piece'
    _refused('stand_category_by_piece', lambda: set_active(stand, True, by='t', now=NOW))


def test_the_routes(floor):
    from app import app as flask_app
    from tests.test_count_return import _headers_for
    seller = _headers_for('items.view')
    keeper = _headers_for('items.view', 'items.edit')
    from flask import g
    raw = flask_app.test_client()

    class _As:
        """Each request as its user: the user read is kept in g for the context."""
        def __getattr__(self, verb):
            def call(*a, **k):
                g.pop('current_user', None)
                return getattr(raw, verb)(*a, **k)
            return call
    client = _As()
    body = {'category_id': floor['earrings'].id, 'safe_box_id': floor['showroom'].id, 'name': 'ستاند 1',
            'tare_grams': 182.4, 'tare_source': 'scale'}
    assert client.post('/api/stands', json=body, headers=seller).status_code == 403
    made = client.post('/api/stands', json=body, headers=keeper)
    assert made.status_code == 201, made.get_data(as_text=True)[:300]
    stand = made.get_json()['stand']
    again = client.post('/api/stands', json=body, headers=keeper)
    assert (again.status_code, again.get_json()['error']) == (400, 'stand_name_taken')

    read = client.get(f'/api/stands/lookup?code={stand["code"].lower()}', headers=seller)
    assert read.status_code == 200 and read.get_json()['stand']['id'] == stand['id']
    assert client.get('/api/stands/lookup?code=KJS-999999', headers=seller).status_code == 404
    listed = client.get(f'/api/stands?category_id={floor["earrings"].id}', headers=seller).get_json()['stands']
    assert [s['id'] for s in listed] == [stand['id']]

    tare = client.post(f'/api/stands/{stand["id"]}/tare', json={'tare_grams': 190, 'tare_source': 'typed'},
                       headers=keeper)
    assert (tare.status_code, tare.get_json()['error']) == (400, 'stand_reason_needed')
    stop = client.patch(f'/api/stands/{stand["id"]}', json={'is_active': False}, headers=keeper)
    assert stop.status_code == 200 and stop.get_json()['stand']['is_active'] is False
    gone = client.get(f'/api/stands/lookup?code={stand["code"]}', headers=seller)
    assert (gone.status_code, gone.get_json()['error']) == (400, 'stand_stopped')


# ── س2: its label -- the code and the karat, its category and its name; no weight, no chip ──

def test_its_label_says_its_code_karat_category_and_name_no_weight(floor):
    from services.stands import stand_label_faces, stand_label_zpl
    stand = _new(floor)
    faces = stand_label_faces(stand)
    assert (faces['code'], faces['number'], faces['karat'], faces['weight']) == (stand.code, stand.code, '21K', None)
    assert faces['name'].startswith('ستاند 1 · '), 'its own name first: a narrow face cuts the category\'s end'
    floor['earrings'].name = 'حلق ذهب 21'
    db.session.flush()
    assert stand_label_faces(stand)['name'] == 'ستاند 1 · حلق ذهب 21', 'a name of the shop\'s fits whole'
    zpl = stand_label_zpl(stand)
    assert stand.code in zpl and '^RFW' not in zpl, 'no chip: a stand is read by its printed code'


def test_its_label_printed_on_the_shops_printer_in_its_turn(floor):
    from app import app as flask_app
    from flask import g
    from tests.test_count_return import _headers_for
    from tests.test_label_setup import Printer
    from tests.test_print_engine import _printer
    stand = _new(floor)
    printer = _printer()
    device = Printer()
    try:
        printer.host, printer.port = '127.0.0.1', device.port
        db.session.flush()
        keeper = _headers_for('items.view', 'items.edit')
        g.pop('current_user', None)
        r = flask_app.test_client().post(f'/api/stands/{stand.id}/print', json={'printer_id': printer.id},
                                         headers=keeper)
        assert r.status_code == 200, r.get_data(as_text=True)[:300]
        sent = [t for t in device.received if stand.code in t]
        assert sent and '^RFW' not in sent[-1]
        g.pop('current_user', None)
        preview = flask_app.test_client().get(f'/api/stands/{stand.id}/label-preview', headers=keeper)
        assert preview.status_code == 200 and preview.get_json()['faces']['code'] == stand.code
        from services.stands import set_active
        set_active(stand, False, by='t', now=NOW)
        db.session.flush()
        g.pop('current_user', None)
        stopped = flask_app.test_client().post(f'/api/stands/{stand.id}/print', json={'printer_id': printer.id},
                                               headers=keeper)
        assert (stopped.status_code, stopped.get_json()['error']) == (400, 'stand_stopped')
    finally:
        device.close()
