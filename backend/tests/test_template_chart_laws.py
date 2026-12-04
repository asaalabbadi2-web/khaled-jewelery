"""The system template's chart holds its laws (ADR-110; the owner, 4 Dec 2026: «اعتمد»).

templates/system/chart.json is the product's chart and 2027's;
templates/transition/2026-2027.json our 2026 accounts' destinations; both
written by tools/chart/template_2027.py. 2026's chart is frozen beside them
(templates/transition/chart-2026-snapshot.json, production 4 Dec 2026).

- law 1: every role 2026 maps, and every required one, sits once, on an account
  of its placement (accounting/role_registry.Role.placement), a weight role on
  a twin;
- law 2: no weight twin where no gold can be;
- law 3: lengths 1/2/3/5 (a party's 10), a child's number beginning with its parent's;
- law 5: each root the code reads receives exactly what it read in 2026 --
  nothing crosses a root, an addition is named;
- law 6: every 2026 account has a destination or a reason it does not move
  (and a balance on one at the close refuses the move: services/transition_2027).

Run:
    python -m pytest tests/test_template_chart_laws.py -v
"""
import json
import os

import pytest

from accounting.role_registry import PARENT, POSTED, ROLES, ROOT, WEIGHT
from tools.chart.template_2027 import CHART, TRANSITION, chart, transition

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SNAPSHOT = os.path.join(HERE, 'templates', 'transition', 'chart-2026-snapshot.json')
LEVELS = (1, 2, 3, 5)
# where no gold can be: cash and banks (ADR-091), payment methods under collection, stock other than gold, taxes receivable,
# prepaid, taxes and zakat payable, the employees' payables, accrued expenses,
# sundry creditors, expense vendors (ADR-110 §1)
NO_GOLD = ('111', '113', '11606', '117', '118', '22', '23', '24', '25', '26')


def _load(path):
    with open(path, encoding='utf-8') as fh:
        return json.load(fh)


@pytest.fixture(scope='module')
def tpl():
    c = _load(CHART)
    return {a['number']: a for a in c['accounts']}


@pytest.fixture(scope='module')
def tr():
    return _load(TRANSITION)


@pytest.fixture(scope='module')
def old():
    s = _load(SNAPSHOT)
    return {a['account_number']: a for a in s['accounts']}, s['roles']


def _under(accounts, root, parent_key):
    """*root* and every account below it."""
    kids = {}
    for n, a in accounts.items():
        kids.setdefault(a[parent_key], []).append(n)
    out, todo = set(), [root]
    while todo:
        n = todo.pop()
        out.add(n)
        todo.extend(kids.get(n, []))
    return out


def test_the_files_are_their_generators():
    assert _load(CHART) == json.loads(json.dumps(chart(), ensure_ascii=False))
    assert _load(TRANSITION) == json.loads(json.dumps(transition(), ensure_ascii=False))


# ── law 3 ─────────────────────────────────────────────────────────────────────

def test_law3_fixed_lengths_and_a_child_begins_with_its_parent(tpl):
    for n, a in tpl.items():
        assert len(n) in LEVELS, n
        assert n.isdigit() and not n.startswith('7'), n
        if a['parent']:
            p = a['parent']
            assert n.startswith(p), (p, n)
            assert LEVELS.index(len(n)) == LEVELS.index(len(p)) + 1, (p, n)
        else:
            assert len(n) == 1, n
    assert _load(CHART)['party_digits'] == 5, "a party's account: its parent's 5 digits + 5"


# ── law 1 ─────────────────────────────────────────────────────────────────────

def _placed(tpl):
    out = {}
    for n, a in tpl.items():
        for r in a['roles']:
            assert r not in out, f'{r} on two accounts'
            out[r] = (n, 'cash')
        for r in a['twin_roles']:
            assert r not in out, f'{r} on two accounts'
            out[r] = (n, 'twin')
    return out


def test_law1_every_role_2026_maps_sits_in_the_template(tpl, old):
    """A role 2026 maps on a party's or a safe's own account («cash»: the main cash safe)
    is that account's, carried with it -- not the template's."""
    accounts, roles_2026 = old
    placed = _placed(tpl)
    missing = sorted(r for r, n in roles_2026.items() if r in ROLES and not ROLES[r].retired and r not in placed
                     and not (accounts[n]['ledger_of_one'] or len(n) >= 7))
    assert not missing


