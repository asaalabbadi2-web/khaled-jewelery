"""A receipt's piece registered by mistake, its coding undone at the station (the owner, 30 Nov 2026:
«صلاحية منفصلة»).

A weight typed wrong at the station passed the unusual-weight question, and the piece stood: never
edited (its weight a book fact, printed on its label, written in its chip), never deleted (the
books name it). Undoing a stock batch's piece was the manager's alone; a receipt's had no way back.
Registering a piece writes no entry -- it puts its number on the line's allocations -- and its wage
is its share of the invoice's, read, not kept. So:

1. a receipt's piece, held, its coding undone as a batch's is: its number lifted off the line's
   allocations, no entry; its grams the line's rest again, to code anew; its number kept, never
   used again; the line counts it no more -- its pieces, its share of the wage, its receipt's
   cancelling;
2. not once the line's rest was closed, or a piece took the count's surplus over it: its entry
   was written on the pieces as they stood -- a count's after; nor once it moved from where its
   line put it: brought back first, its grams then the line's own again;
3. a split's part still not: its split has its own entry;
4. its own permission, «إلغاء ترميز قطعة» (items.uncode): the manager's, and whoever the owner
   gives it -- the coder at the station. The batch undone stays the manager's (items.delete).

Run:
    python -m pytest tests/test_piece_uncode_receipt.py -v
"""
import pytest
from flask import g

from models import InvoiceItem, JournalEntry, StockLineAllocation, db
from services.coding_rest import close_rest
from services.pieces import (PieceRefused, line_pieces, line_rest, line_view, piece_held, pieces_weight,
                             register_piece)
from tests.test_piece_registration import bangles_by_the_piece  # noqa: F401
from tests.test_piece_sale import _piece
from tests.test_receiving_correction import showroom  # noqa: F401
from tests.test_stock_count import NOW, roles  # noqa: F401
from tests.test_supplier_purchase_effect import app, rollback_after_each, world  # noqa: F401


@pytest.fixture(autouse=True)
def _fence(app, rollback_after_each):
    yield


def _refused(call):
    with pytest.raises(PieceRefused) as refused:
        call()
    return refused.value.code


def _received_piece(auth_headers, world, showroom, bangles_by_the_piece):
    """A 20 g receipt line, not yet invoiced, a piece of 14.37 g coded from it."""
    piece = _piece(auth_headers, world, showroom, bangles_by_the_piece, invoiced=False)
    return piece, db.session.get(InvoiceItem, piece.receipt_item_id)


def test_a_receipts_piece_undone_its_grams_the_lines_rest_again_no_entry(auth_headers, world, roles, showroom,
                                                                         bangles_by_the_piece):
    from services.pieces import uncode_piece
    piece, line = _received_piece(auth_headers, world, showroom, bangles_by_the_piece)
    assert line_rest(line) == pytest.approx(5.63)
    entries = JournalEntry.query.count()
    uncode_piece(piece, reason='وزن مكتوب خطأ', by='coder', now=NOW)
    assert piece_held(piece.id) == 0.0, 'no longer a piece in the stock'
    assert not StockLineAllocation.query.filter_by(item_id=piece.id).count(), 'its number lifted off the line'
    assert JournalEntry.query.count() == entries, 'no entry'
    assert line_rest(line) == pytest.approx(20.0), 'its grams to code again'
    assert pieces_weight(line) == 0.0 and line_pieces(line) == [], 'the line counts it no more'
    assert line_view(line)['pieces'] == 0
    assert (piece.uncoded_at, piece.uncoded_by, piece.uncode_reason) == (NOW, 'coder', 'وزن مكتوب خطأ')
    again = register_piece(line, weight=14.73, by='coder', now=NOW)
    assert again.item_code != piece.item_code, 'a new number: the old one is never used again'
    assert line_rest(line) == pytest.approx(5.27)


def test_not_once_the_lines_rest_was_closed(auth_headers, world, roles, showroom, bangles_by_the_piece):
    from services.pieces import uncode_piece
    piece, line = _received_piece(auth_headers, world, showroom, bangles_by_the_piece)
    register_piece(line, weight=5.6, by='t', now=NOW)                            # 0.03 g left
    close_rest(line, reason='فرق الميزان', by='t', now=NOW)
    assert _refused(lambda: uncode_piece(piece, reason='x', by='t', now=NOW)) == 'piece_uncode_rest_closed'
    assert piece_held(piece.id) > 0


