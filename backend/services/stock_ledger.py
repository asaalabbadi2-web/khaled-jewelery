"""The stock is the entry lines themselves (ADR-045 A1, the owner, 13 Oct 2026).

Location from the safe (SafeBox.stock_location), karat and grams from the
posted line, category from its allocation (StockLineAllocation). There is no
second ledger to drift: the karat totals are the books' by construction.

- allocate(): the one writer of an allocation, and its law -- a line's
  allocations for a karat never exceed its grams there, carry its sign, and
  only a stock safe's line is allocated.
- allocate_invoice(): an invoice allocates its stock lines by its items'
  categories, in its posting's transaction; a failure refuses the posting.
- spread(): the one rule laying a karat's parts on the lines carrying it --
  the invoice's, and melting's and renewal's (ت3).
- stock_balances(): the one reader -- grams per (safe, karat, category), the
  unallocated rest under category None («بلا تصنيف»).
"""
from __future__ import annotations

from sqlalchemy import func

from models import (
    Invoice, InvoiceItem, Item, JournalEntry, JournalEntryLine, SafeBox, StockLineAllocation, db,
)

KARATS = (18, 21, 22, 24)
# A gram difference below this is no difference (the weight column's tolerance, stage-4 item 11c).
TOLERANCE = 0.005


class StockAllocationError(ValueError):
    """An allocation the law refuses -- the posting that asked for it is refused with it."""


def line_grams(line, karat: int) -> float:
    if karat not in KARATS:
        return 0.0
    return float(getattr(line, f'debit_{karat}k') or 0.0) - float(getattr(line, f'credit_{karat}k') or 0.0)


def _stock_safe_ids_by_account() -> dict:
    return {int(aid): int(sid) for sid, aid in db.session.query(SafeBox.id, SafeBox.account_id)
            .filter(SafeBox.stock_location.isnot(None)).all()}


def _karat_of(category):
    from services.categories import latin
    try:
        return int(round(float(latin(category.karat or '').strip())))
    except (TypeError, ValueError):
        return None


def _piece_on_account(item_id: int, account_id: int) -> float:
    """A piece's grams on one account: its allocations on that account's counted lines."""
    from accounting.balances import counted_line_filters
    grams = (db.session.query(func.coalesce(func.sum(StockLineAllocation.grams), 0.0))
             .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
             .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
             .filter(StockLineAllocation.item_id == int(item_id), JournalEntryLine.account_id == int(account_id),
                     *counted_line_filters())
             .scalar())
    return round(float(grams or 0.0), 6)


def _is_piece(item_id: int) -> bool:
    """A coded piece -- not a catalogue item of before (I-), sold by its name with no place held."""
    from services.pieces import is_piece
    return is_piece(db.session.get(Item, int(item_id)))


def kind_of(category) -> str:
    """Gold is worked or scrap by its category (ADR-107)."""
    return 'scrap' if category.is_scrap else 'worked'


def _refuse_mixing(line, safe: SafeBox, karat: int, category_id: int, grams: float, item_id) -> None:
    """ADR-107 §1: a category of its place's kind, of its own karat; a piece out only from where it is.
    A mixed balance of before moves toward nothing only (as a group account, ADR-095)."""
    from models import COST_POOL_OF_LOCATION, Category
    category = db.session.get(Category, int(category_id))
    if category is None:
        raise StockAllocationError(f'التصنيف {category_id} غير موجود')
    own = _karat_of(category)
    if own is not None and own != int(karat):
        raise StockAllocationError(f'«{category.name}» عيار {own}: لا يوزَّع عليه ذهب عيار {karat}')
    pool = COST_POOL_OF_LOCATION.get(safe.stock_location)
    if pool is not None and kind_of(category) != pool:
        held = category_held(safe, karat, category.id)
        if not (held * grams < 0 and abs(grams) <= abs(held) + TOLERANCE):
            words = 'كسر' if pool == 'scrap' else 'مشغول'
            raise StockAllocationError(f'«{safe.name}» تحمل ذهبًا {words}: لا يوزَّع فيها على «{category.name}»')
    if item_id is not None and grams < 0 and _is_piece(item_id):
        here = _piece_on_account(item_id, line.account_id)
        if here + grams < -TOLERANCE:
            raise StockAllocationError(f'القطعة {item_id} ليست في «{safe.name}»: لا تخرج منها')