def test_law1_every_required_role_sits_in_the_template(tpl):
    from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE, REQUIRED_ROLES
    placed = _placed(tpl)
    missing = sorted({r for op, r in REQUIRED_ROLES if op == DEFAULT_MAPPING_OPERATION_TYPE} - set(placed))
    assert not missing


def _party_parents(accounts, tr):
    """(2027 account, 'cash' | 'twin') 2026's parties and safes land under."""
    out = set()
    for n, a in accounts.items():
        d = _destination(n, accounts, tr)
        if d and d.endswith(':party'):
            base = d.split(':')[0]
            out.add((base[1:], 'twin') if base.startswith('7') else (base, 'cash'))
    return out


# The one account that is a group and posted on at once, named by its role (the owner, 4 Dec 2026:
# «موافق على الاستثناء (أ)»): the scrap stock's twin -- its own weight lines (57 on 71310 in 2026, the
# last on 1 Oct) and the scrap safes under it, both read by the gold cost (services/gold_cost.py:99)
# and the stock report (routes/reports.py:1755). Known Gaps SCRAP-TWIN-GROUP-1: its terminal fix.
POSTED_GROUP_EXCEPTIONS = {('gold_inventory_scrap', 'twin')}


def test_law1_each_role_on_an_account_of_its_placement(tpl, old, tr):
    accounts, roles_2026 = old
    by_role = {(n, 'cash') for n, a in tpl.items() if any(ROLES[r].placement == PARENT for r in a['roles'] if r in ROLES)}
    by_role |= {(n, 'twin') for n, a in tpl.items()
                if any(ROLES[r].placement == PARENT for r in a['twin_roles'] if r in ROLES)}
    landed = _party_parents(accounts, tr)                  # whatever its role: parties land under it
    for role, (n, side) in _placed(tpl).items():
        assert role in ROLES and not ROLES[role].retired, f'{role}: not a live role of the registry'
        r, a = ROLES[role], tpl[n]
        assert (side == 'twin') == (r.kind == WEIGHT), f'{role}: a weight role sits on a twin'
        if side == 'twin':
            assert a['gold'] != 'cash', f'{role}: on the twin of {n}, which has none'
        if r.placement == ROOT:
            # a group of the template, or a parties' parent (its parties make it one)
            assert a['group'] or (len(n) == 5 and ((n, side) in landed or (n, side) in by_role)), \
                f'{role} (root) on {n}, a leaf'
        elif r.placement == PARENT:
            # a parent of parties (5 digits, its parties below it) or of accounts made
            # under it (a group: the VAT settlement's, the non-recoverable VAT's)
            assert len(n) == 5 or a['group'], f'{role} (a parent) on {n}: neither a group nor a parties\' parent'
        else:
            assert r.placement == POSTED
            assert not a['group'] and (n, side) not in by_role and (n, side) not in landed and len(n) == 5, \
                f'{role} (posted) on {n}: a line is written on it, so it is a leaf'
            twin_2026 = accounts.get(roles_2026.get(role), {}).get('twin')
            twin_posted = side == 'cash' and bool(twin_2026 and accounts[twin_2026]['lines'])
            if twin_posted and ((n, 'twin') in landed or (n, 'twin') in by_role):
                assert (role, 'twin') in POSTED_GROUP_EXCEPTIONS or (r.needs_twin is False and side == 'cash'
                                                                     and a['gold'] == 'cash'), \
                    f'{role} on {n}: its twin is posted on and parties land under it'


# ── law 2 ─────────────────────────────────────────────────────────────────────

def test_law2_no_weight_twin_where_no_gold_can_be(tpl):
    wrong = sorted(n for n, a in tpl.items() if a['gold'] != 'cash' and n.startswith(NO_GOLD))
    assert not wrong


def test_law2_a_group_with_a_twin_below_has_its_own(tpl):
    for n, a in tpl.items():
        if a['gold'] != 'cash' and a['parent']:
            assert tpl[a['parent']]['gold'] != 'cash', f'{n} has a twin, its parent {a["parent"]} none'


# ── law 6 (static): every 2026 account has a destination or a reason ─────────

