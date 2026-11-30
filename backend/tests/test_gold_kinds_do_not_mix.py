"""Gold is worked or scrap by its category, and no place nor document takes the other kind (ADR-107).

Measured on the 27 Nov production copy: «بنجرة كسر عيار 21» and «خاتم كسر عيار
21» are worked categories by their flag, scrap by their name -- four scrap sales
sold them, and the scrap safe holds −34.75 g of worked categories. And with
pieces (not deployed yet): a scrap sale takes a piece out of the scrap safe
while it sits in the showroom; a scrap purchase names a piece back into the
stock; the station codes the scrap safe; a transfer puts a piece in a custody.

The law is at the one writer of the stock's allocations (ADR-045), so every
posting is under it; the documents say it first, in words; a mixed balance of
before moves toward nothing only (as a group account, ADR-095). The owner's
decisions (30 Nov 2026): 70/71 stopped; a piece in the showroom only; a piece
we sold comes back by a sale return as itself, or bought as scrap -- its tag
stopped, never sold again under its number.

Run:
    python -m pytest tests/test_gold_kinds_do_not_mix.py -v
"""
import importlib
import uuid
from datetime import date, datetime

import pytest
from flask import g
from sqlalchemy import func

from app import app as flask_app
from models import Category, InvoiceItem, JournalEntry, JournalEntryLine, SafeBox, Settings, StockLineAllocation, db
from services.pieces import (PieceRefused, active_tag, mount_tag, open_coding, out_of_stock, piece_held,
                             piece_wage_per_gram, register_piece)
from services.stock_ledger import StockAllocationError, allocate, category_held
from tests.retraction_world import world  # noqa: F401 (fixture)
from tests.test_coding_open_batch import _bangles
from tests.test_melting_and_renewal_go_one_way import _holds, _safe
from tests.test_piece_transfer import _transfer
from tests.test_stock_count import NOW


@pytest.fixture(autouse=True)
def _behind_the_fence(db_fence):
    Settings.query.first().receiving_from = date(2026, 1, 1)
    db.session.flush()
    yield


def _category(karat=21, *, scrap=False, active=True):
    c = Category(name=f'{"كسر" if scrap else "سلسال"} {uuid.uuid4().hex[:6]} {karat}', karat=str(karat),
                 is_scrap=scrap, is_active=active)
    db.session.add(c)
    db.session.flush()
    return c


def _line(box, karat, grams):
    """A posted line on the box: grams in (positive) or out (negative)."""
    other = SafeBox.query.filter(SafeBox.account_id != box.account_id).first()
    je = JournalEntry(entry_number=f'K-{uuid.uuid4().hex[:10]}', date=datetime(2026, 11, 1), description='t',
                      is_posted=True)
    db.session.add(je)
    db.session.flush()
    side = f'debit_{karat}k' if grams > 0 else f'credit_{karat}k'
    twin = f'credit_{karat}k' if grams > 0 else f'debit_{karat}k'
    line = JournalEntryLine(journal_entry_id=je.id, account_id=box.account_id, **{side: abs(grams)})
    db.session.add_all([line, JournalEntryLine(journal_entry_id=je.id, account_id=other.account_id,
                                               **{twin: abs(grams)})])
    db.session.flush()
    return line


def _refused(fn, *args, **kw):
    try:
        fn(*args, **kw)
    except StockAllocationError:
        return True
    return False


def _pieces(box, *weights):
    category = _bangles()
    _holds(box, 21, 100.0)
    batch = open_coding(safe_box_id=box.id, category_id=category.id, weight=None, by='t', now=NOW)
    return [register_piece(batch, weight=w, wage=10, by='t', now=NOW) for w in weights]


def _post(auth_headers, payload):
    g.pop('current_user', None)
    r = flask_app.test_client().post('/api/invoices', headers=auth_headers, json=payload)
    return r.status_code, r.get_json() or {}


