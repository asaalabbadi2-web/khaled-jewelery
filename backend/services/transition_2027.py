"""The move to 2027's database (ADR-044 phase 4) -- TR-1a: the chart and its roles.

The owner, 12 Oct 2026: «سنة 2027 سنبدأ بصفحة بيضاء» -- a new database; 4 Dec 2026:
the system template (ADR-110) is 2027's chart, «اعتمد».

Run with the application on the 2027 database (empty: its schema, no account)
and 2026's closed database read through its own connection, never written:

- chart_rows(): the system template (templates/system/chart.json) -- each
  account and, where gold can be, its weight twin (7 + its number);
- role_rows(): the template's roles on their accounts; 2026's other mappings
  (an operation's own, or a role on a party's or a safe's account) by their
  accounts' destinations (templates/transition/2026-2027.json), what is not yet
  made returned to be mapped once the master data is in (map_carried_roles);
- build_chart_and_roles(): both written into the 2027 database, in the
  caller's transaction. The parties' accounts and the master data are TR-1b.

Both files live under backend/ -- shipped in the image the switch runs in (the
22 Oct numbering lived under docs/, which the image does not hold).
"""
from __future__ import annotations

import json
import os

BACKEND = os.path.abspath(os.path.join(os.path.dirname(__file__), '..'))
CHART = os.path.join(BACKEND, 'templates', 'system', 'chart.json')
TRANSITION = os.path.join(BACKEND, 'templates', 'transition', '2026-2027.json')
BY = 'transition_2027'
TYPES = {'1': 'Asset', '2': 'Liability', '3': 'Equity', '4': 'Revenue', '5': 'Expense'}
TWIN, WEIGHT_ONLY, CASH_ONLY = 'twin', 'weight_only', 'cash'


class TransitionRefused(ValueError):
    pass


def _load(path):
    with open(path, encoding='utf-8') as fh:
        return json.load(fh)


def translation() -> dict:
    """Our 2026 accounts' destinations (ADR-110 law 6): to, parties_under, made_under, not_carried."""
    return _load(TRANSITION)


def numbering() -> dict:
    """{2026 number: 2027 number} of the chart's accounts (a twin by the twin rule: 7 + its number)."""
    return translation()['to']


def template_accounts() -> dict:
    return {a['number']: a for a in _load(CHART)['accounts']}


def chart_rows() -> list:
    """The template's accounts as rows: each account, and its twin where gold can be."""
    from accounting.twins import twin_number
    rows = []
    for a in _load(CHART)['accounts']:
        n, parent, kind = a['number'], a['parent'], TYPES[a['number'][0]]
        if a['gold'] != WEIGHT_ONLY:
            rows.append({'account_number': n, 'name': a['name'], 'type': kind, 'transaction_type': 'cash',
                         'tracks_weight': False, 'parent_account_number': parent,
                         'memo_account_number': twin_number(n) if a['gold'] == TWIN else None})
        if a['gold'] != CASH_ONLY:
            rows.append({'account_number': twin_number(n), 'name': a['name'] + ' وزني', 'type': kind,
                         'transaction_type': 'gold', 'tracks_weight': True,
                         'parent_account_number': twin_number(parent) if parent else None,
                         'memo_account_number': n if a['gold'] == TWIN else None})
    return rows


def role_rows(mappings) -> tuple:
    """*mappings*: (operation, role, 2026 account number, active) of 2026.
    Returns ([(operation, role, 2027 number, active)] -- the template's own and
    2026's others translated --, [(operation, role, 2026 number, active)] whose
    account is a party's or a safe's: mapped once it is made)."""
    from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE as DEFAULT
    from accounting.twins import financial_number_of, twin_number
    tpl = template_accounts()
    rows, seen = [], set()
    for n, a in tpl.items():
        for role in a['roles']:
            rows.append((DEFAULT, role, n, True))
            seen.add((DEFAULT, role))
        for role in a['twin_roles']:
            rows.append((DEFAULT, role, twin_number(n), True))
            seen.add((DEFAULT, role))
    new, later = numbering(), []
    for operation, role, number, active in mappings:
        if (operation, role) in seen:
            continue
        financial = financial_number_of(number)
        cash = financial if financial in new else number
        if cash in new:
            target = new[cash] if cash == number else twin_number(new[cash])
            if new[cash] in tpl:
                rows.append((operation, role, target, bool(active)))
                continue
        later.append((operation, role, number, bool(active)))
    return rows, later


def source_mappings(source_engine) -> list:
    """2026's roles, each with its account's number -- read only."""
    from sqlalchemy import text
    with source_engine.connect() as conn:
        return [tuple(r) for r in conn.execute(text(
            'SELECT m.operation_type, m.account_type, a.account_number, m.is_active '
            'FROM accounting_mapping m JOIN account a ON a.id = m.account_id '
            'ORDER BY m.account_type, m.operation_type'))]


