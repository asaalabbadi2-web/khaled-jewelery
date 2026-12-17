"""A piece's coding undone, its grams back to the place's unclassified -- the category was the mistake.

The owner, 17 Dec 2026: sets coded as necklaces from KJ-004000 -- 58 pieces, 1,217.23 g -- were undone and
coded again as sets. Undoing gave their grams back to «عقد ذهب 21» (their category, under no number); coding
them as sets took the same grams again from «بلا تصنيف 21». The unclassified ran out, the station refused the
sets still to code, and «عقد ذهب 21» held 1,178.59 g no necklace was there for. «اتفق مع توصيتك»: the undoing
asks where the grams go --

1. its category, as ever (the default); or the place's unclassified of its karat, when the category was the
   mistake: no entry, the place's grams as they were, the category's free grams as before the piece;
2. only a piece of an open batch (coded from the unclassified, piece by piece): a weighed batch's grams are
   its rest to code, a receipt's its line's -- refused, nothing written (tests/test_piece_uncode_receipt.py);
3. several at once, all or none; the routes take it; a piece's view says whether it may; its history says
   where its gold went.

Run:
    python -m pytest tests/test_piece_uncode_to_unclassified.py -v
"""
import pytest

from models import JournalEntry, StockLineAllocation, db
from services.pieces import PieceRefused, mount_tag, open_coding, piece_view, register_piece
from services.stock_ledger import category_held
from tests.test_coding_open_batch import _bangles, _bought, _place_balance, _behind_the_fence, _unclassified  # noqa: F401
from tests.test_melting_and_renewal_go_one_way import _holds, _safe
from tests.test_stock_count import NOW


def _wrongly_coded(*weights, held=None):
    """Pieces coded from the showroom's unclassified 21 into the wrong category's open batch."""
    showroom, necklaces, sets = _safe('showroom'), _bangles(), _bangles()
    _holds(showroom, 21, held if held is not None else round(sum(weights), 3))
    batch = open_coding(safe_box_id=showroom.id, category_id=necklaces.id, weight=None, by='t', now=NOW)
    pieces = [register_piece(batch, weight=w, wage=10, by='t', now=NOW) for w in weights]
    for p in pieces:
        mount_tag(p, by='t', now=NOW)
    return showroom, necklaces, sets, batch, pieces


def test_its_grams_back_to_the_unclassified_no_entry_the_place_as_it_was():
    from services.pieces import uncode_piece
    showroom, necklaces, _, _, [piece] = _wrongly_coded(12.4, held=30.0)
    entries, balance = JournalEntry.query.count(), _place_balance(showroom)
    unclassified, free = _unclassified(showroom), category_held(showroom, 21, necklaces.id) - 12.4
    uncode_piece(piece, reason='تصنيف خطأ', by='manager', now=NOW, to_unclassified=True)
    assert _unclassified(showroom) == pytest.approx(unclassified + 12.4), 'its grams the place\'s unclassified'
    assert category_held(showroom, 21, necklaces.id) == pytest.approx(free), 'nothing left on the wrong category'
    assert not StockLineAllocation.query.filter_by(item_id=piece.id).count()
    assert (JournalEntry.query.count(), _place_balance(showroom)) == (entries, balance), 'no entry'
    assert piece.uncoded_at == NOW


def test_coded_again_in_its_right_category_the_station_does_not_refuse():
    """The day's case, small: the unclassified only enough for the pieces once."""
    from services.pieces import uncode_piece
    showroom, necklaces, sets, _, [piece] = _wrongly_coded(16.29)
    assert _unclassified(showroom) == pytest.approx(0.0)
    uncode_piece(piece, reason='تصنيف خطأ', by='manager', now=NOW, to_unclassified=True)
    right = open_coding(safe_box_id=showroom.id, category_id=sets.id, weight=None, by='t', now=NOW)
    again = register_piece(right, weight=16.29, wage=10, by='t', now=NOW)
    assert again.category_id == sets.id
    assert category_held(showroom, 21, necklaces.id) == pytest.approx(0.0), 'no necklace grams with no necklace'


