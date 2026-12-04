"""Two purchases entered twice, the first left posted with no entry, retracted (the owner, 4 Dec 2026).

#32 (شركة مصاغ) stands in #52's place and #36 (الجوهرة الأنيقة) in #37's: their
entries deleted on 9 Feb 2026, they stayed posted -- in every reader of
invoices, and as gold obligations the voucher's picker offered. Retracted as
an invoice is (unposted, 'rejected', audited), no entry written; the books do not
move. services/repair/duplicate_purchases.py says what is proven first.

Dry run by default -- nothing written:
    python tools/repair/duplicate_purchases.py
Apply (one transaction; a second run finds them done):
    python tools/repair/duplicate_purchases.py --apply --by <name>
Rehearse on a restored copy first (DATABASE_URL=...).
"""
import argparse
import json
import os
import sys

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..')))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--apply', action='store_true', help='write (default: dry run)')
    ap.add_argument('--by', default='repair', help='who applies it (recorded)')
    args = ap.parse_args(argv)
    from app import app
    from models import db
    from services.repair.duplicate_purchases import retract

    from datetime import datetime
    now = datetime.now()  # the run's one clock, passed down (ADR-015)
    with app.app_context():
        try:
            result = retract(by=args.by, now=now, dry_run=not args.apply)
            if args.apply:
                db.session.commit()
            else:
                db.session.rollback()
        except Exception:
            db.session.rollback()
            raise
    print(json.dumps(result, ensure_ascii=False, indent=2, default=str))
    print('APPLIED' if args.apply else 'DRY RUN -- nothing written (rolled back)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