def build_chart_and_roles(source_engine) -> dict:
    """The 2027 chart and its roles into the (empty) 2027 database. Refuses a
    database that holds an account. The caller commits."""
    from coa_seed import seed_rows
    from models import Account, AccountingMapping, db

    if Account.query.count():
        raise TransitionRefused('قاعدة 2027 ليست فارغة: فيها حسابات')
    created = seed_rows(db, chart_rows(), created_by=BY)
    ids = {a.account_number: a.id for a in Account.query.all()}
    rows, later = role_rows(source_mappings(source_engine))
    for operation, role, number, active in rows:
        db.session.add(AccountingMapping(operation_type=operation, account_type=role,
                                         account_id=ids[number], is_active=active))
    db.session.flush()
    return {'accounts': created, 'roles': len(rows), 'later': later}


def map_carried_roles(later, accounts: '_Accounts') -> dict:
    """2026's roles on a party's or a safe's account (the main cash safe's «cash»), mapped
    on that account as carried -- after the master data; one whose account does not move is said."""
    from models import AccountingMapping, db
    mapped, unmapped = [], []
    by_number = {row.account_number: i for i, row in accounts.src.items()}
    for operation, role, number, active in later:
        old = by_number.get(number)
        new = accounts.map.get(old) if old is not None else None
        if new is None:
            unmapped.append((operation, role, number))
            continue
        db.session.add(AccountingMapping(operation_type=operation, account_type=role, account_id=new,
                                         is_active=active))
        mapped.append((operation, role, number))
    db.session.flush()
    return {'mapped': mapped, 'unmapped': unmapped}


# ── TR-1b: the parties' accounts and the master data ─────────────────────────

# What an empty database seeds as it first starts, before 2026's settings say
# not to (app.py: ensure_default_payment_types) -- replaced by 2026's rows.
SEEDED_AT_START = ('payment_type',)


# The tables carried, parents first; each one's columns that name an account,
# a 2026 account number, or a safe (whose ids are kept).
MASTER = (
    # what a category and a piece name (the owner, 27 Nov 2026): its section, its size system and its
    # sizes, its model with the photos it shows, and a piece held its chips -- carried, or 2027's first
    # foreign key refuses the categories and the pieces open without their chips
    ('item_section', {}), ('size_system', {}), ('size_system_size', {}), ('attachment', {}),
    ('branch', {}), ('payment_type', {}), ('category', {}), ('piece_model', {}), ('piece_model_size', {}),
    ('item', {}), ('piece_tag', {}),
    ('safe_box', {'account_id': 'account'}),       # a supplier names its safe (an office's deposit)
    ('customer', {'account_id': 'account', 'account_category_id': 'account'}),
    ('supplier', {'account_id': 'account', 'account_category_id': 'account', 'default_safe_box_id': 'safe'}),
    ('office', {'account_category_id': 'account'}),
    ('contribution_scheme', {}), ('contribution_component', {}),
    ('employee', {'account_id': 'account', 'gold_safe_box_id': 'safe', 'cash_safe_box_id': 'safe'}),
    ('employee_account', {'account_id': 'account'}),
    ('payment_method', {'default_safe_box_id': 'safe', 'settlement_bank_safe_box_id': 'safe',
                        'fee_expense_account_id': 'account', 'commission_vat_pending_account_id': 'account'}),
    ('leave_type', {}), ('employee_document_type', {}), ('salary_structure', {}), ('bonus_rule', {}),
    ('dimension_definition', {}), ('dimension_value', {}), ('dimension_set', {}), ('dimension_set_item', {}),
    ('inventory_costing_config', {}), ('vat_policy_period', {}),
    ('supplier_settlement_policy', {}), ('supplier_settlement_reason_limit', {}),
    ('app_user', {}), ('users', {}),
    ('settings', {'main_cash_safe_box_id': 'safe', 'main_scrap_gold_safe_box_id': 'safe',
                  'sale_gold_safe_box_id': 'safe', 'stones_display_revenue_account_id': 'account',
                  'stones_pending_account_id': 'account', 'bonus_expense_account_number': 'number',
                  'bonus_payable_account_number': 'number'}),
)


# A carried row's references to 2026's documents, which stay in its archive: cleared in 2027 (the owner,
# 27 Nov 2026) -- a piece's receipt line, its coding batch, the split it came of; a chip's print attempt.
CLEARED = frozenset({('item', 'receipt_item_id'), ('item', 'coding_id'), ('item', 'split_part_id'),
                     ('piece_tag', 'attempt_id')})


