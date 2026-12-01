"""A piece-by-piece batch's category below its pieces, settled from the unclassified (the owner, 1 Dec 2026: «صفّره»).

On the 1 Dec copy the showroom's «سبايك ذهب عيار 24» held 13.5 g less than its
pieces (PIECES_BEYOND_CATEGORY): its batch, opened on 27 Nov, settled the
category's sales until then from the unclassified 24k; two bars were sold by
weight after it (4071, 15 g; 4077, 1 g; a voucher brought 2.5 g back); the 21
bars coded on 30 Nov took their grams from the unclassified, as an open batch's
piece does when its category has no free grams -- so 13.5 g stayed there. The
place's 24k (69.645 g) is its pieces' (69.6 g): nothing is missing, only the split.

What it writes: the batch's own law at its opening (services/pieces.
_open_piece_by_piece) -- the category's grams under no piece brought to nothing
from the place's unclassified grams of its karat (services.stock_ledger.classify):
no entry, the place's grams as they were. One audit row per settle.

Only where a piece-by-piece batch of that category is in that place (ended or not --
its pieces took the unclassified grams): a
category below its pieces otherwise -- a coded receipt line returned to its
supplier, its pieces still said held -- is not its sales, and is said, never
guessed. Short of the unclassified, it is said and left: the count's. Read from
check_pieces_beyond_category -- the one reader -- so a second run finds nothing.
Dry run by default (nothing written). The caller commits.
"""
from __future__ import annotations

import json

from models import AuditLog, SafeBox, StockCoding, db


def _plan():
    """(settles, skipped) from what the nightly check says."""
    from services.books_invariants import check_pieces_beyond_category
    from services.stock_ledger import TOLERANCE, unclassified_grams
    settles, skipped = [], []
    for fact in check_pieces_beyond_category():
        d = fact.detail
        base = {'safe_box_id': d['safe_box_id'], 'safe_box_name': d['safe_box_name'], 'karat': d['karat'],
                'category_id': d['category_id'], 'category_name': d['category_name'],
                'grams': round(-float(d['grams_under_no_piece']), 3)}
        batch = (StockCoding.query.filter(StockCoding.safe_box_id == d['safe_box_id'],
                                          StockCoding.category_id == d['category_id'],
                                          StockCoding.weight.is_(None))
                 .order_by(StockCoding.id).first())
        if batch is None:
            skipped.append({**base, 'why': f'لا دفعة ترميز قطعةً قطعة لـ«{d["category_name"]}» في '
                                           f'«{d["safe_box_name"]}»: ليس من مبيعاتها، يُرى بعينه'})
            continue
        held = unclassified_grams(db.session.get(SafeBox, d['safe_box_id']), d['karat'])
        if base['grams'] > held + TOLERANCE:
            skipped.append({**base, 'why': f'في «{d["safe_box_name"]}» عيار {d["karat"]} بلا تصنيف '
                                           f'{max(held, 0.0):.3f} جم فقط: يعالجه الجرد'})
            continue
        settles.append({**base, 'coding_id': batch.id, 'unclassified_before': held})
    return settles, skipped


def settle(*, by: str, now, dry_run: bool = True) -> dict:
    """{settled, skipped} -- written unless *dry_run*."""
    settles, skipped = _plan()
    if dry_run:
        return {'settled': settles, 'skipped': skipped}
    from services.stock_ledger import classify
    for s in settles:
        classify(db.session.get(SafeBox, s['safe_box_id']), s['karat'], s['category_id'], s['grams'],
                 now=now, by=by)
        db.session.add(AuditLog(user_name=by, action='pieces_beyond_category_settled', entity_type='stock_coding',
                                entity_id=s['coding_id'], success=True,
                                details=json.dumps(s, ensure_ascii=False, default=str)))
    db.session.flush()
    return {'settled': settles, 'skipped': skipped}
