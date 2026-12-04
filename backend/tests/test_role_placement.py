"""Every role says where its account sits (ADR-110 law 1; the owner, 4 Dec 2026: «اعتمد»).

A role is a ROOT the code reads with all under it (accounting/chart_tree.py),
a PARENT a party's account is made under -- both are groups -- or POSTED: a
line is written on it, so its account is a leaf (ADR-095 refuses a line on a
group). The template's law reads this field from the registry itself, never a
list written a second time.

Run:
    python -m pytest tests/test_role_placement.py -v
"""
from accounting import chart_tree
from accounting.role_registry import PARENT, POSTED, ROLES, ROOT


def test_every_live_role_says_where_its_account_sits():
    unsaid = [k for k, r in ROLES.items() if not r.retired and r.placement not in (ROOT, PARENT, POSTED)]
    assert not unsaid


def test_the_roots_are_the_roles_the_code_reads_with_their_subtree():
    read = {v for k, v in vars(chart_tree).items() if k.endswith('_ROOT') and isinstance(v, str)}
    said = {k for k, r in ROLES.items() if not r.retired and r.placement == ROOT}
    assert said == read


def test_a_role_a_line_is_written_on_is_not_a_group():
    """valuation_equity sits beside the roots in chart_tree but is posted on (services/gold_cost_books.py)."""
    assert ROLES['valuation_equity'].placement == POSTED
    assert ROLES['opening_balance_equity'].placement == POSTED
