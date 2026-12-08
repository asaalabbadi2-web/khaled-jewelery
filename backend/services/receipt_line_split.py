"""A receipt line split by its pieces' weights, before its invoice is completed (the owner, 8 Dec 2026: «استلام
ذهب من مورد بوزن ٣٩٩.٧ من ديوان الذهب ولكن في الفاتورة ظهر الوزن كامل كسطر واحد وهي بالاصل سبايك مختلف اوزانها
واجورها» -- «مبلغ ثابت لكل سبيكة حسب حجمها» -- «موافق، ابدأ»).

A receipt line's wage is its invoice's, per gram (the owner, 9 Nov 2026; services/pieces.line_wages): bullion's
too, one line per bar size -- then the bars of a line, all of one weight, take one share each: the bar's fixed
wage. A line received whole and coded bar by bar is split here into one line per weight of its pieces:

- each weight its line: its pieces moved to it (receipt_item_id), its weight their sum, its count theirs, its
  supplier's weight its own; the line keeps the largest weight, the others follow it in order -- the order the
  invoice completing the receipt matches them in (services/receiving.completion_refusal);
- nothing else changes: the receipt's weight, its entry and its stock -- held by the receipt entry's lines by
  karat and category (StockLineAllocation), never by the invoice's line;
- refused, nothing written: its invoice completed; some of it not coded, a return or a rest closed over it, its
  supplier's weight other than its own, a correction of it (ADR-056: its before and after name the line as it
  stood), stones on it, a piece of it out of the stock; one weight only.
"""
from __future__ import annotations

import json

from models import AuditLog, Invoice, InvoiceItem, Item, db
from services.pieces import GRAM, PieceRefused, closed_rest, line_rest, piece_held, returned_loose


def split_by_piece_weight(line: InvoiceItem, *, by: str, now) -> list:
    """The line and its new siblings, one per weight of its pieces, the largest first."""
    line = InvoiceItem.query.with_for_update().get(line.id)
    invoice = Invoice.query.with_for_update().get(line.invoice_id)
    if invoice.invoice_type != 'شراء' or invoice.receiving_stage != 'received':
        raise PieceRefused('line_split_invoiced', 'يُقسَّم سطر الاستلام قبل إكمال فاتورته فقط')
    if returned_loose(line) > GRAM or InvoiceItem.query.filter_by(original_invoice_item_id=line.id).first():
        raise PieceRefused('line_split_returned', 'على هذا السطر مرتجع للمورد: لا يُقسَّم')
    from models import InvoiceCorrection
    if InvoiceCorrection.query.filter_by(invoice_item_id=line.id).first() is not None:
        raise PieceRefused('line_split_corrected', 'صُحّح هذا السطر بمستند تصحيح: لا يُقسَّم')
    if closed_rest(line) > GRAM:
        raise PieceRefused('line_split_rest_closed', 'أُقفل باقي هذا السطر: لا يُقسَّم')
    rest = line_rest(line)
    if rest > GRAM:
        raise PieceRefused('line_split_rest', f'رمّز السطر كله أولًا: باقيه {rest:.3f} جم')
    if float(line.stones_weight or 0.0) > GRAM:
        raise PieceRefused('line_split_stones', 'سطر بفصوص لا يُقسَّم بأوزان قطعه')
    supplier = line.supplier_weight
    if supplier is not None and abs(float(supplier) - float(line.weight or 0.0)) > GRAM:
        raise PieceRefused('line_split_supplier_weight',
                           'وزن المورد لهذا السطر غير وزنه المستلَم: يُسوّى الفرق أولًا ثم يُقسَّم')
    pieces = (Item.query.filter(Item.receipt_item_id == line.id, Item.uncoded_at.is_(None))
              .order_by(Item.id).with_for_update().all())
    for piece in pieces:
        if piece_held(piece.id) <= GRAM:
            raise PieceRefused('line_split_piece_out', f'القطعة {piece.item_code} ليست في المخزون: لا يُقسَّم السطر')
    groups: dict = {}
    for piece in pieces:
        groups.setdefault(round(float(piece.weight or 0.0), 3), []).append(piece)
    if len(groups) < 2:
        raise PieceRefused('line_split_one_weight', 'قطع هذا السطر كلها بوزن واحد: لا يُقسَّم')

    ordered = sorted(groups.items(), key=lambda kv: kv[0], reverse=True)
    weights = [round(sum(float(p.weight or 0.0) for p in group), 3) for _, group in ordered]
    # a rest within the scale's drift stays on the line it was on
    weights[0] = round(weights[0] + round(float(line.weight or 0.0) - sum(weights), 3), 3)
    line.weight, line.quantity = weights[0], len(ordered[0][1])
    if supplier is not None:
        line.supplier_weight = weights[0]
    lines = [line]
    for (_, group), weight in zip(ordered[1:], weights[1:]):
        sibling = InvoiceItem(invoice_id=line.invoice_id, name=line.name, karat=line.karat,
                              category_id=line.category_id, weight=weight, quantity=len(group),
                              supplier_weight=weight if supplier is not None else None,
                              price=0.0, wage=0.0, net=0.0, tax=0.0, standing_weight=0.0, stones_weight=0.0,
                              weight_source=line.weight_source)
        db.session.add(sibling)
        lines.append(sibling)
    db.session.flush()
    for target, (_, group) in zip(lines, ordered):
        for piece in group:
            piece.receipt_item_id = target.id
    db.session.flush()
    AuditLog.log_action(user_name=by, action='receipt_line_split', entity_type='InvoiceItem', entity_id=line.id,
                        entity_number=str(invoice.invoice_type_id),
                        details=json.dumps({'invoice_id': invoice.id,
                                            'lines': [{'id': l.id, 'bar': bar, 'count': len(group),
                                                       'weight': l.weight}
                                                      for l, (bar, group) in zip(lines, ordered)],
                                            'at': now.isoformat()}, ensure_ascii=False))
    return lines
