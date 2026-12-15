"""A piece's history (ADR-115 م2; the owner, 15 Dec 2026: «سجل حركة القطعة»).

- its birth where its gold was placed -- the gold its coding took from older lines is its birth, no move;
- its moves in the books, one a document: a transfer from a place to a place; a sale with its invoice's number
  and customer; a document deleted, or a draft, no move;
- its label printed and its chips adopted and stopped; its words edited, before and after; its coding undone,
  said with what can no longer be read;
- its counts, as their finish froze them;
- the earliest first, its birth before anything of the same moment.

Run:
    python -m pytest tests/test_piece_history.py -v
"""
import uuid
from datetime import timedelta

from models import Customer, Invoice, JournalEntry, JournalEntryLine, db
from services.piece_history import piece_history
from services.piece_scan import finish_scan, start_scan
from services.pieces import mount_tag, uncode_piece, update_piece_words
from services.stock_ledger import allocate
from tests.test_piece_scan import _read, _tag
from tests.test_piece_transfer import _bangles, _behind_the_fence, _pieces, _transfer  # noqa: F401 (fixture)
from tests.test_melting_and_renewal_go_one_way import _safe
from tests.test_stock_count import NOW


def _kinds(piece):
    return [e['kind'] for e in piece_history(piece)]


def _sale(box, piece, *, at, deleted=False, posted=True):
    """A sale invoice of the piece, its entry referring to it: the piece's grams out of [box]."""
    customer = Customer(name='سارة الأحمد', customer_code=f'T-{uuid.uuid4().hex[:8]}')
    invoice = Invoice(invoice_type_id=int(uuid.uuid4().hex[:5], 16) + 100000, invoice_type='بيع', date=at,
                      total=1000.0)
    db.session.add_all([customer, invoice])
    db.session.flush()
    invoice.customer_id = customer.id
    entry = JournalEntry(entry_number=f'S-{uuid.uuid4().hex[:10]}', date=at, description='بيع', is_posted=posted,
                         reference_type='invoice', reference_id=invoice.id, is_deleted=deleted)
    db.session.add(entry)
    db.session.flush()
    out = JournalEntryLine(journal_entry_id=entry.id, account_id=box.account_id, credit_21k=piece.weight)
    db.session.add(out)
    db.session.flush()
    allocate(out, 21, piece.category_id, -piece.weight, item_id=piece.id, by='t', now=at)
    return invoice


def test_born_where_its_gold_was_placed_the_gold_it_took_no_move():
    showroom = _safe('showroom')
    a, = _pieces(showroom, _bangles(), 10.0)
    [born] = piece_history(a)
    assert born['kind'] == 'born' and born['place']['id'] == showroom.id
    assert 'رُمّزت من ذهب' in born['words'] and showroom.name in born['words']


def test_a_transfer_says_from_and_to_and_a_sale_its_invoice_and_customer(auth_headers):
    showroom, branch = _safe('showroom'), _safe('showroom', 'معرض الفرع')
    a, = _pieces(showroom, _bangles(), 14.37)
    r = _transfer(auth_headers, showroom, branch, 14.37, [a.item_code])
    assert r.status_code == 201, r.get_data(as_text=True)[:300]
    invoice = _sale(branch, a, at=NOW + timedelta(days=400))
    events = piece_history(a)
    moved = next(e for e in events if e['kind'] == 'moved')
    assert showroom.name in moved['words'] and 'معرض الفرع' in moved['words'], moved['words']
    sold = next(e for e in events if e['kind'] == 'sold')
    assert invoice.invoice_number in sold['words'] and 'سارة الأحمد' in sold['words']
    assert sold['document'] == {'type': 'invoice', 'id': invoice.id, 'number': invoice.invoice_number,
                                'kind': 'بيع', 'party': 'سارة الأحمد'}
    assert _kinds(a)[0] == 'born' and _kinds(a).index('moved') < _kinds(a).index('sold'), 'the earliest first'


def test_a_deleted_or_draft_document_is_no_move():
    showroom = _safe('showroom')
    a, b = _pieces(showroom, _bangles(), 10.0, 11.0)
    _sale(showroom, a, at=NOW + timedelta(days=1), deleted=True)
    _sale(showroom, b, at=NOW + timedelta(days=1), posted=False)
    assert 'sold' not in _kinds(a) and 'sold' not in _kinds(b)


def test_its_label_its_words_and_its_coding_undone():
    showroom = _safe('showroom')
    a, = _pieces(showroom, _bangles(), 10.0)
    mount_tag(a, by='t', now=NOW + timedelta(minutes=10))
    update_piece_words(a, name='بنجرة الشمس', by='t', now=NOW + timedelta(minutes=20))
    uncode_piece(a, reason='وزن مكتوب خطأ', by='t', now=NOW + timedelta(minutes=30))
    events = piece_history(a)
    assert [e['kind'] for e in events] == ['born', 'tag_adopted', 'edited', 'tag_stopped', 'uncoded']
    assert 'الاسم' in events[2]['words'] and 'بنجرة الشمس' in events[2]['words']
    assert 'وزن مكتوب خطأ' in events[4]['words'] and 'لا تُقرأ من الدفاتر' in events[4]['words'], \
        'what can no longer be read is said'


def test_its_counts_as_their_finish_froze_them():
    showroom = _safe('showroom')
    a, b = _pieces(showroom, _bangles(), 10.0, 11.0)
    for piece in (a, b):
        mount_tag(piece, by='t', now=NOW)
    scan = start_scan(safe_box_id=showroom.id, kind='check', by='t', now=NOW + timedelta(hours=1))
    for press in range(1, 5):
        _read(scan, _tag(a), press=press)
    finish_scan(scan.id, by='t', now=NOW + timedelta(hours=2))
    [counted] = [e for e in piece_history(b) if e['kind'] == 'counted']
    assert counted['verdict'] == 'missing' and 'ناقصة' in counted['words']
    assert counted['document'] == {'type': 'piece_scan', 'id': scan.id}
    assert [e['verdict'] for e in piece_history(a) if e['kind'] == 'counted'] == ['found']


def test_sightings_of_a_day_in_a_place_one_line_how_many_times_said():
    showroom = _safe('showroom')
    rings, bangles = _bangles(), _bangles()
    ring, = _pieces(showroom, rings, 5.0)
    bangle, = _pieces(showroom, bangles, 10.0)
    for piece in (ring, bangle):
        mount_tag(piece, by='t', now=NOW)
    for hour in (1, 2, 3):                      # three counts of the bangles a day, the ring read by each
        scan = start_scan(safe_box_id=showroom.id, kind='check', by='t', now=NOW + timedelta(hours=hour),
                          category_id=bangles.id)
        for press in range(1, 5):
            _read(scan, _tag(bangle), _tag(ring), press=press)
        finish_scan(scan.id, by='t', now=NOW + timedelta(hours=hour, minutes=30))
    [seen] = [e for e in piece_history(ring) if e['kind'] == 'seen']
    assert seen['times'] == 3 and 'رُئيت 3 مرات في' in seen['words']
    assert len([e for e in piece_history(bangle) if e['kind'] == 'counted']) == 3, 'counts are never merged'
