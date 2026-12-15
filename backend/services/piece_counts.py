"""A piece's count record (ADR-115 م1; the owner, 15 Dec 2026: «سجل حركة القطعة، مع إعطاء أولوية قصوى لدقة
سجل الجرد»): what the counts by scan said of each piece, read from their own frozen verdicts -- one reader, for
the pieces' list, its filters and a piece's history.

The rules (each a test, tests/test_piece_counts.py):

1. A finished scan alone counts: an open one judges nothing yet, an abandoned one never did -- what was read in
   either is no record.
2. Its verdicts as frozen at its finish (piece_scan.finish_scan) -- never judged again from today's books: a
   piece found on the 15th and sold on the 16th was found on the 15th.
3. Two facts, apart:
   - **counted** -- the last finished scan whose expected pieces it was among (its scope at its start), and its
     verdict there: found, missing, unread (the scan finished early), untagged, moved (it left during the scan);
   - **seen** -- the last finished scan that read it -- its adopted tag or its printed code -- in scope or not
     (a category's count reads the whole showroom: a sighting all the same), with its place and verdict.
4. A stopped tag, an attempt never adopted, a value no piece's: no sighting -- a stopped tag may be a label
   thrown away, not the piece.
5. «missing» only where the scan read its place whole; finished early it is «unread» (the scan's own law,
   kept here as it was frozen).
6. Seen where the books held it elsewhere: said so, with the books' place, as the scan's own words froze it.

A scan's moment is its finish: the record's date, and the order -- the later finish the last, the later scan on
the same instant.
"""
from __future__ import annotations

from sqlalchemy.orm import load_only

from models import PieceScan, PieceScanExpected, PieceScanRead, SafeBox, db
from services.piece_scan import ELSEWHERE, FOUND, KINDS, OTHER_SCOPE, OUT, WORDS

# what a read says of a piece that was there (rule 4: the rest is no sighting)
SIGHTINGS = (FOUND, ELSEWHERE, OTHER_SCOPE, OUT)

# the record's filters, as the list's `count` asks them
COUNT_FILTERS = ('never_counted', 'never_seen', 'missing', 'unread', 'untagged')


def _scan_fact(scan: PieceScan, place_names: dict) -> dict:
    return {'scan_id': scan.id, 'at': scan.finished_at.isoformat(), 'date': scan.finished_at.date().isoformat(),
            'kind': scan.kind, 'kind_words': KINDS.get(scan.kind), 'complete': bool(scan.complete),
            'place': {'id': scan.safe_box_id, 'name': place_names.get(scan.safe_box_id)}}


def _finished_scans(ids) -> dict:
    """{scan id: the scan} -- its facts alone, once each: a scan's every place at its start (`places`, a piece
    a key) is not read here -- loaded with every row it took 7 seconds for 3,456 pieces."""
    ids = set(ids)
    if not ids:
        return {}
    return {s.id: s for s in PieceScan.query.options(load_only(
        PieceScan.id, PieceScan.safe_box_id, PieceScan.kind, PieceScan.finished_at, PieceScan.complete))
        .filter(PieceScan.id.in_(ids))}


def _later(a, b) -> bool:
    """Whether scan [a] finished after [b]: by its finish, then by its number (rule 3's order)."""
    return (a.finished_at, a.id) > (b.finished_at, b.id)