def child_number(parent_number: str, siblings, *, weight: bool) -> str:
    """The next number under *parent_number* at the template's fixed lengths
    (ADR-110 law 3, account_number_generator.TEMPLATE_CHILD_LENGTH -- the one
    rule): after its siblings' last. A weight account's level is its financial
    number's (its number without the 7). A party's level holds no child."""
    from account_number_generator import TEMPLATE_CHILD_LENGTH
    own = parent_number[1:] if weight else parent_number
    child_len = TEMPLATE_CHILD_LENGTH.get(len(own))
    if child_len is None:
        raise TransitionRefused(f'لا ابن تحت الحساب {parent_number}: ليس في ترقيم القالب مستوى تحته')
    width = child_len - len(own)
    taken = [int(n[len(parent_number):]) for n in siblings
             if n.startswith(parent_number) and len(n) == len(parent_number) + width]
    return parent_number + str(max(taken + [0]) + 1).zfill(width)


class _Accounts:
    """2026 account id -> 2027 account id (ADR-110 law 6): a chart account by
    its destination (its twin: 7 + it); a party's, a safe's, an employee's
    account made under its parent's destination -- or under the account the
    translation names for its parent's parties (parties_under), an office's
    under the offices' parent -- at the next number, with its twin; an account the code makes
    for one (a method's pending VAT) made again under its group (made_under).
    An account that does not move, named by a carried row, refuses by name."""

    def __init__(self, conn):
        from sqlalchemy import text
        self.src = {r.id: r for r in conn.execute(text(
            'SELECT id, account_number, name, type, transaction_type, tracks_weight, parent_id, memo_account_id '
            'FROM account'))}
        tr = translation()
        self.new, self.parties_under = tr['to'], tr['parties_under']
        self.made_under, self.not_carried = tr['made_under'], tr['not_carried']
        # the offices' parent: the account the template gives the role (ADR-110 §2), never a number
        self.offices_parent = next(n for n, a in template_accounts().items() if 'office_accounts_parent' in a['roles'])
        self.offices = {r[0] for r in conn.execute(text(
            'SELECT s.account_id FROM office o JOIN supplier s ON s.id = o.supplier_id '
            'WHERE s.account_id IS NOT NULL'))}
        self.map = {}
        self.created = []

    def _target(self, number):
        from models import Account
        found = Account.query.filter_by(account_number=number).first()
        if found is None:
            raise TransitionRefused(f'الحساب {number} ليس في شجرة 2027')
        return found

    def _make(self, parent, row, *, weight):
        from models import Account, db
        siblings = [a.account_number for a in Account.query.filter_by(parent_id=parent.id)]
        account = Account(account_number=child_number(parent.account_number, siblings, weight=weight),
                          name=row.name, type=row.type, transaction_type=row.transaction_type,
                          tracks_weight=bool(row.tracks_weight), parent_id=parent.id)
        db.session.add(account)
        db.session.flush()
        self.created.append((row.account_number, account.account_number, row.name))
        return account

    def _cash_twin(self, row):
        twin = self.src.get(row.memo_account_id)
        return twin if (row.tracks_weight and twin is not None and not twin.tracks_weight) else None

    def _party_parent(self, row):
        """The 2027 account a party's or a safe's account is made under."""
        from models import db, Account
        if row.id in self.offices:
            return self._target(self.offices_parent)
        parent = self.src.get(row.parent_id)
        if parent is None:
            raise TransitionRefused(f'الحساب {row.account_number} «{row.name}» بلا أب في شجرة 2026')
        cash = self._cash_twin(parent) if parent.tracks_weight else parent
        key = cash.account_number if cash is not None else None
        if key in self.parties_under:
            number = self.parties_under[key]
            from accounting.twins import twin_number
            return self._target(twin_number(number) if row.tracks_weight else number)
        return db.session.get(Account, self.id(parent.id))

    def id(self, old_id):
        from account_pair_service import link_accounts
        from models import Account, db
        if old_id is None or old_id not in self.src:
            return None
        if old_id in self.map:
            return self.map[old_id]
        row = self.src[old_id]
        number = row.account_number
        if number in self.not_carried:
            raise TransitionRefused(f'الحساب {number} «{row.name}» لا ينتقل ({self.not_carried[number]})، '
                                    'وصفٌّ ينتقل يذكره')
        if number in self.new:
            self.map[old_id] = self._target(self.new[number]).id
            return self.map[old_id]
        twin = self._cash_twin(row)
        if twin is not None and twin.account_number not in self.not_carried:
            if twin.account_number in self.new:
                from accounting.twins import twin_number
                self.map[old_id] = self._target(twin_number(self.new[twin.account_number])).id
                return self.map[old_id]
            self.id(twin.id)                          # a twin is made with its financial account
            return self.map[old_id]
        if number in self.made_under:
            account = self._make(self._target(self.made_under[number]), row, weight=False)
            self.map[old_id] = account.id
            return account.id
        parent = self._party_parent(row)
        account = self._make(parent, row, weight=bool(row.tracks_weight))
        self.map[old_id] = account.id
        memo = self.src.get(row.memo_account_id)
        if memo is not None and not row.tracks_weight and parent.memo_account_id \
                and memo.account_number not in self.not_carried:
            from accounting.twins import twin_number
            made = Account(account_number=twin_number(account.account_number), name=memo.name, type=memo.type,
                           transaction_type=memo.transaction_type, tracks_weight=True,
                           parent_id=parent.memo_account_id)
            db.session.add(made)
            db.session.flush()
            link_accounts(account, made, created_by=BY)
            self.map[memo.id] = made.id
        return account.id


