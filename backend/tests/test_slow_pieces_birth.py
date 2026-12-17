"""A piece sits from its birth when no receipt says when it came (the owner, 18 Dec 2026).

«القطع الراكدة» read a piece's coming into the stock from the dates of the entries its gold was allocated on. A
piece coded from the stock takes its gold from the place's oldest lines -- 2026's opening -- so 3,795 of 3,946
pieces «entered the stock on 1 Jan 2026, 350 days ago», while their history (ADR-115) says they were born on the
day they were coded. «ابدأ بإصلاح القطع الراكدة». The laws:

1. a piece of a receipt sits from its receipt -- the books say when it came (tests/test_model_stock.py);
2. any other piece -- coded from the stock, carried into a new year with its documents left in the archive --
   sits, the first time, from its birth (piece_history.born_at, the one reading): its history's «born» day;
   the report says its coming is unknown, that it sits *since its coding* at least;
3. before its birth it is no piece of the stock; sold and come back, it sits from its coming back, as ever.

Run:
    python -m pytest tests/test_slow_pieces_birth.py -v
"""
from datetime import date, datetime

from services.piece_history import piece_history
from services.pieces import open_coding, register_piece
from services.reports.model_stock import slow_pieces
from tests.test_coding_open_batch import _bangles, _behind_the_fence  # noqa: F401
from tests.test_melting_and_renewal_go_one_way import _holds, _safe
from tests.test_model_movement import _move
from tests.test_stock_count import NOW

CODED = datetime(2026, 11, 28, 10, 0)        # its gold on a line of 1 Sep (_holds)


def _coded(weight=9.06, *, at=CODED):
    showroom, bangles = _safe('showroom'), _bangles()
    _holds(showroom, 21, 50.0)
    batch = open_coding(safe_box_id=showroom.id, category_id=bangles.id, weight=None, by='t', now=at)
    return showroom, bangles, register_piece(batch, weight=weight, wage=10, by='t', now=at)


def _row(piece, *, as_of, min_days=0):
    rows = slow_pieces(now=NOW, as_of=as_of, min_days=min_days, category_id=piece.category_id).to_dict()['rows']
    return next((r for r in rows if r['item_code'] == piece.item_code), None)


def test_a_coded_piece_sits_from_its_coding_as_its_history_says():
    _, _, piece = _coded()
    row = _row(piece, as_of=date(2026, 12, 17))
    born = next(e for e in piece_history(piece) if e['kind'] == 'born')
    assert row['entered'] == born['date'] == '2026-11-28', 'its coding day, not its gold\'s line of 1 Sep'
    assert row['days'] == 19
    assert row['whence'] == 'ترميز — وصولها غير معروف'


def test_before_its_birth_it_is_no_piece_of_the_stock():
    _, _, piece = _coded()
    assert _row(piece, as_of=date(2026, 11, 1)) is None


def test_sold_and_come_back_it_sits_from_its_coming_back():
    showroom, _, piece = _coded(6.0)
    _move(piece, [(showroom, -6.0)], kind='بيع', when=datetime(2026, 12, 1))
    _move(piece, [(showroom, 6.0)], kind='مرتجع بيع', when=datetime(2026, 12, 10))
    row = _row(piece, as_of=date(2026, 12, 17))
    assert (row['entered'], row['days']) == ('2026-12-10', 7)


def test_carried_into_a_new_year_it_sits_from_its_birth_not_the_opening():
    """2027 carries the piece and clears its coding (transition_2027.CLEARED); its gold on the opening's entry."""
    from models import StockLineAllocation, db
    showroom, _, piece = _coded(4.0)
    StockLineAllocation.query.filter_by(item_id=piece.id).delete()
    piece.coding_id = None
    db.session.flush()
    _move(piece, [(showroom, 4.0)], kind='افتتاحي', when=datetime(2027, 1, 1))
    row = _row(piece, as_of=date(2027, 1, 10))
    assert (row['entered'], row['days']) == ('2026-11-28', 43)
    assert row['whence'] == 'تسجيل — وصولها غير معروف'
