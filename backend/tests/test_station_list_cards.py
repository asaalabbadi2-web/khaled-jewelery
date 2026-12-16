"""The station's list read at a glance (the owner, 16 Dec 2026: «الأسطر متشابهة ويصعب مسحها بصرياً بسرعة» --
«ابدأ مع شارة البطاقات الفاشلة»).

- each line or batch says its labels failed or awaiting a word -- the jobs «معالجة الفشل» lists, no other;
- a supplier's lines first, then the stock's batches; in each, by karat, then by its category's name.

Run:
    python -m pytest tests/test_station_list_cards.py -v
"""
import uuid

from models import Category, LabelPrinter, PrintJob, db
from services.pieces import pending_lines
from tests.test_melting_and_renewal_go_one_way import _safe
from models import JournalEntryLine
from services.pieces import open_coding, register_piece
from services.stock_ledger import allocate
from tests.test_melting_and_renewal_go_one_way import _holds
from tests.test_piece_transfer import _behind_the_fence  # noqa: F401 (fixture)
from tests.test_stock_count import NOW


def _category(name):
    c = Category(name=f'{name} {uuid.uuid4().hex[:5]} 21', karat='21', tracking='piece')
    db.session.add(c)
    db.session.flush()
    return c


def _pieces(box, category, *weights):
    """An open batch -- «قطعة قطعة», as the shop's are -- and its pieces: on the station's list while the place
    holds more of the category."""
    _holds(box, 21, 60.0)
    line = JournalEntryLine.query.filter_by(account_id=box.account_id).order_by(JournalEntryLine.id.desc()).first()
    allocate(line, 21, category.id, 60.0, by='t', now=NOW)
    batch = open_coding(safe_box_id=box.id, category_id=category.id, weight=None, by='t', now=NOW)
    return [register_piece(batch, weight=w, wage=10, by='t', now=NOW) for w in weights]


def _job(piece, status):
    printer = LabelPrinter.query.first()
    if printer is None:
        printer = LabelPrinter(name=f'p-{uuid.uuid4().hex[:5]}', host='127.0.0.1', port=9100, is_active=True,
                               created_at=NOW, created_by='t')
        db.session.add(printer)
        db.session.flush()
    db.session.add(PrintJob(item_id=piece.id, printer_id=printer.id, kind='first', request_key=uuid.uuid4().hex,
                            status=status, requested_by='t', requested_at=NOW))
    db.session.flush()


def _mine(*categories):
    ids = {c.id for c in categories}
    return [v for v in pending_lines() if v.get('category_id') in ids]


def test_each_batch_says_its_labels_failed_or_awaiting_a_word_and_no_other():
    box = _safe('showroom')
    necklaces, rings = _category('عقد'), _category('خاتم')
    a, b, c = _pieces(box, necklaces, 5.0, 6.0, 7.0)
    d, = _pieces(box, rings, 3.0)
    _job(a, 'failed')
    _job(b, 'needs_attention')
    _job(c, 'completed')                # printed: nothing to see to
    _job(c, 'pending')                  # on its way: not failed
    said = {v['category_id']: v['failed_labels'] for v in _mine(necklaces, rings)}
    assert said == {necklaces.id: 2, rings.id: 0}


def test_the_stocks_batches_by_karat_then_by_their_categorys_name():
    box = _safe('showroom')
    zebra, alpha = _category('ي'), _category('أ')
    _pieces(box, zebra, 5.0)
    _pieces(box, alpha, 5.0)
    assert [v['category_id'] for v in _mine(zebra, alpha)] == [alpha.id, zebra.id], 'by name, not by its opening'