def _excluded(conn) -> dict:
    """What does not move (the owner, 6 Nov 2026: «اي موظف تم ايقافه لا ينتقل»):
    the stopped employees, their accounts, structures, users and custody
    safes. A custody safe of one holding a balance refuses, by name."""
    from sqlalchemy import text
    from models import CASH_CUSTOMER_NAMES
    from services.receiving import waiting_receipts
    # a receipt waiting for its invoice stays in 2026's archive, its invoice never made in 2027
    # (receiving turned on in 2026, the owner, 7 Dec 2026)
    waiting = waiting_receipts(conn)
    if waiting:
        raise TransitionRefused(f'استلام ينتظر فاتورته: {"، ".join(waiting)} — تُستكمل فاتورته أو يُلغى قبل الإقفال')
    employees = {r.id for r in conn.execute(text('SELECT id FROM employee WHERE NOT is_active'))}
    # one walk-in customer (the owner, 6 Nov 2026: «عميل نقدي واحد + الثلاثة»):
    # the first; the others, each with an account and no balance, stay behind
    cash = sorted(r.id for r in conn.execute(text('SELECT id, name FROM customer'))
                  if ' '.join(str(r.name or '').split()) in CASH_CUSTOMER_NAMES)
    duplicates = set(cash[1:])
    owing = conn.execute(text(
        'SELECT c.customer_code FROM customer c JOIN journal_entry_line l ON l.account_id = c.account_id '
        'JOIN journal_entry j ON j.id = l.journal_entry_id WHERE c.id = ANY(:ids) '
        'AND NOT COALESCE(l.is_deleted, false) AND NOT COALESCE(j.is_deleted, false) AND j.is_posted '
        'GROUP BY c.customer_code HAVING ABS(SUM(l.cash_debit - l.cash_credit)) > 0.005'),
        {'ids': list(duplicates) or [-1]}).fetchall()
    if owing:
        raise TransitionRefused(f'عميل نقدي مكرَّر عليه رصيد: {", ".join(r[0] for r in owing)} — يُحسم قبل الإقفال')
    safes = {sid for r in conn.execute(text('SELECT gold_safe_box_id, cash_safe_box_id FROM employee '
                                            'WHERE NOT is_active')) for sid in r if sid}
    held = conn.execute(text(
        'SELECT s.name, SUM(l.cash_debit - l.cash_credit), SUM(l.debit_18k - l.credit_18k), '
        'SUM(l.debit_21k - l.credit_21k), SUM(l.debit_22k - l.credit_22k), SUM(l.debit_24k - l.credit_24k) '
        'FROM safe_box s JOIN journal_entry_line l ON l.account_id = s.account_id '
        'JOIN journal_entry j ON j.id = l.journal_entry_id '
        'WHERE s.id = ANY(:ids) AND NOT COALESCE(l.is_deleted, false) AND NOT COALESCE(j.is_deleted, false) '
        'AND j.is_posted GROUP BY s.name'), {'ids': list(safes) or [-1]}).fetchall()
    for name, *amounts in held:
        if any(abs(float(a or 0)) > 0.0005 for a in amounts):
            raise TransitionRefused(f'عهدة «{name}» لموظف موقوف فيها رصيد: يُحسم قبل الإقفال')
    # the photos the models show go with them; every other attachment is a 2026 document's
    attachments = {a for r in conn.execute(text('SELECT photo_id, thumbnail_id FROM piece_model')) for a in r if a}
    return {'employees': employees, 'safes': safes, 'customers': duplicates, 'items': _items_held(conn),
            'attachments': attachments}


def _items_held(conn) -> set:
    """The items the stock holds at the close: their allocations on posted
    lines add to more than nothing (the owner, 8 Nov 2026). The rest -- a piece
    sold, a purchase lot given back to its category (services/repair/lot_items),
    a catalogue product «سبايك ذهب عيار 24» stands for -- stay in 2026's archive."""
    from sqlalchemy import text
    return {r[0] for r in conn.execute(text(
        'SELECT a.item_id FROM stock_line_allocation a '
        'JOIN journal_entry_line l ON l.id = a.journal_entry_line_id '
        'JOIN journal_entry j ON j.id = l.journal_entry_id '
        'WHERE a.item_id IS NOT NULL AND NOT COALESCE(l.is_deleted, false) '
        'AND NOT COALESCE(j.is_deleted, false) AND j.is_posted '
        'GROUP BY a.item_id HAVING ABS(SUM(a.grams)) > 0.0005'))}


