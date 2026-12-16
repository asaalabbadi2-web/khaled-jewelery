"""Inventory API Blueprint — /api/inventory/ (ADR-045: the stock is the entry lines)

Endpoints:
    GET  /balance                  المخزون لكل (موقع × تصنيف × عيار)
    GET  /balance/summary          الإجمالي بالموقع وبالعيار، ونصيب «بلا تصنيف»
    GET  /count                    قائمة جلسات الجرد
    POST /count                    فتح جلسة جرد لموقع أو لكل المواقع
    GET  /count/<id>               تفاصيل جلسة + سطورها
    PUT  /count/<id>/entry         تسجيل عدّ فعلي لسطر
    POST /count/<id>/close         إغلاق الجلسة (تحضير للاعتماد)
    POST /count/<id>/return        رفض العدّ: إعادة جلسة مغلقة إلى العدّ بسبب
    POST /count/<id>/approve       اعتماد الجلسة + قيد فروق الجرد في الدفاتر
    POST /count/<id>/cancel        إلغاء جلسة مفتوحة
    GET  /adjustment-reasons       أسباب فروق الجرد المقننة
    GET  /reconciliation           الدفاتر والمصنَّف وآخر جرد لكل (موقع × عيار)
    GET  /health                   ما قد يكون خطأً في المخزون

The old inventory ledger's manual adjustment, its view and its backfill are
retired with it (ADR-045 C3): a difference is a count, and a count is an entry.

Permissions:
    inventory.view    → GET  balance, balance/summary, count, count/<id>, adjustment-reasons
    inventory.count   → POST count, PUT entry, POST close, POST cancel
    inventory.approve → POST approve, POST return, GET reconciliation, GET health
"""
from __future__ import annotations

from datetime import datetime
from flask import Blueprint, request, jsonify, g

from auth_decorators import require_permission
from models import db, Category, InventoryCountLine, InventoryCountReturn, InventoryCountSession, SafeBox

# ── Adjustment reason codes ───────────────────────────────────────────────────
# Source of truth for the coded reason list.  Flutter reads this via
# GET /inventory/adjustment-reasons — do NOT hardcode reasons in the client.
# After 3–5 Pilot cycles, run:
#   SELECT reason, COUNT(*) FROM inventory_adjustment GROUP BY reason ORDER BY 2 DESC
# to see the distribution and decide whether SKU/Barcode investment is justified.
# The list lives with the entry that says its labels (services/inventory_accounting_service).
from services.inventory_accounting_service import ADJUSTMENT_REASONS, CLASSIFICATION_REASON  # noqa: E402
_VALID_REASON_CODES = {r['code'] for r in ADJUSTMENT_REASONS}
_REASON_REQUIRES_NOTE = {r['code']: r['requires_note'] for r in ADJUSTMENT_REASONS}

# Category name cache — populated lazily, cleared on first request after restart
_category_name_cache: dict[int, str] = {}

def _category_name(category_id) -> str | None:
    if category_id is None:
        return None
    if category_id not in _category_name_cache:
        cat = Category.query.get(category_id)
        _category_name_cache[category_id] = cat.name if cat else f'#{category_id}'
    return _category_name_cache[category_id]

inventory_bp = Blueprint('inventory', __name__, url_prefix='/api/inventory')


# ── helpers ───────────────��──────────────────────────────��────────────────────

def _current_user() -> str:
    u = getattr(g, 'current_user', None)
    if u is None:
        return 'unknown'
    return getattr(u, 'username', None) or getattr(u, 'email', None) or str(u.id)


def _get_session_or_404(session_id: int):
    s = InventoryCountSession.query.get(session_id)
    if s is None:
        return None, jsonify({'error': 'جلسة الجرد غير موجودة', 'session_id': session_id}), 404
    return s, None, None


def _resolve_reason(raw: str) -> str | None:
    """Return the canonical code for a reason; None if unrecognised."""
    if not raw:
        return None
    if raw in _VALID_REASON_CODES:
        return raw
    # Accept legacy labels for backward compat
    match = next((r['code'] for r in ADJUSTMENT_REASONS if r['label'] == raw), None)
    return match


def _err(msg: str, code: int = 400):
    return jsonify({'error': msg}), code


# ── Balance ───────────────���─────────────────────────────��─────────────────────

@inventory_bp.route('/locations', methods=['GET'])
@require_permission('inventory.view')
def get_locations():
    """The stock screen (INV-1, ADR-086): each stock location by karat from the
    books, its last approved count and open session, by section. One reader in
    place of the balance, its summary, the reconciliation and the health."""
    from services.stock_ledger import stock_locations
    return jsonify(stock_locations(now=datetime.now())), 200