def _destination(number, accounts, tr):
    """2026 *number*'s 2027 account ('-' when it does not move, None when nothing says)."""
    a = accounts[number]
    if number in tr['to']:
        return tr['to'][number]
    if number in tr.get('made_under', {}):
        return tr['made_under'][number] + ':made'
    if number in tr['not_carried']:
        return '-'
    if a['tracks_weight'] and a['twin'] and a['twin'] in accounts:
        d = _destination(a['twin'], accounts, tr)
        if d != '-' or not a['ledger_of_one']:
            return d if d in (None, '-') else '7' + d
        # a safe's weight account whose cash side does not move: the safe moves by it, a party
    if a['ledger_of_one'] or len(number) >= 7:
        p = a['parent']
        if p in tr['parties_under']:
            return tr['parties_under'][p] + ':party'
        d = _destination(p, accounts, tr) if p else None
        return d if d in (None, '-') else d + ':party'
    return None


def test_law6_every_2026_account_has_a_destination_or_a_reason(old, tr):
    accounts, _ = old
    unsaid = sorted(n for n in accounts if _destination(n, accounts, tr) is None)
    assert not unsaid


def test_law6_a_weight_account_with_lines_lands_on_a_twin(old, tr, tpl):
    accounts, _ = old
    lost = []
    for n, a in accounts.items():
        if a['tracks_weight'] and a['lines']:
            d = _destination(n, accounts, tr)
            if d is None or (d == '-' and n not in tr['not_carried']):
                lost.append(n)
            else:
                base = d.split(':')[0]
                if base.startswith('7') and base[1:] in tpl and tpl[base[1:]]['gold'] == 'cash':
                    lost.append(n)
    assert not lost, f'weight lines with no twin to land on: {lost}'


def test_law6_a_party_lands_under_a_five_digit_parent(old, tr):
    accounts, _ = old
    bad = sorted(n for n, a in accounts.items() if (a['ledger_of_one'] or len(n) >= 7)
                 and (_destination(n, accounts, tr) or '').endswith(':party')
                 and len(_destination(n, accounts, tr).split(':')[0].lstrip('7')) != 5)
    assert not bad


def test_law6_an_account_made_again_lands_under_a_three_digit_group(old, tr, tpl):
    for n, parent in tr['made_under'].items():
        assert len(parent) == 3 and tpl[parent]['group'], (n, parent)


# ── law 5: every reader of the code receives exactly what it read in 2026 ────

# Each place the code reads all under an account, by the account's role: the role and what is read --
# the account itself and all below it, its twin's, or its parent's. A reader added to the code (a new
# subtree_ids call) fails test_law5_the_readers_are_all_listed until it is listed here.
READERS = sorted({(k, 'self') for k, r in ROLES.items() if not r.retired and r.placement == ROOT}
                 | {(k, 'twin') for k, r in ROLES.items() if not r.retired and r.placement == ROOT and r.needs_twin}
                 | {
    ('cash_root', 'parent'),                         # services/reports/cash_flow.py: «النقدية والبنوك»
    ('gold_inventory_new', 'self'), ('gold_inventory_scrap', 'self'),          # services/gold_cost.py own()
    ('purchases_gold_scrap', 'self'), ('manufacturing_wage', 'self'),         # services/gold_cost.py own()
    ('gold_cost_of_sales', 'self'), ('gold_exchange_difference', 'self'),      # services/gold_cost.py
    ('gold_with_parties', 'self'), ('gold_cost_of_sales_weight', 'self'),      # services/gold_cost.py
    ('sales_returns', 'twin'),                                                # services/gold_cost.py twin()
    ('gold_inventory_scrap', 'twin'),                # routes/reports.py: the scrap safes' weight
    ('employee_personal_parent', 'self'),            # services/weight_position.py
    ('salary_expense', 'parent'),                    # services/reports/payroll.py
    ('employee_bonus_payable_parent', 'self'),       # services/reports/bonus_payables.py
    ('customer_accounts_parent', 'self'),            # services/opening_figures.py PARTY_ROLES
})