def count_records(item_ids=None) -> dict:
    """{piece id: {'counted': {...} | None, 'seen': {...} | None}} -- every piece a finished scan expected or
    read; a piece neither is not a key. *item_ids*: those alone."""
    finished = PieceScan.status == 'finished'
    expected = (db.session.query(PieceScanExpected.item_id, PieceScanExpected.verdict, PieceScanExpected.scan_id)
                .join(PieceScan, PieceScan.id == PieceScanExpected.scan_id).filter(finished))
    reads = (db.session.query(PieceScanRead.item_id, PieceScanRead.verdict, PieceScanRead.words, PieceScanRead.scan_id)
             .join(PieceScan, PieceScan.id == PieceScanRead.scan_id)
             .filter(finished, PieceScanRead.item_id.isnot(None), PieceScanRead.verdict.in_(SIGHTINGS)))
    if item_ids is not None:
        ids = list(item_ids)
        expected = expected.filter(PieceScanExpected.item_id.in_(ids))
        reads = reads.filter(PieceScanRead.item_id.in_(ids))
    expected, reads = expected.all(), reads.all()
    scans = _finished_scans({r[-1] for r in expected} | {r[-1] for r in reads})
    counted: dict = {}
    for item_id, verdict, scan_id in expected:
        scan = scans[scan_id]
        if verdict is None:                     # a finished scan freezes every one; none is no verdict to say
            continue
        if item_id not in counted or _later(scan, counted[item_id][1]):
            counted[item_id] = (verdict, scan)
    seen: dict = {}
    for item_id, verdict, words, scan_id in reads:
        scan = scans[scan_id]
        if item_id not in seen or _later(scan, seen[item_id][2]):
            seen[item_id] = (verdict, words, scan)
    place_names = dict(db.session.query(SafeBox.id, SafeBox.name).all())
    records = {}
    for item_id in set(counted) | set(seen):
        c, s = counted.get(item_id), seen.get(item_id)
        records[item_id] = {
            'counted': None if c is None else {**_scan_fact(c[1], place_names), 'verdict': c[0],
                                               'verdict_words': WORDS.get(c[0])},
            'seen': None if s is None else {**_scan_fact(s[2], place_names), 'verdict': s[0],
                                            'verdict_words': WORDS.get(s[0]), 'words': s[1]},
        }
    return records


def count_history(item_id: int) -> list:
    """Every finished scan that expected or read the piece, the latest first: each its scan, whether it was
    counted there (its verdict) and whether it was seen (its read's verdict and words)."""
    finished = PieceScan.status == 'finished'
    by_scan: dict = {}
    counted = (db.session.query(PieceScanExpected.verdict, PieceScanExpected.scan_id)
               .join(PieceScan, PieceScan.id == PieceScanExpected.scan_id)
               .filter(finished, PieceScanExpected.item_id == item_id).all())
    seen = (db.session.query(PieceScanRead.verdict, PieceScanRead.words, PieceScanRead.scan_id)
            .join(PieceScan, PieceScan.id == PieceScanRead.scan_id)
            .filter(finished, PieceScanRead.item_id == item_id, PieceScanRead.verdict.in_(SIGHTINGS)).all())
    scans = _finished_scans({r[-1] for r in counted} | {r[-1] for r in seen})
    for verdict, scan_id in counted:
        by_scan.setdefault(scan_id, {'scan': scans[scan_id], 'counted': None, 'seen': None})['counted'] = verdict
    for verdict, words, scan_id in seen:
        by_scan.setdefault(scan_id, {'scan': scans[scan_id], 'counted': None, 'seen': None})['seen'] = (verdict, words)
    place_names = dict(db.session.query(SafeBox.id, SafeBox.name).all())
    rows = sorted(by_scan.values(), key=lambda r: (r['scan'].finished_at, r['scan'].id), reverse=True)
    return [{**_scan_fact(r['scan'], place_names),
             'counted': None if r['counted'] is None else {'verdict': r['counted'],
                                                           'verdict_words': WORDS.get(r['counted'])},
             'seen': None if r['seen'] is None else {'verdict': r['seen'][0], 'verdict_words': WORDS.get(r['seen'][0]),
                                                     'words': r['seen'][1]}}
            for r in rows]


def matches(record: dict | None, count: str | None, seen_before=None) -> bool:
    """Whether a piece's record answers the list's filters: *count* one of [COUNT_FILTERS]; *seen_before* a
    day -- not seen on it or after (never seen among them)."""
    counted = (record or {}).get('counted')
    seen = (record or {}).get('seen')
    if count == 'never_counted' and counted is not None:
        return False
    if count == 'never_seen' and seen is not None:
        return False
    if count in ('missing', 'unread', 'untagged') and (counted is None or counted['verdict'] != count):
        return False
    if seen_before is not None and seen is not None and seen['date'] >= seen_before.isoformat():
        return False
    return True