def _sale(world, line, *, scrap=False):
    price = 1000.0
    return {'customer_id': world['customer'].id, 'invoice_type': 'بيع', 'transaction_type': 'sell',
            'gold_type': 'scrap' if scrap else 'new', 'employee_id': world['holder'].id,
            'date': datetime.now().isoformat(), 'total': price, 'total_weight': line['weight'], 'total_cost': 0.0,
            'total_tax': 0.0, 'amount_paid': 0.0, 'payments': [],
            'items': [{'name': 'سطر', 'price': price, 'net': price, 'quantity': 1, 'selling_price': price,
                       'wage': 0, **line}]}


def _scrap_purchase(world, line):
    price = 100.0
    return {'customer_id': world['customer'].id, 'invoice_type': 'شراء من عميل', 'gold_type': 'scrap',
            'transaction_type': 'buy', 'employee_id': world['holder'].id,
            'scrap_holder_employee_id': world['holder'].id, 'safe_box_id': world['pm'].default_safe_box_id,
            'date': datetime.now().isoformat(), 'total': price, 'total_weight': line['weight'], 'total_cost': price,
            'total_tax': 0.0, 'amount_paid': price,
            'payments': [{'payment_method_id': world['pm'].id, 'amount': price}],
            'items': [{'name': 'كسر', 'standing_weight': line['weight'], 'stones_weight': 0.0, 'price': price,
                       'net': price, 'quantity': 1, **line}]}


# ── 1. the law at the one writer ─────────────────────────────────────────────

def test_a_scrap_category_is_not_laid_on_worked_gold():
    showroom = _safe('showroom')
    line = _line(showroom, 21, 10.0)
    assert _refused(allocate, line, 21, _category(scrap=True).id, 5.0, by='t', now=NOW)
    assert not _refused(allocate, line, 21, _category().id, 5.0, by='t', now=NOW), 'worked on worked'


@pytest.mark.parametrize('location', ['scrap', 'custody', 'deposit'])
def test_a_worked_category_is_not_laid_on_scrap_gold(location):
    box = _safe(location)
    line = _line(box, 21, 10.0)
    assert _refused(allocate, line, 21, _category().id, 5.0, by='t', now=NOW), location
    assert not _refused(allocate, line, 21, _category(scrap=True).id, 5.0, by='t', now=NOW), 'scrap on scrap'


def test_a_line_takes_only_its_categorys_karat():
    showroom = _safe('showroom')
    line = _line(showroom, 18, 10.0)
    assert _refused(allocate, line, 18, _category(21).id, 5.0, by='t', now=NOW)
    assert not _refused(allocate, line, 18, _category(18).id, 5.0, by='t', now=NOW)


def test_a_piece_leaves_only_from_where_it_is():
    here, there = _safe('showroom'), _safe('showroom', 'معرض آخر')
    (piece,) = _pieces(here, 12.4)
    out_there = _line(there, 21, -12.4)
    assert _refused(allocate, out_there, 21, piece.category_id, -12.4, item_id=piece.id, by='t', now=NOW)
    assert piece_held(piece.id) == 12.4


def test_a_mixed_balance_of_before_moves_toward_nothing_only():
    """The scrap safe's −34.75 g of «بنجرة كسر عيار 21»: brought back to nothing, never past it nor deeper."""
    scrap, bangles_scrap_named = _safe('scrap'), _category()
    sold = _line(scrap, 21, -34.75)
    db.session.add(StockLineAllocation(journal_entry_line_id=sold.id, karat=21, category_id=bangles_scrap_named.id,
                                       grams=-34.75, created_by='before', created_at=NOW))
    db.session.flush()
    deeper = _line(scrap, 21, -1.0)
    assert _refused(allocate, deeper, 21, bangles_scrap_named.id, -1.0, by='t', now=NOW), 'away from nothing'
    back = _line(scrap, 21, 40.0)
    assert _refused(allocate, back, 21, bangles_scrap_named.id, 40.0, by='t', now=NOW), 'past nothing'
    assert not _refused(allocate, back, 21, bangles_scrap_named.id, 34.75, by='t', now=NOW), 'to nothing'


