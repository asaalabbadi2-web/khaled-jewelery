"""The pieces list's other filters, a sold piece's invoice and customer, and the export (ADR-115 م3).

- weight from and to; a section (its categories); the weight's source (the scale, typed, not said);
- its origin (a receipt, a coding, a split), its supplier; the days it was received; the days it left;
- a piece out by an invoice says the invoice's number and its customer;
- the export: every piece the filters choose -- the list's own filtering -- as a report's contract;
- a filter not understood is refused in words.

Run:
    python -m pytest tests/test_pieces_filters_m3.py -v
"""
from datetime import timedelta

import pytest

from models import db
from services.pieces import PiecesFilterInvalid, pieces_export, pieces_list
from tests.test_melting_and_renewal_go_one_way import _safe
from tests.test_piece_history import _sale
from tests.test_piece_scan import _behind_the_fence, shelves  # noqa: F401 (fixtures)
from tests.test_piece_transfer import _bangles, _pieces
from tests.test_stock_count import NOW


def _codes(**filters):
    return {p['item_code'] for p in pieces_list(today=NOW + timedelta(days=5), per_page=100, **filters)['pieces']}


@pytest.fixture
def four():
    showroom = _safe('showroom')
    pieces = _pieces(showroom, _bangles(), 10.0, 11.0, 12.0, 13.0)
    return showroom, pieces


def test_weight_from_and_to(four):
    _, (a, b, c, d) = four
    mine = {p.item_code for p in (a, b, c, d)}
    assert _codes(weight_min=11, weight_max=12) & mine == {b.item_code, c.item_code}
    assert _codes(weight_min='12.5') & mine == {d.item_code}


def test_a_section_is_its_categories(shelves):
    s = shelves
    assert _codes(section_id=s['section'].id) == {s['b18'].item_code, s['b21'].item_code, s['far'].item_code}


def test_the_weight_source(four):
    _, (a, b, c, d) = four
    a.weight_source, b.weight_source, c.weight_source, d.weight_source = 'scale', 'typed', None, 'scale'
    db.session.flush()
    mine = {p.item_code for p in (a, b, c, d)}
    assert _codes(weight_source='typed') & mine == {b.item_code}
    assert _codes(weight_source='none') & mine == {c.item_code}
    assert _codes(weight_source='scale') & mine == {a.item_code, d.item_code}


def test_origin_and_the_days_received(four):
    _, pieces = four
    mine = {p.item_code for p in pieces}
    assert _codes(origin='coding') & mine == mine and not _codes(origin='receipt') & mine
    assert _codes(received_from=NOW.date(), received_to=NOW.date()) & mine == mine
    assert not _codes(received_from=(NOW + timedelta(days=1)).date()) & mine


def test_a_sold_piece_says_its_invoice_and_customer_and_the_days_it_left(four):
    showroom, (a, b, *_) = four
    invoice = _sale(showroom, a, at=NOW + timedelta(days=2))
    [row] = pieces_list(today=NOW + timedelta(days=5), state='sold', q=a.item_code)['pieces']
    assert row['left_document'] == {'invoice_id': invoice.id, 'number': invoice.invoice_number, 'kind': 'بيع',
                                    'party': 'سارة الأحمد'}
    day = (NOW + timedelta(days=2)).date()
    assert a.item_code in _codes(state='sold', left_from=day, left_to=day)
    assert a.item_code not in _codes(state='sold', left_from=day + timedelta(days=1))
    [kept] = pieces_list(today=NOW + timedelta(days=5), q=b.item_code)['pieces']
    assert kept['left_document'] is None, 'in stock: no exit'


def test_the_export_is_every_piece_the_filters_choose_as_a_report(four):
    showroom, (a, b, c, d) = four
    report = pieces_export(today=NOW, safe_box_id=showroom.id)
    assert (report['id'], report['basis']) == ('pieces', 'documents')
    assert {c['key'] for c in report['columns']} >= {'item_code', 'weight', 'last_counted', 'left_document', 'party'}
    assert sorted(r['item_code'] for r in report['rows']) == sorted(p.item_code for p in (a, b, c, d)), \
        'every one, no page'
    assert report['totals']['weight'] == pytest.approx(46.0)
    listed = pieces_list(today=NOW, safe_box_id=showroom.id, weight_min=11, per_page=100)
    exported = pieces_export(today=NOW, safe_box_id=showroom.id, weight_min=11)
    assert {p['item_code'] for p in listed['pieces']} == {r['item_code'] for r in exported['rows']}, \
        'the list and its export choose alike'


@pytest.mark.parametrize('filters', [
    {'weight_min': -1}, {'weight_min': 5, 'weight_max': 2}, {'weight_max': 'ثقيل'}, {'weight_source': 'eye'},
    {'origin': 'gift'}, {'received_from': '15/12/2026'}, {'left_to': 'yesterday'},
])
def test_a_filter_not_understood_is_refused_in_words(filters):
    with pytest.raises(PiecesFilterInvalid):
        pieces_list(today=NOW, **filters)
