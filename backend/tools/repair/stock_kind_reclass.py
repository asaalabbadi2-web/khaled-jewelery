"""Gold held under a category of the other kind, reclassified to its place's kind (ADR-107 خ5).

On the 27 Nov copy: the main scrap safe's −29.50 g of «بنجرة كسر عيار 21» and
−5.25 g of «خاتم كسر عيار 21» go to «كسر 21» -- one zero-net entry on the
safe; its gold and the books' totals unchanged. services/repair/
stock_kind_reclass.py says why and how.

Dry run by default -- nothing written:
    python tools/repair/stock_kind_reclass.py
Apply (one transaction; a second run finds nothing):
    python tools/repair/stock_kind_reclass.py --apply --by <name>
Rehearse on a restored copy first (DATABASE_URL=...), then on production --
after the release carrying ADR-107 is deployed, and after 70/71 are stopped.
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
    from services.repair.stock_kind_reclass import reclassify

    from datetime import datetime
    now = datetime.now()  # the run's one clock, passed down (ADR-015)
    with app.app_context():
        try:
            result = reclassify(by=args.by, now=now, dry_run=not args.apply)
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