@pytest.mark.parametrize('location, scrap', [('custody', False), ('scrap', False), ('showroom', True)])
def test_a_count_counts_its_places_kind_only(location, scrap):
    """A category added as it is counted (the owner, 6 Nov 2026) -- of its place's kind, or said at
    the count: its approval would be refused by the law with nothing written."""
    from services.inventory_count_service import InventoryCountService as S
    box = _safe(location)
    session = S.open_session(branch_id=None, safe_box_id=box.id, opened_by='t', now=NOW)
    with pytest.raises(ValueError) as refused:
        S.record_count(session, category_id=_category(scrap=scrap).id, karat=21.0, counted_weight=5.0,
                       counted_by='t', now=NOW, safe_box_id=box.id)
    assert 'لا يُعدّ فيها' in str(refused.value)


# ── 2. the documents say it first ────────────────────────────────────────────

def test_a_scrap_sale_sells_no_worked_category(auth_headers, world):
    status, body = _post(auth_headers, _sale(world, {'karat': 21, 'weight': 7.5, 'category_id': _category().id},
                                             scrap=True))
    assert (status, body.get('error')) == (400, 'scrap_sale_line_worked'), body


def test_a_scrap_sale_sells_no_piece(auth_headers, world):
    (piece,) = _pieces(_safe('showroom'), 12.4)
    line = {'item_id': piece.id, 'karat': 21, 'weight': piece.weight, 'category_id': piece.category_id,
            'wage': piece_wage_per_gram(piece)}
    status, body = _post(auth_headers, _sale(world, line, scrap=True))
    assert (status, body.get('error')) == (400, 'scrap_sale_line_worked'), body
    assert piece_held(piece.id) == 12.4


def test_a_sale_sells_no_scrap_category(auth_headers, world):
    status, body = _post(auth_headers, _sale(world, {'karat': 21, 'weight': 2.0,
                                                     'category_id': _category(scrap=True).id}))
    assert (status, body.get('error')) == (400, 'sale_line_scrap'), body


def test_a_sale_line_is_its_categorys_karat(auth_headers, world):
    status, body = _post(auth_headers, _sale(world, {'karat': 21, 'weight': 2.0, 'category_id': _category(18).id}))
    assert (status, body.get('error')) == (400, 'line_karat_not_category'), body


def test_a_stopped_category_is_not_sold(auth_headers, world):
    """The owner (30 Nov 2026): 70/71 stopped -- and stopped is not chosen, nor sent."""
    status, body = _post(auth_headers, _sale(world, {'karat': 21, 'weight': 2.0,
                                                     'category_id': _category(active=False).id}))
    assert (status, body.get('error')) == (400, 'line_category_stopped'), body


def test_a_scrap_purchase_buys_no_worked_category(auth_headers, world):
    status, body = _post(auth_headers, _scrap_purchase(world, {'karat': 21, 'weight': 1.0,
                                                               'category_id': _category().id}))
    assert (status, body.get('error')) == (400, 'scrap_purchase_line_worked'), body


# ── 2a. a scrap sale: a karat and a weight, its category the server's ────────
# Measured on the 27 Nov copy: since 13 Oct every scrap sale line chose «بنجرة
# كسر» or «خاتم كسر», never «كسر 21» -- which still reads 515.39 g held.

def _scrap_safe_holding(classified, unclassified):
    """The main scrap safe: *classified* g of «كسر 21», *unclassified* more with no category."""
    scrap = _safe('scrap')
    Settings.query.first().main_scrap_gold_safe_box_id = scrap.id
    kasr = _category(21, scrap=True)
    line = _line(scrap, 21, classified + unclassified)
    allocate(line, 21, kasr.id, classified, by='t', now=NOW)
    return scrap, kasr


