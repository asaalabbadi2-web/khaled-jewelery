"""The scans left open, left (the owner, 13 Dec 2026: «الجرد بالمسح ... لماذا تتراكم الجلسات» -- «موافق على
ترك القديمة»).

Twenty scans were open on 13 Dec 2026, the oldest from 22 Nov -- most of them every piece read and never
finished: «ابدأ الجرد» opened one beside the open one each time (since then it goes on with it). Those up to a
scan named by the owner are left as the screen's «ترك الجرد» leaves one (services/piece_scan.abandon_scan):
nothing judged, their reads kept, not a place's last count. The newer stay open, to be finished or left by hand.
"""
from __future__ import annotations

from models import PieceScan
from services.piece_scan import abandon_scan


def leave_open_scans(*, up_to_id: int, by: str, now, dry_run: bool = True) -> dict:
    """The open scans whose id is at most [up_to_id] left; what it did, and what stays open."""
    open_scans = PieceScan.query.filter_by(status='open').order_by(PieceScan.id).all()
    left = [s for s in open_scans if s.id <= int(up_to_id)]
    kept = [s for s in open_scans if s.id > int(up_to_id)]
    if not dry_run:
        for scan in left:
            abandon_scan(scan.id, by=by, now=now)
    return {
        'left': [{'id': s.id, 'started_at': s.started_at, 'started_by': s.started_by,
                  'category_id': s.category_id, 'section_id': s.section_id} for s in left],
        'still_open': [s.id for s in kept],
    }