# ── Count Sessions ────────────────────────���──────────────────────────���────────

@inventory_bp.route('/count', methods=['GET'])
@require_permission('inventory.view')
def list_count_sessions():
    """قائمة جلسات الج��د مع فلاتر.

    Query params:
        branch_id (int)
        status    (str): open | counting | closed | approved
        limit     (int): default 50
    """
    q = InventoryCountSession.query

    branch_id = request.args.get('branch_id', type=int)
    status = request.args.get('status')
    limit = min(request.args.get('limit', 50, type=int), 200)

    if branch_id is not None:
        q = q.filter_by(branch_id=branch_id)
    if status:
        q = q.filter_by(status=status)

    sessions = q.order_by(InventoryCountSession.id.desc()).limit(limit).all()
    return jsonify([_session_summary(s) for s in sessions]), 200


@inventory_bp.route('/count', methods=['POST'])
@require_permission('inventory.count')
def open_count_session():
    """فتح جلسة جرد جديدة وتعبئة السطور من الأرصدة الحالية.

    Body (JSON):
        safe_box_id (int, optional) -- one stock location; omitted: every one (ADR-045 C1)
        branch_id   (int, optional)
        notes       (str, optional)
    """
    from services.inventory_count_service import InventoryCountService

    data = request.get_json(silent=True) or {}
    branch_id = data.get('branch_id')
    safe_box_id = data.get('safe_box_id')

    # blind_count=True by default — manager may pass false for spot-checks
    blind_count = data.get('blind_count', True)
    if not isinstance(blind_count, bool):
        blind_count = str(blind_count).lower() not in ('false', '0', 'no')

    session_type = data.get('session_type', 'periodic')

    try:
        session = InventoryCountService.open_session(
            branch_id=branch_id,
            opened_by=_current_user(),
            now=datetime.now(),
            notes=data.get('notes', ''),
            blind_count=blind_count,
            session_type=session_type,
            safe_box_id=int(safe_box_id) if safe_box_id else None,
        )
        db.session.flush()
        if session_type == 'opening':
            InventoryCountService.populate_opening_lines(session)
        else:
            InventoryCountService.populate_lines(session)
        db.session.commit()
        return jsonify(_session_detail(session)), 201
    except ValueError as e:
        db.session.rollback()
        return _err(str(e))
    except Exception as e:
        db.session.rollback()
        return _err(f'خطأ في فتح الجلسة: {e}', 500)


@inventory_bp.route('/count/<int:session_id>', methods=['GET'])
@require_permission('inventory.view')
def get_count_session(session_id: int):
    """تفاصيل جلسة الجرد مع كامل سطورها."""
    s, err, code = _get_session_or_404(session_id)
    if err:
        return err, code
    return jsonify(_session_detail(s)), 200


@inventory_bp.route('/count/<int:session_id>/entry', methods=['PUT'])
@require_permission('inventory.count')
def record_count_entry(session_id: int):
    """تسجيل (أو تحديث) العدّ الفعلي لـ bucket واحد.

    Body (JSON):
        category_id    (int,   required; null -- «بلا تصنيف»)
        karat          (float, required)
        counted_weight (float, required)
        safe_box_id    (int,   required when the session counts every location)
        weight_source  ('scale' | 'typed', optional -- where the weight came from, ADR-106)
    """
    from services.inventory_count_service import InventoryCountService

    s, err, code = _get_session_or_404(session_id)
    if err:
        return err, code

    data = request.get_json(silent=True) or {}
    category_id = data.get('category_id')
    karat = data.get('karat')
    counted_weight = data.get('counted_weight')

    if 'category_id' not in data or karat is None or counted_weight is None:
        return _err('category_id و karat و counted_weight مطلوبة')

    try:
        line = InventoryCountService.record_count(
            session=s,
            category_id=category_id,
            karat=float(karat),
            counted_weight=float(counted_weight),
            counted_by=_current_user(),
            now=datetime.now(),
            safe_box_id=data.get('safe_box_id'),
            weight_source=data.get('weight_source'),
        )
        is_opening = getattr(s, 'session_type', 'periodic') == 'opening'
        db.session.commit()
        return jsonify(_count_line(line, reveal_expected=_should_reveal_expected(s), is_opening=is_opening)), 200
    except ValueError as e:
        db.session.rollback()
        return _err(str(e))
    except Exception as e:
        db.session.rollback()
        return _err(f'خطأ في تسجيل العدّ: {e}', 500)