def allocate(line, karat: int, category_id: int, grams: float, *, now, item_id=None, by=None):
    """Allocate grams of a stock line's karat to a category -- or refuse."""
    safes = _stock_safe_ids_by_account()
    if int(line.account_id) not in safes:
        raise StockAllocationError(f'السطر {line.id} ليس على خزينة مخزون')
    net = line_grams(line, int(karat))
    if abs(net) <= TOLERANCE:
        raise StockAllocationError(f'السطر {line.id} لا يحمل عيار {karat}')
    if grams * net < 0:
        raise StockAllocationError(f'التوزيع بعكس إشارة السطر {line.id}')
    _refuse_mixing(line, db.session.get(SafeBox, safes[int(line.account_id)]), int(karat), category_id, grams,
                   item_id)
    taken = float(db.session.query(func.coalesce(func.sum(StockLineAllocation.grams), 0.0))
                  .filter(StockLineAllocation.journal_entry_line_id == line.id,
                          StockLineAllocation.karat == int(karat)).scalar() or 0.0)
    if abs(taken + grams) > abs(net) + TOLERANCE:
        raise StockAllocationError(
            f'التوزيع يتجاوز السطر {line.id} في عيار {karat}: {abs(taken + grams):.3f} من {abs(net):.3f}')
    row = StockLineAllocation(journal_entry_line_id=line.id, karat=int(karat), category_id=int(category_id),
                              item_id=item_id, grams=round(float(grams), 3), created_by=by,
                              created_at=now)
    db.session.add(row)
    db.session.flush()
    return row


def allocate_invoice(invoice: Invoice, *, now, by=None) -> list:
    """An invoice's stock lines, allocated by its items' categories.

    Idempotent: lines already allocated are left as they are. An invoice with
    no stock line allocates nothing. Items heavier than the stock lines of
    their karat are a disagreement between the invoice and its entry: refused.
    """
    safes = _stock_safe_ids_by_account()
    lines = (JournalEntryLine.query.join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
             .filter(JournalEntry.reference_type == 'invoice', JournalEntry.reference_id == invoice.id,
                     JournalEntry.is_deleted.is_(False), JournalEntryLine.is_deleted.is_(False),
                     JournalEntryLine.account_id.in_(list(safes) or [-1]))
             .order_by(JournalEntryLine.id).all())
    if not lines:
        return []
    if StockLineAllocation.query.filter(
            StockLineAllocation.journal_entry_line_id.in_([l.id for l in lines])).first() is not None:
        return []

    from services.categories import is_scrap_document
    scrap = is_scrap_document(invoice)          # its lines scrap: a piece named comes in as scrap (ADR-107 §4)
    by_karat = {}
    for ii in InvoiceItem.query.filter_by(invoice_id=invoice.id).order_by(InvoiceItem.id).all():
        weight = float(ii.weight or 0.0)
        if weight <= 0:
            continue
        karat = int(round(float(ii.karat or 0.0)))
        category_id = ii.category_id
        if category_id is None and ii.item_id:
            item = db.session.get(Item, ii.item_id)
            category_id = getattr(item, 'category_id', None)
        by_karat.setdefault(karat, []).append((category_id, None if scrap else ii.item_id, weight))

    written = []
    for karat, items in by_karat.items():
        written += spread(lines, karat, _scrap_as_far_as_held(lines, karat, items, safes), now=now, by=by,
                          what=f'أوزان أصناف الفاتورة {invoice.id}')
    return written


def _scrap_as_far_as_held(lines, karat: int, parts, safes: dict) -> list:
    """Scrap leaving a scrap holder takes its scrap category as far as the holder holds it, the rest
    unclassified -- one rule for all gold out of the scrap (ADR-107 §2a; the owner, 10 Nov 2026 for
    a voucher, 30 Nov 2026 for a scrap sale and a scrap purchase's return). Parts kept as they are
    when the karat's lines do not all take gold out of the scrap pool."""
    from models import COST_POOL_OF_LOCATION, Category
    carrying = [l for l in lines if abs(line_grams(l, karat)) > TOLERANCE]
    boxes = {safes[int(l.account_id)] for l in carrying}
    if not carrying or any(line_grams(l, karat) > 0 for l in carrying):
        return parts
    holders = [db.session.get(SafeBox, box_id) for box_id in boxes]
    if any(COST_POOL_OF_LOCATION.get(h.stock_location) != 'scrap' for h in holders):
        return parts
    room, kept = {}, []
    for category_id, item_id, grams in parts:
        category = db.session.get(Category, int(category_id)) if category_id is not None else None
        if category is None or not category.is_scrap or item_id is not None:
            kept.append((category_id, item_id, grams))
            continue
        if category_id not in room:
            room[category_id] = max(sum(category_held(h, karat, category_id) for h in holders), 0.0)
        take = min(grams, room[category_id])
        room[category_id] -= take
        if take > TOLERANCE:
            kept.append((category_id, None, round(take, 6)))
    return kept


