"""A count by the stands: each weighed, less its empty weight, the line their sum (ADR-114 س4).

The owner, 14 Dec 2026: four stands of small earrings, hung on the stand itself,
the scale holding each whole. A count weighs each stand as it is; its empty
weight off is what hangs on it:
  1. a reading is a stand of the line's category in the line's place, at work,
     weighed: its gross, its empty weight then, its net -- kept, each; a stand
     weighed again replaces its reading; what is off the stands is one reading
     more («خارج الستاندات»), replaced the same way;
  2. the line's counted weight is its readings' sum, written by the count's one
     writer (record_count) -- a classification takes it from «بلا تصنيف» as any;
  3. a bucket with stands at work is counted by them only: a total typed on it
     is refused (the sum and the total never two);
  4. a session is not closed with a stand of a bucket read in part left unread,
     but with a reason -- kept in its notes;
  5. refused: a stand stopped, of another category or place, weighed under its
     empty weight (more than 0.05 g: the wrong stand, or its empty weight), a
     weight past two places, a session not counting.

Run:
    python -m pytest tests/test_stand_count.py -v
"""
from datetime import datetime

import pytest

from models import InventoryCountLine, db
from tests.test_stock_count import NOW, _category, _safe, _stock, app, roles, rollback_after_each  # noqa: F401


@pytest.fixture
def floor(app):
    from services.stands import create_stand
    box, earrings = _safe(), _category()
    _stock(box, 300.0)                                      # the karat's gold, not yet classified
    a = create_stand(category_id=earrings.id, safe_box_id=box.id, name='ستاند 1', tare=180.0, tare_source='scale',
                     by='t', now=NOW)
    b = create_stand(category_id=earrings.id, safe_box_id=box.id, name='ستاند 2', tare=170.0, tare_source='scale',
                     by='t', now=NOW)
    return {'box': box, 'earrings': earrings, 'a': a, 'b': b}


def _session(floor, kind='periodic'):
    from services.inventory_count_service import InventoryCountService as S
    session = S.open_session(branch_id=None, safe_box_id=floor['box'].id, opened_by='t', now=NOW, session_type=kind)
    S.populate_lines(session)
    return session


def _read(session, floor, stand, gross, source='scale'):
    from services.stand_count import read_stand
    return read_stand(session, safe_box_id=floor['box'].id, category_id=floor['earrings'].id,
                      stand_id=stand.id if stand is not None else None, gross=gross, source=source, by='t', now=NOW)


def _refused(words, call):
    with pytest.raises(ValueError) as refused:
        call()
    assert words in str(refused.value), str(refused.value)


def test_a_stand_weighed_is_its_net_and_the_line_their_sum(floor):
    session = _session(floor)
    line = _read(session, floor, floor['a'], 230.55)
    assert (line.counted_weight, line.weight_source) == (50.55, 'scale')
    line = _read(session, floor, floor['b'], 200.0, source='typed')
    assert (line.counted_weight, line.weight_source) == (80.55, 'typed'), 'one typed: the line is typed'
    line = _read(session, floor, floor['a'], 231.55)
    assert line.counted_weight == 81.55, 'a stand weighed again replaces its reading'
    from models import InventoryCountStandReading as R
    kept = [(r.stand_id, r.gross_grams, r.tare_grams, r.net_grams) for r in R.query.filter_by(line_id=line.id)
            .order_by(R.id)]
    assert sorted(kept) == sorted([(floor['a'].id, 231.55, 180.0, 51.55), (floor['b'].id, 200.0, 170.0, 30.0)])


def test_what_is_off_the_stands_is_one_reading_more(floor):
    session = _session(floor)
    _read(session, floor, floor['a'], 230.0)
    line = _read(session, floor, None, 5.0)
    assert line.counted_weight == 55.0
    line = _read(session, floor, None, 6.25)
    assert line.counted_weight == 56.25, 'weighed again: replaced, not added'


def test_a_bucket_with_stands_is_counted_by_them_only(floor):
    from services.inventory_count_service import InventoryCountService as S
    session = _session(floor)
    _refused('يُعدّ بستانداته', lambda: S.record_count(session, category_id=floor['earrings'].id, karat=21,
                                                       counted_weight=80.0, counted_by='t', now=NOW,
                                                       safe_box_id=floor['box'].id))


def test_the_refusals(floor):
    from services.stands import create_stand, set_active
    session = _session(floor)
    other = _category()
    stranger = create_stand(category_id=other.id, safe_box_id=floor['box'].id, name='ستاند غريب', tare=100.0,
                            tare_source='typed', by='t', now=NOW)
    _refused('ليس من', lambda: _read(session, floor, stranger, 150.0))
    _refused('أقل من وزنه فارغًا', lambda: _read(session, floor, floor['a'], 179.9))
    assert _read(session, floor, floor['a'], 179.96).counted_weight == 0.0, 'within 0.05 g: an empty stand'
    _refused('بخانتين', lambda: _read(session, floor, floor['a'], 230.555))
    set_active(floor['b'], False, by='t', now=NOW)
    _refused('موقوف', lambda: _read(session, floor, floor['b'], 200.0))