def _stands_answer(s, safe_box_id, category_id):
    from services.stand_count import stands_view
    view = stands_view(s, safe_box_id=safe_box_id, category_id=category_id)
    line = view.pop('line')
    is_opening = getattr(s, 'session_type', 'periodic') == 'opening'
    view['line'] = (_count_line(line, reveal_expected=_should_reveal_expected(s), is_opening=is_opening)
                    if line is not None else None)
    return view


@inventory_bp.route('/count/<int:session_id>/stands', methods=['GET'])
@require_permission('inventory.count')
def count_bucket_stands(session_id: int):
    """A bucket's stands and what each weighed, what is off them, and its line (ADR-114 س4).

    Query: safe_box_id, category_id.
    """
    s, err, code = _get_session_or_404(session_id)
    if err:
        return err, code
    try:
        safe_box_id = int(request.args.get('safe_box_id') or s.safe_box_id)
        category_id = int(request.args['category_id'])
    except (KeyError, TypeError, ValueError):
        return _err('safe_box_id و category_id مطلوبان')
    return jsonify(_stands_answer(s, safe_box_id, category_id)), 200


@inventory_bp.route('/count/<int:session_id>/stand-readings', methods=['POST'])
@require_permission('inventory.count')
def count_stand_reading(session_id: int):
    """A stand weighed -- or what is off the stands (stand_id null) -- its empty
    weight off; the line its readings' sum (ADR-114 س4).

    Body (JSON): safe_box_id, category_id, stand_id (or null), gross_grams,
    weight_source ('scale' | 'typed').
    """
    from services.stand_count import read_stand

    s, err, code = _get_session_or_404(session_id)
    if err:
        return err, code
    data = request.get_json(silent=True) or {}
    try:
        safe_box_id = int(data.get('safe_box_id') or s.safe_box_id)
        category_id = int(data['category_id'])
    except (KeyError, TypeError, ValueError):
        return _err('safe_box_id و category_id مطلوبان')
    try:
        read_stand(s, safe_box_id=safe_box_id, category_id=category_id, stand_id=data.get('stand_id'),
                   gross=data.get('gross_grams'), source=data.get('weight_source'), by=_current_user(),
                   now=datetime.now())
        db.session.commit()
    except ValueError as e:
        db.session.rollback()
        return _err(str(e))
    return jsonify(_stands_answer(s, safe_box_id, category_id)), 200


@inventory_bp.route('/count/<int:session_id>/close', methods=['POST'])
@require_permission('inventory.count')
def close_count_session(session_id: int):
    """إغلاق الجلسة.

    Body (JSON):
        force (bool, default false) — إغلاق حتى مع وجود أصناف لم تُعدّ.
            يُستخدم عندما تكون بعض القطع خارج المحل (عند الصائغ، مرهونة…).
            الأصناف غير المعدودة تظهر في تقرير المطابقة كـ "غير محدد".
    """
    from services.inventory_count_service import InventoryCountService

    s, err, code = _get_session_or_404(session_id)
    if err:
        return err, code

    data = request.get_json(silent=True) or {}
    force = bool(data.get('force', False))
    zero_uncounted = bool(data.get('zero_uncounted', False))

    try:
        uncounted = InventoryCountService.close_session(
            s, force=force, zero_uncounted=zero_uncounted, now=datetime.now(),
            stands_missing_reason=data.get('stands_missing_reason') or '',
        )
        db.session.commit()
        resp = _session_summary(s)
        if uncounted:
            resp['warning'] = f'{uncounted} صنف لم يُعدّ — تم الإغلاق بالقوة'
        return jsonify(resp), 200
    except ValueError as e:
        db.session.rollback()
        return _err(str(e))
    except Exception as e:
        db.session.rollback()
        return _err(f'خطأ في إغلاق الجلسة: {e}', 500)


@inventory_bp.route('/count/<int:session_id>/cancel', methods=['POST'])
@require_permission('inventory.count')
def cancel_count_session(session_id: int):
    """إلغاء جلسة فُتحت بالخطأ (فرع خاطئ، تهيئة خاطئة).

    فقط الجلسات بحالة open أو counting يمكن إلغاؤها.
    الجلسات المغلقة أو المعتمدة لا يمكن إلغاؤها.
    """
    s, err, code = _get_session_or_404(session_id)
    if err:
        return err, code

    if s.status not in ('open', 'counting'):
        return _err(f'لا يمكن إلغاء جلسة بحالة "{s.status}" — فقط الجلسات المفتوحة قابلة للإلغاء')

    s.status = 'cancelled'
    s.closed_at = datetime.now()
    try:
        db.session.commit()
        return jsonify(_session_summary(s)), 200
    except Exception as e:
        db.session.rollback()
        return _err(f'خطأ في إلغاء الجلسة: {e}', 500)


