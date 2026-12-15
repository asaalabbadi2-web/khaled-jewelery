"""A piece's count record (ADR-115 م1; the owner, 15 Dec 2026: «مع إعطاء أولوية قصوى لدقة سجل الجرد»).

One test a rule of services/piece_counts:
1. a finished scan alone counts -- an open or abandoned one is no record;
2. its verdicts as frozen at its finish, never judged again from today's books;
3. counted (expected, and its verdict) apart from seen (read, in scope or not), the latest of each;
4. a stopped tag is no sighting;
5. «missing» only where the scan read its place whole, «unread» when finished early;
6. seen where the books held it elsewhere: said so, with the books' place.
And the list: each piece its record, and its filters -- never counted, never seen, last missing, not seen since.

Run:
    python -m pytest tests/test_piece_counts.py -v
"""
from datetime import date, timedelta

import pytest

from services.piece_counts import count_history, count_records
from services.piece_scan import abandon_scan, finish_scan, start_scan
from services.pieces import epc_of, pieces_list, replace_tag
from tests.test_piece_scan import _behind_the_fence, _read, _tag, shelves, shop  # noqa: F401 (fixtures)
from tests.test_piece_transfer import _sold
from tests.test_stock_count import NOW


def _whole(scan, *values, at=NOW):
    """A scan read whole: its values at the first press, then three quiet presses -- complete -- and finished."""
    for press in range(1, 5):
        _read(scan, *values, press=press)
    return finish_scan(scan.id, by='t', now=at)


def _scan(place, at=NOW, **scope):
    return start_scan(safe_box_id=place.id, kind='check', by='t', now=at, **scope)


def test_a_finished_scan_alone_is_a_record(shop):
    a = shop['a']
    open_one = _scan(shop['showroom'])
    _read(open_one, _tag(a), press=1)
    assert a.id not in count_records(), 'an open scan judges nothing yet'
    abandon_scan(open_one.id, by='t', now=NOW)
    left = _scan(shop['showroom'])
    _read(left, _tag(a), press=1)
    abandon_scan(left.id, by='t', now=NOW)
    assert a.id not in count_records(), 'an abandoned scan never judged'
    # and should one ever carry verdicts (a later change freezing them on leaving), it is still no record
    from models import PieceScanExpected, PieceScanRead, db
    for scan in (open_one, left):
        PieceScanExpected.query.filter_by(scan_id=scan.id, item_id=a.id).update({'verdict': 'found'})
        PieceScanRead.query.filter_by(scan_id=scan.id).update({'item_id': a.id, 'verdict': 'found'})
    db.session.flush()
    assert a.id not in count_records(), 'left is left: its reads are no count'
    _whole(_scan(shop['showroom']), _tag(a))
    assert count_records()[a.id]['counted']['verdict'] == 'found'


def test_the_verdict_as_frozen_at_the_finish_not_judged_again(shop):
    a = shop['a']
    _whole(_scan(shop['showroom']), _tag(a), _tag(shop['b']), _tag(shop['c']))
    _sold(shop['showroom'], a)                       # sold the day after the count
    record = count_records()[a.id]
    assert (record['counted']['verdict'], record['seen']['verdict']) == ('found', 'found'), \
        'found on the day of the count, whatever the books say since'
    assert record['counted']['date'] == NOW.date().isoformat()


def test_counted_apart_from_seen_and_the_latest_of_each(shelves):
    s = shelves
    first = _scan(s['showroom'], category_id=s['bangles21'].id)
    _whole(first, _tag(s['b21']), _tag(s['ring']), at=NOW)
    ring = count_records()[s['ring'].id]
    assert ring['counted'] is None, 'not in the scope of a bangles count: not counted by it'
    assert ring['seen']['verdict'] == 'other_scope' and ring['seen']['place']['id'] == s['showroom'].id, \
        'read all the same: seen there, that day'
    later = _scan(s['showroom'], at=NOW + timedelta(days=1))
    _whole(later, _tag(s['b21']), _tag(s['b18']), _tag(s['ring']), at=NOW + timedelta(days=1))
    b21 = count_records()[s['b21'].id]
    assert (b21['counted']['scan_id'], b21['seen']['scan_id']) == (later.id, later.id), 'the latest finish'
    assert [h['scan_id'] for h in count_history(s['b21'].id)] == [later.id, first.id], 'its history, latest first'


def test_a_stopped_tag_read_is_no_sighting(shop):
    b = shop['b']
    old = epc_of(b.item_code)
    replace_tag(b, reason='تلفت', value=epc_of(b.item_code, 1), by='t', now=NOW)
    _whole(_scan(shop['branch']), old, _tag(shop['far']))
    assert b.id not in count_records(), 'its old label read in another place: perhaps a label thrown away'


