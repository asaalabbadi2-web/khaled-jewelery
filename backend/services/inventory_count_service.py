"""InventoryCountService -- the count on the one reader (ADR-045 C1).

Lifecycle:
    open_session()    -> status='open'      one location (a stock safe) or every one
    populate_lines()  -> one line per (location, category, karat) of the stock,
                         its expected weight frozen at opening
    record_count()    -> counted weight and variance, status='counting'
    close_session()   -> status='closed'    (close policy below)
    return_session()  -> status='counting'  the approver sends it back, with a reason
    approve_session() -> status='approved'  writes the difference entry

The expected weights are the stock itself (services/stock_ledger): the posted
lines on the stock safes and their category allocations. The approval writes
ONE posted entry (reference_type 'inventory_count'): per location and karat, a
safe line for what was found over and one for what was found short (a line
keeps its sign), each allocated to its categories; only their NET reaches the
shortage role's weight account («خسارة الوزن (الفقد)») or the surplus role's
(«زيادة جرد») -- the rest moved between categories, neither lost nor gained.
The books then hold, per (location, category, karat), what was counted. The
owner, 13 Oct 2026. Grams only for now: the value line comes with the two pools'
accounts (ADR-042 phase 3); 2026's last count needs none (ADR-044 opens 2027
at the opening average). Every time is passed in (clock guard).

Close policy:
    session_type='opening':  every line counted (or zero_uncounted) -- the
        catalogue's categories are listed at zero where nothing is held.
    session_type='periodic': partial close with force=True (a piece at the
        jeweller is still ours, «عند الصائغ»).
    session_type='classify': a category weighed whole, the same grams taken
        from «بلا تصنيف» of its karat at once -- never typed -- so each karat
        nets to nothing; what is not weighed is left as it is (the owner,
        19 Nov 2026: the stock on hand classified before it is coded).
    Either: a line whose books are negative (a transfer's trace, not gold) is
        counted zero at close, never left as the books (8 Nov 2026).
"""
from __future__ import annotations

from typing import TYPE_CHECKING, List

if TYPE_CHECKING:
    from models import InventoryCountLine, InventoryCountSession

STANDARD_KARATS = (18.0, 21.0, 22.0, 24.0)
CLASSIFY = 'classify'
GRAM_TOLERANCE = 0.005


