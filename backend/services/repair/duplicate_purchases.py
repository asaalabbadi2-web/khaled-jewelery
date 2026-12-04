"""Two purchases entered twice, the first left posted with no entry, retracted (the owner, 4 Dec 2026).

On 9 Feb 2026 the old delete path deleted the entries of purchases #32
(شركة مصاغ, 787,128.39, «إلغاء») and #36 (الجوهرة الأنيقة, 425,867.61,
«تعديل») and left both posted; each was entered again -- #52 (15 Feb, 798,337.32)
and #37 (9 Feb, 425,867.62) -- with its entry. The books hold the second alone
and are right (the owner: «حساب شركة مصاغ سليم في رصيده»). The first counted in
every reader of invoices and stood as a live gold obligation -- 1,406.17 g and
775.3 g of 21k the voucher's invoice picker offered (POSTED-INVOICE-NO-ENTRY-1).

What it writes: each first retracted the one way an invoice is
(services/invoice_rejection.reject_invoice_document): unposted, 'rejected', one
audit row saying which invoice it duplicated (an invoice has no note of its own). No entry: it has none,
and its twin's are untouched -- so the period lock, which guards entries, is not
reopened. Its obligation rows stay, the fixed record (ADR-028); a rejected
invoice is not a live obligation.

Only what is proven: the first posted and booked by no posted entry (the nightly
check's one rule), the twin posted and booked, the same supplier, and the same
gold owed karat by karat. Anything else is said and left. A second run finds
them done. Dry run by default (nothing written). The caller commits.
"""
from __future__ import annotations

import json

from models import AuditLog, Invoice, db

# The owner's word, 4 Dec 2026: the duplicate -> the invoice that stands in its place.
DUPLICATES = {32: 52, 36: 37}
ACTION = 'duplicate_purchase_retracted'
TOLERANCE = 0.0005


def _owed(invoice_id: int) -> dict:
    """What the invoice obliged, standing or not -- the record, read through the funnel."""
    from services.gold_allocation_service import recorded_obligations_for_invoice
    rows = recorded_obligations_for_invoice(invoice_id)
    out = {}
    for r in rows:
        out[int(r.karat)] = round(out.get(int(r.karat), 0.0) + float(r.weight or 0.0), 3)
    return out


def _plan(pairs: dict) -> tuple:
    from services.books_invariants import RETRACTED_INVOICE_STATUSES, check_posted_invoices_without_entry
    unbooked = {f.subject_key for f in check_posted_invoices_without_entry()}
    retract, done, skipped = [], [], []
    for dup_id, twin_id in sorted(pairs.items()):
        dup, twin = db.session.get(Invoice, dup_id), db.session.get(Invoice, twin_id)
        base = {'invoice_id': dup_id, 'twin_id': twin_id}
        if dup is None or twin is None:
            skipped.append({**base, 'why': 'الفاتورة أو بديلها غير موجود'})
            continue
        base.update({'number': dup.invoice_type_id, 'twin_number': twin.invoice_type_id,
                     'supplier_id': dup.supplier_id, 'total': round(float(dup.total or 0.0), 2),
                     'twin_total': round(float(twin.total or 0.0), 2)})
        if (dup.status or '') in RETRACTED_INVOICE_STATUSES and not dup.is_posted:
            done.append(base)
            continue
        why = None
        if not dup.is_posted or dup.invoice_type != 'شراء':
            why = 'ليست فاتورة شراء مرحّلة'
        elif f'invoice:{dup_id}' not in unbooked:
            why = 'لها قيد مرحّل: ليست بلا قيد'
        elif not twin.is_posted or (twin.status or '') in RETRACTED_INVOICE_STATUSES or f'invoice:{twin_id}' in unbooked:
            why = f'بديلها #{twin.invoice_type_id} لا يقف بقيده'
        elif dup.supplier_id != twin.supplier_id:
            why = 'بديلها لمورد آخر'
        else:
            owed, twin_owed = _owed(dup_id), _owed(twin_id)
            if not owed or set(owed) != set(twin_owed) or any(abs(owed[k] - twin_owed[k]) > TOLERANCE for k in owed):
                why = f'الذهب المستحق لا يطابق بديلها ({owed} مقابل {twin_owed})'
            else:
                base['gold_owed'] = owed
        if why:
            skipped.append({**base, 'why': why})
        else:
            retract.append(base)
    return retract, done, skipped


def retract(*, by: str, now, dry_run: bool = True, pairs: dict = None) -> dict:
    """{retracted, done, skipped} -- written unless *dry_run*."""
    from services.invoice_rejection import reject_invoice_document
    plan, done, skipped = _plan(DUPLICATES if pairs is None else pairs)
    if dry_run:
        return {'retracted': plan, 'done': done, 'skipped': skipped}
    for p in plan:
        inv = db.session.get(Invoice, p['invoice_id'])
        inv.is_posted, inv.posted_at, inv.posted_by = False, None, None
        db.session.flush()
        result = reject_invoice_document(inv, by=by, now=now)
        if 'refusal' in result:
            raise RuntimeError(f"#{p['invoice_id']}: {result['refusal']}")
        inv.status = 'rejected'
        db.session.add(AuditLog(user_name=by, action=ACTION, entity_type='invoice', entity_id=inv.id,
                                entity_number=str(inv.invoice_type_id), success=True,
                                details=json.dumps({**p, 'why': f"مكررة: أُعيد إدخالها #{p['twin_number']}"},
                                                   ensure_ascii=False, default=str)))
    db.session.flush()
    return {'retracted': plan, 'done': done, 'skipped': skipped}