def test_missing_only_where_the_place_was_read_whole_unread_when_finished_early(shop):
    _whole(_scan(shop['showroom']), _tag(shop['a']), _tag(shop['b']))
    whole = count_records()
    assert whole[shop['c'].id]['counted']['verdict'] == 'missing'
    assert whole[shop['untagged'].id]['counted']['verdict'] == 'untagged', 'no adopted tag: never missing'
    assert whole[shop['c'].id]['seen'] is None

    early = _scan(shop['showroom'], at=NOW + timedelta(days=1))
    _read(early, _tag(shop['a']), press=1)
    finish_scan(early.id, by='t', now=NOW + timedelta(days=1), early=True, reason='انقطع التيار')
    after = count_records()
    assert after[shop['c'].id]['counted']['verdict'] == 'unread', 'finished early: not read, never missing'
    assert after[shop['c'].id]['counted']['verdict_words'] == 'لم تُقرأ (مسح غير مكتمل)'


def test_seen_where_the_books_held_it_elsewhere_says_both_places(shop):
    _whole(_scan(shop['showroom']), _tag(shop['a']), _tag(shop['far']))
    seen = count_records()[shop['far'].id]['seen']
    assert seen['verdict'] == 'elsewhere' and seen['place']['id'] == shop['showroom'].id, 'seen here'
    assert 'معرض الفرع' in seen['words'], 'the books held it there'


def test_the_list_carries_each_record_and_filters_by_it(shop):
    _whole(_scan(shop['showroom']), _tag(shop['a']), _tag(shop['b']))
    today = NOW + timedelta(days=3)
    codes = lambda **kw: {p['item_code'] for p in pieces_list(today=today, per_page=100, **kw)['pieces']}  # noqa: E731
    mine = {shop[k].item_code for k in ('a', 'b', 'c', 'untagged', 'far')}
    assert codes(count='never_counted') & mine == {shop['far'].item_code}
    assert codes(count='never_seen') & mine == {shop['c'].item_code, shop['untagged'].item_code, shop['far'].item_code}
    assert codes(count='missing') & mine == {shop['c'].item_code}
    assert codes(seen_before=(NOW + timedelta(days=1)).date()) & mine == mine, 'none seen since the day after'
    assert codes(seen_before=NOW.date()) & mine == {shop['c'].item_code, shop['untagged'].item_code,
                                                     shop['far'].item_code}, 'seen that day: not «not since»'
    row = next(p for p in pieces_list(today=today, q=shop['a'].item_code)['pieces'])
    assert (row['last_counted']['verdict'], row['last_seen']['place']['id']) == ('found', shop['showroom'].id)


def test_an_unknown_count_filter_or_day_is_refused(shop):
    from services.pieces import PiecesFilterInvalid
    with pytest.raises(PiecesFilterInvalid):
        pieces_list(today=NOW, count='lost')
    with pytest.raises(PiecesFilterInvalid):
        pieces_list(today=NOW, seen_before='15/12/2026')
    assert pieces_list(today=NOW, seen_before=date(2026, 1, 1))['total'] >= 0


# ── «متابعة الجرد» (ADR-115 م1ب) ──────────────────────────────────────────────

def test_the_overview_groups_stock_by_place_and_category_from_the_records(shop):
    from services.piece_counts import count_overview
    showroom_scan = _scan(shop['showroom'])
    _whole(showroom_scan, _tag(shop['a']), _tag(shop['b']))
    left = _scan(shop['branch'])
    _read(left, _tag(shop['far']), press=1)
    abandon_scan(left.id, by='t', now=NOW)
    groups = {(g['place']['id'], g['category']['id']): g for g in count_overview()['groups']}
    here = groups[(shop['showroom'].id, shop['a'].category_id)]
    assert (here['pieces'], here['never_seen'], here['missing'], here['never_counted']) == (4, 2, 1, 0), \
        'c missing and never seen; the untagged one never seen, never missing'
    assert here['grams'] == pytest.approx(10.0 + 11.0 + 12.0 + 13.0)
    assert here['last_count']['scan_id'] == showroom_scan.id
    there = groups[(shop['branch'].id, shop['far'].category_id)]
    assert there['last_count'] is None, 'an abandoned scan is no count of its place'
    assert (there['never_seen'], there['never_counted']) == (1, 1)


def test_the_overview_puts_the_neediest_first(shop):
    from services.piece_counts import count_overview
    _whole(_scan(shop['showroom']), _tag(shop['a']), _tag(shop['b']))
    mine = [g for g in count_overview()['groups']
            if g['place']['id'] in (shop['showroom'].id, shop['branch'].id)]
    assert [g['place']['id'] for g in mine] == [shop['showroom'].id, shop['branch'].id], \
        'a missing piece before a place never counted'
    summary = count_overview()['summary']
    assert summary['missing'] >= 1 and summary['groups_never_counted'] >= 1


def test_a_group_counted_by_another_scope_keeps_its_last_count(shelves):
    """A count of the whole place counts each category in it: the bangles' last count is the place's."""
    from services.piece_counts import count_overview
    s = shelves
    whole = _scan(s['showroom'])
    _whole(whole, _tag(s['b21']), _tag(s['b18']), _tag(s['ring']))
    groups = {(g['place']['id'], g['category']['id']): g for g in count_overview()['groups']}
    assert groups[(s['showroom'].id, s['ring'].category_id)]['last_count']['scan_id'] == whole.id
    assert groups[(s['showroom'].id, s['b21'].category_id)]['category']['section']['id'] == s['section'].id
