"""A piece-by-piece batch's category below its pieces, settled from the unclassified (the owner, 1 Dec 2026).

On the 1 Dec copy: the showroom's «سبايك ذهب عيار 24» 13.5 g below its pieces
(bars sold by weight after its batch opened; the bars coded after took the
unclassified 24k) -- brought to nothing from the showroom's 13.545 g of
unclassified 24k; no entry, its gold unchanged. services/repair/
pieces_beyond_category.py says why and how.

Dry run by default -- nothing written:
    python tools/repair/pieces_beyond_category.py
Apply (one transaction; a second run finds nothing):
    python tools/repair/pieces_beyond_category.py --apply --by <name>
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
    from services.repair.pieces_beyond_category import settle

    from datetime import datetime
    now = datetime.now()  # the run's one clock, passed down (ADR-015)
    with app.app_context():
        try:
            result = settle(by=args.by, now=now, dry_run=not args.apply)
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
