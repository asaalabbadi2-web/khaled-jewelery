"""Stands of a weight-tracked category: a label and an empty weight (ADR-114).

The owner, 14 Dec 2026: «في بعض التصنيفات من الصعب ترميز كل قطعه لوحدها» --
four stands of small earrings, one karat, hung on the stand itself. A stand's
gold is its category's in its place; the stand is what its label names and
what a count weighs, less its empty weight. It holds no balance of its own.
"""
from __future__ import annotations

import re

from sqlalchemy import func

from models import COST_POOL_OF_LOCATION, Category, SafeBox, StockStand, StockStandTare, db

TARE_SOURCES = ('scale', 'typed')
GRAM = 0.0005
_CODE = re.compile(r'^KJS-?(\d{1,6})$')


class StandRefused(ValueError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


def _karat(category) -> int | None:
    from services.categories import latin
    try:
        return int(round(float(latin(category.karat or '').strip())))
    except (TypeError, ValueError):
        return None


def _refuse_category(category) -> None:
    """§1: an active weight-tracked category of one karat -- not one by the
    piece (its gold is its pieces'), nor the scrap (no stand sells scrap)."""
    if category is None or category.is_active is False or category.is_scrap or not _karat(category):
        raise StandRefused('stand_category_invalid', 'الستاند لتصنيف نشط من الذهب المشغول بعيار واحد')
    if (category.tracking or 'weight') != 'weight':
        raise StandRefused('stand_category_by_piece', f'«{category.name}» يُتابَع بالقطعة: الستاند لتصنيف يُتابَع بالوزن')


def _refuse_place(safe) -> None:
    """§1: where worked gold is held (ADR-107 §3) -- not the scrap, a custody
    (it holds scrap), nor an office's deposit."""
    if safe is None or COST_POOL_OF_LOCATION.get(getattr(safe, 'stock_location', None)) != 'worked':
        raise StandRefused('stand_place_invalid', 'اختر خزينة ذهب مشغول: المعروض')


def _tare(tare, source) -> float:
    """§2: more than nothing, from the scale or typed -- said which."""
    try:
        grams = round(float(tare), 3)
    except (TypeError, ValueError):
        grams = 0.0
    if grams <= GRAM or source not in TARE_SOURCES:
        raise StandRefused('stand_tare_invalid', 'وزن الستاند فارغًا أكبر من صفر، من الميزان أو مكتوبًا')
    return grams


def _next_code() -> str:
    last = db.session.query(func.max(StockStand.code)).scalar()
    n = int(last[4:]) + 1 if last and last[4:].isdigit() else 1
    return f'KJS-{n:06d}'


def create_stand(*, category_id, safe_box_id, name, tare, tare_source, by, now) -> StockStand:
    """A stand set up -- or StandRefused. Its first empty weight kept."""
    try:
        category = db.session.get(Category, int(category_id))
        safe = db.session.get(SafeBox, int(safe_box_id))
    except (TypeError, ValueError):
        category = safe = None
    _refuse_category(category)
    _refuse_place(safe)
    name = ' '.join(str(name or '').split())
    if not name:
        raise StandRefused('stand_name_needed', 'سمِّ الستاند: «ستاند 1» مثلًا')
    taken = (StockStand.query.filter_by(category_id=category.id, safe_box_id=safe.id, is_active=True)
             .filter(func.lower(StockStand.name) == name.lower()).first())
    if taken is not None:
        raise StandRefused('stand_name_taken', f'«{name}» مستعمل لستاند آخر من التصنيف في المكان نفسه')
    grams = _tare(tare, tare_source)
    stand = StockStand(code=_next_code(), name=name, category_id=category.id, safe_box_id=safe.id,
                       tare_grams=grams, tare_source=tare_source, is_active=True, created_at=now, created_by=by)
    db.session.add(stand)
    db.session.flush()
    db.session.add(StockStandTare(stand_id=stand.id, tare_grams=grams, source=tare_source, reason=None, at=now, by=by))
    db.session.flush()
    return stand


def set_tare(stand: StockStand, *, tare, source, reason, by, now) -> StockStand:
    """§2: a stand's empty weight changed, with its reason -- each kept."""
    reason = ' '.join(str(reason or '').split())
    if not reason:
        raise StandRefused('stand_reason_needed', 'سبب تغيير وزن الستاند فارغًا مطلوب')
    grams = _tare(tare, source)
    stand.tare_grams, stand.tare_source = grams, source
    db.session.add(StockStandTare(stand_id=stand.id, tare_grams=grams, source=source, reason=reason[:200],
                                  at=now, by=by))
    db.session.flush()
    return stand


def rename(stand: StockStand, name) -> StockStand:
    name = ' '.join(str(name or '').split())
    if not name:
        raise StandRefused('stand_name_needed', 'سمِّ الستاند: «ستاند 1» مثلًا')
    taken = (StockStand.query.filter_by(category_id=stand.category_id, safe_box_id=stand.safe_box_id, is_active=True)
             .filter(StockStand.id != stand.id, func.lower(StockStand.name) == name.lower()).first())
    if taken is not None:
        raise StandRefused('stand_name_taken', f'«{name}» مستعمل لستاند آخر من التصنيف في المكان نفسه')
    stand.name = name
    db.session.flush()
    return stand


def set_active(stand: StockStand, active: bool, *, by, now) -> StockStand:
    """Stopped, never deleted; back at work only on what §1 allows still."""
    if active and not stand.is_active:
        _refuse_category(db.session.get(Category, stand.category_id))
        _refuse_place(db.session.get(SafeBox, stand.safe_box_id))
    stand.is_active = bool(active)
    db.session.flush()
    return stand


def stands_at_work(category_id: int) -> int:
    """§4: a category's stands at work -- its tracking by weight while any is."""
    return StockStand.query.filter_by(category_id=int(category_id), is_active=True).count()


def stand_code(text) -> str | None:
    """A typed or read stand code as stored -- «kjs000001» is KJS-000001."""
    found = _CODE.match(''.join(str(text or '').split()).upper())
    return f'KJS-{int(found.group(1)):06d}' if found else None


def stand_by_code(text):
    code = stand_code(text)
    return StockStand.query.filter_by(code=code).first() if code else None


def stand_view(stand: StockStand) -> dict:
    """§3: what its label names -- its category's grams in its place with it,
    said as the stock screen says them (ADR-086 A1): a balance once an
    approved count classified the place, else the movement since the
    allocations began. On the 13 Dec copy «حلق ذهب 21» in the showroom read
    -3.14 g: the showroom was never counted -- a movement, not a balance."""
    from services.stock_ledger import category_held, place_counted
    category = db.session.get(Category, stand.category_id)
    safe = db.session.get(SafeBox, stand.safe_box_id)
    karat = _karat(category)
    return {
        'id': stand.id,
        'code': stand.code,
        'name': stand.name,
        'category': {'id': category.id, 'name': category.name, 'karat': karat},
        'safe_box': {'id': safe.id, 'name': safe.name},
        'tare_grams': stand.tare_grams,
        'tare_source': stand.tare_source,
        'is_active': bool(stand.is_active),
        'category_grams': {
            'grams': round(category_held(safe, karat, category.id), 3) if karat else 0.0,
            'is_balance': place_counted(safe.id),
        },
    }


def stands_of(*, category_id=None, safe_box_id=None, with_stopped=False) -> list:
    q = StockStand.query
    if category_id is not None:
        q = q.filter_by(category_id=int(category_id))
    if safe_box_id is not None:
        q = q.filter_by(safe_box_id=int(safe_box_id))
    if not with_stopped:
        q = q.filter_by(is_active=True)
    return q.order_by(StockStand.code).all()


# ── its label (ADR-114 س2): the code, the karat, its category and its name -- no weight, no chip ──

def _label_facts(stand: StockStand) -> dict:
    """What its label carries, in the code the labels print in now and with
    the shop's name (live, as a piece's, §13). No weight: what hangs on it
    changes with each sale; no chip: it is read by its printed code."""
    from services.label_printing import label_brand, label_code
    category = db.session.get(Category, stand.category_id)
    karat = _karat(category)
    # its own name first: on a face too narrow, the category's end is what is cut
    return {'karat': str(karat) if karat else None, 'name': f'{stand.name} · {category.name}',
            'code_type': label_code(), 'brand': label_brand()}


def stand_label_faces(stand: StockStand) -> dict:
    from services.piece_label import label_faces
    return label_faces(stand.code, **_label_facts(stand))


def stand_label_zpl(stand: StockStand) -> str:
    from services.piece_label import label_zpl
    return label_zpl(stand.code, write_tag=False, **_label_facts(stand))