def _sale_lines_on(invoice_id, box):
    entries = [e.id for e in JournalEntry.query.filter_by(reference_type='invoice', reference_id=invoice_id,
                                                          is_deleted=False)]
    return [l.id for l in JournalEntryLine.query.filter(JournalEntryLine.journal_entry_id.in_(entries or [-1]),
                                                        JournalEntryLine.account_id == box.account_id)]


def test_a_scrap_sale_line_takes_its_karats_scrap_category(auth_headers, world):
    scrap, kasr = _scrap_safe_holding(10.0, 0.0)
    status, body = _post(auth_headers, _sale(world, {'karat': 21, 'weight': 8.0}, scrap=True))
    assert status == 201, body
    line = InvoiceItem.query.filter_by(invoice_id=body['id']).one()
    assert line.category_id == kasr.id, 'its karat\'s «كسر», not chosen by the seller'
    assert _sale_lines_on(body['id'], scrap), 'the sale took its gold from the main scrap safe'
    assert category_held(scrap, 21, kasr.id) == 2.0


def test_a_scrap_sale_takes_its_category_as_far_as_held_the_rest_unclassified(auth_headers, world):
    """The owner's rule for gold paid out of the scrap (10 Nov 2026): «كسر 21» never below nothing."""
    scrap, kasr = _scrap_safe_holding(6.0, 4.0)
    status, body = _post(auth_headers, _sale(world, {'karat': 21, 'weight': 8.0}, scrap=True))
    assert status == 201, body
    assert _sale_lines_on(body['id'], scrap), 'the sale took its gold from the main scrap safe'
    assert category_held(scrap, 21, kasr.id) == 0.0, 'the 6 g it held, not −2'
    taken = (db.session.query(func.coalesce(func.sum(StockLineAllocation.grams), 0.0))
             .filter(StockLineAllocation.journal_entry_line_id.in_(_sale_lines_on(body['id'], scrap)))
             .scalar())
    assert round(float(taken), 3) == -6.0, 'the other 2 g leave unclassified'


def test_a_scrap_purchase_return_takes_its_category_as_far_as_the_custody_holds(auth_headers, world):
    """One rule for all gold out of the scrap (the owner, 30 Nov 2026): the seller moved 6 of the
    10 g bought to the main scrap safe; the purchase reversed takes the 4 «كسر 21» still held."""
    custody = db.session.get(SafeBox, world['holder'].gold_safe_box_id)
    custody.stock_location = 'custody'
    kasr = _category(21, scrap=True)
    status, bought = _post(auth_headers, _scrap_purchase(world, {'karat': 21, 'weight': 10.0}))
    assert status == 201, bought
    assert category_held(custody, 21, kasr.id) == 10.0, 'all of it in, as «كسر 21»'
    moved = _line(custody, 21, -6.0)                       # carried to the main scrap safe
    allocate(moved, 21, kasr.id, -6.0, by='t', now=NOW)
    g.pop('current_user', None)
    r = flask_app.test_client().post(f'/api/invoices/{bought["id"]}/reverse', headers=auth_headers,
                                     json={'reason': 'عيب', 'payments': [{'payment_method_id': world['pm'].id}]})
    assert r.status_code == 201, r.get_data(as_text=True)[:300]
    assert category_held(custody, 21, kasr.id) == 0.0, 'the 4 g it held, not −6'


# ── 3. a piece is in the showroom only ───────────────────────────────────────

@pytest.mark.parametrize('location', ['scrap', 'custody'])
def test_the_station_codes_worked_gold_only(location):
    box = _safe(location)
    _holds(box, 21, 50.0)
    with pytest.raises(PieceRefused) as refused:
        open_coding(safe_box_id=box.id, category_id=_bangles().id, weight=None, by='t', now=NOW)
    assert refused.value.code == 'coding_location_invalid'


def test_a_piece_is_not_moved_into_a_custody(auth_headers):
    showroom, custody = _safe('showroom'), _safe('custody')
    (piece,) = _pieces(showroom, 12.4)
    r = _transfer(auth_headers, showroom, custody, 12.4, [piece.item_code])
    assert r.status_code == 400 and r.get_json()['error'] == 'piece_destination_invalid', r.get_data(as_text=True)
    assert piece_held(piece.id) == 12.4


