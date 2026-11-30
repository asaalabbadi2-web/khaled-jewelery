"""A piece registered by mistake, its coding undone -- the station's rehearsal, through the routes the
screens call, on a restored copy (ADR-087, amendment of 30 Nov 2026).

The owner's question (30 Nov 2026): «تمرين على نسخة أولًا». On a copy of production, migrated to the
code's head: a receipt's bangles coded by a seller given «إلغاء ترميز قطعة» by the owner's own screen;
a weight typed wrong, undone, and coded anew; the permission its own (a seller without it refused,
deleting items not it, the manager by his role); refused once the line's rest is closed or the piece
moved; the invoice completed after it, its pieces' wages its line's to the halala; the old number
never sold; a stock batch's piece and the batch undone as before; no entry from any undoing; the
nightly checks as they were. It writes: on a copy, never a reference nor production.

    createdb -T ref_1127 un1130
    DATABASE_URL=postgresql:///un1130 alembic upgrade head
    DATABASE_URL=postgresql:///un1130 BYPASS_AUTH_FOR_DEVELOPMENT=0 python tools/receiving/uncode_gate.py \
        --showroom 30 --custody 39 --bangles 28 --chains 51 --coder 17 --other 19 --manager 16
"""
import argparse
import os
import sys
from datetime import date, datetime

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..')))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    for name in ('showroom', 'custody', 'bangles', 'chains', 'coder', 'other', 'manager'):
        ap.add_argument(f'--{name}', type=int, required=True)
    args = ap.parse_args(argv)
    database = os.environ.get('DATABASE_URL', '').rsplit('/', 1)[-1]
    if not database or database.startswith('ref_') or 'khaled' in database or database == 'yasargold':
        raise SystemExit(f'a copy, never a reference nor production: {database or "(none)"}')
    if os.environ.get('BYPASS_AUTH_FOR_DEVELOPMENT') != '0':
        raise SystemExit('BYPASS_AUTH_FOR_DEVELOPMENT=0: a rehearsal about a permission runs with the auth on')

    from flask import g
    from app import app
    from auth_decorators import generate_token
    from models import (AppUser, Category, InvoiceItem, Item, JournalEntry, SafeBox, Settings, Supplier, User,
                        db)
    from services.pieces import line_wages, piece_held
    from tools.receiving.parity import checks

    R = []

    def check(name, ok, detail=''):
        ok = bool(ok)
        R.append((name, ok))
        print(('PASS' if ok else 'FAIL'), name, detail)

    with app.app_context():
        s = Settings.query.first(); s.receiving_from = date(2026, 1, 1); db.session.commit()
        admin = User.query.filter_by(is_admin=True, is_active=True).first()
        c = app.test_client()

        def as_(user):
            token = {'Authorization': f'Bearer {generate_token(user)}'}     # read once: the session is renewed

            def call(m, url, **kw):
                g.pop('current_user', None)
                db.session.remove()
                r = getattr(c, m)(url, headers=token, **kw)
                return r.status_code, (r.get_json() or {})
            return call

        def fresh(model, id_):
            db.session.remove()
            return db.session.get(model, id_)

        coder, other, manager = (db.session.get(AppUser, i) for i in (args.coder, args.other, args.manager))
        for u in (coder, other, manager):
            # the copy's idle sessions are old: the auth would say session_expired
            from sqlalchemy import text
            db.session.execute(text('UPDATE session_activity SET last_activity_at = localtimestamp '
                                    'WHERE user_id = :u'), {'u': u.id})
        db.session.commit()
        A, Coder, Other, Manager = as_(admin), as_(coder), as_(other), as_(manager)
        showroom, custody = db.session.get(SafeBox, args.showroom), db.session.get(SafeBox, args.custody)
        bangles, chains = db.session.get(Category, args.bangles), db.session.get(Category, args.chains)
        entries = lambda: JournalEntry.query.count()  # noqa: E731
        sup = Supplier.query.filter(Supplier.name.like('%الحبيشي%')).first() or Supplier.query.filter_by(
            is_active=True).first()
        for cat in (bangles, chains):
            st, b = A('put', f'/api/categories/{cat.id}', json={'tracking': 'piece'})
            check(f'«{cat.name}» by the piece', st == 200 and b.get('tracking') == 'piece', b.get('message', ''))
        # taken after the switch: a category by weight is not read by the pieces' checks, and the 27 Nov
        # copy's bangles hold -507.17 g under no piece on the showroom the moment they are by the piece
        before = checks()

        # the owner gives the seller «إلغاء ترميز قطعة» (and coding) from the users' screen
        st, b = Coder('post', f'/api/pieces/{0}/uncode', json={'reason': 'x'})
        check('a seller without it: refused before anything', st == 403, str(st))
        st, b = A('put', f'/api/users/{coder.id}/permissions',
                  json={'permissions': {'items.create': True, 'items.uncode': True}})
        check('the owner grants «إلغاء ترميز قطعة» from the users\' screen', st == 200, b.get('error', ''))
        coder = fresh(AppUser, args.coder)
        check('   the seller now holds it', 'items.uncode' in coder.effective_permissions())
        check('   the manager holds it by his role', 'items.uncode' in fresh(AppUser, args.manager).effective_permissions())

        # the receipt: bangles 45 g, and a second line of 10 g
        st, b = A('post', '/api/purchase-receipts', json={'supplier_id': sup.id, 'request_key': 'uncode-gate-1',
                  'lines': [{'category_id': bangles.id, 'karat': 21, 'weight': 45.0, 'supplier_weight': 45.0},
                            {'category_id': bangles.id, 'karat': 21, 'weight': 10.0, 'supplier_weight': 10.0}]})
        receipt = b['invoice']; check('receipt saved', st == 201, receipt.get('invoice_number'))
        st, b = A('get', '/api/pieces/pending')
        mine = sorted((l for l in b['lines'] if l.get('invoice_id') == receipt['id']), key=lambda l: l['weight'])
        small, line = mine[0]['line_id'], mine[1]['line_id']
        check('both lines wait at the station', [l['weight'] for l in mine] == [10.0, 45.0])

        def register(call, source_id, w, key, batch=False, **kw):
            body = {('coding_id' if batch else 'line_id'): source_id, 'weight': w, 'request_key': key, **kw}
            return call('post', '/api/pieces', json=body)

        codes = []
        for i, w in enumerate((14.37, 15.20, 1.54)):              # 1.54: 15.43 typed wrong
            st, b = register(Coder, line, w, f'ug-{i}')
            codes.append(b['piece'])
        check('the seller codes three, the third a weight typed wrong', st == 201 and b['line']['rest'] == 13.89,
              f"rest {b['line']['rest']}")
        wrong = codes[2]

        n = entries()
        st, b = Other('post', f"/api/pieces/{wrong['id']}/uncode", json={'reason': 'وزن مكتوب خطأ'})
        check('another seller, not given it: refused', st == 403, str(st))
        st, b = Coder('post', f"/api/pieces/{wrong['id']}/uncode", json={'reason': 'وزن مكتوب خطأ'})
        check('the seller undoes the wrong one', st == 200 and b['piece']['uncoded_at'], b.get('message', ''))
        check('   no entry', entries() == n, f'{n} -> {entries()}')
        check('   no longer in the stock', piece_held(wrong['id']) == 0.0)
        st, b = Coder('get', f'/api/pieces/lines/{line}')
        check('   its weight the line\'s rest again; the line counts two',
              b['line']['rest'] == 15.43 and b['line']['pieces'] == 2 and len(b['pieces']) == 2,
              f"rest {b['line']['rest']} pieces {b['line']['pieces']}")
        st, b = register(Coder, line, 15.43, 'ug-3')
        check('coded anew: a new number, nothing left', st == 201 and b['piece']['item_code'] != wrong['item_code']
              and b['line']['rest'] == 0.0, f"{wrong['item_code']} -> {b['piece']['item_code']}")
        st, b = Coder('post', f"/api/pieces/{wrong['id']}/uncode", json={'reason': 'x'})
        check('undone once', st == 400 and b.get('error') == 'piece_uncoded', b.get('error', ''))

        # the manager, by his role -- the 15.20 one, then coded anew
        st, b = Manager('post', f"/api/pieces/{codes[1]['id']}/uncode", json={'reason': 'وزن مكتوب خطأ'})
        check('the manager undoes one by his role', st == 200, b.get('message', ''))
        st, b = register(Manager, line, 15.20, 'ug-4')
        check('   and codes it anew', st == 201 and b['line']['rest'] == 0.0)

        # refused: the rest closed; the piece moved
        st, b = register(Coder, small, 9.97, 'ug-5')
        closed = b['piece']
        st, b = A('post', '/api/pieces/rest-close', json={'line_id': small, 'reason': 'فرق الميزان'})
        check('the 10 g line\'s rest closed (0.03)', st == 201, b.get('message', ''))
        st, b = Coder('post', f"/api/pieces/{closed['id']}/uncode", json={'reason': 'x'})
        check('   its piece: refused, its words', st == 400 and b.get('error') == 'piece_uncode_rest_closed',
              b.get('message', ''))
        first = codes[0]
        st, b = A('post', '/api/safe-boxes/transfer-voucher', json={'from_safe_box_id': showroom.id,
                  'to_safe_box_id': custody.id, 'weights': {'21k': first['weight']}, 'pieces': [first['item_code']]})
        check('a piece moved to a custody', st == 201, b.get('message', ''))
        st, b = Coder('post', f"/api/pieces/{first['id']}/uncode", json={'reason': 'x'})
        check('   moved: refused, its words', st == 400 and b.get('error') == 'piece_uncode_moved', b.get('message', ''))
        A('post', '/api/safe-boxes/transfer-voucher', json={'from_safe_box_id': custody.id,
          'to_safe_box_id': showroom.id, 'weights': {'21k': first['weight']}, 'pieces': [first['item_code']]})

        # the invoice completed after it: 18 a gram, the pieces' wages the line's to the halala
        payload = {'invoice_type': 'شراء', 'gold_type': 'new', 'supplier_id': sup.id,
                   'date': datetime.now().isoformat(), 'settlement_method': 'credit', 'amount_paid': 0.0,
                   'vat_applied': False, 'total': 0.0, 'total_tax': 0.0, 'wage_tax_total': 0.0, 'gold_tax_total': 0.0,
                   'gold_subtotal': 0.0, 'manufacturing_wage_cash': 990.0, 'wage_subtotal': 990.0,
                   'items': [{'name': bangles.name, 'karat': 21, 'weight': w, 'quantity': 1, 'wage_per_gram': 18.0,
                              'manufacturing_wage_per_gram': 18.0, 'wage': 18.0, 'wage_total': 18.0 * w,
                              'category_id': bangles.id} for w in (45.0, 10.0)],
                   'supplier_gold_lines': [{'karat': 21, 'weight': 55.0}]}
        st, b = A('post', f"/api/purchase-receipts/{receipt['id']}/complete", json=payload)
        check('invoice completed', st in (200, 201), b.get('error') or b.get('message') or '')
        st, b = A('get', f'/api/pieces/lines/{line}')
        wages = [p['wage'] for p in b['pieces']]
        shares = line_wages(db.session.get(InvoiceItem, line))
        check('   the three standing pieces: 810.00, the line\'s to the halala',
              round(sum(wages), 2) == shares['line'] == 810.0 and shares['rest'] == 0.0, f'{wages}')
        old = fresh(Item, wrong['id'])
        check('   the undone one takes no share', wrong['id'] not in shares['pieces'] and old.uncoded_at is not None)

        # a stock batch: its piece, then the batch, as before -- the batch the manager's
        st, b = A('post', '/api/stock-codings', json={'safe_box_id': showroom.id, 'category_id': chains.id,
                                                    'weight': 20.0})
        cid = b['line']['coding_id']
        st, b = register(Coder, cid, 11.11, 'ug-6', batch=True, wage=15.0)
        p1 = b['piece']
        st, b = register(Coder, cid, 6.5, 'ug-7', batch=True, wage=15.0)
        st, b = Coder('post', f"/api/pieces/{p1['id']}/uncode", json={'reason': 'وزن مكتوب خطأ'})
        check('a batch\'s piece undone by the seller given it', st == 200, b.get('message', ''))
        st, b = Coder('post', f'/api/stock-codings/{cid}/uncode', json={'reason': 'x'})
        check('   the batch undone: not the seller\'s (items.delete)', st == 403, str(st))
        st, b = A('post', f'/api/stock-codings/{cid}/uncode', json={'reason': 'لم يكتمل'})
        check('   the batch undone by the manager', st == 200 and b['undone'] == 1, str(b.get('undone')))
        A('put', f'/api/categories/{chains.id}', json={'tracking': 'weight'})

        check('the nightly checks: as they were', checks() == before, f'{checks()} vs {before}')
        print('\nRESULT', sum(ok for _, ok in R), 'of', len(R), 'passed')
        return 0 if all(ok for _, ok in R) else 1


if __name__ == '__main__':
    sys.exit(main())