# ── «متابعة الجرد»: the record by place and category ───────────────────────

def count_overview() -> dict:
    """«متابعة الجرد» (ADR-115 م1ب; the owner, 15 Dec 2026: «اعتمد»): the pieces in stock by their place and
    category, each group with its pieces and grams, how many no finished scan has seen, how many its last count
    said missing or unread, and the group's last count -- the last finished scan at the place that expected a
    piece of the category, as its start froze its scope. The neediest first: a missing piece, then pieces never
    seen, then never counted, then the oldest count. Every figure the records' own ([count_records])."""
    from models import Category, Item, ItemSection
    from services.pieces import stock_pieces
    stock = stock_pieces()
    records = count_records([piece.id for piece, _ in stock])
    groups: dict = {}
    for piece, place in stock:
        key = (place.id if place is not None else None, piece.category_id)
        group = groups.setdefault(key, {'place': place, 'pieces': 0, 'grams': 0.0, 'never_seen': 0,
                                        'never_counted': 0, 'missing': 0, 'unread': 0})
        record = records.get(piece.id) or {}
        counted, seen = record.get('counted'), record.get('seen')
        group['pieces'] += 1
        group['grams'] += float(piece.weight or 0.0)
        group['never_seen'] += seen is None
        group['never_counted'] += counted is None
        group['missing'] += counted is not None and counted['verdict'] == 'missing'
        group['unread'] += counted is not None and counted['verdict'] == 'unread'
    # each place and category's last count: a finished scan there that expected a piece of it
    last: dict = {}
    pairs = (db.session.query(PieceScan.id, Item.category_id)
             .join(PieceScanExpected, PieceScanExpected.scan_id == PieceScan.id)
             .join(Item, Item.id == PieceScanExpected.item_id)
             .filter(PieceScan.status == 'finished').distinct().all())
    scans = _finished_scans({i for i, _ in pairs})
    for scan_id, category_id in pairs:
        scan = scans[scan_id]
        key = (scan.safe_box_id, category_id)
        if key not in last or _later(scan, last[key]):
            last[key] = scan
    place_names = dict(db.session.query(SafeBox.id, SafeBox.name).all())
    categories = {c.id: c for c in Category.query.filter(Category.id.in_({c for _, c in groups}))} if groups else {}
    sections = dict(db.session.query(ItemSection.id, ItemSection.name).all())
    rows = []
    for (place_id, category_id), g in groups.items():
        category = categories.get(category_id)
        scan = last.get((place_id, category_id))
        rows.append({
            'place': {'id': place_id, 'name': place_names.get(place_id) if place_id else 'أكثر من موقع'},
            'category': {'id': category_id, 'name': getattr(category, 'name', None),
                         'karat': getattr(category, 'karat', None),
                         'section': ({'id': category.section_id, 'name': sections.get(category.section_id)}
                                     if category is not None and category.section_id else None)},
            'pieces': g['pieces'], 'grams': round(g['grams'], 3), 'never_seen': g['never_seen'],
            'never_counted': g['never_counted'], 'missing': g['missing'], 'unread': g['unread'],
            'last_count': None if scan is None else _scan_fact(scan, place_names),
        })
    rows.sort(key=lambda r: (-r['missing'], -r['never_seen'], r['last_count'] is not None,
                             (r['last_count'] or {}).get('at') or '', r['place']['name'] or '',
                             r['category']['name'] or ''))
    return {'groups': rows, 'summary': {
        'pieces': sum(r['pieces'] for r in rows), 'never_seen': sum(r['never_seen'] for r in rows),
        'missing': sum(r['missing'] for r in rows), 'unread': sum(r['unread'] for r in rows),
        'groups_never_counted': sum(1 for r in rows if r['last_count'] is None)}}
