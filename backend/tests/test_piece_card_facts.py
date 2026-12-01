"""A piece read is shown whole (the owner, 1 Dec 2026: «عند قراءة بطاقة قطعه ان تظهر مواصفات القطعه
وصورتها»). A piece has no photo of its own: its model's is what it looks like (ADR-093 §7). The laws:
  - a piece's view -- what «تحقّق من بطاقة» and the station read -- says its model's photo and
    thumbnail, its category and its description, beside what it said before;
  - the items' list the sale reads sends a piece its model's thumbnail and photo, read at once for the
    whole list -- not one question a piece;
  - a piece with no model, or a model with no photo, says none.

Run:
    python -m pytest tests/test_piece_card_facts.py -v
"""
from flask import g

from models import db
from services.pieces import piece_view
from tests.test_piece_models import _bangles, _model, _pair, _piece, app, fenced  # noqa: F401


def _listed(auth_headers, *ids):
    from app import app as flask_app
    g.pop('current_user', None)
    rows = flask_app.test_client().get('/api/items', headers=auth_headers).get_json()
    return {r['id']: r for r in rows if r['id'] in ids}


def test_a_pieces_view_says_its_models_photo_its_category_and_its_description(fenced):
    category, _ = _bangles()
    photo, thumbnail = _pair()
    model = _model(category, photo_id=photo, thumbnail_id=thumbnail)
    piece = _piece(category, model)
    piece.description = 'رقم المصفاة 0042'
    db.session.flush()
    view = piece_view(piece)
    assert view['model'] == {'id': model.id, 'name': model.name, 'photo_id': photo, 'thumbnail_id': thumbnail}
    assert (view['category_id'], view['category_name']) == (category.id, category.name)
    assert view['description'] == 'رقم المصفاة 0042'


def test_no_model_or_no_photo_says_none(fenced):
    category, _ = _bangles()
    bare = _model(category, name='بلا صورة')
    piece = _piece(category, bare)
    assert (piece_view(piece)['model']['photo_id'], piece_view(piece)['model']['thumbnail_id']) == (None, None)
    piece.model_id = None
    db.session.flush()
    assert piece_view(piece)['model'] is None


def test_the_items_list_sends_a_piece_its_models_thumbnail_and_photo(fenced, auth_headers):
    category, _ = _bangles()
    photo, thumbnail = _pair()
    shown = _piece(category, _model(category, photo_id=photo, thumbnail_id=thumbnail))
    bare = _piece(category, _model(category, name='بلا صورة'))
    rows = _listed(auth_headers, shown.id, bare.id)
    assert (rows[shown.id]['model_thumbnail_id'], rows[shown.id]['model_photo_id']) == (thumbnail, photo)
    assert (rows[bare.id]['model_thumbnail_id'], rows[bare.id]['model_photo_id']) == (None, None)


def test_the_items_list_reads_the_models_once(fenced, auth_headers):
    from sqlalchemy import event
    category, _ = _bangles()
    pieces = [_piece(category, _model(category, name=f'موديل {n}', photo_id=p, thumbnail_id=t))
              for n, (p, t) in enumerate(_pair(salt=bytes([n])) for n in range(4))]
    asked = []

    def count(_conn, _cursor, statement, *_):
        if 'piece_model' in statement.lower():
            asked.append(statement)
    event.listen(db.engine, 'before_cursor_execute', count)
    try:
        rows = _listed(auth_headers, *(p.id for p in pieces))
    finally:
        event.remove(db.engine, 'before_cursor_execute', count)
    assert len(rows) == 4
    assert len(asked) == 1, 'the models read once for the list, not once a piece'
