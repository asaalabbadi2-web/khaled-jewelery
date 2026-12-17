"""The sales analysis of one category (the owner, 18 Dec 2026: the summary opens each report on its category).

«تحليل القطع والمخزون» opens the sales analysis on the category its row is: the category's lines alone -- by
model, size, karat, or by seller, customer, day -- each document's value shared on its lines as the analysis
always shares it (tests/test_report_sales_analysis_lines.py). The laws:

1. one category's analysis is its row of the analysis by category -- the same value, grams and documents;
2. a document counts where it sold a line of the category, for its share of it -- by a document's own (its
   seller) too;
3. a part of the sales is not the books' sales revenue: no «matches the books» check on it;
4. the route takes category_id.

Run:
    python -m pytest tests/test_report_sales_analysis_category.py -v
"""
import datetime as dt

import pytest

from tests.retraction_world import world  # noqa: F401 (fixture)
from tests.test_report_sales_analysis_lines import D, rollback_after_each, sold  # noqa: F401


def _analysis(by, category_id=None):
    from services.reports.sales_analysis import sales_analysis
    return sales_analysis(now=D(2041, 7, 1), start=dt.date(2041, 6, 1), end=dt.date(2041, 6, 30), by=by,
                          category_id=category_id)


def test_one_categorys_analysis_is_its_row_of_the_analysis_by_category(sold):
    rings = sold['rings']
    row = next(r for r in _analysis('category').rows if r['group_id'] == rings.id)
    only = _analysis('category', rings.id)
    assert [r['group_id'] for r in only.rows] == [rings.id]
    assert (only.totals['value'], only.totals['weight'], only.totals['invoices']) == \
        (row['value'], row['weight'], row['invoices']) == (pytest.approx(900.0), pytest.approx(3.0), 2)


def test_by_karat_and_by_seller_its_lines_share_alone(sold):
    rings = sold['rings']
    karats = {r['group']: r for r in _analysis('karat', rings.id).rows}
    assert set(karats) == {'عيار 21'}, 'the chains\' 18 is not the rings\''
    assert karats['عيار 21']['value'] == pytest.approx(900.0)
    sellers = _analysis('employee', rings.id)
    assert sellers.totals['value'] == pytest.approx(900.0), 'a document for its share of the category'
    assert sellers.totals['invoices'] == 2


def test_a_part_of_the_sales_is_not_checked_against_the_books(sold):
    assert _analysis('category', sold['rings'].id).checks == []
    assert {c.key for c in _analysis('category').checks} == {'books_agree'}


def test_the_route_takes_it(sold, auth_headers):
    rings = sold['rings']
    from flask import g
    from app import app as flask_app
    with flask_app.test_client() as client:
        got = client.get(f'/api/reports/sales-analysis?start_date=2041-06-01&end_date=2041-06-30&by=karat'
                         f'&category_id={rings.id}', headers=auth_headers)
    g.pop('current_user', None)
    assert got.status_code == 200
    assert got.get_json()['totals']['value'] == pytest.approx(900.0)


def test_a_category_that_is_no_number_refused_not_a_500(auth_headers):
    from flask import g
    from app import app as flask_app
    with flask_app.test_client() as client:
        got = [client.get(f'/api/reports/{path}&category_id=abc', headers=auth_headers).status_code for path in (
            'sales-analysis?start_date=2041-06-01&end_date=2041-06-30', 'slow-pieces?as_of=2041-06-30',
            'model-reorder?as_of=2041-06-30', 'model-movement?start_date=2041-06-01&end_date=2041-06-30')]
    g.pop('current_user', None)
    assert got == [400, 400, 400, 400]