def _as_column(column, value):
    """A JSON value the 2026 database returns as a dict or list, written as
    the 2027 column holds it -- text, unless the column is JSON."""
    from sqlalchemy import JSON
    if isinstance(value, (dict, list)) and not isinstance(column.type, JSON):
        return json.dumps(value, ensure_ascii=False)
    return value


def _skip(table, row, ex) -> bool:
    if table == 'employee':
        return row['id'] in ex['employees']
    if table == 'customer':
        return row['id'] in ex['customers']
    if table in ('employee_account', 'salary_structure', 'app_user'):
        return row.get('employee_id') in ex['employees']
    if table == 'safe_box':
        return row['id'] in ex['safes']
    if table == 'item':
        return row['id'] not in ex['items']
    if table == 'piece_tag':                  # a piece's chips go with it: a piece held, its tags
        return row['item_id'] not in ex['items']
    if table == 'attachment':
        return row['id'] not in ex['attachments']
    return False


def opening_settings(row: dict, *, opens_on) -> dict:
    """2026's settings as 2027 opens with them: the gold's cost from its first
    day (ADR-042), receiving from its first day (ADR-087), no boot seeding."""
    return {**row, 'gold_cost_from': opens_on, 'receiving_from': opens_on,
            'wage_pools_from': opens_on, 'disable_startup_bootstrap': True,
            'chart_numbering': 'template'}      # built from the system template (ADR-110 law 3)


def carry_master_data(source_engine, *, opens_on, accounts: '_Accounts | None' = None) -> dict:
    """The master data into the 2027 database, after its chart and roles:
    each row with its id, its accounts in 2027's, what does not move left
    out. *opens_on*: 2027's first day -- the gold's cost from it (ADR-042)."""
    from sqlalchemy import text
    from models import db

    new = numbering()
    carried, skipped = {}, {}
    with source_engine.connect() as conn:
        accounts = accounts if accounts is not None else _Accounts(conn)     # shared with the opening (TR-4c)
        ex = _excluded(conn)
        # parents first, by the model's own dependencies (a supplier names its
        # safe, an employee his bonus rule)
        order = [t.name for t in db.metadata.sorted_tables]
        for table, columns in sorted(MASTER, key=lambda tc: order.index(tc[0])):
            target = db.metadata.tables[table]
            present = db.session.execute(text(f'SELECT COUNT(*) FROM {table}')).scalar()
            if present and table in SEEDED_AT_START:
                db.session.execute(target.delete())      # the boot's defaults give way to 2026's own
            elif present:
                raise TransitionRefused(f'جدول {table} في قاعدة 2027 ليس فارغًا')
            rows = [dict(r._mapping) for r in conn.execute(text(f'SELECT * FROM {table} ORDER BY 1'))]
            out = []
            for row in rows:
                if _skip(table, row, ex):
                    skipped[table] = skipped.get(table, 0) + 1
                    continue
                for column, kind in columns.items():
                    value = row.get(column)
                    if value is None:
                        continue
                    if kind == 'account':
                        row[column] = accounts.id(value)
                    elif kind == 'number':
                        row[column] = new.get(str(value))
                    elif kind == 'safe' and value in ex['safes']:
                        row[column] = None
                for cleared_table, column in CLEARED:
                    if cleared_table == table and column in row:
                        row[column] = None
                if table == 'settings':
                    row = opening_settings(row, opens_on=opens_on)
                out.append({k: _as_column(target.c[k], v) for k, v in row.items() if k in target.c})
            if out:
                db.session.execute(target.insert(), out)
            carried[table] = len(out)
        db.session.flush()
        for table, _ in MASTER:           # the next id after the carried ones
            if carried.get(table):
                db.session.execute(text(
                    f"SELECT setval(pg_get_serial_sequence('{table}', 'id'), (SELECT MAX(id) FROM {table}))"))
    return {'carried': carried, 'skipped': skipped, 'accounts_made': accounts.created}


def carry_waiting(source_engine, *, year: int) -> dict:
    """TR-3: the year's approved opening into its database -- the count day's
    closing price and the riyals waiting then, from which the year's queue
    starts (services/weight_position.opening_lot). An opening not approved
    does not open a year."""
    from sqlalchemy import text
    from models import OpeningApproval, db

    with source_engine.connect() as conn:
        row = conn.execute(text('SELECT * FROM opening_approval WHERE year = :y'), {'y': year}).mappings().first()
    if row is None or not row['closing_price']:
        raise TransitionRefused(f'افتتاح {year} لم يُعتمد في قاعدة {year - 1}: لا يُنقل ما لم يعتمده المالك')
    if db.session.get(OpeningApproval, year) is not None:
        raise TransitionRefused(f'افتتاح {year} في القاعدة الجديدة من قبل')
    db.session.add(OpeningApproval(**{k: row[k] for k in ('year', 'approved_by', 'approved_at', 'count_day',
                                                          'closing_price', 'waiting_cash', 'to_gold_cash')}))
    db.session.flush()
    return {'count_day': row['count_day'], 'closing_price': row['closing_price'],
            'waiting_cash': row['waiting_cash'], 'to_gold_cash': row['to_gold_cash']}