# subtree reads per file, as the readers above were listed (4 Dec 2026)
SUBTREE_CALLS = {
    'routes/customers.py': 1, 'routes/reports.py': 3, 'routes/suppliers.py': 2, 'routes/system.py': 1,
    'services/expense_vat.py': 1, 'services/gold_cost.py': 12, 'services/gram_profit_accounts.py': 6,
    'services/income_accounts.py': 3, 'services/opening_figures.py': 4, 'services/party_live_balances.py': 2,
    'services/reports/balance_sheet.py': 5, 'services/reports/bonus_payables.py': 1,
    'services/reports/cash_flow.py': 4, 'services/reports/customer_balances.py': 1,
    'services/reports/gold_by_place.py': 2, 'services/reports/payroll.py': 1,
    'services/reports/trial_balance.py': 2, 'services/weight_position.py': 2,
}


def test_law5_the_readers_are_all_listed():
    """A new subtree read in the code -- a report, a pool -- is a new reader law 5 must hold for."""
    import pathlib
    import re
    found = {}
    for p in sorted(pathlib.Path(HERE).rglob('*.py')):
        rel = str(p.relative_to(HERE))
        if rel.startswith(('tests/', 'venv/', 'tools/', 'services/repair/', 'alembic/', 'accounting/chart_tree.py')):
            continue
        text = p.read_text(encoding='utf-8', errors='ignore')
        n = len(re.findall(r'\b(?:role_|twin_)?subtree_ids\(', text)) - len(re.findall(r'def (?:role_|twin_)?subtree_ids\(', text))
        if n:
            found[rel] = n
    assert found == SUBTREE_CALLS, 'a subtree read changed: list its role in READERS, then its count here'


def _read_2026(role, relation, accounts, roles_2026):
    n = roles_2026[role]
    if relation == 'parent':
        n = accounts[n]['parent']
    elif relation == 'twin':
        n = accounts[n]['twin']
    return _under(accounts, n, 'parent') if n else set()


def _read_2027(role, relation, tpl):
    """The template accounts the reader reads, in cash numbers; a twin's read: the twins below."""
    n, side = _placed(tpl)[role]
    if relation == 'parent':
        n = tpl[n]['parent']
    under = _under(tpl, n, 'parent')
    if relation == 'twin' or side == 'twin':
        under = {m for m in under if tpl[m]['gold'] != 'cash'}
    return under


def _weighs(relation, side):
    return relation == 'twin' or side == 'twin'


@pytest.mark.parametrize('role,relation', READERS)
def test_law5_a_reader_receives_exactly_what_it_read(role, relation, old, tr, tpl):
    """The accounts a reader read in 2026 land where it reads in 2027, and nothing from outside it comes
    in. A weight reader is compared by the weight accounts that held a line -- an empty twin of a bank or a
    tax goes by law 2, read by nothing."""
    accounts, roles_2026 = old
    placed = _placed(tpl)
    if role not in roles_2026:
        pytest.skip(f'{role}: not mapped in 2026 -- nothing read then')
    assert role in placed, f'{role}: on no account in the template'
    weighs = _weighs(relation, placed[role][1])
    then = _read_2026(role, relation, accounts, roles_2026)
    if weighs:
        then = {n for n in then if accounts[n]['tracks_weight'] and accounts[n]['lines']}
    now = _read_2027(role, relation, tpl)
    crossed = []
    for n in then:
        d = _destination(n, accounts, tr)
        if d in (None, '-'):
            continue
        base = d.split(':')[0]
        base = base[1:] if base.startswith('7') and accounts[n]['tracks_weight'] else base
        if base not in now:
            crossed.append((n, base))
    assert not crossed, f'{role}/{relation}: read in 2026, outside its reader in 2027: {sorted(crossed)}'
    brought = []
    for o, d in list(tr['to'].items()) + list(tr['made_under'].items()):
        if d not in now:
            continue
        if weighs:
            w = accounts[o]['twin']
            if w and accounts.get(w, {}).get('lines') and w not in then:
                brought.append((w, d))
        elif o not in then and not accounts[o]['tracks_weight']:
            brought.append((o, d))
    assert not brought, f'{role}/{relation}: from outside its reader in 2026, under it in 2027: {sorted(brought)}'
    for n in now:
        a = tpl[n]
        if not a['group'] and n not in tr['to'].values() and n not in tr['parties_under'].values():
            assert a['note'], f'{role}/{relation}: {n} is new under it and says not why'
