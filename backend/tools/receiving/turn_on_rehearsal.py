"""Receiving turned on in 2026, rehearsed through the routes the screens call, on a restored copy.

The owner, 7 Dec 2026: «تشغيله الآن في 2026» (ADR-087's amendment of that day). What turning it on
mid-year changes, each said PASS or FAIL:

- the manager's key «الاستلام من المورد قبل فاتورته» turns it on, on the server's day, with its reason;
- a supplier's new gold dated today is not posted whole (receiving_first); dated before its day it is;
- a receipt of a category by weight is saved and listed as waiting for its invoice;
- while it waits: the nightly checks as they were; the supplier owes its gold -- his weight balance and his
  statement (closing on the balance since 4 Dec) move by its weight, his cash not; receiving is not turned
  off, and 2026's close is refused, each naming it;
- the pause before the close (the owner, 7 Dec 2026: «وقف الاستلام آخر الشهر»، «24 ديسمبر»): its days
  named in the settings with a reason, today in them -- the screens told no receipt is taken, a new one
  refused naming its day; and in them:
- its invoice completed: his weight as at the receipt, his cash moved by the wage and its VAT;
- a supplier's new gold of today posted whole with its invoice, as before receiving; the pause back to 8,
  from 24 Dec;
- completed, it waits no more: turned off, and on again on its first day;
- the nightly checks as they were.

Its books against a purchase posted whole are tools/receiving/parity.py's; the pieces, R3's gate
(tools/receiving/r3_gate.py). It writes: on a copy, never a reference nor production.

    createdb -T ref_1207 turnon
    DATABASE_URL=postgresql:///turnon alembic upgrade head
    DATABASE_URL=postgresql:///turnon python tools/receiving/turn_on_rehearsal.py --supplier-id 14 --category-21 37
"""
import argparse
import os
import sys
from datetime import date, datetime, timedelta

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..')))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--supplier-id', type=int, required=True)
    ap.add_argument('--category-21', type=int, required=True, help='a category of 21 by weight')
    args = ap.parse_args(argv)
    database = os.environ.get('DATABASE_URL', '').rsplit('/', 1)[-1]
    if not database or database.startswith('ref_') or 'khaled' in database or database == 'yasargold':
        raise SystemExit(f'a copy, never a reference nor production: {database or "(none)"}')

    from flask import g
    from app import app
    from auth_decorators import generate_token
    from models import Invoice, Settings, Supplier, User, db
    from services.party_live_balances import compute_live_supplier_balances
    from services.receiving import waiting_receipts
    from services.transition_2027 import TransitionRefused, _excluded
    from tools.receiving.parity import checks, shapes

    R = []

    def check(name, ok, detail=''):
        R.append((name, ok))
        print(('PASS' if ok else 'FAIL'), name, detail)

    with app.app_context():
        admin = User.query.filter_by(is_admin=True, is_active=True).first()
        H = {'Authorization': f'Bearer {generate_token(admin)}'}
        c = app.test_client()

        def call(m, url, **kw):
            g.pop('current_user', None)
            r = getattr(c, m)(url, headers=H, **kw)
            return r.status_code, (r.get_json() or {})

        def turn(on):
            return call('put', '/api/settings', json={'receiving_on': on, 'reason': 'تمرين تشغيل الاستلام في 2026'})

        def start():
            db.session.expire_all()
            return Settings.query.first().receiving_from

        supplier = db.session.get(Supplier, args.supplier_id)

        def owed():
            """The supplier's 21k and cash by the canonical reader, and his statement's closing 21k and cash."""
            db.session.expire_all()
            live = compute_live_supplier_balances([supplier]).get(supplier.id, {})
            st, b = call('get', f'/api/suppliers/{supplier.id}/statement')
            gold = b.get('closing_balance_gold_details') or {}
            said = gold.get('21k', gold.get('21', gold.get(21, 0.0)))
            return (round(float(live.get('21k') or 0), 3), round(float(live.get('cash') or 0), 2),
                    round(float(said or 0), 3), round(float(b.get('closing_balance_cash') or 0), 2))

        before = checks()
        check('off as restored', start() is None, str(start()))

        st, b = turn(True)
        check('turned on from the settings, on the server\'s day', st == 200 and start() == date.today(),
              b.get('message') or str(start()))
        st, b = call('get', '/api/settings')
        check('   the screens are told', b.get('receiving_active') is True, str(b.get('receiving_from')))

        purchase = shapes(args.supplier_id, args.category_21, args.category_21)["the screen's: 12.5 g of 21k at 18, its wage VAT"]
        st, b = call('post', '/api/invoices', json=purchase)
        check('a purchase of new gold today is not posted whole', st == 400 and b.get('error') == 'receiving_first',
              b.get('message') or '')
        yesterday = {**purchase, 'date': (datetime.now() - timedelta(days=1)).isoformat()}
        st, b = call('post', '/api/invoices', json=yesterday)
        check('   dated before its day: posted whole, as before', st in (200, 201),
              (b.get('invoice') or {}).get('invoice_number') or b.get('message') or '')

        at_start = owed()
        st, b = call('post', '/api/purchase-receipts', json={
            'supplier_id': args.supplier_id, 'request_key': 'turn-on-1',
            'lines': [{'category_id': args.category_21, 'karat': 21, 'weight': 12.5, 'supplier_weight': 12.5}]})
        receipt = b.get('invoice') or {}
        check('a receipt of a category by weight', st == 201, receipt.get('invoice_number') or b.get('message') or '')
        st, b = call('get', '/api/purchase-receipts')
        check('   listed as waiting for its invoice', receipt.get('id') in [r['id'] for r in b.get('receipts', [])])
        check('   the one source says it', waiting_receipts(db.session.connection()) == [receipt.get('invoice_number')],
              str(waiting_receipts(db.session.connection())))

        check('   the nightly checks while it waits: as they were', checks() == before)
        received = owed()
        check('   his weight balance moves by its 12.5 g, his cash not',
              abs(abs(received[0] - at_start[0]) - 12.5) < 0.0005 and received[1] == at_start[1],
              f'21k {at_start[0]} -> {received[0]}, cash {at_start[1]} -> {received[1]}')
        check('   his statement closes on that balance', (received[2], received[3]) == (received[0], received[1]),
              f'statement 21k {received[2]} cash {received[3]}')

        st, b = turn(False)
        check('not turned off while it waits, naming it', st == 400 and b.get('error') == 'receiving_receipts_waiting'
              and receipt.get('invoice_number', '?') in b.get('message', '') and start() == date.today(),
              b.get('message') or '')
        try:
            with db.engine.connect() as conn:
                _excluded(conn)
            check("2026's close refused while it waits, naming it", False, 'not refused')
        except TransitionRefused as refused:
            check("2026's close refused while it waits, naming it", receipt.get('invoice_number', '?') in str(refused),
                  str(refused))

        # the pause before the close, today in it: 31 days, the whole of December
        st, b = call('put', '/api/settings', json={'receiving_pause_days': 31, 'reason': 'تمرين وقف الاستلام'})
        st2, shown = call('get', '/api/settings')
        check('the pause named with its reason, today in it: the screens told no receipt is taken',
              st == 200 and shown.get('receipts_taken') is False and shown.get('receiving_active') is True,
              f"from {shown.get('receiving_paused_from')}")
        st, b = call('post', '/api/purchase-receipts', json={
            'supplier_id': args.supplier_id, 'request_key': 'turn-on-paused',
            'lines': [{'category_id': args.category_21, 'karat': 21, 'weight': 3.0, 'supplier_weight': 3.0}]})
        check('   a new receipt refused, naming its day', st == 400 and b.get('error') == 'receiving_paused'
              and f'{date.today().year}-12-01' in (b.get('message') or ''), b.get('message') or '')

        st, b = call('post', f"/api/purchase-receipts/{receipt.get('id')}/complete", json=purchase)
        check('its invoice completed, in the pause', st in (200, 201), b.get('error') or b.get('message') or '')
        check('   it waits no more', waiting_receipts(db.session.connection()) == [])
        invoiced = owed()
        # his cash is the wage and its VAT; the gold's riyals are owed him in weight, said for the record only
        wage = float(purchase['wage_subtotal']) + float(purchase['wage_tax_total'])
        check('   his weight as at the receipt, his cash moved by the wage and its VAT',
              invoiced[0] == received[0] and abs(abs(invoiced[1] - received[1]) - wage) < 0.01,
              f'21k {received[0]} -> {invoiced[0]}, cash {received[1]} -> {invoiced[1]} (wage + VAT {wage})')
        check('   his statement closes on that balance', (invoiced[2], invoiced[3]) == (invoiced[0], invoiced[1]),
              f'statement 21k {invoiced[2]} cash {invoiced[3]}')
        with db.engine.connect() as conn:
            try:
                _excluded(conn)
                check("   2026's close goes on", True)
            except TransitionRefused as refused:
                check("   2026's close goes on", False, str(refused))

        st, b = call('post', '/api/invoices', json=purchase)
        posted = b.get('invoice') or b
        check("in the pause a supplier's new gold of today is posted whole with its invoice",
              st in (200, 201) and posted.get('id') is not None
              and db.session.get(Invoice, posted['id']).receiving_stage is None,
              posted.get('invoice_number') or b.get('message') or '')
        st, b = call('put', '/api/settings', json={'receiving_pause_days': 8, 'reason': 'تمرين وقف الاستلام'})
        st2, shown = call('get', '/api/settings')
        check('   the pause back to 8: from 24 Dec', st == 200
              and shown.get('receiving_paused_from') == f'{date.today().year}-12-24', str(shown.get('receiving_paused_from')))

        st, b = turn(False)
        check('turned off with none waiting', st == 200 and start() is None, b.get('message') or '')
        st, b = turn(True)
        check('   and on again', st == 200 and start() == date.today())

        check('the nightly checks: as they were', checks() == before)
        print('\nRESULT', sum(ok for _, ok in R), 'of', len(R), 'passed')
        return 0 if all(ok for _, ok in R) else 1


if __name__ == '__main__':
    sys.exit(main())
