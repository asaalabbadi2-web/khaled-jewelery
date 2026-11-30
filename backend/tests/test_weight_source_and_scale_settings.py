"""Reading the scale (ADR-106; the owner, 30 Nov 2026).

The shop's scale is read in the browser (Web Serial, on its own computer);
the server keeps two things of it:

1. its port's settings -- the scale's own, written in the system's settings
   to match its menu: the baud rate, the frame (data bits, parity, stop bits)
   and the flow control; a policy, level 1. Anything the scale and Web Serial
   do not speak is refused in words, never saved as a default;
2. where a weight came from, on a piece and on a scrap purchase's line:
   'scale' or 'typed' -- what the screen says; a weight sent with no word is
   unknown (NULL), never guessed; any other word refused before anything is
   written. It is a record the owner follows, not a proof: the server cannot
   tell a typed number from a read one.

Run:
    python -m pytest tests/test_weight_source_and_scale_settings.py -v
"""
from datetime import date

import pytest
from flask import g

from models import Invoice, InvoiceItem, Item, Settings, db
from services.pieces import PieceRefused, open_coding, piece_view, register_piece
from tests.test_coding_open_batch import _bangles
from tests.retraction_world import world  # noqa: F401 (fixture)
from tests.test_melting_and_renewal_go_one_way import _holds, _safe
from tests.test_stock_count import NOW


@pytest.fixture(autouse=True)
def _behind_the_fence(db_fence):
    Settings.query.first().receiving_from = date(2026, 1, 1)
    db.session.flush()
    yield


def _client():
    from tests.test_wage_treatment_follows_the_setting import flask_app
    g.pop('current_user', None)
    return flask_app.test_client()


def _batch():
    showroom, bangles = _safe('showroom'), _bangles()
    _holds(showroom, 21, 100.0)
    return open_coding(safe_box_id=showroom.id, category_id=bangles.id, weight=None, by='t', now=NOW)


# ── 1. the port's settings ───────────────────────────────────────────────────

def _patch(auth_headers, changes):
    client = _client()
    seen = client.get('/api/settings/versions', headers=auth_headers).get_json()['versions']
    g.pop('current_user', None)
    return client.patch('/api/settings', headers=auth_headers, json={
        'changes': changes, 'versions': {k: seen.get(k, 0) for k in changes}, 'reason': 'إعداد الميزان'})


def test_the_scales_settings_default_to_its_factory_9600_8n1_no_flow(auth_headers):
    said = _client().get('/api/settings', headers=auth_headers).get_json()
    assert (said['scale_baud_rate'], said['scale_frame'], said['scale_flow_control']) == (9600, '8N1', 'none')


def test_the_scales_settings_saved_as_its_menu_says(auth_headers):
    r = _patch(auth_headers, {'scale_baud_rate': 2400, 'scale_frame': '7E1', 'scale_flow_control': 'hardware'})
    assert r.status_code == 200, r.get_data(as_text=True)[:300]
    s = Settings.query.first()
    assert (s.scale_baud_rate, s.scale_frame, s.scale_flow_control) == (2400, '7E1', 'hardware')


@pytest.mark.parametrize('change', [{'scale_baud_rate': 1234}, {'scale_baud_rate': 'fast'},
                                    {'scale_frame': '9X3'}, {'scale_flow_control': 'xonxoff'}])
def test_what_the_scale_and_the_browser_do_not_speak_is_refused(auth_headers, change):
    r = _patch(auth_headers, change)
    assert r.status_code == 400 and r.get_json()['error'] == 'invalid_scale_settings', r.get_data(as_text=True)[:300]
    assert r.get_json()['message']
    s = Settings.query.first()
    assert (s.scale_baud_rate, s.scale_frame, s.scale_flow_control) == (9600, '8N1', 'none'), 'nothing saved'


# ── 2. where a weight came from ──────────────────────────────────────────────

def test_a_pieces_weight_from_the_scale_or_typed_kept_and_said():
    batch = _batch()
    read = register_piece(batch, weight=12.4, wage=10, weight_source='scale', by='t', now=NOW)
    typed = register_piece(batch, weight=9.0, wage=10, weight_source='typed', by='t', now=NOW)
    old = register_piece(batch, weight=7.5, wage=10, by='t', now=NOW)
    assert [p.weight_source for p in (read, typed, old)] == ['scale', 'typed', None], 'none sent: unknown'
    assert piece_view(read)['weight_source'] == 'scale'


def test_a_word_not_known_is_refused_before_the_piece_is_made():
    batch = _batch()
    before = Item.query.count()
    with pytest.raises(PieceRefused) as refused:
        register_piece(batch, weight=12.4, wage=10, weight_source='guess', by='t', now=NOW)
    assert refused.value.code == 'weight_source_invalid'
    assert Item.query.count() == before


def test_the_station_sends_it(auth_headers):
    batch = _batch()
    r = _client().post('/api/pieces', headers=auth_headers, json={
        'coding_id': batch.id, 'weight': 12.4, 'wage': 10, 'weight_source': 'scale', 'request_key': 'ws-1'})
    assert r.status_code == 201, r.get_data(as_text=True)[:300]
    assert r.get_json()['piece']['weight_source'] == 'scale'
    assert db.session.get(Item, r.get_json()['piece']['id']).weight_source == 'scale'


def _scrap_purchase(world, source, **extra):
    from tests.test_attachments import _scrap_purchase as base
    payload = base(world, **extra)
    if source is not None:
        payload['items'][0]['weight_source'] = source
    return payload


def test_a_scrap_lines_weight_from_the_scale_kept_and_said(auth_headers, world):
    r = _client().post('/api/invoices', headers=auth_headers, json=_scrap_purchase(world, 'scale'))
    assert r.status_code == 201, r.get_data(as_text=True)[:300]
    line = InvoiceItem.query.filter_by(invoice_id=r.get_json()['id']).one()
    assert line.weight_source == 'scale'
    assert line.to_dict()['weight_source'] == 'scale'
    r = _client().post('/api/invoices', headers=auth_headers, json=_scrap_purchase(world, None))
    assert InvoiceItem.query.filter_by(invoice_id=r.get_json()['id']).one().weight_source is None


def test_a_scrap_lines_unknown_word_refused_before_anything_is_written(auth_headers, world):
    before = Invoice.query.count()
    r = _client().post('/api/invoices', headers=auth_headers, json=_scrap_purchase(world, 'guess'))
    assert r.status_code == 400 and r.get_json()['error'] == 'weight_source_invalid', r.get_data(as_text=True)[:300]
    assert Invoice.query.count() == before

