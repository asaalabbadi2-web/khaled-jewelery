"""Gold held under a category of the other kind, reclassified to its place's kind (ADR-107 خ5).

On the 27 Nov copy the main scrap safe held −29.50 g of «بنجرة كسر عيار 21»
and −5.25 g of «خاتم كسر عيار 21» -- worked categories named scrap, sold in
four scrap sales and a return -- while «كسر 21» read 515.39 g as if none of it
was sold. The owner (30 Nov 2026): «يُوقفان»; the law (services/stock_ledger)
refuses a new one since خ1, and STOCK_KIND_MIXED (خ4) says what is left.

What it writes, per place: one posted entry, its lines on the place's own
account -- for each mixed (karat, category) a line bringing the category to
nothing (the law lets a mixed balance move toward nothing only, as a group
account, ADR-095) and a line taking the same grams from the karat's «كسر».
Zero net in every karat: the place's gold and the books' totals are as they
were; only the split by category moves. Its safe rows are written as a split's
are (services/piece_split). One audit row per move.

A scrap place's mixed category goes to its karat's «كسر» (services.categories.
scrap_category). A worked place holding scrap is said and left: which worked
category it is, is not the tool's to choose. Read from check_stock_kind_mixed
-- the one reader -- so a second run finds nothing. Dry run by default
(nothing written). The caller commits.
"""
from __future__ import annotations

import json

from models import AuditLog, COST_POOL_OF_LOCATION, JournalEntry, JournalEntryLine, SafeBox, db

REFERENCE = 'stock_kind_reclass'


def _side(karat: int, grams: float) -> dict:
    """A line's karat column: grams in (positive) as a debit, out as a credit."""
    return {f'debit_{karat}k': round(grams, 3)} if grams > 0 else {f'credit_{karat}k': round(-grams, 3)}


def _plan():
    """(moves, skipped) from what the nightly check says is mixed."""
    from services.books_invariants import check_stock_kind_mixed
    from services.categories import scrap_category
    moves, skipped = [], []
    for fact in check_stock_kind_mixed():
        d = fact.detail
        base = {'safe_box_id': d['safe_box_id'], 'safe_box_name': d['safe_box_name'], 'karat': d['karat'],
                'category_id': d['category_id'], 'category_name': d['category_name'], 'grams': d['grams']}
        if COST_POOL_OF_LOCATION.get(d['stock_location']) != 'scrap':
            skipped.append({**base, 'why': f'«{d["safe_box_name"]}» ذهب مشغول: أي تصنيف مشغول هو، قرار لا تتخذه الأداة'})
            continue
        target = scrap_category(d['karat'])
        if target is None:
            skipped.append({**base, 'why': f'لا تصنيف كسر فاعل لعيار {d["karat"]}'})
            continue
        moves.append({**base, 'to_category_id': target.id, 'to_category_name': target.name})
    return moves, skipped


def reclassify(*, by: str, now, dry_run: bool = True) -> dict:
    """{moves, skipped, entries} -- written unless *dry_run*."""
    moves, skipped = _plan()
    if dry_run or not moves:
        return {'moves': moves, 'skipped': skipped, 'entries': []}
    from accounting.reference_number_service import generate_journal_entry_number
    from dimensions_service import compute_line_analytics
    from services.repair.entries import write_safe_rows
    from services.stock_ledger import allocate

    entries = []
    for box_id in sorted({m['safe_box_id'] for m in moves}):
        box = db.session.get(SafeBox, box_id)
        mine = [m for m in moves if m['safe_box_id'] == box_id]
        description = f'إعادة تصنيف ذهب من غير نوع «{box.name}» إلى كسر عياره (ADR-107)'[:200]
        entry = JournalEntry(entry_number=generate_journal_entry_number('JE', entry_date=now), date=now,
                             description=description, entry_type='عادي', reference_type=REFERENCE,
                             reference_id=box.id, is_posted=True, is_draft=False, posted_at=now, posted_by=by,
                             created_by=by)
        db.session.add(entry)
        db.session.flush()
        specs, pairs = [], []
        for m in mine:
            words = f'{description}: «{m["category_name"]}» ← «{m["to_category_name"]}»'[:200]
            back = dict(account_id=box.account_id, description=words, **_side(m['karat'], -m['grams']))
            take = dict(account_id=box.account_id, description=words, **_side(m['karat'], m['grams']))
            specs += [back, take]
            pairs.append((m, back, take))
        lines = {}
        for spec in specs:
            line = JournalEntryLine(journal_entry_id=entry.id, **spec)
            line.analytic_amount_cash, line.analytic_weight_24k, line.analytic_weight_main = \
                compute_line_analytics(db.session, line)
            db.session.add(line)
            lines[id(spec)] = line
        db.session.flush()
        for m, back, take in pairs:
            allocate(lines[id(back)], m['karat'], m['category_id'], -m['grams'], by=by, now=now)
            allocate(lines[id(take)], m['karat'], m['to_category_id'], m['grams'], by=by, now=now)
            db.session.add(AuditLog(user_name=by, action='stock_kind_reclassified', entity_type='journal_entry',
                                    entity_id=entry.id, success=True,
                                    details=json.dumps(m, ensure_ascii=False, default=str)))
        write_safe_rows(entry, specs, by, ref_type=REFERENCE)
        db.session.flush()
        entries.append({'id': entry.id, 'entry_number': entry.entry_number, 'safe_box_id': box.id,
                        'moves': len(mine)})
    return {'moves': moves, 'skipped': skipped, 'entries': entries}