@inventory_bp.route('/adjustment-reasons', methods=['GET'])
@require_permission('inventory.view')
def get_adjustment_reasons():
    """قائمة أسباب التسوية المقننة — مصدر الحقيقة للـ Flutter dropdown."""
    return jsonify(ADJUSTMENT_REASONS), 200


@inventory_bp.route('/count/<int:session_id>/return', methods=['POST'])
@require_permission('inventory.approve')
def return_count_session(session_id: int):
    """رفض العدّ: جلسة مغلقة ترجع «قيد العدّ» بأسطرها (المالك، 8 نوفمبر 2026، الخيار أ).

    Body (JSON): reason (str, required). لا يُكتب قيد.
    """
    from services.inventory_count_service import InventoryCountService

    s = InventoryCountSession.query.with_for_update().get(session_id)
    if s is None:
        return _err('جلسة الجرد غير موجودة', 404)
    data = request.get_json(silent=True) or {}
    try:
        InventoryCountService.return_session(s, returned_by=_current_user(), reason=data.get('reason') or '',
                                             now=datetime.now())
        db.session.commit()
        return jsonify(_session_detail(s)), 200
    except ValueError as e:
        db.session.rollback()
        return _err(str(e))


@inventory_bp.route('/count/<int:session_id>/approve', methods=['POST'])
@require_permission('inventory.approve')
def approve_count_session(session_id: int):
    """اعتماد الجلسة — يكتب قيد فروق الجرد في الدفاتر (ADR-045 C1).

    Body (JSON):
        reason (str, required for periodic sessions with variance)
               يجب أن يكون code أو label من ADJUSTMENT_REASONS.
               مثال: "counting_error" أو "خطأ عدّ"
    """
    from services.inventory_count_service import InventoryCountService

    # SELECT FOR UPDATE prevents two concurrent approval requests from both
    # reading status='closed' and creating duplicate adjustment entries.
    s = InventoryCountSession.query.with_for_update().get(session_id)
    if s is None:
        return _err('جلسة الجرد غير موجودة', 404)

    data = request.get_json(silent=True) or {}
    raw_code = (data.get('reason_code') or data.get('reason') or '').strip()
    note     = (data.get('note') or '').strip()

    reason_code = _resolve_reason(raw_code)
    session_type = getattr(s, 'session_type', None) or 'periodic'
    is_periodic = session_type == 'periodic'

    if session_type == 'classify':
        # a classification moves grams between categories: its reason is itself (19 Nov 2026), whatever is sent --
        # the screen approves it with a confirm alone, and sent «OTHER», which asked a note: «تعذر اعتماد الجرد ب
        # other يتطلب ملاحظه توضيحية» (the owner, 16 Dec 2026)
        reason_code = CLASSIFICATION_REASON
    elif is_periodic:
        if reason_code is None:
            valid = '، '.join(f'{r["label"]} ({r["code"]})' for r in ADJUSTMENT_REASONS)
            return _err(f'reason_code مطلوب ومقبول: {valid}')
        # the reason is the counter's choice here: the one that needs a note has it
        if _REASON_REQUIRES_NOTE.get(reason_code) and not note:
            return _err(f'سبب "{reason_code}" يتطلب ملاحظة توضيحية (note)')
    elif reason_code is None:
        reason_code = 'OTHER'

    try:
        session, entry = InventoryCountService.approve_session(
            session=s,
            approved_by=_current_user(),
            now=datetime.now(),
            adjustment_reason=reason_code,
            adjustment_note=note,
        )
        db.session.commit()
        # The differences are an entry in the books now (ADR-045 C1), not an
        # adjustment of the retired inventory ledger.
        return jsonify({
            'session': _session_summary(session),
            'entry': ({'id': entry.id, 'entry_number': entry.entry_number} if entry else None),
            'adjustment': None,
        }), 200
    except ValueError as e:
        db.session.rollback()
        return _err(str(e))
    except Exception as e:
        db.session.rollback()
        return _err(f'خطأ في اعتماد الجلسة: {e}', 500)


# ── Reports ───────────────────────────────────────────────────────────────────

# ── Serialisers ──────────────────────��────────────────────────────────────────

