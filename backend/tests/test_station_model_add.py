"""A model added at the coding station (the owner, 9 Dec 2026: «اليس من الافضل اضافة الموديل في شاشة ترميز
القطع؟» -- «المرمّز يضيف، والصورة اختيارية»).

A piece of a model not set up sent the coder to the models' screen, or it was coded «بلا موديل» --
52 such pieces on the 8 Dec copy. Now, at the station:

1. whoever codes adds it -- items.create, the right a piece is coded with; not without it;
2. its name, and its photo if one is taken -- sent by the same right; its category its line's or
   its batch's, never one sent;
3. a name the category has -- its letters as a search reads them -- is that model, chosen, not a
   second one; one stopped is said so;
4. its supplier's code, expected wage, stones and sizes are the models' screen's: not taken here.

Run:
    python -m pytest tests/test_station_model_add.py -v
"""
import io

import pytest
from flask import g

from models import PieceModel, db
from services.pieces import open_coding
from tests.test_attachments import jpeg
from tests.test_coding_open_batch import _bangles, _behind_the_fence  # noqa: F401
from tests.test_count_return import _headers_for
from tests.test_melting_and_renewal_go_one_way import _holds, _safe
from tests.test_stock_count import NOW


@pytest.fixture
def media(tmp_path, monkeypatch):
    monkeypatch.setenv('MEDIA_ROOT', str(tmp_path / 'media'))


def _batch():
    showroom, bangles = _safe('showroom'), _bangles()
    _holds(showroom, 21, 50.0)
    return open_coding(safe_box_id=showroom.id, category_id=bangles.id, weight=None, by='t', now=NOW), bangles


def _client():
    from tests.test_wage_treatment_follows_the_setting import flask_app
    g.pop('current_user', None)
    return flask_app.test_client()


def _add(headers, **body):
    return _client().post('/api/pieces/models', headers=headers, json=body)


def test_whoever_codes_adds_it_its_category_the_batchs():
    batch, bangles = _batch()
    other = _bangles()
    coder = _headers_for('items.view', 'items.create')
    r = _add(coder, coding_id=batch.id, name='بنجرة الشمس', category_id=other.id, supplier_code='X1',
             expected_wage_per_gram=12)
    assert r.status_code == 201, r.get_data(as_text=True)
    body = r.get_json()
    assert body['added'] is True and body['model']['category']['id'] == bangles.id, 'the batch\'s, not one sent'
    model = db.session.get(PieceModel, body['model']['id'])
    assert (model.supplier_code, model.expected_wage_per_gram) == (None, None), 'the models\' screen\'s'
    assert model.created_by.startswith('cr_'), 'who added it'


def test_not_without_the_right_a_piece_is_coded_with():
    batch, _ = _batch()
    assert _add(_headers_for('items.view'), coding_id=batch.id, name='بنجرة القمر').status_code == 403


def test_a_name_the_category_has_is_that_model_however_its_letters_are_written():
    batch, _ = _batch()
    coder = _headers_for('items.view', 'items.create')
    first = _add(coder, coding_id=batch.id, name='بنجرة الشمس').get_json()['model']
    r = _add(coder, coding_id=batch.id, name='بنجره الشمس')
    assert r.status_code == 200 and r.get_json()['added'] is False
    assert r.get_json()['model']['id'] == first['id'], 'chosen, not a second one'
    db.session.get(PieceModel, first['id']).is_active = False
    db.session.flush()
    r = _add(coder, coding_id=batch.id, name='بنجرة الشمس')
    assert r.status_code == 400 and r.get_json()['error'] == 'model_stopped'


def test_its_photo_sent_by_whoever_codes(media):
    batch, _ = _batch()
    coder = _headers_for('items.view', 'items.create')
    ids = {}
    for role in ('model_photo', 'model_thumbnail'):
        r = _client().post('/api/attachments', headers=coder, content_type='multipart/form-data',
                           data={'role': role, 'file': (io.BytesIO(jpeg(salt=role.encode())), 'm.jpg')})
        assert r.status_code == 201, r.get_data(as_text=True)
        ids[role] = r.get_json()['id']
    r = _add(coder, coding_id=batch.id, name='بنجرة النجمة', photo_id=ids['model_photo'],
             thumbnail_id=ids['model_thumbnail'])
    assert r.status_code == 201, r.get_data(as_text=True)
    assert (r.get_json()['model']['photo_id'], r.get_json()['model']['thumbnail_id']) == \
        (ids['model_photo'], ids['model_thumbnail'])


def test_a_name_is_needed():
    batch, _ = _batch()
    r = _add(_headers_for('items.view', 'items.create'), coding_id=batch.id, name='  ')
    assert r.status_code == 400