def test_to_its_category_as_ever_the_next_category_refused():
    """The default unchanged -- and why the choice: the grams stay on the wrong category."""
    from services.pieces import uncode_piece
    showroom, necklaces, sets, _, [piece] = _wrongly_coded(16.29)
    uncode_piece(piece, reason='رُمّزت بالخطأ', by='manager', now=NOW)
    assert category_held(showroom, 21, necklaces.id) == pytest.approx(16.29)
    right = open_coding(safe_box_id=showroom.id, category_id=sets.id, weight=None, by='t', now=NOW)
    with pytest.raises(PieceRefused) as refused:
        register_piece(right, weight=16.29, wage=10, by='t', now=NOW)
    assert refused.value.code == 'piece_more_than_held'


def test_a_weighed_batchs_piece_refused_nothing_written():
    from services.pieces import uncode_piece
    showroom, bangles = _safe('showroom'), _bangles()
    _bought(showroom, bangles, 30.0)
    batch = open_coding(safe_box_id=showroom.id, category_id=bangles.id, weight=30.0, by='t', now=NOW)
    piece = register_piece(batch, weight=12.0, wage=10, by='t', now=NOW)
    with pytest.raises(PieceRefused) as refused:
        uncode_piece(piece, reason='تصنيف خطأ', by='manager', now=NOW, to_unclassified=True)
    assert refused.value.code == 'uncode_unclassified_open_batch_only'
    assert piece.uncoded_at is None and StockLineAllocation.query.filter_by(item_id=piece.id).count()


def test_several_at_once_all_or_none():
    from services.pieces import uncode_pieces
    from tests.test_piece_transfer import _sold
    showroom, necklaces, _, _, pieces = _wrongly_coded(1.9, 4.35, 9.0)
    unclassified = _unclassified(showroom)
    uncode_pieces([p.id for p in pieces[:2]], reason='تصنيف خطأ', by='manager', now=NOW, to_unclassified=True)
    assert _unclassified(showroom) == pytest.approx(unclassified + 6.25)
    assert pieces[2].uncoded_at is None
    _sold(showroom, pieces[2])
    with pytest.raises(PieceRefused):
        uncode_pieces([pieces[2].id], reason='تصنيف خطأ', by='manager', now=NOW, to_unclassified=True)


def test_a_view_says_whether_it_may_and_the_history_where_its_gold_went():
    from services.piece_history import piece_history
    from services.pieces import uncode_piece
    showroom, bangles = _safe('showroom'), _bangles()
    _bought(showroom, bangles, 30.0)
    weighed = open_coding(safe_box_id=showroom.id, category_id=bangles.id, weight=30.0, by='t', now=NOW)
    kept = register_piece(weighed, weight=12.0, wage=10, by='t', now=NOW)
    assert piece_view(kept)['uncode_to_unclassified'] is False
    _, _, _, _, [piece] = _wrongly_coded(5.0)
    assert piece_view(piece)['uncode_to_unclassified'] is True
    uncode_piece(piece, reason='تصنيف خطأ', by='manager', now=NOW, to_unclassified=True)
    said = [e['words'] for e in piece_history(piece) if e['kind'] == 'uncoded']
    assert said and '«بلا تصنيف»' in said[0], said


def test_the_routes_take_it(app, auth_headers):
    from flask import g
    from tests.test_wage_treatment_follows_the_setting import flask_app
    client = flask_app.test_client()
    showroom, _, _, _, [a, b, c] = _wrongly_coded(1.9, 1.16, 2.0)
    unclassified = _unclassified(showroom)
    g.pop('current_user', None)
    r = client.post(f'/api/pieces/{a.id}/uncode', headers=auth_headers,
                    json={'reason': 'تصنيف خطأ', 'to_unclassified': True})
    assert r.status_code == 200, r.get_data(as_text=True)
    g.pop('current_user', None)
    r = client.post('/api/pieces/uncode', headers=auth_headers,
                    json={'piece_ids': [b.id, c.id], 'reason': 'تصنيف خطأ', 'to_unclassified': True})
    assert r.status_code == 200, r.get_data(as_text=True)
    db.session.expire_all()
    assert _unclassified(showroom) == pytest.approx(unclassified + 5.06)
