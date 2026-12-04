"""SALE-LINE-001 (Known Gap, architecture-v1 §4.6): a sale's worked gold line
with neither a category nor a piece is still taken by the server -- allocated
to «بلا تصنيف» -- past every law a category holds: a category by the piece is
sold by its pieces (ADR-087 R3.2), and a line of no category names none.

Its one way in from the screens, «إضافة صنف يدوي», is gone (the owner, 4 Dec
2026: «نعم، ابنه»), the sale's category row its only weighed line; no sale of
the kind since 5 Oct on the 1 Dec copy. The law is in `refuse_kind_mixing`
(`sale_line_no_category`): the 225 tests in 59 files that posted such lines
name a worked category of their karat now. Witnessed red as a strict xfail
before the law; closed 4 Dec 2026.

Run:
    python -m pytest tests/test_sale_line_needs_a_category.py -v
"""
import pytest

from services.gold_kinds import KindRefused, refuse_kind_mixing
from tests.test_stock_count import app, rollback_after_each  # noqa: F401


def test_a_sale_line_of_no_category_nor_piece_is_refused(app):
    with pytest.raises(KindRefused) as refused:
        refuse_kind_mixing('بيع', 'new', [{'name': 'سلسال', 'karat': 21, 'weight': 2.0}])
    assert refused.value.code == 'sale_line_no_category'


def test_a_scrap_sale_line_of_no_category_stays_its_karats_scrap(app):
    """A scrap sale's line names no category: its karat's scrap, by the server (ADR-107 §5)."""
    refuse_kind_mixing('بيع', 'scrap', [{'karat': 21, 'weight': 2.0}])