# ── TR-4c: 2027's opening entries from 2026's closing (ADR-044 decision 2) ──

CARRY, FOLD, MIRROR, REFUSE = 'carry', 'fold', 'mirror', 'refuse'
COLUMNS = ('cash', '18', '21', '22', '24')
OPENING = 'opening'
POOLS_SECTION = 'مخزنا الذهب: المشغول والكسر'


def place(row, *, template: set, carried: set, mirrors: set) -> str:
    """Where a 2026 account's closing balance goes in 2027: its own account
    (CARRY), retained earnings (FOLD -- an income or expense; an equity
    account 2027 left out, the owner, 6 Nov: 370 «يُترك»), or nowhere -- a
    customer's gold mirror (MIRROR, CUSTGOLD-001: moved to the cost of sales
    before 1 January) or an asset or liability with no place (REFUSE)."""
    if row.id in mirrors:
        return MIRROR
    if row.type in ('Revenue', 'Expense'):
        return FOLD
    if row.account_number in template or row.id in carried:
        return CARRY
    if row.type == 'Equity':
        return FOLD
    return REFUSE


def plan_opening(balances: dict, src: dict, *, template: set, carried: set, mirrors: set, target, retained: tuple,
                 section_of, is_group=None, reasons: dict = None) -> dict:
    """The opening entries -- pure. *balances*: {2026 id: {'cash', '18'..'24'}}
    at the close; *target*: 2026 id -> 2027 id; *retained*: 2027's (32, 732);
    *section_of*: 2027 id -> its group. One entry a group, each balanced on
    32 (riyals) and 732 (each karat). Refuses, by name, what has no place --
    an account that does not move with its *reasons*, and a balance whose
    2027 account is a group (*is_group*, ADR-110 law 6: ADR-095 refuses a line
    on it); says, by figure, a karat the books do not balance in."""
    from collections import defaultdict
    cash_32, weight_732 = retained
    refused, folded = [], defaultdict(float)
    groups = defaultdict(lambda: defaultdict(lambda: defaultdict(float)))
    books = defaultdict(float)
    for old, held in balances.items():
        held = {k: float(held.get(k, 0.0) or 0.0) for k in COLUMNS}
        if all(abs(v) < (0.005 if k == 'cash' else 0.0005) for k, v in held.items()):
            continue
        for k, v in held.items():
            books[k] += v
        row = src[old]
        where = place(row, template=template, carried=carried, mirrors=mirrors)
        if where in (MIRROR, REFUSE):
            why = (reasons or {}).get(row.account_number)
            refused.append(f'{row.account_number} «{row.name}»'
                           + (' — ذهب عميل: يُنقل إلى تكلفة المبيعات قبل 1 يناير (CUSTGOLD-001)' if where == MIRROR
                              else f' — لا ينتقل ({why}) وعليه رصيد' if why
                              else ' — أصل أو التزام بلا مكان في 2027'))
            continue
        new = target(old) if where == CARRY else None
        if new is not None and is_group is not None and is_group(new):
            refused.append(f'{row.account_number} «{row.name}» — رصيده الخاص يصل إلى مجموعة في 2027: يُوزَّع على '
                           'أطرافه أو يُنقل قبل الإقفال (ADR-110 ق6، ADR-095)')
            continue
        if where == FOLD or new in retained:
            for k, v in held.items():
                folded[k] += v
            continue
        for k, v in held.items():
            groups[section_of(new)][new][k] += v
    if refused:
        raise TransitionRefused('أرصدة لا مكان لها في افتتاح 2027: ' + '؛ '.join(sorted(refused)))
    if abs(books['cash']) >= 0.005:
        raise TransitionRefused(f'دفاتر الإقفال غير متوازنة نقدًا: {books["cash"]:,.2f}')

    entries, opened = [], defaultdict(lambda: defaultdict(float))
    for section in sorted(groups):
        lines = []
        rest = defaultdict(float)
        for account_id, held in sorted(groups[section].items()):
            line = {'account_id': account_id, **{k: round(v, 2 if k == 'cash' else 3)
                                                 for k, v in held.items() if abs(v) >= 1e-9}}
            lines.append(line)
            for k in COLUMNS:          # the rest of the lines as they open, rounded -- not of the books
                rest[k] -= line.get(k, 0.0)
        if abs(rest['cash']) >= 0.005:
            lines.append({'account_id': cash_32, 'cash': round(rest['cash'], 2)})
        grams = {k: round(rest[k], 3) for k in COLUMNS[1:] if abs(rest[k]) >= 0.0005}
        if grams:
            lines.append({'account_id': weight_732, **grams})
        for line in lines:
            for k in COLUMNS:
                if k in line:
                    opened[line['account_id']][k] += line[k]
        entries.append({'section': section, 'lines': lines})
    return {
        'entries': entries,
        'opened': {i: {k: round(v, 2 if k == 'cash' else 3) for k, v in held.items() if abs(v) >= 1e-9}
                   for i, held in opened.items()},
        'retained': {k: round(v, 2 if k == 'cash' else 3) for k, v in folded.items() if abs(v) >= 1e-9},
        # the books' karats -- 2026 balanced in the main karat, not karat by karat (22 Oct 2026); 732 took them
        'karat_imbalance': {k: round(books[k], 3) for k in COLUMNS[1:] if abs(books[k]) >= 0.0005},
    }