def test_a_session_closed_with_a_stand_unread_says_why(floor):
    from services.inventory_count_service import InventoryCountService as S
    session = _session(floor)
    _read(session, floor, floor['a'], 230.0)
    _refused('ستاند 2', lambda: S.close_session(session, force=True, now=NOW))
    S.close_session(session, force=True, now=NOW, stands_missing_reason='الستاند 2 عند التلميع')
    assert session.status == 'closed'
    assert 'ستاند 2' in session.notes and 'الستاند 2 عند التلميع' in session.notes


def test_a_bucket_not_weighed_at_all_is_the_count_s_own_rule(floor):
    """No reading at all: not «read in part» -- the uncounted line follows its session's rule."""
    from services.inventory_count_service import InventoryCountService as S
    session = _session(floor, 'classify')
    S.close_session(session, now=NOW)
    assert session.status == 'closed'


def test_a_classification_by_the_stands_takes_from_the_unclassified(floor):
    session = _session(floor, 'classify')
    _read(session, floor, floor['a'], 230.0)
    line = _read(session, floor, floor['b'], 200.0)
    assert line.counted_weight == 80.0
    rest = InventoryCountLine.query.filter_by(session_id=session.id, category_id=None, karat=21.0).one()
    assert rest.counted_weight == 220.0, '«بلا تصنيف» is what the stands did not take'


def test_the_routes(floor):
    from flask import g

    from app import app as flask_app
    from tests.test_count_return import _headers_for
    session = _session(floor)
    db.session.flush()
    counter = _headers_for('inventory.count')
    body = {'safe_box_id': floor['box'].id, 'category_id': floor['earrings'].id, 'stand_id': floor['a'].id,
            'gross_grams': 230.55, 'weight_source': 'scale'}
    g.pop('current_user', None)
    r = flask_app.test_client().post(f'/api/inventory/count/{session.id}/stand-readings', json=body, headers=counter)
    assert r.status_code == 200, r.get_data(as_text=True)[:300]
    view = r.get_json()
    assert view['line']['counted_weight'] == 50.55
    stands = {s['code']: s for s in view['stands']}
    assert stands[floor['a'].code]['reading']['net_grams'] == 50.55
    assert stands[floor['b'].code]['reading'] is None, 'unread: said so'
    assert view['loose'] is None
    g.pop('current_user', None)
    seen = flask_app.test_client().get(
        f'/api/inventory/count/{session.id}/stands?safe_box_id={floor["box"].id}&category_id={floor["earrings"].id}',
        headers=counter)
    assert seen.status_code == 200 and seen.get_json()['line']['counted_weight'] == 50.55
    g.pop('current_user', None)
    bad = flask_app.test_client().post(f'/api/inventory/count/{session.id}/stand-readings',
                                       json={**body, 'gross_grams': 100}, headers=counter)
    assert bad.status_code == 400 and 'أقل من وزنه فارغًا' in bad.get_json()['error']



# the owner, 15 Dec 2026: «انشأت تصنيف جديد لحلق الاستاند كيف اسجل الوزن الفعلي عليه؟» -- a category new, its
# gold still in «بلا تصنيف»: a session made no line for it (lines were the stock's), so its stands had no
# «عدّ بالستاندات», and a total typed on it is refused -- no way to count it. A session opens a line, its
# expected weight nothing, for every category with a stand at work in its place.

def test_a_new_category_with_stands_has_its_line_in_the_count(floor):
    from services.stands import create_stand
    new = _category()                                   # no gold of its own yet
    create_stand(category_id=new.id, safe_box_id=floor['box'].id, name='ستاند 1', tare=150.0, tare_source='scale',
                 by='t', now=NOW)
    session = _session(floor, 'classify')
    line = InventoryCountLine.query.filter_by(session_id=session.id, category_id=new.id).one()
    assert (line.expected_weight, line.counted_weight) == (0.0, None)
    from services.stand_count import read_stand
    stand = new_stand = __import__('models').StockStand.query.filter_by(category_id=new.id).one()
    line = read_stand(session, safe_box_id=floor['box'].id, category_id=new.id, stand_id=new_stand.id,
                      gross=190.5, source='scale', by='t', now=NOW)
    assert line.counted_weight == 40.5
    rest = InventoryCountLine.query.filter_by(session_id=session.id, category_id=None, karat=21.0).one()
    assert rest.counted_weight == 259.5, '«بلا تصنيف»: its 300 less what the new category took'
    assert stand is new_stand


def test_a_stopped_stand_or_another_place_opens_no_line(floor):
    from services.stands import create_stand, set_active
    new, other = _category(), _category()
    stopped = create_stand(category_id=new.id, safe_box_id=floor['box'].id, name='ستاند 1', tare=150.0,
                           tare_source='scale', by='t', now=NOW)
    set_active(stopped, False, by='t', now=NOW)
    create_stand(category_id=other.id, safe_box_id=_safe().id, name='ستاند 1', tare=150.0, tare_source='scale',
                 by='t', now=NOW)
    session = _session(floor)
    assert InventoryCountLine.query.filter_by(session_id=session.id, category_id=new.id).count() == 0
    assert InventoryCountLine.query.filter_by(session_id=session.id, category_id=other.id).count() == 0
