"""No gold is written on cash (ADR-110 §1, ADR-091; the owner, 4 Dec 2026: «أصلح الكود الآن»).

An invoice's party without a weight twin fell back to the cash root's twin as
its default weight account (routes/invoices.py: «default_memo_cash_account_id»),
the reason 2027's template gave «النقدية» a twin against its own law 2. The
fallback was never reached: on the 4 Dec 2026 copy 71100 «النقدية وزني» has no
line in all 2026 -- every invoice's party has its own twin -- and with an
account under it, ADR-095 would refuse a line on it anyway. It is deleted: a
party without a twin has no weight written on cash.

Run:
    python -m pytest tests/test_no_weight_on_the_cash_twin.py -v
"""
import pathlib


def test_an_invoice_never_reads_the_cash_root_s_twin():
    source = (pathlib.Path(__file__).resolve().parents[1] / 'routes' / 'invoices.py').read_text(encoding='utf-8')
    assert 'twin_id(role_account_id(CASH_ROOT))' not in source
    assert 'default_memo_cash_account_id' not in source


def test_nothing_reads_the_cash_root_s_twin():
    """The one reader was the invoice; no other code takes the cash root's twin."""
    root = pathlib.Path(__file__).resolve().parents[1]
    readers = []
    for path in list(root.glob('*.py')) + list(root.glob('routes/*.py')) + list(root.glob('services/**/*.py')) \
            + list(root.glob('accounting/*.py')):
        text = path.read_text(encoding='utf-8')
        if 'CASH_ROOT' in text and 'twin_id(role_account_id(CASH_ROOT))' in text:
            readers.append(str(path.relative_to(root)))
    assert not readers


def test_the_cash_root_needs_no_twin():
    from accounting.role_registry import ROLES
    assert ROLES['cash_root'].needs_twin is False