def spread(lines, karat: int, parts, *, now, by=None, what: str) -> list:
    """Parts of a karat -- (category_id, item_id, grams), grams positive -- laid
    on the lines carrying it, in order, each with its line's sign: the one rule
    for a document whose entry groups a karat into fewer lines than it has
    parts. A part with no category is the lines' unclassified rest. Parts
    heavier than the lines are refused."""
    capacity = [(line, line_grams(line, karat)) for line in lines if abs(line_grams(line, karat)) > TOLERANCE]
    total = sum(abs(net) for _, net in capacity)
    weight = sum(w for _, _, w in parts)
    if weight > total + TOLERANCE:
        raise StockAllocationError(f'{what} في عيار {karat} ({weight:.3f}) تتجاوز قيد مخزونها ({total:.3f})')
    left = [abs(net) for _, net in capacity]
    written = []
    for category_id, item_id, w in parts:
        if category_id is None:
            continue                      # unclassified: the line's rest
        for i, (line, net) in enumerate(capacity):
            if w <= TOLERANCE:
                break
            take = min(w, left[i])
            if take <= TOLERANCE:
                continue
            written.append(allocate(line, karat, category_id, take if net > 0 else -take,
                                    item_id=item_id, by=by, now=now))
            left[i] -= take
            w -= take
    return written


def stock_balances() -> list:
    """Grams per (safe, karat, category) -- the posted lines on stock safes,
    the unallocated rest under category None."""
    from accounting.balances import counted_line_filters
    from services.live_balances import live_balances_by_account_ids

    safes = _stock_safe_ids_by_account()
    if not safes:
        return []
    allocated = (db.session.query(JournalEntryLine.account_id, StockLineAllocation.karat,
                                  StockLineAllocation.category_id, func.sum(StockLineAllocation.grams))
                 .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
                 .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
                 .filter(JournalEntryLine.account_id.in_(list(safes)), *counted_line_filters())
                 .group_by(JournalEntryLine.account_id, StockLineAllocation.karat,
                           StockLineAllocation.category_id).all())
    rows, classified = [], {}
    for account_id, karat, category_id, grams in allocated:
        grams = round(float(grams or 0.0), 3)
        classified[(int(account_id), int(karat))] = classified.get((int(account_id), int(karat)), 0.0) + grams
        if abs(grams) > TOLERANCE:
            rows.append({'safe_box_id': safes[int(account_id)], 'karat': int(karat),
                         'category_id': int(category_id), 'grams': grams})
    for account_id, balance in live_balances_by_account_ids(list(safes)).items():
        for karat in KARATS:
            rest = round(float(balance.get(f'{karat}k') or 0.0) - classified.get((int(account_id), karat), 0.0), 3)
            if abs(rest) > TOLERANCE:
                rows.append({'safe_box_id': safes[int(account_id)], 'karat': karat,
                             'category_id': None, 'grams': rest})
    return rows


def unclassified_grams(safe_box, karat: int) -> float:
    """A stock place's grams of a karat under no category -- its balance less what is allocated: the
    rest stock_balances() reads under category None (2026's stock before the allocation began)."""
    from accounting.balances import counted_line_filters
    from services.live_balances import live_balances_by_account_ids
    balance = float(live_balances_by_account_ids([safe_box.account_id]).get(safe_box.account_id, {})
                    .get(f'{int(karat)}k') or 0.0)
    allocated = float(db.session.query(func.coalesce(func.sum(StockLineAllocation.grams), 0.0))
                      .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
                      .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
                      .filter(JournalEntryLine.account_id == safe_box.account_id,
                              StockLineAllocation.karat == int(karat), *counted_line_filters()).scalar() or 0.0)
    return round(balance - allocated, 3)


