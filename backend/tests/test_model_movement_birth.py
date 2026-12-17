"""The models' movement: a piece no receipt brought comes at its birth, and says how (the owner, 18 Dec 2026).

«حركة الموديلات» read a piece's coming from the dates of the entries its gold was allocated on -- the same
reading «القطع الراكدة» had (tests/test_slow_pieces_birth.py). On the backup of 17 Dec it said 3,874 pieces were
in the stock on 1 Nov, though the coding began on 27 Nov; and 2027's opening would have said every carried piece
«استُلم» on 1 Jan. «اعتمدت التصور، ابدأ بفحص حركة الموديلات». The laws, one reading for every report of the
pieces (model_movement._entries):

1. a piece of a receipt comes with its receipt -- «استُلم» (tests/test_model_movement.py);
2. a piece coded from the stock comes at its coding -- «رُمّز», not «استُلم», and not in the stock before;
3. a split's part comes at the split -- «من تفكيك»;
4. a piece carried into a new year was in the stock at the year's start -- its birth before it.

Run:
    python -m pytest tests/test_model_movement_birth.py -v
"""
from datetime import date, datetime

from services.reports.model_movement import model_movement
from tests.test_coding_open_batch import _behind_the_fence  # noqa: F401
from tests.test_model_movement import _move
from tests.test_slow_pieces_birth import _coded
from tests.test_stock_count import NOW


def _totals(piece, start, end):
    return model_movement(now=NOW, start=start, end=end, by='model', category_id=piece.category_id).to_dict()['totals']


def test_a_coded_piece_comes_at_its_coding_and_says_so():
    _, _, piece = _coded()                                     # its gold on a line of 1 Sep, coded 28 Nov
    november = _totals(piece, date(2026, 11, 1), date(2026, 11, 30))
    assert (november['opening'], november.get('coded'), november['received'], november['closing']) == (0, 1, 0, 1)
    october = _totals(piece, date(2026, 10, 1), date(2026, 10, 31))
    assert (october['opening'], october['closing']) == (0, 0), 'no piece before its birth'


def test_carried_into_a_new_year_it_was_there_at_the_start():
    from models import StockLineAllocation, db
    showroom, _, piece = _coded(4.0)
    StockLineAllocation.query.filter_by(item_id=piece.id).delete()
    piece.coding_id = None
    db.session.flush()
    _move(piece, [(showroom, 4.0)], kind='افتتاحي', when=datetime(2027, 1, 1))
    january = _totals(piece, date(2027, 1, 1), date(2027, 1, 31))
    assert (january['opening'], january['received'], january.get('coded'), january['closing']) == (1, 0, 0, 1)