_CLOSING_BALANCES = """
    SELECT l.account_id, COALESCE(SUM(l.cash_debit - l.cash_credit), 0),
           COALESCE(SUM(l.debit_18k - l.credit_18k), 0), COALESCE(SUM(l.debit_21k - l.credit_21k), 0),
           COALESCE(SUM(l.debit_22k - l.credit_22k), 0), COALESCE(SUM(l.debit_24k - l.credit_24k), 0)
    FROM journal_entry_line l JOIN journal_entry e ON e.id = l.journal_entry_id
    WHERE NOT e.is_deleted AND NOT l.is_deleted AND e.is_posted AND NOT e.is_draft AND e.date < :until
    GROUP BY l.account_id"""

_CLOSING_ALLOCATIONS = """
    SELECT l.account_id, a.karat, a.category_id, a.item_id, SUM(a.grams)
    FROM stock_line_allocation a JOIN journal_entry_line l ON l.id = a.journal_entry_line_id
         JOIN journal_entry e ON e.id = l.journal_entry_id
    WHERE NOT e.is_deleted AND NOT l.is_deleted AND e.is_posted AND NOT e.is_draft AND e.date < :until
    GROUP BY l.account_id, a.karat, a.category_id, a.item_id"""


def _section_of(account_id) -> str:
    """A 2027 account's group: the level-2 ancestor of its financial account
    (a weight account by its pair) -- by the tree, not by its number."""
    from models import Account, db
    account = db.session.get(Account, account_id)
    if account.tracks_weight and account.memo_account_id:
        account = db.session.get(Account, account.memo_account_id) or account
    chain = [account]
    while chain[-1].parent_id:
        chain.append(db.session.get(Account, chain[-1].parent_id))
    return chain[-2].name if len(chain) >= 2 else chain[-1].name