class InventoryCountService:

    # ── Open ──────────────────────────────────────────────────────────────────

    @classmethod
    def open_session(cls, branch_id, opened_by: str, now, notes: str = '', blind_count: bool = True,
                     session_type: str = 'periodic', safe_box_id=None) -> 'InventoryCountSession':
        """Open a count of one stock safe (safe_box_id) or of every one (None).

        Raises ValueError when a session of that scope is open or awaits
        approval, or the safe is not a stock location.
        """
        from models import InventoryCountSession, SafeBox, db

        if session_type not in ('periodic', 'opening', CLASSIFY):
            raise ValueError(f'session_type غير صالح: {session_type}')
        # A count is of one location (ADR-086 law 2): every location at once
        # was one session nobody could finish -- #5, 397 lines, open from 14 Oct.
        if safe_box_id is None:
            raise ValueError('جلسة الجرد لموقع واحد: اختر الموقع')
        # The full count is blind as a periodic one (the owner, 6 Nov 2026: «عدّ
        # أعمى») -- its lines' expected weights are never shown; its review says
        # each karat's books against the counted.
        box = db.session.get(SafeBox, int(safe_box_id))
        if box is None or not box.stock_location:
            raise ValueError('الخزينة المختارة ليست موقع مخزون')
        statuses = ['open', 'counting', 'closed']
        older = InventoryCountSession.query.filter(InventoryCountSession.safe_box_id.is_(None),
                                                   InventoryCountSession.status.in_(statuses)).first()
        if older is not None:
            raise ValueError(f'جلسة جرد قديمة لكل المواقع (#{older.id}) ما زالت قائمة — تُلغى أولاً')
        active = InventoryCountSession.query.filter(
            InventoryCountSession.safe_box_id == int(safe_box_id),
            InventoryCountSession.status.in_(statuses)).first()
        if active is not None and active.status == 'closed':
            raise ValueError(f'جلسة جرد بانتظار الاعتماد (#{active.id}) لهذا الموقع — اعتمدها أولاً قبل فتح جلسة جديدة.')
        if active:
            raise ValueError(f'جلسة جرد مفتوحة بالفعل (#{active.id}) لهذا الموقع — أغلقها أولاً قبل فتح جلسة جديدة.')

        session = InventoryCountSession(
            branch_id=branch_id, safe_box_id=safe_box_id, status='open', session_type=session_type,
            snapshot_ledger_id=None, blind_count=blind_count, opened_by=opened_by, opened_at=now,
            notes=notes or None)
        db.session.add(session)
        db.session.flush()
        return session

    @staticmethod
    def _scope(session) -> set:
        from models import SafeBox, db
        if session.safe_box_id is not None:
            return {int(session.safe_box_id)}
        # A count of all leaves out what no one counts on the floor: a deposit
        # with an office, confirmed by its statement on its own (ADR-052) --
        # zeroed here, the year's opening count would write it off.
        from models import UNCOUNTED_WITH_ALL
        return {sid for (sid,) in db.session.query(SafeBox.id).filter(
            SafeBox.stock_location.isnot(None), SafeBox.stock_location.notin_(UNCOUNTED_WITH_ALL)).all()}

    @staticmethod
    def _line(session, safe_box_id, category_id, karat):
        from models import InventoryCountLine
        q = InventoryCountLine.query.filter_by(session_id=session.id, safe_box_id=safe_box_id,
                                               karat=float(karat))
        q = q.filter(InventoryCountLine.category_id.is_(None)) if category_id is None \
            else q.filter(InventoryCountLine.category_id == int(category_id))
        return q.first()

    # ── Lines from the stock ──────────────────────────────────────────────────

    @classmethod
    def populate_lines(cls, session) -> List['InventoryCountLine']:
        """One line per (location, category, karat) the stock holds, its expected
        weight frozen now. Idempotent."""
        from models import InventoryCountLine, db
        from services.stock_ledger import stock_balances

        if session.status not in ('open', 'counting'):
            raise ValueError(f'لا يمكن ملء الأسطر — حالة الجلسة: {session.status}')
        scope = cls._scope(session)
        created = []
        for row in stock_balances():
            if row['safe_box_id'] not in scope:
                continue
            if cls._line(session, row['safe_box_id'], row['category_id'], row['karat']) is not None:
                continue
            line = InventoryCountLine(session_id=session.id, branch_id=session.branch_id,
                                      safe_box_id=row['safe_box_id'], category_id=row['category_id'],
                                      karat=float(row['karat']), expected_weight=round(float(row['grams']), 4))
            db.session.add(line)
            created.append(line)
        # a category with a stand at work in a place is counted by its stands there, its gold in the books or
        # not yet (ADR-114 س4; the owner, 15 Dec 2026: «انشأت تصنيف جديد لحلق الاستاند»): its line, expected
        # nothing -- else its stands had no line to be weighed on, and a total typed on it is refused
        from models import Category, StockStand
        from services.stands import _karat
        stands = (StockStand.query.filter(StockStand.is_active.is_(True), StockStand.safe_box_id.in_(scope))
                  .with_entities(StockStand.safe_box_id, StockStand.category_id).distinct().all())
        for safe_box_id, category_id in stands:
            karat = _karat(db.session.get(Category, category_id))
            if not karat or cls._line(session, safe_box_id, category_id, karat) is not None:
                continue
            line = InventoryCountLine(session_id=session.id, branch_id=session.branch_id, safe_box_id=safe_box_id,
                                      category_id=category_id, karat=float(karat), expected_weight=0.0)
            db.session.add(line)
            created.append(line)
        if created:
            db.session.flush()
        return created

    @classmethod
    def populate_opening_lines(cls, session) -> List['InventoryCountLine']:
        """The full count's lines (the owner, 6 Nov 2026: «حسب نوع الموقع»): what
        the location holds, and at zero the active categories of its kind -- the
        worked ones for the showroom (and a workshop, a transit), the scrap ones
        for a scrap store, none more for a custody. A stopped category is never
        listed; a category missing is added as it is counted. Idempotent."""
        from models import Category, InventoryCountLine, SafeBox, db

        created = cls.populate_lines(session)
        for safe_box_id in sorted(cls._scope(session)):
            kind = db.session.get(SafeBox, safe_box_id).stock_location
            if kind in ('custody', 'deposit'):
                continue
            categories = Category.query.filter(Category.is_active.is_(True),
                                               Category.is_scrap.is_(kind == 'scrap')).order_by(Category.name)
            for cat in categories:
                try:
                    karats = [float(cat.karat)] if cat.karat else list(STANDARD_KARATS)
                except (TypeError, ValueError):
                    karats = list(STANDARD_KARATS)
                for karat in karats:
                    if cls._line(session, safe_box_id, cat.id, karat) is not None:
                        continue
                    line = InventoryCountLine(session_id=session.id, branch_id=session.branch_id,
                                              safe_box_id=safe_box_id, category_id=cat.id, karat=karat,
                                              expected_weight=0.0)
                    db.session.add(line)
                    created.append(line)
        if created:
            db.session.flush()
        return created

    # ── Record ────────────────────────────────────────────────────────────────

    @staticmethod
    def _refuse_other_kind(safe_box_id: int, category_id: int, karat) -> None:
        """A count line of a category not of its place's kind or karat -- ValueError, said at the
        count: its approval would be refused by the stock's law (ADR-107 §1) with nothing written."""
        from models import COST_POOL_OF_LOCATION, Category, SafeBox, db
        from services.stock_ledger import _karat_of, kind_of
        category = db.session.get(Category, category_id)
        if category is None:
            raise ValueError('التصنيف غير موجود')
        own = _karat_of(category)
        if own is not None and own != int(round(float(karat))):
            raise ValueError(f'«{category.name}» عيار {own}، لا {float(karat):g}')
        box = db.session.get(SafeBox, safe_box_id)
        pool = COST_POOL_OF_LOCATION.get(getattr(box, 'stock_location', None))
        if pool is not None and kind_of(category) != pool:
            words = 'كسر' if pool == 'scrap' else 'مشغول'
            raise ValueError(f'«{box.name}» تحمل ذهبًا {words}: لا يُعدّ فيها «{category.name}»')

    @classmethod
    def record_count(cls, session, category_id, karat: float, counted_weight: float, counted_by: str = '',
                     *, now, safe_box_id=None, weight_source=None, by_stands=False) -> 'InventoryCountLine':
        """Record (or update) the counted weight of one line; a line the stock did
        not hold is created at an expected zero. *weight_source* is where the weight
        came from -- 'scale' or 'typed' as the screen says, None not said (ADR-106);
        any other word refused before anything is written."""
        from models import InventoryCountLine, db
        from services.scale import weight_source as _weight_source

        source = _weight_source(weight_source)

        if session.status not in ('open', 'counting'):
            raise ValueError(f'لا يمكن تسجيل عد — حالة الجلسة: {session.status}')
        if safe_box_id is None:
            safe_box_id = session.safe_box_id
        if safe_box_id is None:
            raise ValueError('حدّد موقع العدّ (الخزينة) — الجلسة تشمل كل المواقع')
        if int(safe_box_id) not in cls._scope(session):
            raise ValueError('الخزينة ليست ضمن مواقع هذه الجلسة')
        classifying = (session.session_type or 'periodic') == CLASSIFY
        if classifying and category_id is None:
            raise ValueError('في جرد التصنيف يُؤخذ «بلا تصنيف» تلقائيًا: زِن التصنيف وحده')
        if category_id is not None:
            cls._refuse_other_kind(int(safe_box_id), int(category_id), karat)
            # a bucket with stands at work is their readings' sum (ADR-114 س4 §3): the sum and a total never two
            from services.stand_count import counted_by_stands
            if not by_stands and counted_by_stands(int(safe_box_id), int(category_id)):
                raise ValueError('هذا التصنيف يُعدّ بستانداته هنا: زِن كل ستاند، وما خارجها «خارج الستاندات»')
        weight = float(counted_weight)
        if weight < 0:
            raise ValueError('الوزن المعدود لا يكون سالبًا')
        # Two places: the scale's and the invoices' (ADR-085, ADR-086 law 4).
        if abs(round(weight, 2) - weight) > 1e-9:
            raise ValueError('الوزن بخانتين عشريتين (0.01 جم)، كما يقرأ الميزان')
        line = cls._line(session, int(safe_box_id), category_id, karat)
        if line is None:
            line = InventoryCountLine(session_id=session.id, branch_id=session.branch_id,
                                      safe_box_id=int(safe_box_id), category_id=category_id,
                                      karat=float(karat), expected_weight=0.0)
            db.session.add(line)
        line.counted_weight = round(float(counted_weight), 4)
        line.variance = round(line.counted_weight - float(line.expected_weight or 0.0), 4)
        line.counted_by = counted_by or None
        line.counted_at = now
        line.weight_source = source
        if session.status == 'open':
            session.status = 'counting'
        db.session.flush()
        if classifying:
            cls._take_from_unclassified(session, int(safe_box_id), float(karat), counted_by=counted_by, now=now)
        return line

    @classmethod
    def _take_from_unclassified(cls, session, safe_box_id: int, karat: float, *, counted_by, now) -> None:
        """A classification count's «بلا تصنيف» of a karat: its books less what
        its categories were weighed over theirs -- the karat nets to nothing.
        Refused when that is more than it holds: what is over is a periodic
        count's, a surplus, not a category's grams."""
        from models import InventoryCountLine, db
        weighed = (InventoryCountLine.query.filter_by(session_id=session.id, safe_box_id=safe_box_id,
                                                      karat=float(karat))
                   .filter(InventoryCountLine.category_id.isnot(None),
                           InventoryCountLine.counted_weight.isnot(None)).all())
        taken = sum(float(l.counted_weight) - float(l.expected_weight or 0.0) for l in weighed)
        rest = cls._line(session, safe_box_id, None, karat)
        held = float(rest.expected_weight or 0.0) if rest is not None else 0.0
        if held - taken < -GRAM_TOLERANCE:
            raise ValueError(f'«بلا تصنيف» عيار {int(karat)} في الدفاتر {held:,.2f} جم، والمصنَّف يأخذ منه '
                             f'{taken:,.2f}: ما زاد ذهب زائد يُعدّ بجرد دوري، لا تصنيف')
        if rest is None:
            rest = InventoryCountLine(session_id=session.id, branch_id=session.branch_id, safe_box_id=safe_box_id,
                                      category_id=None, karat=float(karat), expected_weight=0.0)
            db.session.add(rest)
        rest.counted_weight = round(held - taken, 4)
        rest.variance = round(rest.counted_weight - held, 4)
        rest.counted_by = counted_by or None
        rest.counted_at = now
        db.session.flush()

    # ── Review ────────────────────────────────────────────────────────────────

    @staticmethod
    def karat_review(session) -> list:
        """Per karat of the counted lines: the books (their expected weights,
        frozen at opening), the counted and the difference -- what the approval
        writes per (location, karat). A category's expected means nothing
        before the stock is classified; the karat's total does (ADR-086)."""
        by = {}
        for line in session.lines:
            if line.counted_weight is None:
                continue
            r = by.setdefault(float(line.karat), {'books': 0.0, 'counted': 0.0})
            r['books'] += float(line.expected_weight or 0.0)
            r['counted'] += float(line.counted_weight)
        return [{'karat': k, 'books': round(r['books'], 3), 'counted': round(r['counted'], 3),
                 'difference': round(r['counted'] - r['books'], 3)} for k, r in sorted(by.items())]

    # ── Close ─────────────────────────────────────────────────────────────────

    @classmethod
    def close_session(cls, session, force: bool = False, zero_uncounted: bool = False, *, now,
                      stands_missing_reason: str = '') -> int:
        """Close the session; the number of lines left uncounted (or zeroed).
        A bucket read by some of its stands and not all is closed only with
        *stands_missing_reason*, kept in its notes (ADR-114 س4 §4)."""
        from models import InventoryCountLine, db
        from services.stand_count import unread_in_part

        if session.status not in ('open', 'counting'):
            raise ValueError(f'لا يمكن إغلاق جلسة بحالة: {session.status}')
        unread = unread_in_part(session)
        if unread:
            said = '؛ '.join(f'«{name}»: {"، ".join(missing)}' for name, missing in unread)
            reason = ' '.join(str(stands_missing_reason or '').split())
            if not reason:
                raise ValueError(f'ستاندات لم تُقرأ — {said}. اقرأها، أو اكتب سبب تركها')
            note = f'ستاندات لم تُقرأ — {said}. السبب: {reason}'
            session.notes = f'{session.notes}\n{note}' if session.notes else note
        session_type = session.session_type or 'periodic'
        if session_type == CLASSIFY:
            # what was not weighed is left as it is: not zeroed, not asked (19 Nov 2026)
            session.status = 'closed'
            session.closed_at = now
            return InventoryCountLine.query.filter_by(session_id=session.id).filter(
                InventoryCountLine.counted_weight.is_(None)).count()
        # A category's negative balance is a transfer's trace, not gold (8 Nov
        # 2026): left «as the books» it wrote a phantom shortage. Counted zero.
        for ln in InventoryCountLine.query.filter_by(session_id=session.id).filter(
                InventoryCountLine.counted_weight.is_(None), InventoryCountLine.expected_weight < 0).all():
            ln.counted_weight = 0.0
            ln.variance = round(0.0 - float(ln.expected_weight), 4)
            ln.counted_at = now
        db.session.flush()
        uncounted_q = InventoryCountLine.query.filter_by(session_id=session.id).filter(
            InventoryCountLine.counted_weight.is_(None))
        uncounted = uncounted_q.count()
        if uncounted:
            if session_type == 'opening' and zero_uncounted:
                for ln in uncounted_q.all():
                    ln.counted_weight = 0.0
                    ln.variance = round(0.0 - float(ln.expected_weight or 0.0), 4)
                    ln.counted_at = now
                db.session.flush()
                uncounted = 0
            elif session_type == 'opening':
                raise ValueError(f'جلسة الرصيد الافتتاحي تتطلب عدّ جميع الأصناف — يوجد {uncounted} صنف لم يُعدّ. '
                                 f'أدخل الوزن الفعلي أو اضغط "سجّل الباقي كصفر" إذا لم يتوفر.')
            elif not force:
                raise ValueError(f'يوجد {uncounted} صنف لم يُعدّ — أكمل العدّ أو استخدم "إغلاق مع تحذير" '
                                 f'إذا كانت بعض القطع خارج المحل.')
        session.status = 'closed'
        session.closed_at = now
        return uncounted

    # ── Return to counting («رفض العدّ») ───────────────────────────────────────

    @staticmethod
    def return_session(session, returned_by: str, reason: str, *, now):
        """Send a closed session back to counting (the owner, 8 Nov 2026: option أ).

        Its lines keep their counts; the counter corrects what is wrong and
        closes again. The reason is required; who, when and every line's count
        as it stood are kept (InventoryCountReturn). No entry is written.
        """
        from models import InventoryCountLine, InventoryCountReturn, db

        if session.status != 'closed':
            raise ValueError(f'لا يُرفض إلا عدٌّ مغلق بانتظار الاعتماد — الحالة الحالية: {session.status}')
        reason = (reason or '').strip()
        if not reason:
            raise ValueError('سبب الرفض مطلوب')
        counts = {str(ln.id): ln.counted_weight
                  for ln in InventoryCountLine.query.filter_by(session_id=session.id)}
        returned = InventoryCountReturn(session_id=session.id, returned_by=returned_by, returned_at=now,
                                        reason=reason, counts=counts)
        db.session.add(returned)
        session.status = 'counting'
        session.closed_at = None
        db.session.flush()
        return returned

    # ── Approve ───────────────────────────────────────────────────────────────

    @classmethod
    def approve_session(cls, session, approved_by: str, *, now, adjustment_reason: str = '',
                        adjustment_note: str = '') -> tuple:
        """Approve a closed session and write its difference entry.

        Returns (session, entry) -- entry None when nothing differs. Runs in the
        caller's transaction; a refusal (an unmapped role) refuses the approval.
        """
        if session.status != 'closed':
            raise ValueError(f'يجب إغلاق الجلسة أولاً — الحالة الحالية: {session.status}')
        if (session.session_type or 'periodic') == CLASSIFY:
            # a classification moves grams between categories: no karat may differ
            off = [r for r in cls.karat_review(session) if abs(r['difference']) > GRAM_TOLERANCE]
            if off:
                raise ValueError('جرد التصنيف لا يُغيّر وزن العيار: ' + '، '.join(
                    f"عيار {int(r['karat'])} يختلف {r['difference']:+,.3f} جم" for r in off))
            adjustment_reason = adjustment_reason or 'classification'
        from services.inventory_accounting_service import InventoryAccountingService
        entry = InventoryAccountingService.post_count_differences(
            session, by=approved_by, now=now, reason=adjustment_reason, note=adjustment_note)
        session.status = 'approved'
        session.approved_by = approved_by
        session.approved_at = now
        session.entry_id = entry.id if entry is not None else None
        return session, entry
