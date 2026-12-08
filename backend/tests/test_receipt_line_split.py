"""A receipt line split by its pieces' weights (the owner, 8 Dec 2026: «استلام ذهب من مورد بوزن ٣٩٩.٧ من ديوان
الذهب ولكن في الفاتورة ظهر الوزن كامل كسطر واحد وهي بالاصل سبايك مختلف اوزانها واجورها» -- «مبلغ ثابت لكل سبيكة
حسب حجمها» -- «موافق، ابدأ»).

A receipt line's wage is its invoice's, per gram (the owner, 9 Nov 2026): bullion's too, one line per bar size --
then each bar of a line, of one weight, takes the same share: the bar's fixed wage. Received as one line of
399.7 g, its bars coded one by one at the station (50 x 3, 31.1 x 2, 20 x 5 ...), no wage per gram gives each its
own. So, before its invoice is completed, the line is split into one line per weight of its pieces:

1. each weight its line -- its pieces moved to it, its weight their sum, its count theirs; the line kept the
   largest; the receipt's weight, its entry and its stock untouched (the stock is the receipt entry's, by karat
   and category, not the line's);
2. then its invoice completed line by line: each bar its own wage -- the line's per gram times its weight;
3. refused, nothing written: once its invoice is completed; while some of it is not coded; one weight only;
   a return or a rest closed over it; a piece of it out of the stock;
4. its permission the supplier's invoices' (invoices.supplier).

Run:
    python -m pytest tests/test_receipt_line_split.py -v
"""
import pytest
from flask import g

from models import InvoiceItem, JournalEntry, JournalEntryLine, StockLineAllocation, db
from services.pieces import PieceRefused, line_pieces, line_rest, line_wages, register_piece
from tests.test_piece_registration import bangles_by_the_piece  # noqa: F401
from tests.test_receiving_completes_one_document import _call
from tests.test_receiving_correction import _received, showroom  # noqa: F401
from tests.test_stock_count import NOW, roles  # noqa: F401
from tests.test_supplier_purchase_effect import SHAPES, app, rollback_after_each, world  # noqa: F401

BARS = [5.0, 5.0, 5.0, 2.5, 2.5]          # a 20 g line: three bars of 5 g, two of 2.5 g


@pytest.fixture(autouse=True)
def _fence(app, rollback_after_each):
    yield


def _coded(auth_headers, world, bangles_by_the_piece, weights=BARS):
    invoice, line = _received(auth_headers, world, 20.0)
    bangles_by_the_piece(line)
    pieces = [register_piece(line, weight=w, by='t', now=NOW) for w in weights]
    return invoice, line, pieces


def _split(line):
    from services.receipt_line_split import split_by_piece_weight
    return split_by_piece_weight(line, by='t', now=NOW)


def _refused(call):
    with pytest.raises(PieceRefused) as refused:
        call()
    return refused.value.code


def _books(invoice_id):
    """The receipt's entry lines and the stock allocations on them, as they stand."""
    entries = [e.id for e in JournalEntry.query.filter_by(reference_type='invoice', reference_id=invoice_id)]
    lines = JournalEntryLine.query.filter(JournalEntryLine.journal_entry_id.in_(entries or [-1])).all()
    allocations = StockLineAllocation.query.filter(
        StockLineAllocation.journal_entry_line_id.in_([l.id for l in lines] or [-1])).all()
    return ([(l.id, l.account_id, l.debit_24k, l.credit_24k, l.debit_21k, l.credit_21k, l.cash_debit,
              l.cash_credit) for l in lines],
            sorted((a.journal_entry_line_id, a.item_id, round(float(a.grams), 3)) for a in allocations))


def test_one_line_per_weight_its_pieces_moved_the_books_untouched(auth_headers, world, roles, showroom,
                                                                  bangles_by_the_piece):
    invoice, line, pieces = _coded(auth_headers, world, bangles_by_the_piece)
    line.supplier_weight = 20.0                       # the supplier's weight, as the Dewan's receipt has it
    db.session.flush()
    before = _books(invoice.id)
    lines = _split(line)
    assert [(l.weight, l.quantity) for l in lines] == [(15.0, 3), (5.0, 2)], 'the largest kept on the line'
    assert lines[0].id == line.id
    assert [l.id for l in InvoiceItem.query.filter_by(invoice_id=invoice.id).order_by(InvoiceItem.id)] == \
        [l.id for l in lines], 'the receipt\'s lines, in order'
    assert [p.weight for p in line_pieces(lines[0])] == [5.0, 5.0, 5.0]
    assert [p.weight for p in line_pieces(lines[1])] == [2.5, 2.5]
    assert all(line_rest(l) == 0.0 for l in lines)
    assert sum(l.weight for l in lines) == 20.0 and invoice.total_weight == pytest.approx(20.0)
    new = lines[1]
    assert (new.karat, new.category_id, new.name, new.supplier_weight, lines[0].supplier_weight) == \
        (line.karat, line.category_id, line.name, 5.0, 15.0), 'each line its supplier\'s weight'
    assert _books(invoice.id) == before, 'the entry and the stock as they were'


