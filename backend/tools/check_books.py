"""Run the books invariants against any database — by default writing NOTHING.

    DATABASE_URL=postgresql://…/ref_latest python tools/check_books.py
    DATABASE_URL=postgresql://…/ref_latest python tools/check_books.py --kind GOLD_ATTRIBUTION_MISSING
    python tools/check_books.py --record        # reconcile findings and COMMIT
    python tools/check_books.py --accept POSTED_INVOICE_WITHOUT_ENTRY:invoice:511 --reason "…" [--apply]

Made for the reference bench (restored production snapshots): every structural
change is judged by whether the facts it produces on those snapshots are the
facts the incident history says they should be. Dry-run prints one line per
fact, sorted, so two snapshots can be compared with `diff`.
"""
from __future__ import annotations

import argparse
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))


def reason_of(reason: str, reason_b64: str = '') -> str:
    """The reason as given, or decoded from base64 of its UTF-8 -- Latin letters alone, so Arabic survives
    PowerShell on its way to docker (it arrived as «???» in the deletion reasons of 30 Jul 2026)."""
    if reason_b64:
        import base64
        return base64.b64decode(reason_b64).decode('utf-8')
    return reason


def accept(keys, *, reason: str, by: str, apply: bool) -> int:
    """The owner's acceptance of findings that are true and stay true (services/books_invariants.accept_finding),
    applied through this tool rather than by hand (7 Dec 2026). Each key is KIND:subject_key. All or none: one
    that does not hold refuses them all. A dry run unless *apply*. 0 done, 1 refused, 2 bad arguments."""
    from models import db
    from services.books_invariants import CHECKS, NothingToAccept, accept_finding
    if not (reason or '').strip():
        print('an accepted finding needs its reason (--reason)', file=sys.stderr)
        return 2
    parsed = []
    for key in keys:
        kind, sep, subject = key.partition(':')
        if not sep or kind not in CHECKS or not subject:
            print(f'not KIND:subject_key with a known kind: {key!r}', file=sys.stderr)
            return 2
        parsed.append((kind, subject))
    try:
        for kind, subject in parsed:
            row = accept_finding(kind, subject, by=by, reason=reason)
            print(f'accepted {kind}|{subject}|{row.metric} -- {reason.strip()}')
    except NothingToAccept as refused:
        db.session.rollback()
        print(f'refused, nothing accepted: {refused}', file=sys.stderr)
        return 1
    if apply:
        db.session.commit()
    else:
        db.session.rollback()
        print('dry run: nothing written (--apply to accept)')
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--record', action='store_true',
                        help='reconcile findings in reconciliation_findings and commit')
    parser.add_argument('--kind', action='append',
                        help='limit to one kind (repeatable)')
    parser.add_argument('--detail', action='store_true', help='print each fact\'s detail')
    parser.add_argument('--accept', action='append', metavar='KIND:SUBJECT',
                        help='accept a finding the owner confirmed true (repeatable); a dry run unless --apply')
    parser.add_argument('--reason', default='', help='why it is accepted (with --accept)')
    # Arabic passed through PowerShell to docker on Windows arrives as «???» (the deletion reasons of 30 Jul
    # 2026 read so): the reason can come base64-encoded, Latin letters alone, as UTF-8.
    parser.add_argument('--reason-b64', default='', help='the reason, base64 of its UTF-8 (survives any shell)')
    parser.add_argument('--by', default='المالك', help='who accepts (with --accept)')
    parser.add_argument('--apply', action='store_true', help='with --accept: commit')
    args = parser.parse_args(argv)

    from app import app
    from models import db
    from services.books_invariants import CHECKS, collect_books_facts, run_books_invariants

    with app.app_context():
        if args.accept:
            return accept(args.accept, reason=reason_of(args.reason, args.reason_b64), by=args.by,
                          apply=args.apply)
        if args.record:
            result = run_books_invariants()
            db.session.commit()
            for kind, buckets in result.items():
                print(f"{kind}: " + '  '.join(f"{k}={len(v)}" for k, v in buckets.items()))
            return 0

        facts = collect_books_facts()
        kinds = args.kind or list(CHECKS)
        unknown = [k for k in kinds if k not in CHECKS]
        if unknown:
            print(f'unknown kind(s): {unknown}; known: {list(CHECKS)}', file=sys.stderr)
            return 2
        lines = []
        for kind in kinds:
            for f in facts[kind]:
                line = f'{kind}|{f.subject_key}|{f.metric}'
                if args.detail:
                    line += '|' + json.dumps(f.detail, ensure_ascii=False, sort_keys=True)
                lines.append(line)
        for line in sorted(lines):
            print(line)
        db.session.rollback()   # dry-run: nothing was written; make it explicit
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