def classify(safe_box, karat: int, category_id: int, grams: float, *, now, item_id=None, by=None) -> list:
    """*grams* of a place's unclassified stock of a karat given a category -- and a piece, with
    *item_id* -- on the posted lines into it that hold room, the oldest first, each within its own
    weight ([allocate]'s law): no entry, the place's grams as they were (the owner, 27 Nov 2026:
    «اعتمده»). Refused, nothing written, past what the place holds unclassified."""
    from accounting.balances import counted_line_filters
    grams = round(float(grams), 3)
    if grams <= TOLERANCE:
        return []
    held = unclassified_grams(safe_box, karat)
    if grams > held + TOLERANCE:
        raise StockAllocationError(f'في «{safe_box.name}» عيار {karat} بلا تصنيف {max(held, 0.0):.2f} جم فقط')
    column_in, column_out = getattr(JournalEntryLine, f'debit_{int(karat)}k'), getattr(JournalEntryLine, f'credit_{int(karat)}k')
    taken = (db.session.query(StockLineAllocation.journal_entry_line_id,
                              func.sum(StockLineAllocation.grams).label('grams'))
             .filter(StockLineAllocation.karat == int(karat))
             .group_by(StockLineAllocation.journal_entry_line_id).subquery())
    lines = (db.session.query(JournalEntryLine, func.coalesce(taken.c.grams, 0.0))
             .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
             .outerjoin(taken, taken.c.journal_entry_line_id == JournalEntryLine.id)
             .filter(JournalEntryLine.account_id == safe_box.account_id,
                     func.coalesce(column_in, 0.0) - func.coalesce(column_out, 0.0) > TOLERANCE, *counted_line_filters())
             .order_by(JournalEntry.date, JournalEntryLine.id).all())
    rows, left = [], grams
    for line, allocated in lines:
        if left <= TOLERANCE:
            break
        room = round(line_grams(line, int(karat)) - float(allocated or 0.0), 6)
        if room <= TOLERANCE:
            continue
        take = round(min(left, room), 6)
        rows.append(allocate(line, int(karat), int(category_id), take, item_id=item_id, now=now, by=by))
        left = round(left - take, 6)
    if left > TOLERANCE:
        raise StockAllocationError(f'أسطر «{safe_box.name}» عيار {karat} لا تتسع لـ {left:.3f} جم بلا تصنيف')
    return rows


def category_held(safe_box, karat: int, category_id: int) -> float:
    """Grams a stock safe holds of one category in one karat -- the reader
    stock_balances() reads, for one (safe, karat, category)."""
    from accounting.balances import counted_line_filters
    grams = (db.session.query(func.sum(StockLineAllocation.grams))
             .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
             .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
             .filter(JournalEntryLine.account_id == safe_box.account_id, StockLineAllocation.karat == int(karat),
                     StockLineAllocation.category_id == int(category_id), *counted_line_filters())
             .scalar())
    return round(float(grams or 0.0), 6)


# Where scrap is held (ADR-045's locations): scrap moved between them stays scrap.
SCRAP_HOLDERS = ('custody', 'scrap')


def carry_scrap(entry, source, target, grams_by_karat: dict, *, now, by=None, what: str) -> list:
    """Scrap moved between scrap holders takes its karat's scrap category (the
    owner, 8 Nov 2026): out of the source as much as it holds of it -- never
    below zero, the rest unclassified as it was -- and into the target the
    same. It stayed behind: the custody kept «كسر 21», its «بلا تصنيف» went
    negative. Read before the entry's own lines are allocated."""
    from services.categories import scrap_category
    if source.stock_location not in SCRAP_HOLDERS or target.stock_location not in SCRAP_HOLDERS:
        return []
    lines = (JournalEntryLine.query.filter_by(journal_entry_id=entry.id, is_deleted=False)
             .order_by(JournalEntryLine.id).all())
    written = []
    for karat, grams in sorted(grams_by_karat.items()):
        category = scrap_category(karat) if grams > TOLERANCE else None
        if category is None:
            continue
        take = min(float(grams), max(category_held(source, karat, category.id), 0.0))
        if take <= TOLERANCE:
            continue
        for safe in (source, target):
            written += spread([l for l in lines if l.account_id == safe.account_id], int(karat),
                              [(category.id, None, take)], now=now, by=by, what=what)
    return written