def write_opening(source_engine, *, year: int, accounts: _Accounts, by: str, now) -> dict:
    """TR-4c: 2027's opening entries -- 2026's closing after its count, its
    differences and its valuation (TR-4a, TR-4b), as it is: one entry a
    group on the year's first moment, balanced on 32 / 732; the stock safes'
    categories and pieces with them (ADR-045). Then each account is read
    back against its closing; a difference refuses."""
    from collections import defaultdict
    from datetime import datetime
    from sqlalchemy import text

    from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE, require_account
    from models import Account, JournalEntryLine, db
    from pricing.karat_service import convert_to_main_karat
    from services.repair.entries import write_entry
    from services.stock_ledger import _stock_safe_ids_by_account, allocate

    until = datetime(year, 1, 1)
    with source_engine.connect() as conn:
        balances = {r[0]: dict(zip(COLUMNS, map(float, r[1:])))
                    for r in conn.execute(text(_CLOSING_BALANCES), {'until': until})}
        allocated = list(conn.execute(text(_CLOSING_ALLOCATIONS), {'until': until}))
        root = conn.execute(text(
            "SELECT a.memo_account_id FROM accounting_mapping m JOIN account a ON a.id = m.account_id "
            "WHERE m.account_type = 'customer_receivables_root' AND m.is_active ORDER BY m.id LIMIT 1")).scalar()
    children = defaultdict(set)
    for row in accounts.src.values():
        children[row.parent_id].add(row.id)
    mirrors, todo = set(), [root] if root else []
    while todo:                                     # the customers' weight twins: CUSTGOLD-001's mirror
        i = todo.pop()
        mirrors.add(i)
        todo.extend(children.get(i, ()))

    cash_32 = require_account(DEFAULT_MAPPING_OPERATION_TYPE, 'opening_balance_equity')
    weight_732 = db.session.get(Account, cash_32).memo_account_id
    if not weight_732:
        raise TransitionRefused('الأرباح المحتجزة (32) بلا توأم وزني في شجرة 2027')
    # both pools' gold and their value in one entry -- ADR-044: «الذهب في كل خزينة بالعيار بقيمة
    # متوسط الافتتاح»; a pool's grams without its value is GOLD_MOVED_UNVALUED (the 5 Nov rehearsal)
    from services.gold_cost import pool_accounts
    pools = pool_accounts()
    pooled = pools['worked'] | pools['scrap'] | pools['worked_value'] | pools['scrap_value']
    # ADR-110 law 6: no balance lands on a group -- but the one named exception, the scrap stock's
    # twin (SCRAP-TWIN-GROUP-1): its own weight and the scrap safes under it, as in 2026
    scrap_twin = db.session.get(Account, require_account(DEFAULT_MAPPING_OPERATION_TYPE, 'gold_inventory_scrap'))
    excepted = {scrap_twin.memo_account_id} - {None}

    def is_group(account_id):
        return account_id not in excepted and Account.query.filter_by(parent_id=account_id).first() is not None

    plan = plan_opening(balances, accounts.src, template=set(accounts.new), carried=set(accounts.map),
                        mirrors=mirrors, target=accounts.id, retained=(cash_32, weight_732),
                        section_of=lambda i: POOLS_SECTION if i in pooled else _section_of(i),
                        is_group=is_group, reasons=accounts.not_carried)

    # each stock safe's (karat) -> [(category, item, grams)] at the close, in 2027's accounts
    stock = _stock_safe_ids_by_account()
    parts = defaultdict(list)
    for old, karat, category_id, item_id, grams in allocated:
        new = accounts.map.get(old)
        if new in stock and abs(float(grams or 0)) > 1e-6:
            parts[(new, int(karat))].append((category_id, item_id, float(grams)))

    def spec(account_id, column, amount, description):
        if column == 'cash':
            return {'account_id': account_id, 'description': description,
                    **({'cash_debit': amount} if amount > 0 else {'cash_credit': -amount})}
        main = round(convert_to_main_karat(abs(amount), int(column)), 6)
        return {'account_id': account_id, 'description': description,
                **({f'debit_{column}k': amount, 'debit_weight': main} if amount > 0
                   else {f'credit_{column}k': -amount, 'credit_weight': main})}

    written = []
    for entry in plan['entries']:
        description = f'افتتاح {year} — {entry["section"]} (ADR-044)'
        specs, to_allocate = [], []
        for line in entry['lines']:
            for column in COLUMNS:
                amount = line.get(column, 0.0)
                if column == 'cash' or (line['account_id'], int(column)) not in parts:
                    if abs(amount) >= (0.005 if column == 'cash' else 0.0005):
                        specs.append(spec(line['account_id'], column, amount, description))
                    continue
                # a stock safe: what its categories hold over, and short, each its own line (the allocation law)
                held = parts[(line['account_id'], int(column))]
                over = sum(g for *_, g in held if g > 0)
                short = sum(g for *_, g in held if g < 0)
                rest = amount - over - short                      # unclassified
                for total, sign in ((over + max(rest, 0.0), 1), (short + min(rest, 0.0), -1)):
                    if abs(total) >= 0.0005:
                        specs.append(spec(line['account_id'], column, round(total, 3), description))
                        to_allocate.append((line['account_id'], int(column), sign,
                                            [(c, i, g) for c, i, g in held if g * sign > 0]))
        made = write_entry(date=until, description=description, reference_type=OPENING, reference_id=year,
                           lines=specs, by=by, now=now, prefix='JE', safe_rows=True)
        lines = JournalEntryLine.query.filter_by(journal_entry_id=made.id).all()
        for account_id, karat, sign, held in to_allocate:
            column = f'debit_{karat}k' if sign > 0 else f'credit_{karat}k'
            line = next(l for l in lines if l.account_id == account_id and float(getattr(l, column) or 0) > 0)
            for category_id, item_id, grams in held:
                allocate(line, karat, category_id, round(grams, 3), now=now, item_id=item_id, by=by)
        written.append(made.entry_number)

    # read back: each account opened on its closing (ADR-044's law)
    q = (db.session.query(JournalEntryLine.account_id,
                          db.func.sum(JournalEntryLine.cash_debit - JournalEntryLine.cash_credit),
                          *[db.func.sum(getattr(JournalEntryLine, f'debit_{k}k') - getattr(JournalEntryLine, f'credit_{k}k'))
                            for k in COLUMNS[1:]])
         .filter(JournalEntryLine.account_id.in_(list(plan['opened']) or [-1]))
         .group_by(JournalEntryLine.account_id))
    apart = []
    for account_id, *sums in q:
        got = dict(zip(COLUMNS, (float(v or 0) for v in sums)))
        want = plan['opened'].get(account_id, {})
        for k in COLUMNS:
            if abs(got[k] - want.get(k, 0.0)) > (0.005 if k == 'cash' else 0.0005):
                apart.append((account_id, k, want.get(k, 0.0), got[k]))
    if apart:
        raise TransitionRefused(f'الافتتاح لا يساوي الإقفال في {len(apart)} موضعًا: {apart[:5]}')
    return {'entries': written, 'accounts': len(plan['opened']), 'retained': plan['retained'],
            'karat_imbalance': plan['karat_imbalance'],
            'categories': sum(len(v) for v in parts.values())}
