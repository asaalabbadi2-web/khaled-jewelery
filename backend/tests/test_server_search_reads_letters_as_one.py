"""The server's searches read letters as one (the owner, 9 Dec 2026: «هل طبق البحث بتوحيد الحرف في جميع
حقول البحث بالنظام» -- «ابدأ الثالث»).

The vouchers' search, the journals', the invoices' by party and number, the employees', the users' and
the audit log's compared what was typed with ilike: «مؤسسه» missed «مؤسسة», «احمد» missed «أحمد».
Each now filters through services/arabic_text.search_like -- its column and the text typed both read
as the screens read them. So:

1. ilike is given only a fixed text -- a literal, a type's own word («مرتجع», «sale») -- never what
   was typed: a search typed goes through search_like;
2. a voucher found by its party however its letters are written; a journal by its description.

Run:
    python -m pytest tests/test_server_search_reads_letters_as_one.py -v
"""
import pathlib
import re
import uuid
from datetime import datetime

from flask import g

from models import JournalEntry, Voucher, db

ROOT = pathlib.Path(__file__).resolve().parents[1]
# .ilike( followed by anything but a plain string literal: an f-string, a variable, a term built
_TYPED = re.compile(r"\.ilike\((?!\s*'[^'{]*'\s*\))(?!\s*\"[^\"{]*\"\s*\))")


def _sources():
    for path in ROOT.rglob('*.py'):
        rel = path.relative_to(ROOT).as_posix()
        if rel.startswith(('venv/', 'tests/', 'alembic/', 'tools/')) or '/site-packages/' in rel \
                or rel.startswith('test_'):
            continue
        yield rel, path.read_text(encoding='utf-8')


def test_ilike_is_given_only_a_fixed_text():
    found = [f'{rel}:{text.count(chr(10), 0, m.start()) + 1}' for rel, text in _sources()
             for m in _TYPED.finditer(text)]
    assert not found, 'a search typed compared as typed -- use services.arabic_text.search_like:\n' + \
        '\n'.join(found)


def _reader():
    """The accountant -- an app user of the role that reads the vouchers and the journals."""
    from auth_decorators import generate_token
    from models import AppUser
    user = AppUser(username=f'accountant-{uuid.uuid4().hex[:6]}', role='accountant', is_active=True,
                   password_hash='x')
    db.session.add(user)
    db.session.flush()
    return {'Authorization': f'Bearer {generate_token(user)}'}


def _listed(headers, path):
    from tests.test_wage_treatment_follows_the_setting import flask_app
    g.pop('current_user', None)
    r = flask_app.test_client().get(path, headers=headers)
    assert r.status_code == 200, (path, r.get_data(as_text=True)[:80])
    return r.get_json()


def test_a_voucher_found_by_its_party_however_its_letters_are_written(db_fence):
    number = f'RV-T-{uuid.uuid4().hex[:8]}'
    db.session.add(Voucher(voucher_number=number, voucher_type='receipt', date=datetime(2026, 12, 9),
                           party_name='مؤسسة أحمد للذهب', status='pending', amount_cash=10.0))   # pending: no entry yet (UNPOST-001)
    db.session.flush()
    headers = _reader()
    for typed in ('مؤسسه احمد', 'أحمد', 'مؤسسة'):
        for kind in ('all', 'party'):
            numbers = [v['voucher_number'] for v in
                       _listed(headers, f'/api/vouchers?search={typed}&search_type={kind}&per_page=100')['vouchers']]
            assert number in numbers, (typed, kind)


def test_a_journal_found_by_its_description_however_its_letters_are_written(db_fence):
    number = f'JE-T-{uuid.uuid4().hex[:8]}'
    db.session.add(JournalEntry(entry_number=number, date=datetime(2026, 12, 9), description='تسوية فرق الإيداع',
                                entry_type='عادي', is_posted=True, created_by='t'))
    db.session.flush()
    headers = _reader()
    for typed in ('تسويه فرق', 'الايداع'):
        numbers = [e['entry_number'] for e in
                   _listed(headers, f'/api/journal_entries?search={typed}&per_page=100')['journal_entries']]
        assert number in numbers, typed