def pay_out_scrap(entry, *, now, by=None, what: str) -> list:
    """Gold paid out of a scrap holder leaves as scrap (the owner, 10 Nov 2026):
    each of the entry's lines taking a karat out of a custody or a scrap safe
    takes its karat's scrap category -- as much as the holder holds of it,
    never below zero, the rest unclassified as it was. PV-2026-01534 paid
    190.9 g of 21k out of the scrap safe by weight: «كسر 21» stayed as if
    held, «بلا تصنيف» went to −81.431 g. Worked gold still leaves by weight
    (STOCK-EXIT-1)."""
    from services.categories import scrap_category
    holders = {b.account_id: b for b in SafeBox.query.filter(SafeBox.is_active.is_(True),
                                                            SafeBox.stock_location.in_(SCRAP_HOLDERS))}
    lines = (JournalEntryLine.query.filter_by(journal_entry_id=entry.id, is_deleted=False)
             .order_by(JournalEntryLine.id).all())
    held, written = {}, []
    for line in lines:
        box = holders.get(line.account_id)
        if box is None:
            continue
        for karat in KARATS:
            out = -line_grams(line, karat)
            category = scrap_category(karat) if out > TOLERANCE else None
            if category is None:
                continue
            key = (box.id, karat)
            if key not in held:
                held[key] = max(category_held(box, karat, category.id), 0.0)
            take = min(out, held[key])
            if take <= TOLERANCE:
                continue
            written += spread([line], karat, [(category.id, None, take)], now=now, by=by, what=what)
            held[key] -= take
    return written


def mirror_allocations(pairs, *, now, by=None) -> list:
    """A reversal's lines take back the categories of the lines they reverse
    -- (original, reversal) pairs. A cancelled transfer gave the custody its
    grams back «بلا تصنيف» and left the scrap safe «كسر 21» held, its «بلا
    تصنيف» negative (the owner, 10 Nov 2026)."""
    written = []
    for original, reversal in pairs:
        for a in StockLineAllocation.query.filter_by(journal_entry_line_id=original.id).order_by(
                StockLineAllocation.id):
            written.append(allocate(reversal, a.karat, a.category_id, -float(a.grams), item_id=a.item_id,
                                    by=by, now=now))
    return written


UNCLASSIFIED = 'بلا تصنيف'


def _names(model, ids) -> dict:
    ids = {int(i) for i in ids if i is not None}
    if not ids:
        return {}
    return {int(r.id): r.name for r in model.query.filter(model.id.in_(ids)).all()}


def _location_filter(gold_type):
    """The old report's gold_type: 'scrap' is the raw gold -- the scrap safes
    and the deposits with offices (ADR-052) -- 'new' the rest."""
    from models import SCRAP_LOCATIONS
    if gold_type == 'scrap':
        return SafeBox.stock_location.in_(SCRAP_LOCATIONS)
    if gold_type == 'new':
        return SafeBox.stock_location.notin_(SCRAP_LOCATIONS)
    return None


def category_balances(*, safe_box_id=None, category_id=None, karat=None, group_by_karat=False,
                      gold_type=None) -> list:
    """The stock by (safe, category[, karat]) in the shape the category report
    reads (it read the retired tracker): grams signed, and at the main karat."""
    from models import Category
    from pricing.karat_service import convert_to_main_karat

    rows = stock_balances()
    if gold_type in ('scrap', 'new'):
        allowed = {sid for (sid,) in db.session.query(SafeBox.id).filter(_location_filter(gold_type)).all()}
        rows = [r for r in rows if r['safe_box_id'] in allowed]
    if safe_box_id:
        rows = [r for r in rows if r['safe_box_id'] == int(safe_box_id)]
    if category_id:
        rows = [r for r in rows if r['category_id'] == int(category_id)]
    if karat is not None:
        rows = [r for r in rows if abs(r['karat'] - float(karat)) < 0.001]

    grouped = {}
    for r in rows:
        key = (r['safe_box_id'], r['category_id'], r['karat'] if group_by_karat else None)
        grams, main = grouped.get(key, (0.0, 0.0))
        grouped[key] = (grams + r['grams'], main + convert_to_main_karat(r['grams'], r['karat']))
    safes = _names(SafeBox, [k[0] for k in grouped])
    categories = _names(Category, [k[1] for k in grouped])
    out = []
    for (sid, cid, k), (grams, main) in sorted(grouped.items(), key=lambda kv: (kv[0][0], kv[0][1] or 0, kv[0][2] or 0)):
        row = {'safe_box_id': sid, 'safe_box_name': safes.get(sid),
               'category_id': cid, 'category_name': categories.get(cid) if cid else UNCLASSIFIED,
               'weight_main_karat': round(main, 6), 'weight_grams_signed': round(grams, 6)}
        if group_by_karat:
            row['karat'] = float(k)
        out.append(row)
    return out


