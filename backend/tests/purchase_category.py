"""A supplier purchase line says its category of its karat (services/purchase_lines,
the owner, 8 Nov 2026), and so does a sale's worked line (SALE-LINE-001,
services/gold_kinds): the tests' lines take one -- an active, not scrap
category of the line's karat, made once if the test database has none. A
sale's is one sold by weight: a category by the piece is sold by its pieces
(ADR-087 R3.2)."""
import uuid


def _category_of(karat, **only) -> int:
    from models import Category, db
    k = f'{float(karat):g}'
    found = (Category.query.filter_by(karat=k, is_active=True, is_scrap=False, **only)
             .order_by(Category.id).first())
    if found is None:
        found = Category(name=f'تصنيف {k} {uuid.uuid4().hex[:4]}', karat=k, is_active=True, is_scrap=False)
        db.session.add(found)
        db.session.flush()
    return found.id


def category_of(karat) -> int:
    return _category_of(karat)


def sale_category_of(karat) -> int:
    return _category_of(karat, tracking='weight')


def _categorized(items, of):
    for item in items:
        if isinstance(item, dict) and not item.get('category_id') and not item.get('original_invoice_item_id') \
                and item.get('karat') not in (None, '', 0):
            item['category_id'] = of(item['karat'])
    return items


def categorized(items):
    """The lines, each with its karat's category -- a return's line keeps its own."""
    return _categorized(items, category_of)


def sale_categorized(items):
    """A sale's worked lines, each with its karat's category sold by weight."""
    return _categorized(items, sale_category_of)