def _session_summary(s) -> dict:
    return {
        'id':                 s.id,
        'branch_id':          s.branch_id,
        'safe_box_id':        s.safe_box_id,
        'safe_box_name':      _safe_box_name(s.safe_box_id),
        'entry_id':           s.entry_id,
        'status':             s.status,
        'lines_total':        InventoryCountLine.query.filter_by(session_id=s.id).count(),
        'lines_counted':      InventoryCountLine.query.filter_by(session_id=s.id)
                              .filter(InventoryCountLine.counted_weight.isnot(None)).count(),
        'session_type':       getattr(s, 'session_type', 'periodic') or 'periodic',
        'blind_count':        getattr(s, 'blind_count', True),
        'snapshot_ledger_id': s.snapshot_ledger_id,
        'opened_by':          s.opened_by,
        'opened_at':          s.opened_at.isoformat() if s.opened_at else None,
        'closed_at':          s.closed_at.isoformat() if s.closed_at else None,
        'approved_by':        s.approved_by,
        'approved_at':        s.approved_at.isoformat() if s.approved_at else None,
        'notes':              s.notes,
    }


def _session_detail(s) -> dict:
    summary = _session_summary(s)
    reveal = _should_reveal_expected(s)
    is_opening = getattr(s, 'session_type', 'periodic') == 'opening'
    returns = (InventoryCountReturn.query.filter_by(session_id=s.id)
               .order_by(InventoryCountReturn.returned_at.desc(), InventoryCountReturn.id.desc()).all())
    last = returns[0].counts if returns else None
    summary['lines'] = [_count_line(ln, reveal_expected=reveal, is_opening=is_opening, returned=last)
                        for ln in s.lines]
    summary['returns'] = [{'by': r.returned_by, 'at': r.returned_at.isoformat(), 'reason': r.reason}
                          for r in returns]
    # each karat's books against the counted, once the count may be compared (ADR-086)
    from services.inventory_count_service import InventoryCountService
    summary['by_karat'] = InventoryCountService.karat_review(s) if reveal else None
    return summary


def _safe_box_name(safe_box_id):
    if not safe_box_id:
        return None
    box = db.session.get(SafeBox, int(safe_box_id))
    return box.name if box else None


def _bucket_stands_count(ln) -> int:
    from services.stand_count import bucket_stands
    return len(bucket_stands(ln.safe_box_id, ln.category_id)) if ln.category_id is not None else 0


def _count_line(ln, reveal_expected: bool = False, is_opening: bool = False, returned: dict | None = None) -> dict:
    """Serialise a count line.

    Defaults to reveal_expected=False (fail-secure).
    Callers must explicitly pass reveal_expected=True or use _should_reveal_expected().
    When False: expected_weight, expected_ledger_id, and variance are omitted from
    the response, preventing any client from reading the expected value during a
    blind-count session — regardless of UI logic.
    """
    return {
        'id':               ln.id,
        'session_id':       ln.session_id,
        'branch_id':        ln.branch_id,
        'safe_box_id':      ln.safe_box_id,
        'safe_box_name':    _safe_box_name(ln.safe_box_id),
        'category_id':      ln.category_id,
        'category_name':    _category_name(ln.category_id),
        'karat':            ln.karat,
        'expected_weight':  None if is_opening else (round(float(ln.expected_weight or 0), 4) if reveal_expected else None),
        'expected_ledger_id': None if is_opening else (ln.expected_ledger_id if reveal_expected else None),
        'counted_weight':   round(float(ln.counted_weight), 4) if ln.counted_weight is not None else None,
        'variance':         None if is_opening else (round(float(ln.variance), 4) if ln.variance is not None and reveal_expected else None),
        'counted_by':       ln.counted_by,
        'counted_at':       ln.counted_at.isoformat() if ln.counted_at else None,
        'notes':            ln.notes,
        'weight_source':    ln.weight_source,
        # its bucket's stands at work: counted by them, not typed (ADR-114 س4)
        'stands':           _bucket_stands_count(ln),
        # its count when the approver last sent the session back (رفض العدّ), or
        # absent -- never returned
        **({'count_before_return': returned.get(str(ln.id))} if returned is not None else {}),
    }


def _should_reveal_expected(session) -> bool:
    """True when expected_weight may be shown to the client.

    Rules:
      - Non-blind sessions: always reveal
      - Blind sessions: reveal only after session is closed or approved
    """
    blind = getattr(session, 'blind_count', True)
    if not blind:
        return True
    return session.status in ('closed', 'approved')