def test_not_once_a_piece_took_the_counts_surplus_over_it(auth_headers, world, roles, showroom,
                                                          bangles_by_the_piece):
    from services.pieces import uncode_piece
    piece, line = _received_piece(auth_headers, world, showroom, bangles_by_the_piece)
    last = register_piece(line, weight=5.65, by='t', now=NOW, over_rest_reason='فرق الميزان')
    for p in (piece, last):
        assert _refused(lambda: uncode_piece(p, reason='x', by='t', now=NOW)) == 'piece_uncode_rest_closed'


def test_the_receipt_is_cancelled_once_its_pieces_are_undone(auth_headers, world, roles, showroom,
                                                            bangles_by_the_piece):
    from services.pieces import uncode_piece
    piece, line = _received_piece(auth_headers, world, showroom, bangles_by_the_piece)
    assert pieces_weight(line) > 0
    uncode_piece(piece, reason='وزن مكتوب خطأ', by='t', now=NOW)
    assert pieces_weight(line) == 0.0, '«للاستلام قطع مسجَّلة: تُلغى قطعه أولًا» -- now they are'


def test_its_own_permission_the_managers_and_whoever_is_given_it(auth_headers, world, roles, showroom,
                                                                  bangles_by_the_piece):
    from permissions import ALL_PERMISSIONS, ROLE_PERMISSIONS
    from tests.test_count_return import _headers_for
    from tests.test_wage_treatment_follows_the_setting import flask_app
    assert ALL_PERMISSIONS['items.uncode'] == 'إلغاء ترميز قطعة'
    assert 'items.uncode' in ROLE_PERMISSIONS['manager']
    piece, _ = _received_piece(auth_headers, world, showroom, bangles_by_the_piece)
    client = flask_app.test_client()
    deleter = _headers_for('items.view', 'items.delete')
    g.pop('current_user', None)
    assert client.post(f'/api/pieces/{piece.id}/uncode', headers=deleter, json={'reason': 'x'}).status_code == 403, \
        'its own permission, not deleting items'
    coder = _headers_for('items.view', 'items.create', 'items.uncode')
    g.pop('current_user', None)
    r = client.post(f'/api/pieces/{piece.id}/uncode', headers=coder, json={'reason': 'وزن مكتوب خطأ'})
    assert r.status_code == 200, r.get_data(as_text=True)
    assert r.get_json()['piece']['uncoded_at']


def test_not_once_it_moved_from_where_its_line_put_it(auth_headers, world, roles, showroom, bangles_by_the_piece):
    """Its grams go back to its line's own allocations, where the next piece takes them from: moved by
    a voucher (R3.6), it is brought back first."""
    from services.pieces import uncode_piece
    from tests.test_melting_and_renewal_go_one_way import _safe
    from tests.test_piece_transfer import _transfer
    piece, _ = _received_piece(auth_headers, world, showroom, bangles_by_the_piece)
    branch = _safe('showroom', 'معرض الفرع')
    g.pop('current_user', None)
    r = _transfer(auth_headers, showroom, branch, 14.37, [piece.item_code])
    assert r.status_code == 201, r.get_data(as_text=True)[:400]
    assert _refused(lambda: uncode_piece(piece, reason='x', by='t', now=NOW)) == 'piece_uncode_moved'
    assert piece_held(piece.id) > 0


def test_a_receipts_piece_never_to_the_unclassified_its_grams_its_lines(auth_headers, world, roles, showroom,
                                                                       bangles_by_the_piece):
    """17 Dec 2026: the unclassified is an open batch's piece's only (tests/test_piece_uncode_to_unclassified.py)."""
    from services.pieces import uncode_piece
    piece, line = _received_piece(auth_headers, world, showroom, bangles_by_the_piece)
    code = _refused(lambda: uncode_piece(piece, reason='تصنيف خطأ', by='coder', now=NOW, to_unclassified=True))
    assert code == 'uncode_unclassified_open_batch_only'
    assert piece.uncoded_at is None and line_rest(line) == pytest.approx(5.63)