def test_then_each_bar_its_fixed_wage_through_the_completed_invoice(auth_headers, world, roles, showroom,
                                                                   bangles_by_the_piece):
    invoice, line, pieces = _coded(auth_headers, world, bangles_by_the_piece)
    lines = _split(line)
    build, _ = SHAPES['items only, no VAT']
    payload = build(world)
    first = dict(payload['items'][0])
    # 40 riyals a 5 g bar, 30 a 2.5 g bar: the wage per gram of each line
    payload['items'] = [{**first, 'weight': 15.0, 'category_id': line.category_id, 'karat': line.karat,
                         'wage': 8.0, 'manufacturing_wage_per_gram': 8.0},
                        {**first, 'weight': 5.0, 'category_id': line.category_id, 'karat': line.karat,
                         'wage': 12.0, 'manufacturing_wage_per_gram': 12.0}]
    g.pop('current_user', None)
    status, body = _call(auth_headers, payload, posting_part='cash', complete_invoice_id=invoice.id)
    assert status in (200, 201), body
    shares = {}
    for l in lines:
        shares.update(line_wages(l)['pieces'])
    assert sorted(shares.values()) == [30.0, 30.0, 40.0, 40.0, 40.0], 'each bar its own'


def test_refused_once_its_invoice_is_completed(auth_headers, world, roles, showroom, bangles_by_the_piece):
    invoice, line, pieces = _coded(auth_headers, world, bangles_by_the_piece)
    invoice.receiving_stage = 'invoiced'
    db.session.flush()
    assert _refused(lambda: _split(line)) == 'line_split_invoiced'


def test_refused_while_some_of_it_is_not_coded(auth_headers, world, roles, showroom, bangles_by_the_piece):
    invoice, line, pieces = _coded(auth_headers, world, bangles_by_the_piece, weights=[5.0, 5.0, 2.5])
    assert _refused(lambda: _split(line)) == 'line_split_rest'
    assert [p.receipt_item_id for p in pieces] == [line.id] * 3, 'nothing moved'


def test_refused_with_one_weight_only(auth_headers, world, roles, showroom, bangles_by_the_piece):
    invoice, line, pieces = _coded(auth_headers, world, bangles_by_the_piece, weights=[5.0, 5.0, 5.0, 5.0])
    assert _refused(lambda: _split(line)) == 'line_split_one_weight'


def test_refused_once_the_line_was_corrected(auth_headers, world, roles, showroom, bangles_by_the_piece):
    """A correction puts a posted line right in place (ADR-056): its before and after are of the line as it
    stood -- split under it, they would name a line that is no longer what they say."""
    from models import InvoiceCorrection
    invoice, line, pieces = _coded(auth_headers, world, bangles_by_the_piece)
    db.session.add(InvoiceCorrection(invoice_id=invoice.id, invoice_item_id=line.id, reason='وزن', before={},
                                     after={}, cash_delta=0.0, created_at=NOW))
    db.session.flush()
    assert _refused(lambda: _split(line)) == 'line_split_corrected'


def test_refused_with_a_piece_out_of_the_stock(auth_headers, world, roles, showroom, bangles_by_the_piece):
    from unittest import mock
    invoice, line, pieces = _coded(auth_headers, world, bangles_by_the_piece)
    with mock.patch('services.receipt_line_split.piece_held', lambda item_id: 0.0 if item_id == pieces[0].id else 5):
        assert _refused(lambda: _split(line)) == 'line_split_piece_out'


def test_through_its_route_with_the_suppliers_permission(auth_headers, world, roles, showroom,
                                                         bangles_by_the_piece):
    from tests.test_wage_treatment_follows_the_setting import flask_app
    invoice, line, pieces = _coded(auth_headers, world, bangles_by_the_piece)
    g.pop('current_user', None)
    r = flask_app.test_client().post(f'/api/receipt-lines/{line.id}/split-by-weight', headers=auth_headers)
    assert r.status_code == 200, r.get_json()
    assert [(l['weight'], l['quantity']) for l in r.get_json()['lines']] == [(15.0, 3), (5.0, 2)]
    g.pop('current_user', None)
    again = flask_app.test_client().post(f'/api/receipt-lines/{line.id}/split-by-weight', headers=auth_headers)
    assert again.status_code == 400 and again.get_json()['error'] == 'line_split_one_weight'
