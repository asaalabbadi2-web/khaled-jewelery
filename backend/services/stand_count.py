"""A count by the stands: each weighed, its empty weight off, the line their sum (ADR-114 س4).

The owner, 14 Dec 2026: four stands of small earrings, hung on the stand
itself, the scale holding each whole. A reading is kept for each stand
weighed -- and one for what is off the stands; the line's counted weight is
their sum, written by the count's one writer (InventoryCountService.
record_count), so a classification takes it from «بلا تصنيف» as any line.
"""
from __future__ import annotations

from models import Category, InventoryCountLine, InventoryCountStandReading, StockStand, db

# A stand weighed under its empty weight by more than this is the wrong stand, or its empty weight is
# wrong; within it, the scale's own wobble on an empty stand (ADR-106: it reads to 0.01 g).
TARE_SLACK = 0.05
OFF_THE_STANDS = 'خارج الستاندات'


def bucket_stands(safe_box_id, category_id) -> list:
    """The stands at work of a category in a place -- what counts its line (§3)."""
    if safe_box_id is None or category_id is None:
        return []
    return (StockStand.query.filter_by(safe_box_id=int(safe_box_id), category_id=int(category_id), is_active=True)
            .order_by(StockStand.code).all())


def counted_by_stands(safe_box_id, category_id) -> bool:
    return bool(bucket_stands(safe_box_id, category_id))


def _karat(category) -> int:
    from services.stands import _karat as karat_of
    karat = karat_of(category)
    if not karat:
        raise ValueError('التصنيف بلا عيار')
    return karat


def _two_places(grams, what) -> float:
    try:
        value = float(grams)
    except (TypeError, ValueError):
        raise ValueError(f'{what}: رقم') from None
    if value < 0:
        raise ValueError(f'{what} لا يكون سالبًا')
    if abs(round(value, 2) - value) > 1e-9:
        raise ValueError(f'{what} بخانتين عشريتين (0.01 جم)، كما يقرأ الميزان')
    return round(value, 2)


def read_stand(session, *, safe_box_id, category_id, stand_id, gross, source, by, now) -> InventoryCountLine:
    """A stand weighed -- or what is off the stands, *stand_id* None -- its
    reading replacing the one before; the line's counted weight their sum.
    ValueError, in words, when refused (§1, §5)."""
    from services.inventory_count_service import InventoryCountService as S
    from services.scale import weight_source
    source = weight_source(source) or 'typed'
    if session.status not in ('open', 'counting'):
        raise ValueError(f'لا يمكن تسجيل عد — حالة الجلسة: {session.status}')
    category = db.session.get(Category, int(category_id)) if category_id is not None else None
    if category is None:
        raise ValueError('اختر التصنيف')
    karat = _karat(category)
    gross = _two_places(gross, 'الوزن')
    if stand_id is not None:
        stand = db.session.get(StockStand, int(stand_id))
        if stand is None or stand.category_id != category.id or stand.safe_box_id != int(safe_box_id):
            raise ValueError(f'الستاند ليس من «{category.name}» في هذا المكان')
        if not stand.is_active:
            raise ValueError(f'الستاند {stand.code} موقوف')
        tare = float(stand.tare_grams)
        net = round(gross - tare, 2)
        if net < -TARE_SLACK:
            raise ValueError(f'{stand.name}: {gross:,.2f} جم أقل من وزنه فارغًا {tare:,.2f} — '
                             'تأكّد من الستاند، أو صحّح وزنه فارغًا')
        net = max(net, 0.0)
    else:
        if not counted_by_stands(safe_box_id, category.id):
            raise ValueError(f'«{category.name}» لا ستاندات له هنا: يُعدّ وزنه كله')
        tare, net = 0.0, gross

    line = S._line(session, int(safe_box_id), category.id, karat)
    others = []
    if line is not None:
        others = [r for r in InventoryCountStandReading.query.filter_by(line_id=line.id)
                  if r.stand_id != (int(stand_id) if stand_id is not None else None)]
    total = round(sum(r.net_grams for r in others) + net, 2)
    every_scale = source == 'scale' and all(r.source == 'scale' for r in others)
    line = S.record_count(session, category_id=category.id, karat=karat, counted_weight=total, counted_by=by,
                          now=now, safe_box_id=int(safe_box_id), weight_source='scale' if every_scale else 'typed',
                          by_stands=True)
    InventoryCountStandReading.query.filter_by(
        line_id=line.id, stand_id=int(stand_id) if stand_id is not None else None).delete()
    db.session.add(InventoryCountStandReading(line_id=line.id, stand_id=int(stand_id) if stand_id is not None else None,
                                              gross_grams=gross, tare_grams=tare, net_grams=net, source=source,
                                              read_at=now, read_by=by))
    db.session.flush()
    return line


def _reading_view(r) -> dict | None:
    if r is None:
        return None
    return {'gross_grams': r.gross_grams, 'tare_grams': r.tare_grams, 'net_grams': r.net_grams,
            'source': r.source, 'read_at': r.read_at.isoformat() if r.read_at else None, 'read_by': r.read_by}


def stands_view(session, *, safe_box_id, category_id) -> dict:
    """A bucket's stands and what each weighed, what is off them, and its line."""
    from services.inventory_count_service import InventoryCountService as S
    category = db.session.get(Category, int(category_id))
    line = S._line(session, int(safe_box_id), category.id, _karat(category)) if category is not None else None
    readings = {r.stand_id: r for r in InventoryCountStandReading.query.filter_by(line_id=line.id)} if line else {}
    return {
        'stands': [{'id': s.id, 'code': s.code, 'name': s.name, 'tare_grams': s.tare_grams,
                    'reading': _reading_view(readings.get(s.id))} for s in bucket_stands(safe_box_id, category_id)],
        'loose': _reading_view(readings.get(None)),
        'line': line,
    }


def unread_in_part(session) -> list:
    """(category's name, the names of its stands not read) for each bucket of
    the session read by some of its stands but not all (§4)."""
    out = []
    lines = (InventoryCountLine.query.filter_by(session_id=session.id)
             .filter(InventoryCountLine.category_id.isnot(None)).all())
    for line in lines:
        read = {r.stand_id for r in InventoryCountStandReading.query.filter_by(line_id=line.id)}
        if not read:
            continue
        missing = [s.name for s in bucket_stands(line.safe_box_id, line.category_id) if s.id not in read]
        if missing:
            category = db.session.get(Category, line.category_id)
            out.append((category.name if category else '', missing))
    return out
