"""A document carries lines of its own kind of gold (ADR-107 §2) -- said in words before anything is written.

Gold is worked or scrap by its category; the law is at the one writer of the
stock's allocations (services/stock_ledger.allocate), so no posting escapes it.
This is the same law said first, at the document, by its line:

- a sale (worked): a worked category, not stopped, of the line's karat -- a
  line of no category names its piece (SALE-LINE-001);
- a scrap sale: scrap only -- no worked category, no piece (a piece is worked);
- a customer's scrap purchase: no worked category, nor a worked item.

Returns take their original lines' categories and are not this module's. A
scrap purchase naming a piece is one we sold (ADR-107 §4), its line scrap.
"""
from __future__ import annotations

SALE, CUSTOMER_SCRAP_PURCHASE = 'بيع', 'شراء من عميل'


class KindRefused(ValueError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


def _karat(value):
    from services.categories import latin
    try:
        return int(round(float(latin(str(value)).strip())))
    except (TypeError, ValueError):
        return None


def _category_of(line):
    """The line's category -- its own, else its item's -- and its item."""
    from models import Category, Item, db
    item = None
    if line.get('item_id') not in (None, '', 0, '0'):
        try:
            item = db.session.get(Item, int(line['item_id']))
        except (TypeError, ValueError):
            item = None
    raw = line.get('category_id')
    category = None
    if raw not in (None, '', 0, '0'):
        try:
            category = db.session.get(Category, int(raw))
        except (TypeError, ValueError):
            category = None
    if category is None and item is not None and item.category_id:
        category = db.session.get(Category, int(item.category_id))
    return category, item


def _sent_category(line):
    from models import Category, db
    raw = line.get('category_id')
    try:
        return db.session.get(Category, int(raw)) if raw not in (None, '', 0, '0') else None
    except (TypeError, ValueError):
        return None


def refuse_kind_mixing(invoice_type, gold_type, items) -> None:
    """KindRefused for the first line not of its document's kind (ADR-107 §2)."""
    from services.pieces import is_piece
    kind = (invoice_type or '').strip()
    scrap = (gold_type or 'new').strip().lower() == 'scrap'
    if kind not in (SALE, CUSTOMER_SCRAP_PURCHASE):
        return
    for n, line in enumerate(items or [], start=1):
        if not isinstance(line, dict):
            continue
        category, item = _category_of(line)
        if kind == SALE and scrap and item is not None and is_piece(item):
            raise KindRefused('scrap_sale_line_worked',
                              f'السطر {n}: القطعة {item.item_code} ذهب مشغول: تُباع بفاتورة البيع، أو تُصهر أولًا')
        if kind == CUSTOMER_SCRAP_PURCHASE and item is not None and is_piece(item):
            from services.pieces import PieceRefused, refuse_buying_back
            try:
                refuse_buying_back(item, n)             # a piece of ours back: ADR-107 §4
            except PieceRefused as refused:
                raise KindRefused(refused.code, refused.message) from None
            category = _sent_category(line)             # its own category is worked: the line is scrap
            if category is None:
                continue
        if category is None:
            if kind == SALE and not scrap and item is None:     # SALE-LINE-001: no category nor piece
                raise KindRefused('sale_line_no_category', f'السطر {n}: اختر تصنيفه، أو امسح رقم قطعته')
            continue                                    # its karat's scrap, or an item unclassified, by the server
        if category.is_active is False:
            raise KindRefused('line_category_stopped', f'السطر {n}: «{category.name}» موقوف')
        own, sent = _karat(category.karat), _karat(line.get('karat'))
        if own is not None and sent is not None and own != sent:
            raise KindRefused('line_karat_not_category',
                              f'السطر {n}: «{category.name}» عيار {own}، والسطر عيار {sent}')
        if kind == SALE and not scrap and category.is_scrap:
            raise KindRefused('sale_line_scrap',
                              f'السطر {n}: «{category.name}» كسر: يُباع بفاتورة بيع الكسر')
        if kind == SALE and scrap and not category.is_scrap:
            raise KindRefused('scrap_sale_line_worked',
                              f'السطر {n}: «{category.name}» ذهب مشغول: لا يُباع في بيع الكسر')
        if kind == CUSTOMER_SCRAP_PURCHASE and not category.is_scrap:
            raise KindRefused('scrap_purchase_line_worked',
                              f'السطر {n}: «{category.name}» ذهب مشغول: شراء الكسر يُسجَّل كسرًا')
