"""A piece is born on receiving, by one writer (ADR-087 R3, §5; ADR-085).

register_piece is the one place an Item that is a piece is made. Its source
is a posted receipt's line in a category tracked by the piece, or a batch of
the stock a location already holds (StockCoding, R3.5). It registers its
pieces one by one: each its own number «KJ-» and six digits or more, from a sequence
never reused (ADR-085 law 1); its weight, its stones; its line's category
and karat. The pieces of a line weigh no more than it: the rest stays weight
in its category (the owner, 8 Nov 2026). Nothing moves in the books: the
line's grams were allocated to its category on receiving; a piece takes its
share of that allocation under its own number -- the allocation's one
writer (services/stock_ledger.allocate), the row given up rewritten as it
was less the piece. A batch's pieces take theirs from the allocations of
its category its location holds, not yet pieced. The source is locked while
its pieces are counted.

A piece is weighed on the scale -- its standing weight -- with its stones
(the owner, 20 Nov 2026): weigh() is the one reading of what that is in the
books. A receipt line whose stones are priced by the carat (purchase_stones,
ت4) holds its gold alone: its piece takes its net -- standing less stones. A
line whose stones count as gold, and a batch of the stock on hand, hold the
stones in their gold: the piece takes its standing weight. Either way the
piece's weight is its grams in the books -- what is sold as gold, what its
label and every screen show (the owner, 20 Nov 2026) -- its stones beside
it: within it, or «+» out of it when priced apart.
"""
from __future__ import annotations

import json
import re
from datetime import date

from sqlalchemy import and_, func, or_

from models import (Category, Invoice, InvoiceItem, Item, JournalEntry, JournalEntryLine, PIECE_NUMBER,
                    PieceSplitPart, PieceTag, PrintAttempt, PrintJob, SafeBox, StockCoding, StockLineAllocation, db)

GRAM = 0.0005
RECEIVED_STAGES = ('received', 'invoiced')