def stock_movements(*, safe_box_id=None, category_id=None, invoice_id=None, karat=None, gold_type=None,
                    start=None, end=None, limit=200) -> list:
    """The posted stock lines, newest first, each split into its allocations and
    its unallocated rest -- in the shape the category report reads."""
    from accounting.balances import counted_line_filters
    from models import Category
    from pricing.karat_service import convert_to_main_karat

    safes = _stock_safe_ids_by_account()
    if safe_box_id:
        safes = {a: s for a, s in safes.items() if s == int(safe_box_id)}
    if gold_type in ('scrap', 'new'):
        allowed = {sid for (sid,) in db.session.query(SafeBox.id).filter(_location_filter(gold_type)).all()}
        safes = {a: s for a, s in safes.items() if s in allowed}
    if not safes:
        return []
    q = (db.session.query(JournalEntryLine, JournalEntry)
         .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
         .filter(JournalEntryLine.account_id.in_(list(safes)), *counted_line_filters()))
    if invoice_id:
        q = q.filter(JournalEntry.reference_type == 'invoice', JournalEntry.reference_id == int(invoice_id))
    if start is not None:
        q = q.filter(JournalEntry.date >= start)
    if end is not None:
        q = q.filter(JournalEntry.date < end)
    q = q.order_by(JournalEntry.date.desc(), JournalEntryLine.id.desc())

    limit = max(1, min(int(limit or 200), 1000))
    out, invoices = [], {}
    for line, entry in q.yield_per(500):
        allocations = StockLineAllocation.query.filter_by(journal_entry_line_id=line.id).all()
        inv = None
        if entry.reference_type == 'invoice' and entry.reference_id:
            if entry.reference_id not in invoices:
                invoices[entry.reference_id] = db.session.get(Invoice, entry.reference_id)
            inv = invoices[entry.reference_id]
        for k in KARATS:
            if karat is not None and abs(k - float(karat)) >= 0.001:
                continue
            net = line_grams(line, k)
            if abs(net) <= TOLERANCE:
                continue
            parts = [(a.category_id, a.grams) for a in allocations if a.karat == k]
            rest = round(net - sum(g for _, g in parts), 3)
            if abs(rest) > TOLERANCE:
                parts.append((None, rest))
            for cid, grams in parts:
                if category_id and cid != int(category_id):
                    continue
                out.append({
                    'id': line.id,
                    'created_at': entry.date.isoformat() if entry.date else None,
                    'category_id': cid, 'safe_box_id': safes[int(line.account_id)],
                    'invoice_id': int(entry.reference_id) if entry.reference_type == 'invoice' and entry.reference_id else None,
                    'invoice_type': getattr(inv, 'invoice_type', None),
                    'gold_type': getattr(inv, 'gold_type', None),
                    'karat': float(k),
                    'weight_delta_grams': round(float(grams), 6),
                    'weight_delta_main_karat': round(convert_to_main_karat(float(grams), k), 6),
                    'created_by': entry.posted_by or entry.created_by,
                    'line_label': line.description or entry.description,
                    'note': entry.entry_number,
                })
        if len(out) >= limit:
            break
    out = out[:limit]
    safes_names = _names(SafeBox, {r['safe_box_id'] for r in out})
    categories = _names(Category, {r['category_id'] for r in out})
    for r in out:
        r['safe_box_name'] = safes_names.get(r['safe_box_id'])
        r['category_name'] = categories.get(r['category_id']) if r['category_id'] else UNCLASSIFIED
    return out


# The stock screen's sections (INV-1, ADR-086): the stock the shop counts, the
# employees' custody, and the gold deposited with offices -- a stock location,
# not counted (ADR-052).
SECTIONS = (('stock', 'المخزون', True), ('custody', 'عُهد الموظفين', True),
            ('deposit', 'ودائع لدى المكاتب — لا تُجرد', False))
SESSION_OPEN = ('open', 'counting', 'closed')     # not yet approved or cancelled


def _section_of(stock_location) -> str:
    return stock_location if stock_location in ('custody', 'deposit') else 'stock'


