"""A count's weight from the scale (ADR-106; the owner, 3 Dec 2026). The count
screen reads the shop's scale as the coding station and a scrap purchase do,
and says where each counted weight came from. The laws:
  - a line counted keeps its weight's source -- 'scale' or 'typed', as said;
    counted again, the last count's;
  - a weight sent with no word is unknown (NULL), never guessed;
  - any other word is refused before anything is written;
  - the line the screen reads back says it.

Run:
    python -m pytest tests/test_count_weight_source.py -v
"""
import pytest
from flask import g

from models import InventoryCountLine
from services.scale import WeightSourceInvalid
from tests.test_stock_count import NOW, _category, _safe, _stock, app, rollback_after_each  # noqa: F401


def _session(box):
    from services.inventory_count_service import InventoryCountService as S
    session = S.open_session(branch_id=None, safe_box_id=box.id, opened_by='t', now=NOW)
    S.populate_lines(session)
    return session


def _record(session, box, category, grams, source):
    from services.inventory_count_service import InventoryCountService as S
    return S.record_count(session, category_id=category.id, karat=21, counted_weight=grams, counted_by='t',
                          now=NOW, safe_box_id=box.id, weight_source=source)


def test_a_counted_line_keeps_where_its_weight_came_from(app):
    box, ring = _safe(), _category()
    _stock(box, 20.0, ring)
    session = _session(box)
    assert _record(session, box, ring, 19.5, 'scale').weight_source == 'scale'
    assert _record(session, box, ring, 19.75, 'typed').weight_source == 'typed', 'counted again: the last count'
    assert _record(session, box, ring, 19.75, None).weight_source is None, 'not said: unknown, never guessed'


def test_another_word_is_refused_before_anything_is_written(app):
    box, ring = _safe(), _category()
    _stock(box, 20.0, ring)
    session = _session(box)
    with pytest.raises(WeightSourceInvalid):
        _record(session, box, ring, 19.5, 'guess')
    line = InventoryCountLine.query.filter_by(session_id=session.id, category_id=ring.id).one()
    assert (line.counted_weight, line.weight_source) == (None, None)


def test_the_entry_route_takes_it_and_reads_it_back(app, auth_headers):
    box, ring = _safe(), _category()
    _stock(box, 20.0, ring)
    session = _session(box)
    client = app.test_client()
    body = {'category_id': ring.id, 'karat': 21, 'counted_weight': 19.5, 'safe_box_id': box.id}
    g.pop('current_user', None)
    said = client.put(f'/api/inventory/count/{session.id}/entry', headers=auth_headers,
                      json={**body, 'weight_source': 'scale'})
    assert said.status_code == 200, said.get_json()
    assert said.get_json()['weight_source'] == 'scale'
    g.pop('current_user', None)
    refused = client.put(f'/api/inventory/count/{session.id}/entry', headers=auth_headers,
                         json={**body, 'counted_weight': 1.0, 'weight_source': 'guess'})
    assert refused.status_code == 400
    assert 'مصدر الوزن' in refused.get_json()['error']
    line = InventoryCountLine.query.filter_by(session_id=session.id, category_id=ring.id).one()
    assert (line.counted_weight, line.weight_source) == (19.5, 'scale')
