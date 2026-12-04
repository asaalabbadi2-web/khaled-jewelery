"""2026's chart as it closes, frozen for the template's laws (ADR-110 law 5).

The law «each root the code reads keeps exactly what it reads today» compares
2027's template with 2026's chart -- and CI has no production database. This
writes 2026's chart and its default roles from a database (a restored copy,
read only) into backend/templates/transition/chart-2026-snapshot.json (shipped in the image), which the law reads:

    python tools/chart/snapshot_2026.py --source postgresql:///<copy>

Each account: its number, name, type, whether it tracks weight, its parent's
and its twin's numbers, active, whether a party's or a safe's (a ledger made
for one), and how many counted lines it has. Each default role: its account's
number. A sub-ledger account (a party's, an employee's, a partner's) is kept
without its name (a person's: the law needs its number and parent). Read only: nothing is written to the source.
"""
import argparse
import json
import os
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..', '..'))
SNAPSHOT = os.path.join(ROOT, 'backend', 'templates', 'transition', 'chart-2026-snapshot.json')

ACCOUNTS_SQL = """
SELECT a.account_number, a.name, a.type, a.tracks_weight, p.account_number AS parent, m.account_number AS twin,
       a.is_active,
       (EXISTS (SELECT 1 FROM supplier s WHERE s.account_id = a.id)
        OR EXISTS (SELECT 1 FROM customer c WHERE c.account_id = a.id)
        OR EXISTS (SELECT 1 FROM employee_account e WHERE e.account_id = a.id)
        OR EXISTS (SELECT 1 FROM safe_box b WHERE b.account_id = a.id)
        OR EXISTS (SELECT 1 FROM office o WHERE o.account_category_id = a.id)) AS ledger_of_one,
       (SELECT COUNT(*) FROM journal_entry_line l JOIN journal_entry j ON j.id = l.journal_entry_id
         WHERE l.account_id = a.id AND j.is_posted AND NOT COALESCE(j.is_deleted, false)
           AND NOT COALESCE(j.is_draft, false) AND NOT COALESCE(l.is_deleted, false)) AS lines
FROM account a LEFT JOIN account p ON p.id = a.parent_id LEFT JOIN account m ON m.id = a.memo_account_id
ORDER BY a.account_number
"""

ROLES_SQL = """
SELECT m.account_type, a.account_number FROM accounting_mapping m JOIN account a ON a.id = m.account_id
WHERE m.is_active AND m.operation_type = 'افتراضي' ORDER BY m.account_type
"""


def snapshot(source_url: str) -> dict:
    from sqlalchemy import create_engine, text
    engine = create_engine(source_url, execution_options={'postgresql_readonly': True})
    with engine.connect() as conn:
        accounts = [dict(r._mapping) for r in conn.execute(text(ACCOUNTS_SQL))]
        roles = {r[0]: r[1] for r in conn.execute(text(ROLES_SQL))}
    # a sub-ledger account (a party's, an employee's, a partner's: 7 digits and more in 2026's numbering)
    # carries a person's name -- the law needs its number and parent, never the name
    for a in accounts:
        if a['ledger_of_one'] or len(a['account_number']) >= 7:
            a['name'] = None
    return {'source': 'production copy (read only)', 'accounts': accounts, 'roles': roles}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--source', required=True, help="a restored copy of 2026's database (read only)")
    ap.add_argument('--taken', required=True, help='the copy\'s moment, e.g. "production 4 Dec 2026 08:56"')
    args = ap.parse_args(argv)
    data = snapshot(args.source)
    data['source'] = args.taken
    with open(SNAPSHOT, 'w', encoding='utf-8') as fh:
        json.dump(data, fh, ensure_ascii=False, indent=1, sort_keys=True)
        fh.write('\n')
    print(f"{len(data['accounts'])} accounts, {len(data['roles'])} roles -> {SNAPSHOT}")
    return 0


if __name__ == '__main__':
    sys.exit(main())
