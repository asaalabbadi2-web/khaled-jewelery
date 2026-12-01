"""A piece-by-piece batch's category below its pieces, settled from the unclassified (the owner, 1 Dec 2026: «صفّره»).

On the 1 Dec copy the showroom's «سبايك ذهب عيار 24» held 13.5 g less than its pieces: its batch, opened
on 27 Nov, settled its sales until then from the unclassified 24k; two bars were sold by weight after
(4071, 15 g; 4077, 1 g; a voucher brought 2.5 back), the category below nothing again; the 21 bars coded
on 30 Nov took their grams from the unclassified (the open batch's law), so the 13.5 g stayed there. The
place's 24k (69.645 g) is its pieces' (69.6 g): nothing is missing; only the split is wrong.

The repair is the batch's own law at its opening (tests/test_coding_open_batch.py): the category's grams
under no piece below nothing brought to nothing from the place's unclassified grams of its karat -- no
entry, the place's grams as they were. Only where an open batch of that category is in that place: a
category below its pieces otherwise (a coded receipt line returned to its supplier) is not this, and is
said, never guessed. Short of the unclassified, it is said and left (the count's).

Run:
    python -m pytest tests/test_pieces_beyond_category_settle.py -v
"""
from datetime import date

import pytest

from models import Settings, db
from services.books_invariants import check_pieces_beyond_category
from services.pieces import open_coding, register_piece
from services.stock_ledger import category_held
from tests.test_coding_open_batch import _bangles, _place_balance, _sale, _unclassified
from tests.test_melting_and_renewal_go_one_way import _holds, _safe
from tests.test_stock_count import NOW


@pytest.fixture(autouse=True)
def _behind_the_fence(db_fence):
    Settings.query.first().receiving_from = date(2026, 1, 1)
    db.session.flush()
    yield


def _mine(facts, box, category):
    return [f for f in facts if f.subject_key == f'safe_box:{box.id}:21k:category:{category.id}']


def _the_bars_case(held=100.0):
    """The 1 Dec copy's, in small: a batch opened, the category sold by weight after it, a piece coded."""
    showroom, bars = _safe('showroom'), _bangles()
    _holds(showroom, 21, held)
    batch = open_coding(safe_box_id=showroom.id, category_id=bars.id, weight=None, by='t', now=NOW)
    _sale(showroom, bars, 8.0)                                     # sold by weight, after the settle
    register_piece(batch, weight=10.0, wage=10, by='t', now=NOW)   # its grams from the unclassified
    return showroom, bars


def test_the_category_below_its_pieces_is_settled_from_the_unclassified():
    from services.repair.pieces_beyond_category import settle
    showroom, bars = _the_bars_case()
    assert [f.metric for f in _mine(check_pieces_beyond_category(), showroom, bars)] == [-8.0], 'the case'
    before = (_unclassified(showroom), _place_balance(showroom))

    dry = settle(by='t', now=NOW, dry_run=True)
    assert [(m['category_id'], m['grams']) for m in dry['settled'] if m['safe_box_id'] == showroom.id] \
        == [(bars.id, 8.0)]
    assert _unclassified(showroom) == before[0], 'a dry run writes nothing'

    done = settle(by='t', now=NOW, dry_run=False)
    assert [m['grams'] for m in done['settled'] if m['safe_box_id'] == showroom.id] == [8.0]
    assert _mine(check_pieces_beyond_category(), showroom, bars) == [], 'the night says nothing'
    assert category_held(showroom, 21, bars.id) == 10.0, 'its piece, nothing less'
    assert _unclassified(showroom) == pytest.approx(before[0] - 8.0)
    assert _place_balance(showroom) == before[1], 'no entry: the place holds what it held'
    again = settle(by='t', now=NOW, dry_run=False)
    assert [m for m in again['settled'] if m['safe_box_id'] == showroom.id] == [], 'a second run finds nothing'


def test_short_of_the_unclassified_it_is_said_and_left():
    from services.repair.pieces_beyond_category import settle
    showroom, bars = _the_bars_case(held=12.0)                     # 10 coded, 2 left unclassified, 8 short
    done = settle(by='t', now=NOW, dry_run=False)
    mine = [s for s in done['skipped'] if s['safe_box_id'] == showroom.id]
    assert len(mine) == 1 and 'بلا تصنيف' in mine[0]['why']
    assert [f.metric for f in _mine(check_pieces_beyond_category(), showroom, bars)] == [-8.0], 'left as it was'


def test_without_an_open_batch_of_it_there_it_is_said_not_guessed():
    """A category below its pieces with no piece-by-piece batch in its place -- a coded receipt line
    returned to its supplier, its pieces still said held -- is not the batch's sales: said, left."""
    from models import StockCoding
    from services.repair.pieces_beyond_category import settle
    showroom, bars = _the_bars_case()
    StockCoding.query.filter_by(safe_box_id=showroom.id, category_id=bars.id).update({'weight': 50.0})
    db.session.flush()
    done = settle(by='t', now=NOW, dry_run=False)
    mine = [s for s in done['skipped'] if s['safe_box_id'] == showroom.id]
    assert len(mine) == 1 and 'قطعةً قطعة' in mine[0]['why']
    assert [f.metric for f in _mine(check_pieces_beyond_category(), showroom, bars)] == [-8.0]
