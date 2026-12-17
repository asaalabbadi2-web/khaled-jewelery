"""«تحليل القطع والمخزون»: one summary of each category, each figure its report's (the owner, 18 Dec 2026).

The owner approved the reports centre's new section: a summary of each category of the showroom -- its pieces,
its grams, what sold of it, how long its stock lasts, what sits -- each figure opening the report that explains
it. The summary reckons nothing of its own: each figure is read by the report it opens. The laws:

1. its pieces and what sits are «القطع الراكدة»'s (slow_pieces), its sales «تحليل المبيعات»'s by category --
   in the lines' own grams, not the main karat's: an 18 category's stock and sales in 18;
2. how long a category lasts is its showroom grams over its daily sales in the pace read; short when less
   than the pace, more than a year (the report's choice of days) is a year's stock, none sold is none sold;
3. the gold of the showroom with no piece: the books less the pieces' grams, in parts -- no category, on a
   category with no piece, a category less than nothing -- that sum to it;
4. the routes carry them.

Run:
    python -m pytest tests/test_pieces_summary.py -v
"""
import datetime as dt

import pytest

from tests.retraction_world import world  # noqa: F401 (fixture)
from tests.test_coding_open_batch import _behind_the_fence  # noqa: F401
from tests.test_report_sales_analysis_lines import D, rollback_after_each, sold  # noqa: F401
from tests.test_slow_pieces_birth import _coded

TODAY = dt.datetime(2027, 1, 5, 12, 0)            # the piece coded on 28 Nov: 38 days


def _rows(report):
    return {r['category_id']: r for r in report.to_dict()['rows']}


def test_its_sales_are_the_analysis_by_category_in_their_own_grams(sold):
    from services.reports.pieces_summary import pieces_summary
    from services.reports.sales_analysis import sales_analysis
    rows = _rows(pieces_summary(now=D(2041, 7, 1, 9), pace=30))
    analysis = {r['group_id']: r for r in sales_analysis(now=D(2041, 7, 1, 9), start=dt.date(2041, 6, 2),
                                                          end=dt.date(2041, 7, 1), by='category').rows}
    rings, chains = sold['rings'].id, sold['chains'].id
    assert rows[rings]['sold_pace'] == analysis[rings]['grams'] == pytest.approx(3.0)
    assert rows[chains]['sold_pace'] == pytest.approx(1.0), 'the 18 line\'s own gram, not 18/21 of it'
    assert rows[rings]['sold_30'] == pytest.approx(3.0)


def test_its_pieces_and_what_sits_are_the_slow_pieces_and_its_grams_the_showrooms():
    from services.reports.model_stock import slow_pieces
    from services.reports.pieces_summary import pieces_summary
    _, bangles, piece = _coded(9.06)
    row = _rows(pieces_summary(now=TODAY, slow_days=30))[bangles.id]
    slow = slow_pieces(now=TODAY, as_of=TODAY.date(), min_days=0, category_id=bangles.id).to_dict()['rows']
    assert (row['pieces'], row['slow']) == (len(slow), len(slow)) == (1, 1)
    assert row['weight'] == pytest.approx(9.06), 'the showroom\'s grams of the category'
    assert (row['cover'], row['state']) == (None, 'لا بيع')
    assert _rows(pieces_summary(now=TODAY, slow_days=60))[bangles.id]['slow'] == 0, 'coded 38 days ago'


@pytest.mark.parametrize('weight, sold, state, cover', [
    (100.0, 50.0, 'مناسب', 180),
    (100.0, 300.0, 'قليل', 30),
    (100.0, 10.0, 'أكثر من سنة', 900),
    (100.0, 0.0, 'لا بيع', None),
    (0.0, 20.0, 'نفد', 0),
])
def test_how_long_it_lasts_at_the_pace_read(weight, sold, state, cover):
    from services.reports.pieces_summary import lasts
    assert lasts(weight, sold, pace=90, year=365) == (cover, state)


def test_the_showrooms_gold_with_no_piece_in_parts_that_sum_to_it():
    from services.reports.pieces_summary import uncoded_gold
    showroom, _, _ = _coded(9.06)                                     # 50 g of 21 held, 9.06 coded
    rows = {(r['place'], r['karat']): r for r in uncoded_gold(now=TODAY).to_dict()['rows']}
    row = rows[(showroom.name, 21)]
    assert (row['books'], row['coded'], row['uncoded']) == (pytest.approx(50.0), pytest.approx(9.06),
                                                            pytest.approx(40.94))
    assert row['unclassified'] + row['on_category'] + row['below_zero'] == pytest.approx(row['uncoded'])
    assert row['unclassified'] == pytest.approx(40.94)


def test_the_routes_carry_them(auth_headers):
    from flask import g
    from app import app as flask_app
    with flask_app.test_client() as client:
        summary = client.get('/api/reports/pieces-summary?pace=90&year=365&slow_days=90', headers=auth_headers)
        uncoded = client.get('/api/reports/uncoded-gold', headers=auth_headers)
        wrong = client.get('/api/reports/pieces-summary?pace=7', headers=auth_headers)
    g.pop('current_user', None)
    assert (summary.status_code, uncoded.status_code, wrong.status_code) == (200, 200, 400)
    assert summary.get_json()['id'] == 'pieces_summary' and uncoded.get_json()['id'] == 'uncoded_gold'
