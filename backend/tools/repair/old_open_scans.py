"""The scans left open up to one, left (services/repair/old_open_scans.py; the owner, 13 Dec 2026).

Dry run by default -- prints what it would leave and writes nothing:
    python tools/repair/old_open_scans.py --up-to 46
Apply (one transaction, commits once):
    python tools/repair/old_open_scans.py --up-to 46 --apply --by <name>

Rehearse on a restored copy first (DATABASE_URL=...).
"""
import argparse
import json
import os
import sys
from datetime import datetime

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..')))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--up-to', type=int, required=True, help='leave the open scans whose number is at most this')
    ap.add_argument('--apply', action='store_true', help='write (default: dry run)')
    ap.add_argument('--by', default='old_open_scans', help='who applies it (recorded)')
    args = ap.parse_args(argv)

    from app import app
    from models import db
    from services.repair.old_open_scans import leave_open_scans

    with app.app_context():
        try:
            plan = leave_open_scans(up_to_id=args.up_to, by=args.by, now=datetime.now(), dry_run=not args.apply)
            if args.apply:
                db.session.commit()
            else:
                db.session.rollback()
        except Exception:
            db.session.rollback()
            raise
        print(json.dumps({'applied': bool(args.apply), **plan}, ensure_ascii=False, indent=1, default=str))


if __name__ == '__main__':
    main()