def _last_counts() -> dict:
    """{safe box id: the last approved count on it -- session, when, who, its entry}."""
    from models import InventoryCountLine, InventoryCountSession
    last = {}
    for s in (InventoryCountSession.query.filter_by(status='approved')
              .order_by(InventoryCountSession.approved_at.desc()).all()):
        boxes = ({s.safe_box_id} if s.safe_box_id is not None else
                 {b for (b,) in db.session.query(InventoryCountLine.safe_box_id)
                  .filter(InventoryCountLine.session_id == s.id).distinct() if b is not None})
        entry = db.session.get(JournalEntry, s.entry_id) if s.entry_id else None
        for box in boxes - set(last):
            last[box] = {'session_id': s.id, 'approved_at': s.approved_at.isoformat() if s.approved_at else None,
                         'approved_by': s.approved_by, 'entry_number': entry.entry_number if entry else None}
    return last


def place_counted(safe_box_id) -> bool:
    """Whether an approved count classified the place: its categories are
    balances from then, movement before (ADR-086 A1) -- the stock screen's
    reading, for one place."""
    return safe_box_id is not None and int(safe_box_id) in _last_counts()


def stock_locations(*, now) -> dict:
    """The stock screen (INV-1, ADR-086): each stock safe -- its karats from the
    books, its total at the main karat, its last approved count and the session
    open on it -- by section. Its categories are balances once an approved count
    classified it, else their movement since the allocations began (A1)."""
    from models import Category, InventoryCountLine, InventoryCountSession
    from pricing.karat_service import convert_to_main_karat
    from services.books_invariants import check_stock_allocations

    rows = stock_balances()
    last = _last_counts()
    open_on = {}
    for session in (InventoryCountSession.query.filter(InventoryCountSession.status.in_(SESSION_OPEN))
                    .order_by(InventoryCountSession.id).all()):
        lines = InventoryCountLine.query.filter_by(session_id=session.id)
        open_on.setdefault(session.safe_box_id, {'id': session.id, 'status': session.status,
                                                 'lines_counted': lines.filter(
                                                     InventoryCountLine.counted_weight.isnot(None)).count(),
                                                 'lines_total': lines.count(),
                                                 'session_type': session.session_type or 'periodic'})
    boxes = {int(b.id): b for b in SafeBox.query.filter(SafeBox.stock_location.isnot(None)).all()}
    held = {}
    for r in rows:
        held.setdefault(r['safe_box_id'], []).append(r)
    category_names = _names(Category, {r['category_id'] for r in rows if r['category_id']})

    sections = {key: {'key': key, 'label': label, 'counted': counted, 'total_main': 0.0, 'locations': []}
                for key, label, counted in SECTIONS}
    for box_id, box in sorted(boxes.items(), key=lambda kv: kv[1].name or ''):
        mine = held.get(box_id, [])
        if not mine and not box.is_active:
            continue
        karats = {}
        for r in mine:
            karats[r['karat']] = karats.get(r['karat'], 0.0) + r['grams']
        total = sum(convert_to_main_karat(g, k) for k, g in karats.items())
        counted = box_id in last
        categories = [{'category_id': r['category_id'], 'karat': r['karat'], 'grams': round(r['grams'], 3),
                       'name': category_names.get(r['category_id']) if r['category_id'] else UNCLASSIFIED}
                      for r in mine if r['category_id'] is not None or counted]
        section = sections[_section_of(box.stock_location)]
        section['total_main'] += total
        section['locations'].append({
            'safe_box_id': box_id, 'name': box.name, 'stock_location': box.stock_location,
            'karats': [{'karat': k, 'grams': round(g, 3)} for k, g in sorted(karats.items()) if abs(g) > TOLERANCE],
            'total_main': round(total, 3),
            'negative': any(g < -TOLERANCE for g in karats.values()),
            'last_count': last.get(box_id), 'open_session': open_on.get(box_id),
            'categories_are_balances': counted,
            'categories': sorted(categories, key=lambda c: (c['category_id'] is None, c['name'] or '', c['karat'])),
        })
    out = [dict(sec, total_main=round(sec['total_main'], 3)) for sec in sections.values() if sec['locations']]
    return {'sections': out, 'grand_total_main': round(sum(sec['total_main'] for sec in out), 3),
            'violations': len(check_stock_allocations()),
            'all_locations_session': open_on.get(None), 'generated_at': now.isoformat()}