# ── 4. a piece we sold, back from the customer ───────────────────────────────

def test_a_piece_in_the_stock_is_not_bought_as_scrap(auth_headers, world):
    (piece,) = _pieces(_safe('showroom'), 12.4)
    status, body = _post(auth_headers, _scrap_purchase(world, {'item_id': piece.id, 'karat': 21,
                                                               'weight': piece.weight}))
    assert (status, body.get('error')) == (400, 'piece_in_stock'), body


def _sold_by_a_sale(box, piece):
    """The piece out of the box by a sale invoice's entry -- as a sale writes it: its state «بيعت»."""
    from models import Invoice
    sale = Invoice(invoice_type_id=int(uuid.uuid4().int % 10**8), invoice_type='بيع', gold_type='new',
                   date=datetime(2026, 11, 2), total=1000.0, is_posted=True, status='paid')
    db.session.add(sale)
    db.session.flush()
    out = _line(box, 21, -piece.weight)
    entry = db.session.get(JournalEntry, out.journal_entry_id)
    entry.reference_type, entry.reference_id = 'invoice', sale.id
    allocate(out, 21, piece.category_id, -piece.weight, item_id=piece.id, by='t', now=NOW)


def test_a_sold_piece_bought_as_scrap_is_scrap_its_tag_stopped(auth_headers, world):
    showroom = _safe('showroom')
    (piece,) = _pieces(showroom, 12.4)
    mount_tag(piece, by='t', now=NOW)
    _sold_by_a_sale(showroom, piece)
    _category(21, scrap=True)                     # «كسر 21», as the shop's chart has it
    db.session.get(SafeBox, world['holder'].gold_safe_box_id).stock_location = 'custody'
    db.session.flush()
    status, body = _post(auth_headers, _scrap_purchase(world, {'item_id': piece.id, 'karat': 21,
                                                               'weight': piece.weight}))
    assert status == 201, body
    line = InvoiceItem.query.filter_by(invoice_id=body['id']).one()
    assert db.session.get(Category, line.category_id).is_scrap, 'the line is scrap of its karat'
    assert piece_held(piece.id) == 0.0, 'not back in the stock'
    assert out_of_stock(piece)['state'] == 'bought_as_scrap'
    assert out_of_stock(piece)['words'].startswith('ليست في المخزون — اشتُريت كسرًا')
    assert active_tag(piece) is None, 'its tag stopped'
    status, again = _post(auth_headers, _scrap_purchase(world, {'item_id': piece.id, 'karat': 21,
                                                                'weight': piece.weight}))
    assert (status, again.get('error')) == (400, 'piece_not_sold'), 'bought back once'


# ── 6. the nightly check says what is mixed ──────────────────────────────────

def test_the_nightly_check_says_a_mixed_balance():
    invariants = importlib.import_module('services.books_invariants')
    check = getattr(invariants, 'check_stock_kind_mixed', None)
    assert check is not None, 'STOCK_KIND_MIXED is checked every night'
    scrap, worked = _safe('scrap'), _category()
    sold = _line(scrap, 21, -34.75)
    db.session.add(StockLineAllocation(journal_entry_line_id=sold.id, karat=21, category_id=worked.id,
                                       grams=-34.75, created_by='before', created_at=NOW))
    db.session.flush()
    found = {f.subject_key: f for f in check()}.get(f'safe_box:{scrap.id}:21k:category:{worked.id}')
    assert found is not None and found.kind == 'STOCK_KIND_MIXED' and round(found.metric, 2) == -34.75
    back = _line(scrap, 21, 34.75)                    # reclassified to nothing (ADR-107 خ5)
    allocate(back, 21, worked.id, 34.75, by='t', now=NOW)
    assert f'safe_box:{scrap.id}:21k:category:{worked.id}' not in {f.subject_key for f in check()}, 'nothing held'