class PieceRefused(ValueError):
    def __init__(self, code: str, message: str, detail: dict | None = None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.detail = detail or {}


def is_piece(item) -> bool:
    """An item born a piece: under a receipt line, in a batch of stock, or of a split's part (ADR-099)."""
    return item is not None and (item.receipt_item_id is not None or getattr(item, 'coding_id', None) is not None
                                 or getattr(item, 'split_part_id', None) is not None)


def born_a_piece():
    """The one filter of the items that are pieces -- is_piece's, in a query."""
    return or_(Item.receipt_item_id.isnot(None), Item.coding_id.isnot(None), Item.split_part_id.isnot(None))


def _source_filter(source):
    if isinstance(source, PieceSplitPart):
        return Item.split_part_id == source.id
    if isinstance(source, StockCoding):
        # a piece whose coding was undone is no longer its batch's: its grams are to code again
        return (Item.coding_id == source.id) & Item.uncoded_at.is_(None)
    # a receipt's piece undone at the station (the owner, 30 Nov 2026): its grams the line's rest again
    return (Item.receipt_item_id == source.id) & Item.uncoded_at.is_(None)


def pieces_weight(source) -> float:
    """The grams of the pieces registered under a receipt line, or a batch."""
    return round(float(db.session.query(func.coalesce(func.sum(Item.weight), 0.0))
                       .filter(_source_filter(source)).scalar() or 0.0), 3)


def returned_loose(line) -> float:
    """The grams of a receipt line its supplier returns took back under no
    piece -- every return not rejected (the owner, 18 Nov 2026)."""
    return round(float(db.session.query(func.coalesce(func.sum(InvoiceItem.weight), 0.0))
                       .join(Invoice, Invoice.id == InvoiceItem.invoice_id)
                       .filter(InvoiceItem.original_invoice_item_id == line.id, InvoiceItem.item_id.is_(None),
                               Invoice.invoice_type == 'مرتجع شراء (مورد)',
                               or_(Invoice.status.is_(None), Invoice.status != 'rejected'))
                       .scalar() or 0.0), 3)


def closed_rest(source) -> float:
    """The grams of a receipt line's or a batch's rest closed onto the shortage («إقفال الباقي»)."""
    from models import CodingRestClose
    column = CodingRestClose.coding_id if isinstance(source, StockCoding) else CodingRestClose.receipt_item_id
    return round(float(db.session.query(func.coalesce(func.sum(CodingRestClose.grams), 0.0))
                       .filter(column == source.id).scalar() or 0.0), 3)


def line_rest(line) -> float:
    """What of a receipt line is neither a piece nor returned to its supplier
    loose nor closed: what may still be coded, or returned under no piece -- one
    reading for both, so gold returned is not coded and a piece's gold not returned."""
    return round(float(line.weight or 0.0) - pieces_weight(line) - returned_loose(line) - closed_rest(line), 3)


def receipt_entry_ids(invoice_id: int) -> list:
    """A receipt's own entries: its invoice's, and its corrections' (ADR-087 R1.5 steps B and C) -- the
    correction lays its line's gold on the category under its own reference, and its pieces take it there
    (the owner, 13 Dec 2026: receipt 243 corrected 20.93 -> 30.93, then «ذهب السطر غير موزَّع على تصنيفه»)."""
    from models import InvoiceCorrection
    corrections = [c.id for c in InvoiceCorrection.query.filter_by(invoice_id=int(invoice_id))]
    return [e.id for e in JournalEntry.query.filter(
        JournalEntry.is_deleted.is_(False),
        or_(and_(JournalEntry.reference_type == 'invoice', JournalEntry.reference_id == int(invoice_id)),
            and_(JournalEntry.reference_type == 'invoice_correction', JournalEntry.reference_id.in_(corrections or [-1]))))]


def _receipt_stock_allocations(line: InvoiceItem, karat: int):
    """The receipt's category allocations of this line's karat with no piece
    yet -- the grams a piece takes its share from."""
    entries = receipt_entry_ids(line.invoice_id)
    lines = [l.id for l in JournalEntryLine.query.filter(JournalEntryLine.journal_entry_id.in_(entries or [-1]),
                                                         JournalEntryLine.is_deleted.is_(False))]
    return (StockLineAllocation.query.filter(StockLineAllocation.journal_entry_line_id.in_(lines or [-1]),
                                             StockLineAllocation.karat == karat,
                                             StockLineAllocation.category_id == line.category_id,
                                             StockLineAllocation.item_id.is_(None),
                                             StockLineAllocation.grams > GRAM)
            .order_by(StockLineAllocation.id).all())


def _free_allocations(safe_box: SafeBox, karat: int, category_id: int):
    """A location's allocations of a category and karat on posted, standing
    lines, no piece yet, outside the receipts -- the grams a batch's piece
    takes its share from. A receipt's grams are its own lines' to code: their
    wage is its invoice's, not the batch's."""
    from sqlalchemy import or_, select
    from accounting.balances import counted_line_filters
    from models import InvoiceCorrection
    receipts = select(Invoice.id).where(Invoice.receiving_stage.in_(RECEIVED_STAGES))
    # a receipt's correction lays its gold under its own reference: the receipt's still (13 Dec 2026)
    receipt_corrections = select(InvoiceCorrection.id).where(InvoiceCorrection.invoice_id.in_(receipts))
    return (StockLineAllocation.query
            .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(JournalEntryLine.account_id == safe_box.account_id, StockLineAllocation.karat == int(karat),
                    StockLineAllocation.category_id == int(category_id), StockLineAllocation.item_id.is_(None),
                    # NULL-safe: an entry with no reference (the opening's) is outside them
                    or_(JournalEntry.reference_type.is_(None), JournalEntry.reference_type != 'invoice',
                        JournalEntry.reference_id.is_(None), JournalEntry.reference_id.notin_(receipts)),
                    or_(JournalEntry.reference_type.is_(None), JournalEntry.reference_type != 'invoice_correction',
                        JournalEntry.reference_id.is_(None), JournalEntry.reference_id.notin_(receipt_corrections)),
                    *counted_line_filters()))


def free_grams(safe_box: SafeBox, karat: int, category_id: int) -> float:
    """What a location holds of a category and karat not yet pieced, outside
    the receipts."""
    rows = _free_allocations(safe_box, karat, category_id).all()
    return round(sum(float(r.grams) for r in rows), 3)


STONES_AS_GOLD, STONES_PRICED = 'as_gold', 'priced'


def stones_kind(source) -> str:
    """A source's stones as its purchase said them: a receipt line's priced by
    the carat, out of its gold; else -- any other line, a batch of the stock
    on hand -- counted as gold, as the shop has always posted them."""
    if isinstance(source, InvoiceItem) and (source.stones_kind or '') == STONES_PRICED:
        return STONES_PRICED
    return STONES_AS_GOLD


def open_batch(source) -> bool:
    """A batch with no weight declared: coded piece by piece from its place's unclassified grams of its
    karat (the owner, 27 Nov 2026: «اعتمده»)."""
    return isinstance(source, StockCoding) and source.weight is None


def open_room(batch) -> float:
    """What an open batch's next piece may take: its category's free grams in its place (above
    nothing) and the place's unclassified grams of its karat."""
    from services.stock_ledger import unclassified_grams
    safe = db.session.get(SafeBox, batch.safe_box_id)
    free = max(free_grams(safe, int(batch.karat), batch.category_id), 0.0)
    return round(free + max(unclassified_grams(safe, int(batch.karat)), 0.0), 3)


def batch_rest(batch) -> float:
    """What of a batch is not coded nor closed -- an open batch's, what its place still holds to code."""
    if open_batch(batch):
        return open_room(batch)
    return round(float(batch.weight or 0.0) - pieces_weight(batch) - closed_rest(batch), 3)


def _rest_of(source) -> float:
    if isinstance(source, StockCoding):
        return batch_rest(source)
    if isinstance(source, PieceSplitPart):
        return round(float(source.weight or 0.0) - pieces_weight(source), 3)
    return line_rest(source)


def weigh(source, *, weight, stones_weight=0.0, over_rest_ok: bool = False) -> dict:
    """A piece weighed on the scale, read against its source before it is one:
    {standing_weight, stones_weight, stones_kind, grams -- what it takes of the
    source's gold, its weight in the books -- net_weight -- its gold alone --
    rest, rest_after}; or PieceRefused: not understood, heavier than the rest,
    or than its location holds. The station asks it as the weight is typed,
    and register_piece reads it again, its source locked.

    Heavier than the rest by the scale's drift alone -- within the tolerance,
    nothing closed of its source yet (the owner, 25 Nov 2026: «ماذا ان كان
    الفرق سالب؟» -- «ابنه») -- it is said so (`over_rest`, `over_rest_closable`
    in the refusal's detail); with *over_rest_ok* it is read, its excess the
    count's surplus at its registration (services/coding_rest.close_over)."""
    try:
        standing = round(float(weight), 3)
        stones = round(float(stones_weight or 0.0), 3)
    except (TypeError, ValueError):
        raise PieceRefused('piece_weight_invalid', 'وزن القطعة غير مفهوم') from None
    if standing <= GRAM or stones < 0 or stones >= standing:
        raise PieceRefused('piece_weight_invalid', 'وزن القطعة أكبر من صفر، وفصوصها أقل منه')
    kind = stones_kind(source)
    net = round(standing - stones, 3)
    grams = net if kind == STONES_PRICED else standing
    batch = isinstance(source, StockCoding)
    if open_batch(source):
        # never more than the books hold there: the category's free grams and the unclassified
        room = open_room(source)
        if grams > room + GRAM:
            safe = db.session.get(SafeBox, source.safe_box_id)
            category = db.session.get(Category, source.category_id)
            raise PieceRefused('piece_more_than_held',
                               f'القطعة ({grams:.2f} جم) أثقل مما يحمله الدفتر في «{safe.name}» من عيار {source.karat}: '
                               f'غير مصنّف ومن «{category.name}» {room:.2f} جم فقط')
        return {'standing_weight': standing, 'stones_weight': stones, 'stones_kind': kind, 'grams': grams,
                'net_weight': net, 'rest': room, 'rest_after': round(room - grams, 3), 'over_rest': 0.0}
    rest = _rest_of(source)
    over = 0.0
    if grams > rest + GRAM:
        what = 'ذهب القطعة' if kind == STONES_PRICED else 'القطعة'
        excess = round(grams - max(rest, 0.0), 3)
        closable = (not isinstance(source, PieceSplitPart) and abs(closed_rest(source)) <= GRAM
                    and excess <= coding_rest_tolerance() + GRAM)
        if not (over_rest_ok and closable):
            raise PieceRefused('piece_heavier_than_rest',
                               f'{what} ({grams:.2f} جم) أثقل من باقي {"الدفعة" if batch else "السطر"} ({rest:.2f} جم)'
                               + (f' بـ {excess:.2f} جم — في حدود فرق الميزان: تُسجَّل والزيادة زيادة جرد'
                                  if closable else ''),
                               detail={'over_rest': excess, 'over_rest_closable': closable})
        over = excess
    if batch:
        safe = db.session.get(SafeBox, source.safe_box_id)
        category = db.session.get(Category, source.category_id)
        free = free_grams(safe, int(source.karat), category.id)
        if grams - over > free + GRAM:
            raise PieceRefused('piece_more_than_held',
                               f'القطعة ({grams:.2f} جم) أثقل مما في «{safe.name}» من «{category.name}» '
                               f'خارج الاستلامات بلا ترميز ({free:.2f} جم)')
    return {'standing_weight': standing, 'stones_weight': stones, 'stones_kind': kind, 'grams': grams,
            'net_weight': net, 'rest': rest, 'rest_after': round(rest - grams + over, 3), 'over_rest': over}


def piece_weights(piece: Item, kind=None) -> dict:
    """A piece's weights read from its grams in the books and its source's
    stones: its standing weight -- what the scale said -- and its net. Its
    source's stones kind given, a list's pieces do not each read it."""
    kind = kind or stones_kind(piece_source(piece))
    grams, stones = float(piece.weight or 0.0), float(piece.stones_weight or 0.0)
    standing = grams + stones if kind == STONES_PRICED else grams
    return {'stones_kind': kind, 'standing_weight': round(standing, 3), 'net_weight': round(standing - stones, 3)}


def _source_of(source):
    """The source, locked, its category, karat and the refusal if it is not
    one a piece is born under."""
    if isinstance(source, StockCoding):
        source = StockCoding.query.with_for_update().get(source.id)
        return source, db.session.get(Category, source.category_id), int(source.karat)
    if isinstance(source, PieceSplitPart):
        # written in the split's own transaction (services/piece_split): its karat its piece's
        from models import PieceSplit
        piece = db.session.get(Item, db.session.get(PieceSplit, source.split_id).piece_id)
        return source, db.session.get(Category, source.category_id), int(piece.karat)
    line = InvoiceItem.query.with_for_update().get(source.id)      # its pieces counted alone
    invoice = db.session.get(Invoice, line.invoice_id)
    if (invoice is None or (invoice.invoice_type or '').strip() != 'شراء' or not invoice.is_posted
            or getattr(invoice, 'receiving_stage', None) not in RECEIVED_STAGES):
        raise PieceRefused('piece_line_not_received', 'القطعة تُسجَّل تحت سطر استلام مرحَّل قائم')
    category = db.session.get(Category, line.category_id) if line.category_id else None
    return line, category, int(round(float(line.karat or 0)))


def model_and_size(category: Category, model_id=None, size_id=None):
    """A piece's model and size (ADR-093 §3), or PieceRefused: the model of its
    category and running; the size of its category's size system, and of the
    model's sizes when the model names its sizes."""
    from models import PieceModel, PieceModelSize, SizeSystemSize
    model = size = None
    if model_id not in (None, '', 0, '0'):
        model = db.session.get(PieceModel, int(model_id))
        if model is None:
            raise PieceRefused('model_not_found', 'الموديل غير موجود')
        if model.category_id != category.id:
            raise PieceRefused('model_category_differs', f'الموديل «{model.name}» ليس من «{category.name}»')
        if model.is_active is False:
            raise PieceRefused('model_stopped', f'الموديل «{model.name}» موقوف')
    if size_id not in (None, '', 0, '0'):
        size = db.session.get(SizeSystemSize, int(size_id))
        if size is None or category.size_system_id is None or size.system_id != category.size_system_id:
            raise PieceRefused('size_not_in_category', f'المقاس ليس من نظام مقاسات «{category.name}»')
        if model is not None:
            sizes = {r.size_id for r in PieceModelSize.query.filter_by(model_id=model.id)}
            if sizes and size.id not in sizes:
                raise PieceRefused('size_not_in_model', f'المقاس {size.label} ليس من مقاسات «{model.name}»')
    return model, size


def _written_wage(wage, wage_whole, weight: float) -> float:
    """The wage written for a piece coded from the stock on hand, riyals for
    the whole piece -- per gram times its weight, or the whole as written; or
    PieceRefused. Zero is a wage, none is not."""
    if wage is None or (isinstance(wage, str) and not wage.strip()):
        raise PieceRefused('piece_wage_required', 'اكتب أجرة القطعة: بالجرام أو للقطعة كلها')
    try:
        wage = float(wage)
    except (TypeError, ValueError):
        raise PieceRefused('piece_wage_invalid', 'أجرة القطعة غير مفهومة') from None
    if wage < 0:
        raise PieceRefused('piece_wage_invalid', 'أجرة القطعة صفر أو أكثر')
    return round(wage if wage_whole else wage * weight, 2)


def register_piece(source, *, weight, stones_weight=0.0, model_id=None, size_id=None, wage=None,
                   wage_whole=False, by: str, now, request_key=None, over_rest_reason=None,
                   weight_source=None) -> Item:
    """One piece under a posted receipt's line or a batch of stock -- or PieceRefused.
    Its model and size describe it (ADR-093). A receipt's piece takes its
    invoice's wage (§6): none is written for it. A batch's piece is written its
    own -- `wage` per gram, or the piece's whole with `wage_whole` (ADR-096 §4)."""
    from services.scale import WeightSourceInvalid, weight_source as _weight_source
    from services.stock_ledger import allocate

    # where its weight came from (ADR-106): what the station says, checked before anything is made
    try:
        source_of_weight = _weight_source(weight_source)
    except WeightSourceInvalid as invalid:
        raise PieceRefused(invalid.code, invalid.message) from None
    source, category, karat = _source_of(source)
    batch = isinstance(source, StockCoding)
    part = isinstance(source, PieceSplitPart)
    if batch and source.ended_at is not None:
        raise PieceRefused('coding_ended', 'الدفعة منتهية: لا تُسجَّل فيها قطع')
    if category is None or (category.tracking or 'weight') != 'piece':
        raise PieceRefused('piece_category_by_weight', 'تصنيف السطر يُتابَع بالوزن: لا تُسجَّل فيه قطع')
    model, size = model_and_size(category, model_id, size_id)
    # what the scale said, in the books: its grams of its source's gold (weigh)
    over_reason = str(over_rest_reason or '').strip()
    weighed = weigh(source, weight=weight, stones_weight=stones_weight, over_rest_ok=bool(over_reason))
    weight, stones = weighed['grams'], weighed['stones_weight']
    over_entry = None
    if weighed['over_rest'] > GRAM:
        # the scale's drift over the rest: the count's surplus first, in this transaction
        from services.coding_rest import close_over
        over_entry = close_over(source, weighed['over_rest'], reason=over_reason, by=by, now=now).journal_entry_id
    from services.wage_ledger import pools, riyals_at_average, wage_pools_on
    from_pool = wage_pools_on(now)
    written = wage is not None and not (isinstance(wage, str) and not wage.strip())
    if part:
        # its share of its piece's wage, written at the split (ADR-099 law 7)
        if written:
            raise PieceRefused('piece_wage_from_split', 'جزء التفكيك يأخذ نصيبه من أجرة قطعته: لا تُكتب له أجرة')
        coded_wage = round(float(source.wage), 2)
    elif batch and from_pool:
        # From 2027's opening a piece coded from the stock takes its pool's
        # average (the owner, 20 Nov 2026): its wage moves with its grams.
        if written:
            raise PieceRefused('piece_wage_from_pool',
                               'القطعة تأخذ أجرتها من وعاء تصنيفها بمتوسطه: لا تُكتب لها أجرة')
        coded_wage = riyals_at_average(pools().get((int(karat), category.id), {'riyals': 0.0, 'grams': 0.0}), weight)
    elif batch:
        coded_wage = _written_wage(wage, wage_whole, weight)
    elif written:
        raise PieceRefused('piece_wage_from_invoice', 'قطعة الاستلام تأخذ أجرة فاتورتها: لا تُكتب لها أجرة')
    if part:
        # the split entry's line in, laid on the part's category, not yet pieced
        rows = (StockLineAllocation.query.join(JournalEntryLine,
                                               JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
                .filter(JournalEntryLine.journal_entry_id == source.split.journal_entry_id,
                        StockLineAllocation.karat == int(karat), StockLineAllocation.category_id == category.id,
                        StockLineAllocation.item_id.is_(None), StockLineAllocation.grams > GRAM)
                .order_by(StockLineAllocation.id).all())
    elif batch:
        safe = db.session.get(SafeBox, source.safe_box_id)
        rows = (_free_allocations(safe, karat, category.id).filter(StockLineAllocation.grams > GRAM)
                .order_by(StockLineAllocation.id).all())
        if open_batch(source):
            # its category's free grams up to their net -- a purchase's row its sales have spent is not
            # taken twice -- the rest from the unclassified, below
            cap = max(free_grams(safe, karat, category.id), 0.0)
            kept, total = [], 0.0
            for row in rows:
                if total >= cap - GRAM:
                    break
                kept.append(row)
                total += float(row.grams)
            rows = kept
            from_category = round(min(weight, cap), 6)
    else:
        rows = list(_receipt_stock_allocations(source, karat))
    if over_entry is not None and not batch:
        # a receipt's piece takes the surplus's grams too: its line's own, under no piece
        rows += (StockLineAllocation.query.join(JournalEntryLine,
                                                 JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
                 .filter(JournalEntryLine.journal_entry_id == over_entry, StockLineAllocation.karat == int(karat),
                         StockLineAllocation.category_id == category.id, StockLineAllocation.item_id.is_(None),
                         StockLineAllocation.grams > GRAM).all())

    number = db.session.execute(PIECE_NUMBER.next_value()).scalar()
    code = f'KJ-{int(number):06d}'
    piece = Item(item_code=code, barcode=code, name=model.name if model else category.name,
                 category_id=category.id, karat=str(karat), model_id=model.id if model else None,
                 size_id=size.id if size else None,
                 weight=weight, has_stones=stones > GRAM, stones_weight=stones, price=0.0, stock=1, count=1,
                 receipt_item_id=None if batch or part else source.id, coding_id=source.id if batch else None,
                 split_part_id=source.id if part else None, coded_wage=coded_wage if batch or part else None,
                 created_at=now, created_by=by, request_key=request_key or None,
                 weight_source=source_of_weight)
    db.session.add(piece)
    db.session.flush()

    # Its share of the category's allocation, under its number.
    left = round(min(weight, from_category), 6) if batch and open_batch(source) else weight
    unclassified_part = round(weight - left, 6) if batch and open_batch(source) else 0.0
    for row in rows:
        if left <= GRAM:
            break
        take = round(min(left, float(row.grams)), 6)
        written_line = db.session.get(JournalEntryLine, row.journal_entry_line_id)
        remainder = round(float(row.grams) - take, 6)
        db.session.delete(row)
        db.session.flush()
        if remainder > GRAM:
            allocate(written_line, karat, category.id, remainder, now=now, by=by)
        allocate(written_line, karat, category.id, take, item_id=piece.id, now=now, by=by)
        left = round(left - take, 6)
    if left > GRAM:
        raise PieceRefused('piece_line_not_allocated',
                           'ذهب السطر غير موزَّع على تصنيفه في خزينة مخزون: لا يُسجَّل تحته قطع')
    if unclassified_part > GRAM:
        # the rest of its weight from the place's unclassified grams of its karat (the owner, 27 Nov 2026)
        from services.stock_ledger import StockAllocationError, classify
        try:
            classify(db.session.get(SafeBox, source.safe_box_id), karat, category.id, unclassified_part,
                     item_id=piece.id, now=now, by=by)
        except StockAllocationError as short:
            raise PieceRefused('piece_more_than_held', str(short)) from None
    db.session.flush()
    if from_pool and not part:      # a part's wage is laid by its split's entry (services/piece_split)
        _wage_to_the_piece(piece, source, batch, karat, category, now=now, by=by)
    return piece


def _wage_to_the_piece(piece: Item, source, batch: bool, karat: int, category: Category, *, now, by) -> None:
    """The piece's wage out of its pool to its own, with its grams (ADR-096
    ت3): a batch's at the pool's average; a receipt's its share of its
    invoice's line once the invoice is completed -- before that its wage is
    not on 1320 yet, and the invoice's posting lays it on the piece."""
    from services.wage_ledger import WageAllocationError, _invoice_wage_lines, move_to_piece
    lines = None
    if batch:
        riyals = float(piece.coded_wage or 0.0)
    else:
        share = piece_wage(piece)
        if share is None:
            return
        riyals = float(share)
        lines = [l.id for l in _invoice_wage_lines(db.session.get(Invoice, source.invoice_id))]
    try:
        move_to_piece(int(karat), category.id, piece.id, riyals, lines=lines, now=now, by=by)
    except WageAllocationError as refused:
        raise PieceRefused('piece_wage_not_in_pool', refused.message) from None


def piece_held(item_id: int) -> float:
    """A piece's grams in the stock: its allocations on posted, standing lines
    -- its receipt put it in, a sale takes it out (ADR-045)."""
    return pieces_held([item_id])[int(item_id)]


def pieces_held(item_ids) -> dict:
    """{piece id: its grams in the stock} -- piece_held's reading, a list's in
    one query (the station's batch of 871, the owner, 8 Dec 2026)."""
    from accounting.balances import counted_line_filters
    ids = [int(i) for i in item_ids]
    held = {i: 0.0 for i in ids}
    if not ids:
        return held
    rows = (db.session.query(StockLineAllocation.item_id, func.coalesce(func.sum(StockLineAllocation.grams), 0.0))
            .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(StockLineAllocation.item_id.in_(ids), *counted_line_filters())
            .group_by(StockLineAllocation.item_id).all())
    held.update({int(i): round(float(grams or 0.0), 3) for i, grams in rows})
    return held


def refuse_piece_sales(invoice_type, items) -> None:
    """A sale's lines against the piece's laws, or PieceRefused (ADR-087 R3.2;
    ADR-045; ADR-085 law 3): a piece in the stock -- not sold twice; its
    receipt's invoice completed -- never sold with its wage unknown (law 8);
    the line its weight and its invoice's wage per gram; a category tracked
    by the piece sold by its pieces -- a catalogue item of it too."""
    if (invoice_type or '').strip() != 'بيع':
        return
    for n, line in enumerate(items or [], start=1):
        if not isinstance(line, dict):
            continue
        item_id = line.get('item_id')
        if not item_id:
            category = db.session.get(Category, int(line['category_id'])) if line.get('category_id') else None
            if category is not None and (category.tracking or 'weight') == 'piece':
                raise PieceRefused('piece_category_sold_by_piece',
                                   f'السطر {n}: «{category.name}» يُباع بقطعه: امسح رقم القطعة')
            continue
        piece = db.session.get(Item, int(item_id))
        if not is_piece(piece):
            # a catalogue item (I-): the catalogue's own rules -- but a category by the piece is sold by
            # its pieces, its old item's gold too (the owner, 3 Dec 2026: «نعم، أغلقها»)
            category = db.session.get(Category, piece.category_id) if piece is not None and piece.category_id else None
            if category is not None and (category.tracking or 'weight') == 'piece':
                raise PieceRefused('piece_category_sold_by_piece',
                                   f'السطر {n}: «{category.name}» يُباع بقطعه: امسح رقم القطعة')
            continue
        if piece.uncoded_at is not None:
            raise PieceRefused('piece_uncoded', f'السطر {n}: القطعة {piece.item_code} أُلغي ترميزها: لا تُباع برقمها')
        if piece_held(piece.id) <= GRAM:
            raise PieceRefused('piece_sold', f'السطر {n}: القطعة {piece.item_code} ليست في المخزون: لا تُباع مرتين')
        if piece_wage(piece) is None:
            raise PieceRefused('piece_wage_unknown',
                               f'السطر {n}: القطعة {piece.item_code} لم تُستكمل فاتورة استلامها: أجرتها غير معروفة')
        try:
            weight = round(float(line.get('weight')), 3)
        except (TypeError, ValueError):
            weight = 0.0
        if abs(weight - round(float(piece.weight or 0), 3)) > GRAM:
            raise PieceRefused('piece_weight_differs',
                               f'السطر {n}: القطعة {piece.item_code} تُباع بوزنها ({float(piece.weight):.2f} جم)')
        # its wage is its invoice's (§6), and the sale releases wage x weight
        # from the wages' stock to the expense: a wage typed is a wrong entry
        # (the owner, 18 Nov 2026)
        per_gram = piece_wage_per_gram(piece)
        try:
            sent = float(line.get('wage'))
        except (TypeError, ValueError):
            sent = None
        if sent is None or abs(sent - per_gram) > 0.0005:
            raise PieceRefused('piece_wage_differs',
                               f'السطر {n}: القطعة {piece.item_code} تُباع بأجرة فاتورتها ({per_gram:.2f} للجرام)')


# ── receiving alone makes a piece (ADR-087 §5, law 3; R3.3) ──────────────────

BORN_ON_RECEIVING = 'القطعة تولد في الاستلام وحده: سجّلها تحت سطر استلام، أو بالاستلام من المخزون الموجود'

# A piece's facts: what its allocations and its receipt say -- its wage its
# share of the line's (§6, law 5). Its name and description are words, edited
# from the catalogue; these are not.
PIECE_FIXED = ('item_code', 'barcode', 'weight', 'stones_weight', 'karat', 'category_id', 'count', 'stock',
               'wage', 'manufacturing_wage_per_gram', 'price', 'coded_wage')


def refuse_inline_items(items) -> None:
    """No invoice makes an item (its create_inline closed): PieceRefused."""
    for line in items or []:
        if isinstance(line, dict) and line.get('create_inline'):
            raise PieceRefused('piece_born_on_receiving', BORN_ON_RECEIVING)


def refuse_catalogue_item(now) -> None:
    """The catalogue adds no item while receiving is on: PieceRefused. In 2026,
    with no receiving, it adds as it did -- until the sunset (R6)."""
    from services.receiving import receiving_on
    if receiving_on(now):
        raise PieceRefused('piece_born_on_receiving', BORN_ON_RECEIVING)


def _same(fact, before, after) -> bool:
    if after in (None, '') and before in (None, ''):
        return True
    if fact in ('weight', 'stones_weight', 'count', 'stock', 'karat', 'wage', 'manufacturing_wage_per_gram',
                'price', 'coded_wage'):
        try:
            return abs(float(str(after)) - float(before or 0)) <= GRAM
        except (TypeError, ValueError):
            return False
    if fact == 'category_id':
        return (int(after) if after not in (None, '') else None) == before
    return str(after).strip() == str(before or '').strip()


def refuse_piece_edit(item: Item, data: dict) -> None:
    """A piece's book facts are not edited from the catalogue: PieceRefused.
    A fact sent as it is (the edit screen sends the whole item) is not a change."""
    if not is_piece(item):
        return
    for fact in PIECE_FIXED:
        if fact in (data or {}) and not _same(fact, getattr(item, fact), data[fact]):
            raise PieceRefused('piece_fixed', f'لا يُعدَّل في القطعة {item.item_code} إلا اسمها ووصفها')


_KEEP = object()


def update_piece_words(piece: Item, *, name=_KEEP, description=_KEEP, model_id=_KEEP, size_id=_KEEP,
                       by: str, now) -> dict:
    """A piece's words: its name, its description, its model and its size
    (ADR-093 §5) -- descriptions, edited and recorded; its book facts stay
    (PIECE_FIXED). Its model and size by model_and_size's laws, against what
    it will be. Returns what changed, {fact: [before, after]}; the caller commits."""
    from models import AuditLog, PieceModel, SizeSystemSize
    if not is_piece(piece):
        raise PieceRefused('piece_not_found', 'ليست قطعة')
    category = db.session.get(Category, piece.category_id)
    new_model = piece.model_id if model_id is _KEEP else (int(model_id) if model_id not in (None, '', 0) else None)
    new_size = piece.size_id if size_id is _KEEP else (int(size_id) if size_id not in (None, '', 0) else None)
    if new_model != piece.model_id or new_size != piece.size_id:
        model_and_size(category, new_model, new_size)

    def label(kind, value):
        if value is None:
            return None
        row = db.session.get(PieceModel if kind == 'model' else SizeSystemSize, value)
        return getattr(row, 'name' if kind == 'model' else 'label', None)

    changed = {}
    if name is not _KEEP:
        text = re.sub(r'\s+', ' ', str(name or '')).strip()
        if not text:
            raise PieceRefused('piece_name_empty', 'اكتب اسم القطعة')
        if text != (piece.name or ''):
            changed['name'] = [piece.name, text[:100]]
            piece.name = text[:100]
    if description is not _KEEP:
        text = str(description or '').strip()[:200] or None
        if text != (piece.description or None):
            changed['description'] = [piece.description, text]
            piece.description = text
    if new_model != piece.model_id:
        changed['model'] = [label('model', piece.model_id), label('model', new_model)]
        piece.model_id = new_model
    if new_size != piece.size_id:
        changed['size'] = [label('size', piece.size_id), label('size', new_size)]
        piece.size_id = new_size
    if changed:
        db.session.flush()
        AuditLog.log_action(user_name=by, action='piece_words_edited', entity_type='Item', entity_id=piece.id,
                            entity_number=piece.item_code,
                            details=json.dumps({'changed': changed, 'at': now.isoformat()}, ensure_ascii=False))
    return changed


def refuse_piece_delete(item: Item) -> None:
    """A piece is not deleted: its allocations in the books name it."""
    if is_piece(item):
        raise PieceRefused('piece_not_deleted', f'القطعة {item.item_code} لا تُحذف: الدفاتر تذكرها')


# ── a category's tracking (ADR-087 §5, §6; R3.4) ─────────────────────────────

TRACKINGS = ('weight', 'piece')


def category_pieces_held(category_id: int) -> int:
    """How many pieces of the category are in the stock."""
    from sqlalchemy import or_
    return sum(1 for (item_id,) in db.session.query(Item.id).filter(
                   Item.category_id == int(category_id), born_a_piece())
               if piece_held(item_id) > GRAM)


def set_tracking(category: Category, *, tracking=None) -> None:
    """How a category is tracked -- or PieceRefused. Back to weight while a
    piece of it is held is refused: its pieces would be sold by weight; a
    scrap category is never by the piece."""
    if tracking is None:
        return
    tracking = str(tracking).strip()
    if tracking not in TRACKINGS or (tracking == 'piece' and category.is_scrap):
        raise PieceRefused('category_tracking_invalid', 'طريقة التتبّع بالوزن أو بالقطعة، وتصنيف الكسر بالوزن')
    if tracking == 'weight' and (category.tracking or 'weight') == 'piece':
        held = category_pieces_held(category.id)
        if held:
            raise PieceRefused('category_has_pieces',
                               f'«{category.name}» فيه {held} قطعة في المخزون: يبقى بالقطعة حتى تخرج')
    if tracking == 'piece' and (category.tracking or 'weight') == 'weight' and category.id is not None:
        # its stands sell and count its gold by weight (ADR-114 §4)
        from services.stands import stands_at_work
        at_work = stands_at_work(category.id)
        if at_work:
            raise PieceRefused('category_has_stands',
                               f'«{category.name}» له {at_work} ستاند: أوقفها أولًا ليُتابَع بالقطعة')
    category.tracking = tracking


# ── the wage: a receipt's piece reads its line's (§6); a batch's keeps its own ─

def line_pieces(source):
    """The pieces of a receipt line or a batch, in their order."""
    return Item.query.filter(_source_filter(source)).order_by(Item.id).all()


def wage_shares(pieces, per_gram: float, weight: float):
    """({piece id: its share}, rest) -- law 5, to the halala: each piece its
    wage per gram times its weight; the rest -- the weight not coded -- what
    is left; no rest, the last piece takes the rounding. The one reading of a
    receipt line's shares: the station's, the sale's, the wages' ledger's."""
    total = round(per_gram * float(weight or 0.0), 2)
    shares = {p.id: round(per_gram * float(p.weight or 0.0), 2) for p in pieces}
    rest_weight = round(float(weight or 0.0) - sum(float(p.weight or 0.0) for p in pieces), 3)
    rest = round(total - sum(shares.values()), 2)
    if rest_weight <= GRAM and pieces:
        shares[pieces[-1].id] = round(shares[pieces[-1].id] + rest, 2)
        rest = 0.0
    return shares, rest


def _shares(source, per_gram: float):
    pieces = line_pieces(source)
    shares, rest = wage_shares(pieces, per_gram, float(source.weight or 0.0))
    return {'line': round(per_gram * float(source.weight or 0.0), 2), 'pieces': shares, 'rest': rest,
            'per_gram': per_gram}


def line_wages(source):
    """The source's wage and its shares (law 5) -- or None while unknown. A
    receipt line's is its invoice's, per gram always (the owner, 9 Nov 2026):
    bullion's too -- its line's wage given whole is divided by its weight, one
    line per bar size; unknown until the invoice is completed. A batch's is
    its pieces' own, each written at its coding (ADR-096 §4): no wage per
    gram, nothing left over."""
    if isinstance(source, (StockCoding, PieceSplitPart)):
        shares = {p.id: round(float(p.coded_wage or 0.0), 2) for p in line_pieces(source)}
        return {'line': round(sum(shares.values()), 2), 'pieces': shares, 'rest': 0.0, 'per_gram': None}
    invoice = db.session.get(Invoice, source.invoice_id)
    if invoice is None or getattr(invoice, 'receiving_stage', None) != 'invoiced':
        return None
    return _shares(source, float(source.wage or 0.0))


def piece_source(piece: Item):
    if getattr(piece, 'split_part_id', None) is not None:
        return db.session.get(PieceSplitPart, piece.split_part_id)
    if piece.coding_id is not None:
        return db.session.get(StockCoding, piece.coding_id)
    if piece.receipt_item_id is not None:
        return db.session.get(InvoiceItem, piece.receipt_item_id)
    return None


def source_wage_per_gram(source):
    """A receipt line's wage per gram once its invoice is completed -- None
    while unknown (law 8), and for a batch, whose pieces each have their own."""
    wages = line_wages(source)
    if wages is None or wages['per_gram'] is None:
        return None
    # unrounded: the sale releases wage x weight, and 12.333 rounded to 12.33
    # would leave 0.03 of a 10.01 g piece's wage in the wages' stock
    return round(float(wages['per_gram']), 6)


def piece_wage_per_gram(piece: Item):
    """A piece's wage per gram, as a sale line reads it: its receipt line's,
    or its own over its weight, unrounded -- None while unknown (law 8)."""
    source = piece_source(piece)
    if isinstance(source, (StockCoding, PieceSplitPart)):
        weight = float(piece.weight or 0.0)
        return None if piece.coded_wage is None or weight <= GRAM else round(float(piece.coded_wage) / weight, 6)
    return source_wage_per_gram(source) if source is not None else None


def wages_per_gram(pieces) -> dict:
    """{piece id: its wage per gram -- its receipt line's once the invoice is
    completed, a batch's piece its own; None while unknown (law 8)} -- one
    reading a receipt line, for the lists that show many pieces."""
    by_line: dict = {}
    out = {}
    for piece in pieces:
        if piece.receipt_item_id:
            by_line.setdefault(piece.receipt_item_id, []).append(piece.id)
        elif getattr(piece, 'coding_id', None) or getattr(piece, 'split_part_id', None):
            out[piece.id] = piece_wage_per_gram(piece)
    for line_id, ids in by_line.items():
        line = db.session.get(InvoiceItem, line_id)
        per_gram = source_wage_per_gram(line) if line is not None else None
        out.update({i: per_gram for i in ids})
    return out


WAGE_SAME, WAGE_DIFFERS, WAGE_AWAITING, WAGE_NO_EXPECTED = 'same', 'model_wage_differs', 'awaiting_invoice', \
    'no_expected'
WAGE_BY_PIECE = 'by_piece'      # a batch: each piece its own wage, the model's expected beside it


def wage_check(source, model) -> dict:
    """The source's wage per gram against the model's expected one (ADR-093
    §1) -- a warning, never a refusal: the piece's wage is its source's."""
    expected = float(model.expected_wage_per_gram) if model is not None and \
        model.expected_wage_per_gram is not None else None
    if isinstance(source, StockCoding):
        return {'state': WAGE_BY_PIECE, 'invoice_per_gram': None, 'expected_per_gram': expected}
    actual = source_wage_per_gram(source)
    if expected is None:
        state = WAGE_NO_EXPECTED
    elif actual is None:
        state = WAGE_AWAITING
    else:
        state = WAGE_DIFFERS if abs(actual - expected) > 0.005 else WAGE_SAME
    return {'state': state, 'invoice_per_gram': actual, 'expected_per_gram': expected}


def piece_wage(piece: Item):
    """A piece's wage, from its source -- None while unknown (law 8)."""
    source = piece_source(piece)
    wages = line_wages(source) if source is not None else None
    return None if wages is None else wages['pieces'].get(piece.id)


# ── the station (R3.4) ───────────────────────────────────────────────────────

def line_view(line: InvoiceItem) -> dict:
    """A receipt line as the station shows it: its document, its category,
    its weight, its pieces and its rest."""
    from models import Supplier
    invoice = db.session.get(Invoice, line.invoice_id)
    category = db.session.get(Category, line.category_id) if line.category_id else None
    supplier = db.session.get(Supplier, invoice.supplier_id) if invoice and invoice.supplier_id else None
    pieces = line_pieces(line)
    coded = round(sum(float(p.weight or 0.0) for p in pieces), 3)
    return {'kind': 'receipt', 'line_id': line.id, 'coding_id': None, 'invoice_id': line.invoice_id,
            'invoice_number': getattr(invoice, 'invoice_number', None),
            'date': invoice.date.isoformat() if invoice and invoice.date else None,
            'stage': getattr(invoice, 'receiving_stage', None),
            'supplier_name': getattr(supplier, 'name', None),
            'category_id': line.category_id, 'category_name': getattr(category, 'name', None),
            'karat': int(round(float(line.karat or 0))), 'weight': round(float(line.weight or 0.0), 3),
            'size_system_id': getattr(category, 'size_system_id', None),
            'wage_per_gram': source_wage_per_gram(line), 'wage_by_piece': False,
            'stones_kind': stones_kind(line),
            'pieces': len(pieces), 'pieces_weight': coded, 'returned_loose': returned_loose(line),
            'rest': line_rest(line), **_rest_closing(line, line_rest(line))}


def piece_view(piece: Item) -> dict:
    """A piece as a screen shows it -- «تحقّق من بطاقة», the station, the list: its facts, its model with
    the model's photo (a piece has none of its own, ADR-093 §7; the owner, 1 Dec 2026: «تظهر مواصفات
    القطعه وصورتها»), its category and its description."""
    return piece_views([piece])[0]


def piece_views(pieces) -> list[dict]:
    """Each piece's view, the list read as a list: its source's wages once, its chips, labels and grams
    in a query each -- a batch of 871 read its whole batch again for each piece's wage, 8 seconds to open
    (the owner, 8 Dec 2026: «الاستجابة متأخرة جدا»)."""
    from models import PieceModel, SizeSystemSize
    pieces = list(pieces)
    if not pieces:
        return []
    ids = [p.id for p in pieces]
    tags, labels, held = active_tags(ids), label_states(ids), pieces_held(ids)
    wages_of: dict = {}
    views = []
    for piece in pieces:
        source = piece_source(piece)
        key = (type(source).__name__, getattr(source, 'id', None))
        if key not in wages_of:
            wages_of[key] = line_wages(source) if source is not None else None
        wages = wages_of[key]
        wage = None if wages is None else wages['pieces'].get(piece.id)
        tag = tags.get(piece.id)
        model = db.session.get(PieceModel, piece.model_id) if getattr(piece, 'model_id', None) else None
        size = db.session.get(SizeSystemSize, piece.size_id) if getattr(piece, 'size_id', None) else None
        category = db.session.get(Category, piece.category_id) if piece.category_id else None
        views.append({
            'uncoded_at': piece.uncoded_at.isoformat() if getattr(piece, 'uncoded_at', None) else None,
            'uncoded_by': getattr(piece, 'uncoded_by', None), 'uncode_reason': getattr(piece, 'uncode_reason', None),
            'id': piece.id, 'item_code': piece.item_code, 'barcode': piece.barcode, 'name': piece.name,
            'model': {'id': model.id, 'name': model.name, 'photo_id': model.photo_id,
                      'thumbnail_id': model.thumbnail_id} if model else None,
            'size': {'id': size.id, 'label': size.label} if size else None,
            'category_id': piece.category_id, 'category_name': getattr(category, 'name', None),
            'description': piece.description,
            'karat': piece.karat, 'weight': round(float(piece.weight or 0.0), 3),
            'stones_weight': round(float(piece.stones_weight or 0.0), 3), **piece_weights(piece),
            'weight_source': getattr(piece, 'weight_source', None),
            'line_id': piece.receipt_item_id,
            'coding_id': piece.coding_id, 'split_part_id': piece.split_part_id,
            # its coding may be undone with its grams to the place's unclassified (uncode_piece)
            'uncode_to_unclassified': isinstance(source, StockCoding) and open_batch(source),
            'wage': wage, 'wage_known': wage is not None, 'in_stock': held[piece.id] > GRAM,
            'created_at': piece.created_at.isoformat() if piece.created_at else None,
            'created_by': piece.created_by, 'tag': tag.value if tag is not None else None,
            'label': labels[piece.id]})
    return views


STATION_SHOWN = 50


def piece_mark(piece: Item, kind: str) -> dict:
    """What the station counts and checks of a piece it does not show: its model's and size's ids, as a
    view says them, and its weights -- the count by model and size, the weight's check (the owner,
    9 Dec 2026: a batch of 871 sent whole at each opening)."""
    return {'id': piece.id, 'uncoded_at': None,
            'model': {'id': piece.model_id} if getattr(piece, 'model_id', None) else None,
            'size': {'id': piece.size_id} if getattr(piece, 'size_id', None) else None,
            'weight': round(float(piece.weight or 0.0), 3),
            'standing_weight': piece_weights(piece, kind)['standing_weight']}


def station_pieces(source, *, before=None, limit: int = STATION_SHOWN) -> dict:
    """A line's or a batch's pieces as the station opens them: the newest [limit] in full, how many older
    are left, and -- on opening -- every piece's mark. [before] a piece id: the older ones, in full."""
    pieces = line_pieces(source)
    older = [p for p in pieces if before is None or p.id < int(before)]
    shown = older[-limit:] if limit > 0 else []
    out = {'pieces': piece_views(shown), 'more': len(older) - len(shown)}
    if before is None:
        kind = stones_kind(source)
        out['marks'] = [piece_mark(p, kind) for p in pieces]
    return out


def label_state(piece: Item):
    """Its label as the station shows it (ADR-097): its last print job and
    that job's last attempt -- None when none was asked."""
    return label_states([piece.id])[piece.id]


def label_states(item_ids) -> dict:
    """{piece id: its label's state} -- label_state's reading, a list's in two queries."""
    ids = [int(i) for i in item_ids]
    jobs: dict = {}
    if ids:
        for job in PrintJob.query.filter(PrintJob.item_id.in_(ids)).order_by(PrintJob.id.desc()):
            jobs.setdefault(job.item_id, job)
    attempts: dict = {}
    if jobs:
        for attempt in (PrintAttempt.query.filter(PrintAttempt.job_id.in_([j.id for j in jobs.values()]))
                        .order_by(PrintAttempt.id.desc())):
            attempts.setdefault(attempt.job_id, attempt)
    return {i: _label_of(jobs.get(i), attempts.get(jobs[i].id) if i in jobs else None) for i in ids}


def _label_of(job, attempt):
    if job is None:
        return None
    return {'job_id': job.id, 'kind': job.kind, 'status': job.status,
            'requested_at': job.requested_at.isoformat() if job.requested_at else None,
            'attempt_id': attempt.id if attempt else None, 'generation': attempt.generation if attempt else None,
            'printed': attempt.printed if attempt else None, 'written': attempt.written if attempt else None,
            'verified': attempt.verified if attempt else None,
            'error_code': attempt.error_code if attempt else None,
            'message': attempt.error_message if attempt else None}


def coded_lines(invoice_id: int) -> dict:
    """{line id: its rest and its pieces in the stock} for a receipt's lines
    coded into pieces -- what its supplier's return may take back, by piece
    or as the rest (the owner, 18 Nov 2026). A line not coded is not here."""
    out = {}
    for line in InvoiceItem.query.filter_by(invoice_id=int(invoice_id)).order_by(InvoiceItem.id):
        pieces = line_pieces(line)
        if not pieces:
            continue
        out[line.id] = {'rest': max(line_rest(line), 0.0),
                        'pieces': [v for v in piece_views(pieces) if v['in_stock']]}
    return out


def coding_rest_tolerance() -> float:
    from models import Settings
    value = getattr(Settings.query.first(), 'coding_rest_tolerance', None)
    return float(0.05 if value is None else value)


def _rest_closing(source, rest: float) -> dict:
    """Whether the station offers «إقفال الباقي»: a rest above nothing, within
    the tolerance -- the scale's drift; beyond it, a count's."""
    tolerance = coding_rest_tolerance()
    closed = closed_rest(source)
    return {'rest_tolerance': tolerance, 'rest_closed': closed,
            'rest_closable': abs(closed) <= GRAM and GRAM < rest <= tolerance + GRAM}


def pending_lines() -> list[dict]:
    """The station's list: posted receipt lines of categories tracked by the
    piece with weight left to code, oldest first."""
    rows = (InvoiceItem.query.join(Invoice, Invoice.id == InvoiceItem.invoice_id)
            .join(Category, Category.id == InvoiceItem.category_id)
            .filter(Invoice.is_posted.is_(True), Invoice.receiving_stage.in_(RECEIVED_STAGES),
                    Category.tracking == 'piece')
            .order_by(Invoice.date, InvoiceItem.id).all())
    views = [line_view(line) for line in rows]
    views += [coding_view(c) for c in StockCoding.query.filter(StockCoding.ended_at.is_(None))
              .order_by(StockCoding.id).all()]
    views = [v for v in views if v['rest'] > GRAM]
    # each its labels failed or awaiting a word -- what «معالجة الفشل» lists, by its line or batch (the owner,
    # 16 Dec 2026: «الأسطر متشابهة ويصعب مسحها بصرياً بسرعة» -- «ابدأ مع شارة البطاقات الفاشلة»)
    failed_by_line, failed_by_batch = _failed_labels()
    for v in views:
        v['failed_labels'] = (failed_by_batch.get(v['coding_id'], 0) if v.get('coding_id')
                              else failed_by_line.get(v['line_id'], 0))
    # a supplier's lines first, then the batches of the stock; in each, by karat, then by category's name
    views.sort(key=lambda v: (v.get('kind') == 'stock', int(v.get('karat') or 0), v.get('category_name') or '',
                              v.get('date') or ''))
    return views


def _failed_labels() -> tuple[dict, dict]:
    """({receipt line id: its pieces' labels failed}, {coding batch id: the same}) -- the jobs «معالجة الفشل»
    lists: failed, or awaiting a word (routes/pieces.print_jobs_open)."""
    rows = (db.session.query(Item.receipt_item_id, Item.coding_id, func.count(PrintJob.id))
            .join(PrintJob, PrintJob.item_id == Item.id)
            .filter(PrintJob.status.in_(('failed', 'needs_attention')))
            .group_by(Item.receipt_item_id, Item.coding_id).all())
    by_line, by_batch = {}, {}
    for line_id, coding_id, n in rows:
        if coding_id:
            by_batch[coding_id] = by_batch.get(coding_id, 0) + int(n)
        elif line_id:
            by_line[line_id] = by_line.get(line_id, 0) + int(n)
    return by_line, by_batch


# ── «ترميز من المخزون الموجود» (R3.5) ───────────────────────────────────────

def coding_view(batch: StockCoding) -> dict:
    """A batch as the station shows it, as a receipt line: its location for a
    supplier, its number for an invoice's."""
    category = db.session.get(Category, batch.category_id)
    safe = db.session.get(SafeBox, batch.safe_box_id)
    pieces = line_pieces(batch)
    coded = round(sum(float(p.weight or 0.0) for p in pieces), 3)
    # From 2027's opening its pieces take the pool's average: shown, not asked (ADR-096 ت3).
    from services.wage_ledger import pool_average, wage_pools_on
    from_pool = wage_pools_on(batch.created_at)
    pool_per_gram = pool_average(int(batch.karat), batch.category_id)['per_gram'] if from_pool else None
    return {'kind': 'stock', 'line_id': None, 'coding_id': batch.id, 'invoice_id': None,
            'invoice_number': f'ترميز مخزون #{batch.id}', 'stage': 'stock',
            'date': batch.created_at.isoformat() if batch.created_at else None,
            'supplier_name': None, 'safe_box_id': batch.safe_box_id, 'safe_name': getattr(safe, 'name', None),
            'category_id': batch.category_id, 'category_name': getattr(category, 'name', None),
            'karat': int(batch.karat),
            'weight': coded if open_batch(batch) else round(float(batch.weight), 3),
            'open_batch': open_batch(batch), 'settled_grams': batch.settled_grams,
            'ended_at': batch.ended_at.isoformat() if batch.ended_at else None,
            'size_system_id': getattr(category, 'size_system_id', None),
            'wage_per_gram': None, 'wage_by_piece': not from_pool, 'wage_from_pool': from_pool,
            'pool_wage_per_gram': pool_per_gram, 'note': batch.note, 'stones_kind': stones_kind(batch),
            'pieces': len(pieces), 'pieces_weight': coded, 'rest': batch_rest(batch),
            **(_rest_closing(batch, batch_rest(batch)) if not open_batch(batch) else
               {'rest_tolerance': coding_rest_tolerance(), 'rest_closed': 0.0, 'rest_closable': False})}


def reserved_grams(safe_box_id: int, karat: int, category_id: int) -> float:
    """What the open batches of a location's category have yet to code."""
    batches = StockCoding.query.filter_by(safe_box_id=safe_box_id, karat=karat, category_id=category_id).all()
    # an open batch declares nothing: it reserves nothing
    return round(sum(max(batch_rest(b), 0.0) for b in batches if not open_batch(b)), 3)


def open_coding(*, safe_box_id, category_id, weight, note=None, by: str, now) -> StockCoding:
    """A batch of a location's stock of a category to code -- or PieceRefused.
    Its weight no more than the location holds of it not yet pieced nor
    promised to an open batch. It takes no wage: each piece is written its
    own (ADR-096 §4)."""
    from services.receiving import coding_on
    if not coding_on(now):
        raise PieceRefused('coding_not_open', 'الترميز من المخزون الموجود لم يُفتح: يفتحه المدير من الإعدادات')
    try:
        safe = db.session.get(SafeBox, int(safe_box_id))
        category = db.session.get(Category, int(category_id))
    except (TypeError, ValueError):
        safe = category = None
    # a piece is worked gold, coded where worked gold is held (ADR-107 §3): not the scrap, a
    # custody (it holds scrap), nor an office's deposit (its gold held for it, ADR-052)
    from models import COST_POOL_OF_LOCATION
    if safe is None or COST_POOL_OF_LOCATION.get(getattr(safe, 'stock_location', None)) != 'worked':
        raise PieceRefused('coding_location_invalid', 'اختر خزينة ذهب مشغول: المعروض')
    if category is None or category.is_active is False or (category.tracking or 'weight') != 'piece':
        raise PieceRefused('piece_category_by_weight', 'التصنيف غير موجود أو موقوف أو يُتابَع بالوزن')
    karat = int(round(float(category.karat or 0)))
    if weight is None or weight == '':
        return _open_piece_by_piece(safe, category, karat, note=note, by=by, now=now)
    try:
        weight = round(float(weight), 3)
    except (TypeError, ValueError):
        raise PieceRefused('coding_figures_invalid', 'وزن الدفعة مطلوب') from None
    if weight <= GRAM:
        raise PieceRefused('coding_figures_invalid', 'وزن الدفعة أكبر من صفر')
    room = round(free_grams(safe, karat, category.id) - reserved_grams(safe.id, karat, category.id), 3)
    if weight > room + GRAM:
        raise PieceRefused('coding_more_than_held',
                           f'في «{safe.name}» من «{category.name}» خارج الاستلامات وبلا ترميز '
                           f'{max(room, 0.0):.2f} جم فقط')
    batch = StockCoding(safe_box_id=safe.id, category_id=category.id, karat=karat, weight=weight,
                        note=(str(note).strip()[:200] or None) if note else None,
                        created_at=now, created_by=by)
    db.session.add(batch)
    db.session.flush()
    return batch


def _open_piece_by_piece(safe, category, karat: int, *, note, by: str, now) -> StockCoding:
    """A batch with no weight (the owner, 27 Nov 2026: «اعتمده»): its category's balance in its place
    below nothing -- its sales since the allocation began, out of the unclassified stock -- brought to
    nothing from the place's unclassified grams of its karat, written on it as settled_grams."""
    from services.stock_ledger import StockAllocationError, category_held, classify, unclassified_grams
    net = category_held(safe, karat, category.id)
    settled = None
    if net < -GRAM:
        need = round(-net, 3)
        held = unclassified_grams(safe, karat)
        if need > held + GRAM:
            raise PieceRefused('coding_unclassified_short',
                               f'مبيعات «{category.name}» في «{safe.name}» منذ بدء التوزيع {need:.2f} جم، '
                               f'وغير المصنّف من عيار {karat} فيها {max(held, 0.0):.2f} جم فقط: يعالجه الجرد')
        try:
            classify(safe, karat, category.id, need, now=now, by=by)
        except StockAllocationError as short:
            raise PieceRefused('coding_unclassified_short', str(short)) from None
        settled = need
    batch = StockCoding(safe_box_id=safe.id, category_id=category.id, karat=karat, weight=None,
                        settled_grams=settled, note=(str(note).strip()[:200] or None) if note else None,
                        created_at=now, created_by=by)
    db.session.add(batch)
    db.session.flush()
    return batch


def end_coding(batch: StockCoding, *, by: str, now) -> StockCoding:
    """A batch ended at the station: it takes no piece after; nothing written but its end."""
    batch = StockCoding.query.with_for_update().get(batch.id)
    if batch.ended_at is not None:
        raise PieceRefused('coding_ended', 'الدفعة منتهية من قبل')
    batch.ended_at, batch.ended_by = now, by
    db.session.flush()
    return batch


def uncode_piece(piece: Item, *, reason, by: str, now, to_unclassified: bool = False) -> Item:
    """A held piece of a stock batch (the owner, 28 Nov 2026) or of a receipt's line (30 Nov 2026),
    its coding undone -- or PieceRefused, nothing written: its grams back to its category in its
    place under no number (no entry, the place's grams as they were) -- a line's, its rest to code
    again -- its adopted chip stopped, its number kept, said uncoded. Not a sold piece, not a split's
    (its split's entry), not one of a line whose rest was closed or took the count's surplus (its
    entry written on the pieces as they stood), not one whose wage the wages' ledger gave it
    (ADR-096: an entry moved it).

    *to_unclassified* (the owner, 17 Dec 2026: sets coded as necklaces, undone, their grams left on «عقد ذهب 21»
    and taken again from «بلا تصنيف 21» to code them as sets -- «اتفق مع توصيتك»): the category was the
    mistake, so its grams go back to the place's unclassified of its karat instead -- its allocations lifted
    off, no entry, the place's grams as they were. Only a piece of an open batch: it was coded from the
    unclassified; a weighed batch's grams are its rest to code, a receipt's its line's."""
    from models import AuditLog, PieceTag, WageAllocation
    reason = str(reason or '').strip()
    if not reason:
        raise PieceRefused('uncode_reason_required', 'اكتب سبب إلغاء الترميز')
    piece = Item.query.with_for_update().get(piece.id)
    if piece is None or not is_piece(piece):
        raise PieceRefused('piece_unknown', 'ليست قطعة مرمَّزة')
    if piece.uncoded_at is not None:
        raise PieceRefused('piece_uncoded', f'القطعة {piece.item_code} أُلغي ترميزها من قبل')
    if to_unclassified:
        batch = db.session.get(StockCoding, piece.coding_id) if piece.coding_id else None
        if batch is None or not open_batch(batch):
            raise PieceRefused('uncode_unclassified_open_batch_only',
                               f'القطعة {piece.item_code} ليست من دفعة ترميز مفتوحة من «بلا تصنيف»: يعود ذهبها '
                               'إلى ' + ('سطر استلامها' if piece.receipt_item_id else 'تصنيفها') + ' فقط')
    if piece.coding_id is None and piece.receipt_item_id is None:
        raise PieceRefused('piece_uncode_split',
                           f'القطعة {piece.item_code} جزء من تفكيك: يُصحَّح التفكيك بمستنده، لا بإلغاء الترميز')
    if piece.receipt_item_id is not None:
        line = db.session.get(InvoiceItem, piece.receipt_item_id)
        if abs(closed_rest(line)) > GRAM:
            raise PieceRefused('piece_uncode_rest_closed',
                               f'باقي سطر القطعة {piece.item_code} أُقفل أو زِيد جردًا بقيد: قطعه نهائية، '
                               'ويصحّحها الجرد')
        # its grams go back to the line's own allocations, where the next piece takes them from
        receipt = set(receipt_entry_ids(line.invoice_id))
        moved = (StockLineAllocation.query.join(JournalEntryLine,
                                                JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
                 .filter(StockLineAllocation.item_id == piece.id,
                         JournalEntryLine.journal_entry_id.notin_(receipt or {-1})).first())
        if moved is not None:
            raise PieceRefused('piece_uncode_moved',
                               f'القطعة {piece.item_code} نُقلت من موقع استلامها: أعدها إليه أولًا')
    if piece_held(piece.id) <= GRAM:
        raise PieceRefused('piece_not_in_stock', f'القطعة {piece.item_code} ليست في المخزون')
    if WageAllocation.query.filter_by(item_id=piece.id).first() is not None:
        raise PieceRefused('piece_uncode_wage_moved',
                           f'أجرة القطعة {piece.item_code} في دفتر الأجور بقيد: لا يُلغى ترميزها')
    # its open print job ends with its coding (the owner, 7 Dec 2026: KJ-000255 uncoded, its job left in the
    # station's failures, a label printed for it after); a label on its way now, not under it
    from services.label_printing import OPEN_STATES
    jobs = (PrintJob.query.filter(PrintJob.item_id == piece.id, PrintJob.status.in_(OPEN_STATES))
            .with_for_update().all())
    if any(j.status in ('printing', 'verifying') for j in jobs):
        raise PieceRefused('piece_label_printing',
                           f'بطاقة القطعة {piece.item_code} تُطبع الآن: انتظر انتهاءها ثم ألغِ الترميز')
    for job in jobs:
        job.status = 'cancelled'
    for row in StockLineAllocation.query.filter_by(item_id=piece.id).all():
        if to_unclassified:
            db.session.delete(row)                      # the place's unclassified: its balance less what is allocated
        else:
            row.item_id = None                          # its category's, under no number
    tag = PieceTag.query.filter_by(item_id=piece.id, stopped_at=None).first()
    if tag is not None:
        tag.stopped_at, tag.stopped_by, tag.stop_reason = now, by, f'أُلغي ترميز القطعة: {reason}'[:200]
    piece.uncoded_at, piece.uncoded_by, piece.uncode_reason = now, by, reason[:200]
    db.session.flush()
    AuditLog.log_action(user_name=by, action='piece_uncoded', entity_type='Item', entity_id=piece.id,
                        entity_number=piece.item_code,
                        details=json.dumps({'reason': reason, 'coding_id': piece.coding_id,
                                            'line_id': piece.receipt_item_id,
                                            'weight': float(piece.weight or 0), 'at': now.isoformat(),
                                            'grams_to': 'unclassified' if to_unclassified else 'category'},
                                           ensure_ascii=False))
    return piece


UNCODE_MOST = 200


def uncode_pieces(piece_ids, *, reason, by: str, now, to_unclassified: bool = False) -> list:
    """Several pieces of one line or batch, their coding undone for one reason -- all, or none: each as
    uncode_piece says it, one refused and none undone, it named (the owner, 13 Dec 2026: 31 undone one by one,
    17 in a row, the same reason typed each time). The caller commits, or rolls back on the refusal."""
    reason = str(reason or '').strip()
    if not reason:
        raise PieceRefused('uncode_reason_required', 'اكتب سبب إلغاء الترميز')
    try:
        ids = sorted({int(i) for i in (piece_ids or [])})
    except (TypeError, ValueError):
        ids = []
    if not ids:
        raise PieceRefused('uncode_pieces_required', 'اختر القطع التي يُلغى ترميزها')
    if len(ids) > UNCODE_MOST:
        raise PieceRefused('uncode_pieces_too_many', f'{UNCODE_MOST} قطعة على الأكثر في المرة الواحدة')
    pieces = Item.query.filter(Item.id.in_(ids)).order_by(Item.id).all()
    if len(pieces) != len(ids):
        raise PieceRefused('piece_unknown', 'قطعة مختارة غير موجودة')
    if len({(p.coding_id, p.receipt_item_id) for p in pieces}) != 1:
        raise PieceRefused('uncode_pieces_one_source', 'القطع المختارة من سطر أو دفعة واحدة')
    # all or none, here itself: a refusal takes back what was undone before it
    savepoint = db.session.begin_nested()
    try:
        done = [uncode_piece(p, reason=reason, by=by, now=now, to_unclassified=to_unclassified) for p in pieces]
    except PieceRefused:
        savepoint.rollback()
        raise
    savepoint.commit()
    return done


def uncode_batch(batch: StockCoding, *, reason, by: str, now) -> list:
    """A batch undone (the owner, 28 Nov 2026): each of its pieces still held uncoded (uncode_piece),
    the batch ended. A piece sold stays its sale's. Returns the pieces undone."""
    reason = str(reason or '').strip()
    if not reason:
        raise PieceRefused('uncode_reason_required', 'اكتب سبب إلغاء الدفعة')
    batch = StockCoding.query.with_for_update().get(batch.id)
    undone = []
    for piece in Item.query.filter(Item.coding_id == batch.id, Item.uncoded_at.is_(None)).order_by(Item.id).all():
        if piece_held(piece.id) > GRAM:
            undone.append(uncode_piece(piece, reason=reason, by=by, now=now))
    if batch.ended_at is None:
        batch.ended_at, batch.ended_by = now, by
    db.session.flush()
    return undone


# ── a piece moves with the voucher that names it (R3.6) ─────────────────────

def piece_location(piece: Item):
    """The stock safe holding the piece: its allocations' net, by account."""
    from accounting.balances import counted_line_filters
    rows = (db.session.query(JournalEntryLine.account_id, func.sum(StockLineAllocation.grams))
            .join(StockLineAllocation, StockLineAllocation.journal_entry_line_id == JournalEntryLine.id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(StockLineAllocation.item_id == piece.id, *counted_line_filters())
            .group_by(JournalEntryLine.account_id).all())
    held = [account_id for account_id, grams in rows if float(grams or 0.0) > GRAM]
    return SafeBox.query.filter_by(account_id=held[0]).first() if len(held) == 1 else None


# A piece's number as it is typed (the owner, 21 Nov 2026): its prefix «KJ-»
# optional -- the same for every piece -- its digits its number, Arabic or
# Latin (\d and int() read Arabic-Indic digits as they are).
_PIECE_NUMBER = re.compile(r'^(?:KJ-?)?0*(\d{1,16})$')


def piece_code(text) -> str | None:
    """The piece number a text names, or None: «1», «١», «000001», «kj-1» and
    «KJ-000001» are all KJ-000001; a number longer than six digits as it is
    (KJ-1234567). The one reading of a typed piece number -- the screens ask,
    they do not build it."""
    text = ''.join(str(text or '').split()).upper()
    found = _PIECE_NUMBER.match(text)
    if not found or int(found.group(1)) <= 0:
        return None
    return f'KJ-{int(found.group(1)):06d}'


def piece_by_code(text):
    """The item a typed piece number names, or None -- its number read by
    [piece_code], else the code as typed. A number alone is never an id."""
    code = piece_code(text) or ''.join(str(text or '').split()).upper()
    return Item.query.filter_by(item_code=code).first() if code else None


def _piece_by_ref(ref):
    return piece_by_code(ref)


def pieces_grams_at(safe_box: SafeBox, karat: int) -> float:
    """The grams of the pieces a location holds in a karat -- pieces only: a
    catalogue item of before (I-) names its allocations too, and is not one."""
    from sqlalchemy import or_
    from accounting.balances import counted_line_filters
    grams = (db.session.query(func.coalesce(func.sum(StockLineAllocation.grams), 0.0))
             .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
             .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
             .join(Item, Item.id == StockLineAllocation.item_id)
             .filter(JournalEntryLine.account_id == safe_box.account_id, StockLineAllocation.karat == int(karat),
                     born_a_piece(), *counted_line_filters())
             .scalar())
    return round(float(grams or 0.0), 3)


def refuse_piece_transfer(from_safe: SafeBox, to_safe: SafeBox, refs, weights: dict, held: dict = None) -> list:
    """The pieces a transfer names -- or PieceRefused: each a piece, named
    once, in the stock and in the source; into a place of worked gold (ADR-107
    §3) -- not a custody, the scrap, nor an office's deposit; each karat's weight at least its pieces'. And what
    stays in the source of a karat (*held*, its balance, less what moves)
    covers the pieces left there: pieces moved unnamed would stay «in» a
    location their gold has left."""
    pieces, seen = [], set()
    for ref in refs or []:
        piece = _piece_by_ref(ref)
        if not is_piece(piece):
            raise PieceRefused('piece_unknown', f'لا قطعة بالرقم {ref}')
        if piece.id in seen:
            raise PieceRefused('piece_named_twice', f'القطعة {piece.item_code} مذكورة مرتين')
        seen.add(piece.id)
        if piece_held(piece.id) <= GRAM:
            raise PieceRefused('piece_sold', f'القطعة {piece.item_code} ليست في المخزون')
        where = piece_location(piece)
        if where is None or where.id != from_safe.id:
            raise PieceRefused('piece_not_here', f'القطعة {piece.item_code} ليست في «{from_safe.name}»'
                                                 + (f' بل في «{where.name}»' if where is not None else ''))
        pieces.append(piece)
    from models import COST_POOL_OF_LOCATION
    if pieces and COST_POOL_OF_LOCATION.get(getattr(to_safe, 'stock_location', None)) != 'worked':
        raise PieceRefused('piece_destination_invalid',
                           'القطعة ذهب مشغول: تُنقل إلى المعروض أو الصائغ أو قيد النقل، لا إلى عهدة ولا كسر ولا وديعة')
    by_karat = {}
    for piece in pieces:
        k = int(round(float(piece.karat)))
        by_karat[k] = round(by_karat.get(k, 0.0) + float(piece.weight), 3)
    for karat, grams in by_karat.items():
        if grams > float(weights.get(karat) or 0.0) + GRAM:
            raise PieceRefused('transfer_lighter_than_pieces',
                               f'وزن عيار {karat} في السند أقل من قطعه ({grams:.2f} جم)')
    for karat, moving in (weights or {}).items():
        moving = float(moving or 0.0)
        if held is None or moving <= GRAM:
            continue
        staying = round(float(held.get(karat) or 0.0) - moving, 3)
        left = round(pieces_grams_at(from_safe, karat) - by_karat.get(karat, 0.0), 3)
        if left > staying + GRAM:
            raise PieceRefused('pieces_left_unnamed',
                               f'يبقى في «{from_safe.name}» من عيار {karat} {max(staying, 0.0):.2f} جم '
                               f'وفيه قطع {left:.2f} جم: سمِّ القطع المنقولة')
    return pieces


def carry_pieces(entry, from_safe: SafeBox, to_safe: SafeBox, pieces, *, now, by, what: str) -> list:
    """Each piece's share out of the source's line and into the target's,
    under its number -- the allocation's one rule (spread)."""
    from services.stock_ledger import spread
    lines = (JournalEntryLine.query.filter_by(journal_entry_id=entry.id, is_deleted=False)
             .order_by(JournalEntryLine.id).all())
    written = []
    for piece in pieces:
        karat = int(round(float(piece.karat)))
        part = [(piece.category_id, piece.id, round(float(piece.weight), 3))]
        for safe in (from_safe, to_safe):
            written += spread([l for l in lines if l.account_id == safe.account_id], karat, part,
                              now=now, by=by, what=what)
    return written



# ── its RFID tag (R3.7, §7; ADR-085 law 2; law 6) ────────────────────────────

EPC_PREFIX = '4B4A'          # «KJ» in ASCII hexadecimal
TECHNOLOGIES = ('uhf_epc96',)


GENERATIONS = 9999            # ADR-097 law 2: 0 the labels before it, 1..9999 an attempt's each
NUMBER_DIGITS = 16


def epc_of(number: str, generation: int = 0) -> str:
    """A number's tag value (ADR-097 law 2): 4B4A, its generation in four
    digits, its number in sixteen -- 24 hexadecimal characters (EPC-96).
    Generation 0 is the value before ADR-097, character for character."""
    digits = ''.join(ch for ch in str(number) if ch.isdigit())
    n, generation = int(digits or 0), int(generation)
    if not 1 <= n < 10 ** NUMBER_DIGITS:
        raise ValueError(f'رقم القطعة من 1 إلى {NUMBER_DIGITS} خانة: {number!r}')
    if not 0 <= generation <= GENERATIONS:
        raise ValueError(f'جيل الرقاقة من 0 إلى {GENERATIONS}: {generation}')
    return f'{EPC_PREFIX}{generation:04d}{n:0{NUMBER_DIGITS}d}'


def epc_parts(value: str):
    """(number, generation) a value of ours says -- None for another's."""
    value = str(value or '').strip().upper()
    if len(value) != 24 or not value.startswith(EPC_PREFIX) or not value[4:].isdigit():
        return None
    n = int(value[8:])
    return (f'KJ-{n:06d}', int(value[4:8])) if n >= 1 else None


def number_of_epc(value: str):
    """The number a value of ours says, of any generation -- None for another's."""
    parts = epc_parts(value)
    return parts[0] if parts else None


def next_generation(piece: Item) -> int:
    """The generation a new attempt on *piece* takes (ADR-097 law 2): after
    every generation an attempt or a tag of it ever had -- none reused, 0
    kept for the labels before. Or PieceRefused when all are spent."""
    attempts = (db.session.query(func.max(PrintAttempt.generation))
                .join(PrintJob, PrintJob.id == PrintAttempt.job_id).filter(PrintJob.item_id == piece.id).scalar())
    tags = db.session.query(func.max(PieceTag.generation)).filter(PieceTag.item_id == piece.id).scalar()
    generation = max(int(attempts or 0), int(tags or 0)) + 1
    if generation > GENERATIONS:
        raise PieceRefused('tag_generations_spent', f'استُنفدت أجيال رقاقات القطعة {piece.item_code}')
    return generation


TAG_ACTIVE, TAG_STOPPED, TAG_UNCONFIRMED, TAG_UNKNOWN = 'active', 'stopped', 'unconfirmed', 'unknown'


def tag_state(value: str) -> dict:
    """What a value a reader read is (ADR-097 §2; the owner, 20 Nov 2026): an
    active tag -- its piece counts; a stopped one -- not counted, said; one an
    attempt wrote and never confirmed -- not counted, to be destroyed; else
    unknown -- recorded, not counted. A stopped tag's history is kept to be
    known again."""
    value = str(value or '').strip().upper()
    parts = epc_parts(value)
    code, generation = parts if parts else (None, None)
    said = f' — القطعة {code} — الجيل {generation:04d}' if parts else ''
    active = PieceTag.query.filter_by(value=value, stopped_at=None).first()
    if active is not None:
        piece = db.session.get(Item, active.item_id)
        return {'state': TAG_ACTIVE, 'counted': True, 'item_id': piece.id, 'item_code': piece.item_code,
                'generation': active.generation, 'message': None}
    stopped = PieceTag.query.filter_by(value=value).order_by(PieceTag.stopped_at.desc()).first()
    if stopped is not None:
        piece = db.session.get(Item, stopped.item_id)
        return {'state': TAG_STOPPED, 'counted': False, 'item_id': piece.id, 'item_code': piece.item_code,
                'generation': stopped.generation, 'stopped_at': stopped.stopped_at.isoformat(),
                'stop_reason': stopped.stop_reason,
                'message': f'رقاقة ملغاة{said} — لا تُحتسب في الجرد'}
    attempt = PrintAttempt.query.filter_by(epc=value).first()
    if attempt is not None:
        job = db.session.get(PrintJob, attempt.job_id)
        piece = db.session.get(Item, job.item_id)
        # said destroyed and read again: the statement was not so -- the label is here
        message = (f'رقاقة سُجّل إتلافها{said} (بإفادة {attempt.resolved_by}) وما زالت موجودة — أتلفها'
                   if attempt.resolution == 'destroyed' else f'رقاقة من محاولة لم تُعتمد{said} — أتلفها')
        return {'state': TAG_UNCONFIRMED, 'counted': False, 'item_id': piece.id, 'item_code': piece.item_code,
                'generation': attempt.generation, 'resolution': attempt.resolution, 'message': message,
                # its end still unknown: the reader that read it may settle it (ADR-085 ت2)
                'attempt_id': attempt.id, 'unsettled': job.status == 'needs_attention' and attempt.finished_at is None}
    return {'state': TAG_UNKNOWN, 'counted': False, 'item_id': None, 'item_code': code,
            'generation': generation, 'message': unknown_tag_words(value)}


def unknown_tag_words(value: str) -> str:
    """What a value no tag and no attempt ever had is said -- by [tag_state], and by a count's reads
    judged at once (services/piece_scan.judge_all)."""
    return f'رقاقة غير معروفة {value} — لا تُحتسب'


def _valid_epc96(value: str) -> bool:
    return len(value) == 24 and all(ch in '0123456789ABCDEF' for ch in value)


def active_tag(piece: Item):
    return active_tags([piece.id]).get(piece.id)


def active_tags(item_ids) -> dict:
    """{piece id: its active tag} -- one a piece (law 6), a list's in one query."""
    ids = [int(i) for i in item_ids]
    tags: dict = {}
    if ids:
        for tag in PieceTag.query.filter(PieceTag.item_id.in_(ids), PieceTag.stopped_at.is_(None)).order_by(PieceTag.id):
            tags.setdefault(tag.item_id, tag)
    return tags


def piece_by_tag(value: str):
    """The piece whose active tag a reader read."""
    tag = PieceTag.query.filter_by(value=str(value or '').strip().upper(), stopped_at=None).first()
    return db.session.get(Item, tag.item_id) if tag is not None else None


def mount_tag(piece: Item, *, value=None, technology='uhf_epc96', by: str, now) -> PieceTag:
    """A tag on a piece -- or PieceRefused: one active a piece; an active
    value never another's (law 6); EPC-96, 24 hexadecimal characters."""
    if not is_piece(piece):
        raise PieceRefused('piece_unknown', 'الرقاقة تُركَّب على قطعة مرمَّزة')
    if technology not in TECHNOLOGIES:
        raise PieceRefused('tag_value_invalid', f'تقنية الرقاقة غير معروفة: {technology}')
    value = str(value).strip().upper() if value else epc_of(piece.item_code)
    if not _valid_epc96(value):
        raise PieceRefused('tag_value_invalid', 'رمز الرقاقة 24 خانة ست عشرية (EPC-96)')
    if active_tag(piece) is not None:
        raise PieceRefused('piece_has_active_tag', f'للقطعة {piece.item_code} رقاقة نشطة: استبدلها إن تلفت')
    other = PieceTag.query.filter_by(value=value, stopped_at=None).first()
    if other is not None:
        raise PieceRefused('tag_in_use', f'الرمز {value} على رقاقة نشطة لقطعة أخرى')
    parts = epc_parts(value)
    tag = PieceTag(item_id=piece.id, value=value, technology=technology, mounted_at=now, mounted_by=by,
                   generation=parts[1] if parts else 0)
    db.session.add(tag)
    db.session.flush()
    return tag


def replace_tag(piece: Item, *, reason, value=None, by: str, now) -> PieceTag:
    """A damaged tag stopped with its reason, a new one mounted; the piece and
    its number as they were."""
    reason = str(reason or '').strip()
    if not reason:
        raise PieceRefused('tag_reason_required', 'اذكر سبب استبدال الرقاقة')
    old = active_tag(piece)
    if old is not None:
        old.stopped_at, old.stopped_by, old.stop_reason = now, by, reason[:200]
        db.session.flush()
    return mount_tag(piece, value=value, technology=old.technology if old is not None else 'uhf_epc96',
                     by=by, now=now)


# ── the pieces' list (the owner, 16 Nov 2026) ───────────────────────────────

PIECE_STATES = ('in_stock', 'sold', 'returned_to_supplier', 'split', 'uncoded', 'bought_as_scrap', 'out')
PIECE_SORTS = {'number': Item.item_code, 'weight': Item.weight, 'name': Item.name}
PIECES_PER_PAGE_MAX = 100


class PiecesFilterInvalid(ValueError):
    """A filter, a sort or a page the list does not know."""


def _held_by_piece() -> dict:
    """{piece id: {account id: grams}} -- every piece's allocations on counted
    lines, net by account, in one reading."""
    from accounting.balances import counted_line_filters
    rows = (db.session.query(StockLineAllocation.item_id, JournalEntryLine.account_id,
                             func.sum(StockLineAllocation.grams))
            .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(StockLineAllocation.item_id.isnot(None), *counted_line_filters())
            .group_by(StockLineAllocation.item_id, JournalEntryLine.account_id).all())
    held: dict = {}
    for item_id, account_id, grams in rows:
        held.setdefault(item_id, {})[account_id] = float(grams or 0.0)
    return held


def stock_pieces(category_id=None) -> list:
    """[(piece, its safe box or None)] -- the pieces in stock, of a category or
    all: their allocations hold more than nothing (the list's reading), their
    place the one stock safe that holds them."""
    held = _held_by_piece()
    query = Item.query.filter(born_a_piece())
    if category_id is not None:
        query = query.filter(Item.category_id == int(category_id))
    account_of_safe = {s.account_id: s for s in SafeBox.query.filter(SafeBox.account_id.isnot(None))}
    found = []
    for piece in query.all():
        accounts = {a: g for a, g in held.get(piece.id, {}).items() if g > GRAM}
        if sum(held.get(piece.id, {}).values()) <= GRAM:
            continue
        found.append((piece, account_of_safe.get(next(iter(accounts))) if len(accounts) == 1 else None))
    return found


def _last_exits(item_ids) -> dict:
    """{piece id: (day, state)} -- the document that last took each piece out:
    a sale, a return to its supplier, or anything else (out)."""
    from accounting.balances import counted_line_filters
    if not item_ids:
        return {}
    rows = (db.session.query(StockLineAllocation.item_id, JournalEntry.date, JournalEntry.reference_type,
                             JournalEntry.reference_id)
            .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(StockLineAllocation.item_id.in_(list(item_ids)), StockLineAllocation.grams < -GRAM,
                    *counted_line_filters())
            .order_by(JournalEntry.date, StockLineAllocation.id).all())
    last = {item_id: (when, ref_type, ref_id) for item_id, when, ref_type, ref_id in rows}
    invoice_ids = {ref_id for _, ref_type, ref_id in last.values() if ref_type == 'invoice' and ref_id}
    kinds = dict(db.session.query(Invoice.id, Invoice.invoice_type).filter(Invoice.id.in_(invoice_ids)).all()
                 if invoice_ids else [])
    state_of = {'بيع': 'sold', 'مرتجع شراء (مورد)': 'returned_to_supplier'}

    def state(ref_type, ref_id):
        if ref_type == SPLIT_REFERENCE:
            return 'split'
        return state_of.get(kinds.get(ref_id) if ref_type == 'invoice' else None, 'out')
    exits = {item_id: (when, state(ref_type, ref_id)) for item_id, (when, ref_type, ref_id) in last.items()}
    for item_id, when in bought_as_scrap(list(exits)).items():
        if exits[item_id][1] == 'sold':
            exits[item_id] = (when, 'bought_as_scrap')
    return exits


# ── a piece we sold, bought back from the customer as scrap (ADR-107 §4) ─────
# The owner, 30 Nov 2026: «الاثنان بقاعدة» -- by a sale return it comes back
# itself; bought as scrap it is scrap: its gold enters the custody as «كسر» with
# no piece, its tag is stopped, and it is never sold again under its number.

CUSTOMER_SCRAP_PURCHASE = 'شراء من عميل'


def bought_as_scrap(item_ids) -> dict:
    """{piece id: the day} -- the pieces a posted, standing customer scrap purchase names."""
    from services.books_invariants import RETRACTED_INVOICE_STATUSES
    if not item_ids:
        return {}
    rows = (db.session.query(InvoiceItem.item_id, func.min(Invoice.date))
            .join(Invoice, Invoice.id == InvoiceItem.invoice_id)
            .filter(InvoiceItem.item_id.in_(list(item_ids)), Invoice.invoice_type == CUSTOMER_SCRAP_PURCHASE,
                    Invoice.is_posted.is_(True),
                    func.coalesce(Invoice.status, '').notin_(list(RETRACTED_INVOICE_STATUSES)))
            .group_by(InvoiceItem.item_id).all())
    return {item_id: when for item_id, when in rows}


def refuse_buying_back(piece: Item, n: int) -> None:
    """A piece named in a customer's scrap purchase is one we sold -- or PieceRefused."""
    if piece_held(piece.id) > GRAM:
        raise PieceRefused('piece_in_stock', f'السطر {n}: القطعة {piece.item_code} في المخزون: لا تُشترى')
    gone = out_of_stock(piece)
    if gone is None or gone['state'] != 'sold':
        raise PieceRefused('piece_not_sold', f'السطر {n}: القطعة {piece.item_code} {gone["words"] if gone else ""}'
                                             ': تُشترى كسرًا قطعة بعناها فقط')


def stop_tags_bought_as_scrap(invoice: Invoice, *, by, now) -> list:
    """A posted customer scrap purchase stops the active tag of each piece it names."""
    if (invoice.invoice_type or '').strip() != CUSTOMER_SCRAP_PURCHASE or not invoice.is_posted:
        return []
    stopped = []
    for line in InvoiceItem.query.filter(InvoiceItem.invoice_id == invoice.id, InvoiceItem.item_id.isnot(None)):
        piece = db.session.get(Item, line.item_id)
        tag = active_tag(piece) if is_piece(piece) else None
        if tag is None:
            continue
        tag.stopped_at, tag.stopped_by = now, by
        tag.stop_reason = f'اشتُريت كسرًا — {invoice.invoice_type} {invoice.id}'[:200]
        stopped.append(tag)
    if stopped:
        db.session.flush()
    return stopped


SPLIT_REFERENCE = 'piece_split'     # services/piece_split: the entry that split a piece (ADR-099)
EXITS = {'sold': 'بيعت', 'returned_to_supplier': 'أُرجعت للمورد', 'split': 'فُكِّكت',
         'bought_as_scrap': 'اشتُريت كسرًا', 'out': 'خرجت'}


def out_of_stock(piece: Item) -> dict | None:
    """How a piece no longer held left -- {state, date, words}, the words
    «ليست في المخزون — بيعت <day>» -- or None while it is held. What a reader
    says of it, in a count by scan and in «تحقّق من بطاقة» alike (the owner,
    21 Nov 2026)."""
    if piece_held(piece.id) > GRAM:
        return None
    if getattr(piece, 'uncoded_at', None) is not None:
        day = f'{piece.uncoded_at:%Y-%m-%d}'
        return {'state': 'uncoded', 'date': day, 'words': f'ليست قطعة في المخزون — أُلغي ترميزها {day}'}
    exit_ = _last_exits([piece.id]).get(piece.id)
    if exit_ is None:
        return {'state': 'out', 'date': None, 'words': 'ليست في المخزون'}
    when, state = exit_
    day = f'{when:%Y-%m-%d}' if when else None
    went = f' — {EXITS[state]}' + (f' {day}' if day else '')
    return {'state': state, 'date': day, 'words': f'ليست في المخزون{went}'}


def _received_view(piece: Item) -> dict | None:
    """Where the piece was born: its receipt (date, document, supplier) or its batch of stock."""
    from models import Supplier
    source = piece_source(piece)
    if isinstance(source, StockCoding):
        safe = db.session.get(SafeBox, source.safe_box_id)
        return {'kind': 'coding', 'date': source.created_at.date().isoformat() if source.created_at else None,
                'document': None, 'invoice_id': None, 'supplier_name': None,
                'safe_name': getattr(safe, 'name', None)}
    if isinstance(source, InvoiceItem):
        invoice = db.session.get(Invoice, source.invoice_id)
        supplier = db.session.get(Supplier, invoice.supplier_id) if invoice and invoice.supplier_id else None
        return {'kind': 'receipt', 'date': invoice.date.date().isoformat() if invoice and invoice.date else None,
                'document': getattr(invoice, 'invoice_number', None), 'invoice_id': source.invoice_id,
                'supplier_name': getattr(supplier, 'name', None)}
    if isinstance(source, PieceSplitPart):
        whole = db.session.get(Item, source.split.piece_id)
        return {'kind': 'split', 'date': source.split.split_at.date().isoformat(), 'document': whole.item_code,
                'invoice_id': None, 'supplier_name': None, 'safe_name': None}
    return None


NO_MODEL = 'none'      # the filter for the pieces with no model -- or no size (ADR-093 §4)


PIECE_WEIGHT_SOURCES = ('scale', 'typed', 'none')     # «مصدر الوزن»: the scale's, typed, or not said (ADR-115 م3)
PIECE_ORIGINS = ('receipt', 'coding', 'split')        # «المصدر»: a supplier's receipt, a coding, a split's part
PIECES_EXPORT_MOST = 20000


def _a_day(value, words):
    if value in (None, ''):
        return None
    if isinstance(value, date):
        return value
    try:
        return date.fromisoformat(str(value).strip())
    except ValueError:
        raise PiecesFilterInvalid(f'{words} تاريخ بصيغة سنة-شهر-يوم') from None


def _grams_of(value, words):
    if value in (None, ''):
        return None
    try:
        grams = float(value)
    except (TypeError, ValueError):
        raise PiecesFilterInvalid(f'{words} رقم بالجرام') from None
    if grams < 0:
        raise PiecesFilterInvalid(f'{words} لا يكون سالبًا')
    return grams


def _origins(pieces) -> dict:
    """{piece id: (its origin, its day, its supplier id or None)} -- every piece's birth in a query a kind."""
    from models import PieceSplit, PieceSplitPart
    receipts = {p.receipt_item_id for p in pieces if p.receipt_item_id}
    codings = {p.coding_id for p in pieces if p.coding_id}
    parts = {p.split_part_id for p in pieces if getattr(p, 'split_part_id', None)}
    by_line = {i: (d, s) for i, d, s in db.session.query(InvoiceItem.id, Invoice.date, Invoice.supplier_id)
               .join(Invoice, Invoice.id == InvoiceItem.invoice_id).filter(InvoiceItem.id.in_(receipts))} \
        if receipts else {}
    by_coding = dict(db.session.query(StockCoding.id, StockCoding.created_at).filter(StockCoding.id.in_(codings))) \
        if codings else {}
    by_part = dict(db.session.query(PieceSplitPart.id, PieceSplit.split_at)
                   .join(PieceSplit, PieceSplit.id == PieceSplitPart.split_id).filter(PieceSplitPart.id.in_(parts))) \
        if parts else {}
    origins = {}
    for p in pieces:
        if p.receipt_item_id in by_line:
            when, supplier = by_line[p.receipt_item_id]
            origins[p.id] = ('receipt', when, supplier)
        elif p.coding_id in by_coding:
            origins[p.id] = ('coding', by_coding[p.coding_id], None)
        elif getattr(p, 'split_part_id', None) in by_part:
            origins[p.id] = ('split', by_part[p.split_part_id], None)
    return origins


def _exit_documents(item_ids) -> dict:
    """{piece id: its last exit's invoice -- number, kind, its customer or supplier} (ADR-115 م3: a sold piece's
    invoice and customer); a piece out by no invoice is not a key."""
    from accounting.balances import counted_line_filters
    from models import Customer, Supplier
    if not item_ids:
        return {}
    rows = (db.session.query(StockLineAllocation.item_id, JournalEntry.reference_type, JournalEntry.reference_id)
            .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(StockLineAllocation.item_id.in_(list(item_ids)), StockLineAllocation.grams < -GRAM,
                    *counted_line_filters())
            .order_by(JournalEntry.date, StockLineAllocation.id).all())
    exits = {item_id: (ref_type, ref_id) for item_id, ref_type, ref_id in rows}     # each piece's last exit
    last = {item_id: ref_id for item_id, (ref_type, ref_id) in exits.items() if ref_type == 'invoice' and ref_id}
    invoices = {inv.id: inv for inv in Invoice.query.filter(Invoice.id.in_(set(last.values())))} if last else {}
    customers = {c.id: c.name for c in Customer.query.filter(
        Customer.id.in_({i.customer_id for i in invoices.values() if i.customer_id}))} if invoices else {}
    suppliers = {s.id: s.name for s in Supplier.query.filter(
        Supplier.id.in_({i.supplier_id for i in invoices.values() if i.supplier_id}))} if invoices else {}
    documents = {}
    for item_id, invoice_id in last.items():
        invoice = invoices.get(invoice_id)
        if invoice is None:
            continue
        documents[item_id] = {'invoice_id': invoice.id, 'number': invoice.invoice_number, 'kind': invoice.invoice_type,
                              'party': customers.get(invoice.customer_id) or suppliers.get(invoice.supplier_id)}
    return documents


def _pieces_chosen(*, q=None, category_id=None, karat=None, safe_box_id=None, model_id=None, size_id=None,
                   state='in_stock', sort='number', descending=True, untagged=False, count=None, seen_before=None,
                   section_id=None, weight_min=None, weight_max=None, weight_source=None, origin=None,
                   supplier_id=None, received_from=None, received_to=None, left_from=None, left_to=None):
    """The pieces the filters choose, sorted, and what was read to choose them -- the one filtering of the list
    and its export (ADR-115 م3)."""
    from services.piece_counts import COUNT_FILTERS, count_records, matches
    if state not in PIECE_STATES + ('all',):
        raise PiecesFilterInvalid(f'حالة غير معروفة: {state}')
    if sort not in PIECE_SORTS:
        raise PiecesFilterInvalid(f'ترتيب غير معروف: {sort}')
    if count not in (None, '') + COUNT_FILTERS:
        raise PiecesFilterInvalid(f'حال جرد غير معروفة: {count}')
    if weight_source not in (None, '') + PIECE_WEIGHT_SOURCES:
        raise PiecesFilterInvalid(f'مصدر وزن غير معروف: {weight_source}')
    if origin not in (None, '') + PIECE_ORIGINS:
        raise PiecesFilterInvalid(f'مصدر غير معروف: {origin}')
    seen_before = _a_day(seen_before, '«لم تُرَ منذ»')
    received_from, received_to = _a_day(received_from, 'بداية الاستلام'), _a_day(received_to, 'نهاية الاستلام')
    left_from, left_to = _a_day(left_from, 'بداية الخروج'), _a_day(left_to, 'نهاية الخروج')
    weight_min, weight_max = _grams_of(weight_min, 'أقل وزن'), _grams_of(weight_max, 'أكثر وزن')
    if weight_min is not None and weight_max is not None and weight_min > weight_max:
        raise PiecesFilterInvalid('أقل وزن أكبر من أكثر وزن')

    query = Item.query.filter(born_a_piece())
    if category_id is not None:
        query = query.filter(Item.category_id == int(category_id))
    if section_id is not None:
        query = query.filter(Item.category_id.in_(
            db.session.query(Category.id).filter(Category.section_id == int(section_id))))
    if karat is not None:
        query = query.filter(Item.karat == str(int(karat)))
    if weight_min is not None:
        query = query.filter(Item.weight >= weight_min - 0.0005)
    if weight_max is not None:
        query = query.filter(Item.weight <= weight_max + 0.0005)
    if weight_source == 'none':
        query = query.filter(or_(Item.weight_source.is_(None), Item.weight_source == ''))
    elif weight_source:
        query = query.filter(Item.weight_source == weight_source)
    for column, value in ((Item.model_id, model_id), (Item.size_id, size_id)):
        if value in (None, ''):
            continue
        if str(value) == NO_MODEL:
            query = query.filter(column.is_(None))
        else:
            try:
                query = query.filter(column == int(value))
            except (TypeError, ValueError):
                raise PiecesFilterInvalid('الموديل والمقاس رقمان، أو «none» لما ليس له') from None
    text = str(q or '').strip()
    number = piece_code(text)
    if number:
        # a number alone is a piece's number (the owner, 21 Nov 2026): that piece
        query = query.filter(Item.item_code == number)
    elif text:
        tagged = db.session.query(PieceTag.item_id).filter(PieceTag.value == text.upper(),
                                                           PieceTag.stopped_at.is_(None))
        # a name's letters as a search reads them (the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف»)
        from services.arabic_text import search_like
        query = query.filter(search_like(Item.item_code, text) | search_like(Item.name, text)
                             | Item.id.in_(tagged))
    every = query.all()

    held = _held_by_piece()
    every_piece = Item.query.filter(born_a_piece()).all()
    in_stock = {p.id for p in every_piece if sum(held.get(p.id, {}).values()) > GRAM}
    exits = _last_exits([p.id for p in every_piece if p.id not in in_stock])
    account_of_safe = {s.account_id: s for s in SafeBox.query.filter(SafeBox.account_id.isnot(None))}

    def state_of(piece):
        if piece.id in in_stock:
            return 'in_stock'
        if getattr(piece, 'uncoded_at', None) is not None:      # its coding undone (the owner, 28 Nov 2026)
            return 'uncoded'
        return exits.get(piece.id, (None, 'out'))[1]

    def place_of(piece):
        if piece.id not in in_stock:
            return None
        accounts = [a for a, grams in held.get(piece.id, {}).items() if grams > GRAM]
        return account_of_safe.get(accounts[0]) if len(accounts) == 1 else None

    def left_of(piece):
        if piece.id in in_stock:
            return None
        if getattr(piece, 'uncoded_at', None) is not None:
            return (piece.uncoded_at, 'uncoded')
        return exits.get(piece.id)

    chosen = [p for p in every if state == 'all' or state_of(p) == state]
    if untagged:
        adopted = {i for (i,) in db.session.query(PieceTag.item_id).filter(PieceTag.stopped_at.is_(None))}
        chosen = [p for p in chosen if p.id not in adopted]
    if safe_box_id is not None:
        chosen = [p for p in chosen if (place_of(p) is not None and place_of(p).id == int(safe_box_id))]
    origins = _origins(chosen)
    if origin:
        chosen = [p for p in chosen if (origins.get(p.id) or (None,))[0] == origin]
    if supplier_id is not None:
        chosen = [p for p in chosen if (origins.get(p.id) or (None, None, None))[2] == int(supplier_id)]
    if received_from is not None or received_to is not None:
        def received_in(p):
            when = (origins.get(p.id) or (None, None))[1]
            day = when.date() if when is not None else None
            return day is not None and (received_from is None or day >= received_from) \
                and (received_to is None or day <= received_to)
        chosen = [p for p in chosen if received_in(p)]
    if left_from is not None or left_to is not None:
        def left_in(p):
            left = left_of(p)
            day = left[0].date() if left and left[0] else None
            return day is not None and (left_from is None or day >= left_from) and (left_to is None or day <= left_to)
        chosen = [p for p in chosen if left_in(p)]
    records = count_records()
    if count or seen_before is not None:
        chosen = [p for p in chosen if matches(records.get(p.id), count or None, seen_before)]
    key = {'number': lambda p: p.item_code or '', 'weight': lambda p: float(p.weight or 0.0),
           'name': lambda p: (p.name or '', p.item_code or '')}[sort]
    chosen.sort(key=key, reverse=bool(descending))
    return chosen, {'in_stock': in_stock, 'exits': exits, 'every_piece': every_piece, 'records': records,
                    'state_of': state_of, 'place_of': place_of, 'left_of': left_of}


def pieces_list(*, page=1, per_page=25, today, **filters) -> dict:
    """The pieces -- searched by number, name or a tag read; filtered by
    category, section, karat, place, state ('all' for every state), weight range and source, origin, supplier,
    received and left periods (ADR-115 م3); sorted and paged -- each with its place, state and receipt, its exit's
    invoice and customer; the shop's summary, whatever the filter; and what the filter matched, every page of it:
    its count, its grams and those without a tag. *untagged*: only those without an adopted tag -- the
    labels waiting (ADR-097 ط4). *today*: the caller's clock (ADR-015).
    Each piece with its count record -- the last finished scan that counted it, the last that saw it (ADR-115
    م1, services/piece_counts); *count*: one of its filters (never counted, never seen, last missing, unread,
    untagged); *seen_before*: a day -- the pieces not seen on it or since."""
    try:
        page, per_page = int(page), int(per_page)
    except (TypeError, ValueError):
        raise PiecesFilterInvalid('الصفحة وعدد القطع فيها أرقام') from None
    if page < 1 or not 1 <= per_page <= PIECES_PER_PAGE_MAX:
        raise PiecesFilterInvalid(f'الصفحة من 1، والقطع فيها من 1 إلى {PIECES_PER_PAGE_MAX}')
    chosen, ctx = _pieces_chosen(**filters)
    shown = chosen[(page - 1) * per_page: page * per_page]
    rows = _rows(shown, ctx)

    in_stock, exits, every_piece = ctx['in_stock'], ctx['exits'], ctx['every_piece']
    tagged_now = {i for (i,) in db.session.query(PieceTag.item_id).filter(PieceTag.stopped_at.is_(None))}
    month = today.replace(day=1, hour=0, minute=0, second=0, microsecond=0)
    weights = {p.id: float(p.weight or 0.0) for p in every_piece}
    summary = {
        'in_stock_count': len(in_stock),
        'in_stock_weight': round(sum(weights[i] for i in in_stock), 3),
        'in_stock_untagged': len(in_stock - tagged_now),
        'sold_this_month': sum(1 for when, kind in exits.values() if kind == 'sold' and when and when >= month),
    }
    # the pieces the filter matched, every page of them, beside the shop's (the owner, 13 Dec 2026)
    matched = {
        'count': len(chosen),
        'weight': round(sum(weights[p.id] for p in chosen), 3),
        'untagged': sum(1 for p in chosen if p.id not in tagged_now),
    }
    return {'pieces': rows, 'total': len(chosen), 'page': page, 'per_page': per_page, 'summary': summary,
            'matched': matched}


def _rows(pieces, ctx) -> list:
    """Each piece as the list shows it: its view, place, state, receipt, exit's invoice, count record."""
    in_stock, records = ctx['in_stock'], ctx['records']
    documents = _exit_documents([p.id for p in pieces if p.id not in in_stock])
    rows = []
    for piece, view in zip(pieces, piece_views(pieces)):
        where = ctx['place_of'](piece)
        left = ctx['left_of'](piece)
        view.update({'state': ctx['state_of'](piece), 'in_stock': piece.id in in_stock,
                     'location': {'id': where.id, 'name': where.name} if where is not None else None,
                     'left_at': left[0].date().isoformat() if left and left[0] else None,
                     'left_document': documents.get(piece.id),
                     'received': _received_view(piece),
                     'last_counted': (records.get(piece.id) or {}).get('counted'),
                     'last_seen': (records.get(piece.id) or {}).get('seen')})
        rows.append(view)
    return rows


_WEIGHT_SOURCE_WORDS = {'scale': 'الميزان', 'typed': 'مكتوب'}
_STATE_WORDS = {'in_stock': 'في المخزون', 'sold': 'بيعت', 'returned_to_supplier': 'رُدّت إلى المورد',
                'split': 'فُكِّكت', 'uncoded': 'أُلغي ترميزها', 'bought_as_scrap': 'اشتُريت كسرًا',
                'out': 'خرجت من المخزون'}


def pieces_export(*, today, **filters) -> dict:
    """The pieces the filters choose, every one, as a report's contract (ADR-083 ت1; the app writes the workbook
    from it as it writes a report's) -- ADR-115 م3: «تصدير القائمة المفلترة». At most [PIECES_EXPORT_MOST]."""
    chosen, ctx = _pieces_chosen(**filters)
    if len(chosen) > PIECES_EXPORT_MOST:
        raise PiecesFilterInvalid(f'التصدير {PIECES_EXPORT_MOST} قطعة على الأكثر: ضيّق التصفية')
    columns = [('item_code', 'رقم القطعة', 'text'), ('name', 'الاسم', 'text'), ('category', 'التصنيف', 'text'),
               ('karat', 'العيار', 'text'), ('weight', 'الوزن', 'grams'), ('stones', 'الأحجار', 'grams'),
               ('weight_source', 'مصدر الوزن', 'text'), ('wage', 'المصنعية', 'money'), ('place', 'المكان', 'text'),
               ('state', 'الحالة', 'text'), ('left_at', 'تاريخ الخروج', 'text'), ('left_document', 'مستند الخروج', 'text'),
               ('party', 'العميل أو المورد', 'text'), ('received_at', 'الاستلام', 'text'),
               ('received_from', 'مصدر الاستلام', 'text'), ('last_counted', 'آخر جرد', 'text'),
               ('last_counted_verdict', 'نتيجته', 'text'), ('last_seen', 'آخر رؤية', 'text'),
               ('last_seen_place', 'مكان الرؤية', 'text')]
    rows = []
    for r in _rows(chosen, ctx):
        received, document = r.get('received') or {}, r.get('left_document') or {}
        counted, seen = r.get('last_counted') or {}, r.get('last_seen') or {}
        source = (received.get('supplier_name') if received.get('kind') == 'receipt'
                  else ('ترميز' if received.get('kind') == 'coding' else ('تفكيك' if received.get('kind') == 'split'
                                                                       else None)))
        rows.append({'item_code': r['item_code'], 'name': r.get('name'), 'category': r.get('category_name'),
                     'karat': r.get('karat'), 'weight': round(float(r.get('weight') or 0.0), 3),
                     'stones': round(float(r.get('stones_weight') or 0.0), 3),
                     'weight_source': _WEIGHT_SOURCE_WORDS.get(r.get('weight_source') or '', 'غير مذكور'),
                     'wage': r.get('wage'), 'place': (r.get('location') or {}).get('name'),
                     'state': _STATE_WORDS.get(r['state'], r['state']), 'left_at': r.get('left_at'),
                     'left_document': document.get('number'), 'party': document.get('party'),
                     'received_at': received.get('date'), 'received_from': source,
                     'last_counted': counted.get('date'), 'last_counted_verdict': counted.get('verdict_words'),
                     'last_seen': seen.get('date'), 'last_seen_place': (seen.get('place') or {}).get('name')})
    return {'id': 'pieces', 'title': 'القطع', 'basis': 'documents',
            'columns': [{'key': k, 'label': label, 'kind': kind} for k, label, kind in columns],
            'rows': rows,
            'totals': {'weight': round(sum(r['weight'] for r in rows), 3),
                       'stones': round(sum(r['stones'] for r in rows), 3)},
            'checks': [], 'read_at': today.isoformat()}
