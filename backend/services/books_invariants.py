"""The books, checked against each other — every night, and never touched.

Every incident of September 2026 was found by a person reconciling by hand,
weeks or months late; none by the system. The attribution table held zero rows
for its whole life. 92,385.00 of posted receipts read as zero in the safe-box
statements for four months. A rejected invoice distorted a supplier's balance,
and deleting it doubled the distortion. Each was visible in the data the day it
happened, to anything that looked.

This module looks. Each check below asserts one agreement between records that
must agree, and returns the FACTS where they do not -- never a count, so a
finding can always name what it is about.

It REPORTS. It never repairs. A job that silently heals a divergence destroys
the only evidence that some writer is wrong, and the wrong writer then keeps
writing. Findings go to ReconciliationFinding, the table designed as "one
source of truth for all operational gaps"; tests/test_books_invariants.py::
TestReportOnly proves no financial table is touched.

THE ALARM IS A CHANGE, NOT A STATE. The first run will report historical damage
-- five safe boxes have drifted for months. That is a baseline, visible until
corrected. What matters each morning is what is NEW, or what MOVED: a drift that
grows is a writer still damaging the statement tonight. So a finding whose
magnitude changes is closed with its old value and reopened with the new one,
and "what happened last night" is simply the findings opened by the last run.

Witnessed on the reference bench (seven restored production snapshots): the
difference in findings between the snapshot before and after invoice 3132 was
deleted is exactly {+ORPHAN_POSTED_ENTRY 7413, -UNPOSTED_ENTRY_IN_LIMBO 7410,
7411, 7414} -- the reversal that doubled the supplier's gold, and the entries
that had been distorting it since the invoice was rejected. The pre-existing
safe-box comparison did not move across that incident: the delete removed both
sides. Entry-level checks exist because balance comparisons are blind to that.
"""
from __future__ import annotations

import json
from datetime import datetime
from typing import NamedTuple, Optional

from sqlalchemy.orm import aliased
from sqlalchemy import and_, exists, func, or_

from models import (
    Invoice,
    JournalEntry,
    JournalEntryLine,
    ReconciliationFinding,
    SafeBox,
    Voucher,
    VoucherAccountLine,
    VoucherInvoiceGoldAttribution,
    WeightClosingOrder,
    db,
)
from services.safebox_subledger import (
    DRIFT_THRESHOLD, GOLD_DRIFT_THRESHOLD, gold_subledger_by_box, subledger_totals_by_box,
)

SOURCE = 'books_invariants'

ORPHAN_POSTED_ENTRY = 'ORPHAN_POSTED_ENTRY'
UNPOSTED_ENTRY_IN_LIMBO = 'UNPOSTED_ENTRY_IN_LIMBO'
POSTED_ENTRY_OF_UNPOSTED_INVOICE = 'POSTED_ENTRY_OF_UNPOSTED_INVOICE'
GOLD_ATTRIBUTION_MISSING = 'GOLD_ATTRIBUTION_MISSING'
SAFEBOX_SUBLEDGER_DRIFT = 'SAFEBOX_SUBLEDGER_DRIFT'
SAFEBOX_GOLD_DRIFT = 'SAFEBOX_GOLD_DRIFT'
RETRACTED_INVOICE_POSTED = 'RETRACTED_INVOICE_POSTED'
OPEN_CLOSING_OF_RETRACTED_INVOICE = 'OPEN_CLOSING_OF_RETRACTED_INVOICE'
COMMISSION_NOT_WRITTEN = 'COMMISSION_NOT_WRITTEN'
ENTRY_WEIGHT_UNBALANCED = 'ENTRY_WEIGHT_UNBALANCED'
STOCK_ALLOCATION_INVALID = 'STOCK_ALLOCATION_INVALID'
STOCK_UNCLASSIFIED_NEGATIVE = 'STOCK_UNCLASSIFIED_NEGATIVE'
ROLE_NOT_MAPPED = 'ROLE_NOT_MAPPED'
CLEARING_DUE_DRIFT = 'CLEARING_DUE_DRIFT'
GOLD_COST_DRIFT = 'GOLD_COST_DRIFT'
GOLD_MOVED_UNVALUED = 'GOLD_MOVED_UNVALUED'
GOLD_WITH_PARTY_ADRIFT = 'GOLD_WITH_PARTY_ADRIFT'
BONUS_RUN_FAILED = 'BONUS_RUN_FAILED'
KARAT_CONVERSION_ADRIFT = 'KARAT_CONVERSION_ADRIFT'
PERIOD_EXPENSE_LEDGER_DRIFT = 'PERIOD_EXPENSE_LEDGER_DRIFT'
PERIOD_EXPENSE_MONTH_MISSING = 'PERIOD_EXPENSE_MONTH_MISSING'
CASH_SAFE_HOLDS_GOLD = 'CASH_SAFE_HOLDS_GOLD'
GROUP_ACCOUNT_POSTED = 'GROUP_ACCOUNT_POSTED'
ATTACHMENT_LEFT_PENDING = 'ATTACHMENT_LEFT_PENDING'
PIECES_BEYOND_CATEGORY = 'PIECES_BEYOND_CATEGORY'
STOCK_KIND_MIXED = 'STOCK_KIND_MIXED'
BACKUP_TOOLS_MISMATCH = 'BACKUP_TOOLS_MISMATCH'
WAGES_NOT_ALLOCATED = 'WAGES_NOT_ALLOCATED'
WAGE_POOL_NEGATIVE = 'WAGE_POOL_NEGATIVE'
WAGE_POOL_OVERSOLD = 'WAGE_POOL_OVERSOLD'
PIECE_SPLIT_UNBALANCED = 'PIECE_SPLIT_UNBALANCED'
RETURNED_PIECE_UNLABELED = 'RETURNED_PIECE_UNLABELED'
UNCONFIRMED_DEPOSIT = 'UNCONFIRMED_DEPOSIT'
MISSING_COMMISSION_TAX_INVOICE = 'MISSING_COMMISSION_TAX_INVOICE'
POSTED_INVOICE_WITHOUT_ENTRY = 'POSTED_INVOICE_WITHOUT_ENTRY'

KINDS = (
    ORPHAN_POSTED_ENTRY,
    UNPOSTED_ENTRY_IN_LIMBO,
    GOLD_ATTRIBUTION_MISSING,
    SAFEBOX_SUBLEDGER_DRIFT,
    SAFEBOX_GOLD_DRIFT,
    RETRACTED_INVOICE_POSTED,
    OPEN_CLOSING_OF_RETRACTED_INVOICE,
    COMMISSION_NOT_WRITTEN,
    ENTRY_WEIGHT_UNBALANCED,
    STOCK_ALLOCATION_INVALID,
    STOCK_UNCLASSIFIED_NEGATIVE,
    ROLE_NOT_MAPPED,
    CLEARING_DUE_DRIFT,
    GOLD_COST_DRIFT,
    GOLD_MOVED_UNVALUED,
    GOLD_WITH_PARTY_ADRIFT,
    BONUS_RUN_FAILED,
    KARAT_CONVERSION_ADRIFT,
    PERIOD_EXPENSE_LEDGER_DRIFT,
    PERIOD_EXPENSE_MONTH_MISSING,
    CASH_SAFE_HOLDS_GOLD,
    GROUP_ACCOUNT_POSTED,
    ATTACHMENT_LEFT_PENDING,
    PIECES_BEYOND_CATEGORY,
    STOCK_KIND_MIXED,
    BACKUP_TOOLS_MISMATCH,
    WAGES_NOT_ALLOCATED,
    WAGE_POOL_NEGATIVE,
    WAGE_POOL_OVERSOLD,
    PIECE_SPLIT_UNBALANCED,
    RETURNED_PIECE_UNLABELED,
    UNCONFIRMED_DEPOSIT,
    MISSING_COMMISSION_TAX_INVOICE,
    POSTED_INVOICE_WITHOUT_ENTRY,
)

# An invoice in one of these states is retracted: its entries must not count
# anywhere. Any other unposted invoice is awaiting approval.
RETRACTED_INVOICE_STATUSES = ('rejected', 'cancelled')

# A magnitude that moves by less than this has not moved. Policy (ADR-030).
METRIC_EPSILON = 0.005

# A pool's value in the books against its replay: within this, the cents each
# posting rounds to. Policy (ADR-042 phase 3).
GOLD_COST_TOLERANCE = 1.00

# DRIFT_THRESHOLD is services/safebox_subledger.py's: the reconciliation screen
# reads the same one, so the two cannot disagree about what counts as drift.


class Fact(NamedTuple):
    kind: str
    subject_key: str
    metric: Optional[float]
    detail: dict


def _entry_cash(entry_ids) -> dict:
    """{journal_entry_id: sum of its live lines' cash debit} -- the size of an entry."""
    if not entry_ids:
        return {}
    rows = (
        db.session.query(JournalEntryLine.journal_entry_id,
                         func.coalesce(func.sum(JournalEntryLine.cash_debit), 0.0))
        .filter(JournalEntryLine.journal_entry_id.in_(list(entry_ids)))
        .filter(func.coalesce(JournalEntryLine.is_deleted, False) == False)  # noqa: E712
        .group_by(JournalEntryLine.journal_entry_id)
        .all()
    )
    return {int(r[0]): round(float(r[1] or 0.0), 2) for r in rows}


# ======================================================================
# The checks
# ======================================================================

def _not_reversed():
    """An entry with a posted reversal no longer counts -- corrected by an entry,
    as stage 4 corrects (services/repair/rejected_invoice_reversal.py), or as a
    cancelled voucher is: its entry stands and its voucher_reversal takes it back
    (3303's receipt 7864 and REV-2026-00047 were reported as damage, 10 Oct 2026)."""
    rev = aliased(JournalEntry)
    voucher_rev = aliased(JournalEntry)
    return and_(
        ~exists().where(and_(rev.reference_type == 'journal_entry_reversal', rev.reference_id == JournalEntry.id,
                             func.coalesce(rev.is_posted, False) == True,  # noqa: E712
                             func.coalesce(rev.is_deleted, False) == False)),  # noqa: E712
        ~exists().where(and_(Voucher.journal_entry_id == JournalEntry.id,
                             Voucher.status == 'cancelled',
                             voucher_rev.reference_type == 'voucher_reversal',
                             voucher_rev.reference_id == Voucher.id,
                             func.coalesce(voucher_rev.is_posted, False) == True,  # noqa: E712
                             func.coalesce(voucher_rev.is_deleted, False) == False)),  # noqa: E712
    )


def _moves_something():
    """An entry with no non-zero live line moves no balance: nothing to report.
    REV-00014 is one -- a reversal of voucher 638 written with no lines."""
    line = aliased(JournalEntryLine)
    cols = [line.cash_debit, line.cash_credit] + [
        getattr(line, f'{side}_{k}') for side in ('debit', 'credit') for k in ('18k', '21k', '22k', '24k', 'weight')]
    return exists().where(and_(line.journal_entry_id == JournalEntry.id,
                               func.coalesce(line.is_deleted, False) == False,  # noqa: E712
                               or_(*[func.coalesce(c, 0.0) != 0 for c in cols])))


def check_orphan_posted_entries() -> list:
    """A posted entry whose document is gone.

    It still counts in every balance it touches, and nothing can ever reverse it
    through its document again. Reversal 7413 was this: left posted when invoice
    3132's delete took its original, it doubled supplier 15's gold distortion
    (-20.742 -> -41.485 g-eq).
    """
    rows = (
        db.session.query(JournalEntry.id, JournalEntry.entry_number,
                         JournalEntry.reference_type, JournalEntry.reference_id)
        .filter(func.coalesce(JournalEntry.is_deleted, False) == False)  # noqa: E712
        .filter(func.coalesce(JournalEntry.is_posted, False) == True)  # noqa: E712
        .filter(_not_reversed())
        .filter(_moves_something())
        .filter(or_(
            and_(JournalEntry.reference_type.in_(['voucher', 'voucher_reversal']),
                 ~exists().where(Voucher.id == JournalEntry.reference_id)),
            and_(JournalEntry.reference_type.in_(['invoice', 'invoice_payments']),
                 JournalEntry.reference_id.isnot(None),
                 ~exists().where(Invoice.id == JournalEntry.reference_id)),
        ))
        .all()
    )
    cash = _entry_cash([r.id for r in rows])
    return [
        Fact(ORPHAN_POSTED_ENTRY, f'journal_entry:{r.id}', cash.get(int(r.id), 0.0), {
            'entry_number': r.entry_number,
            'missing': f'{r.reference_type}:{r.reference_id}',
            'cash_debit': cash.get(int(r.id), 0.0),
        })
        for r in rows
    ]


def check_unposted_entries_in_limbo() -> list:
    """posted=False yet not a draft.

    The one state the readers disagreed about: party_live_balances counted it
    (or_(is_posted, not is_draft)), the account and safe-box readers did not -- the
    same entry moved a supplier's balance and not the ledger, until every reader
    read counted_line_filters (STMT-SUPPLIER-RELAXED, 3 Dec 2026). Invoice 3132's
    three entries sat here from the moment it was rejected, distorting supplier
    15 by -20.742 g-eq and -1,322.50 -- before anything was deleted.

    Not when the entry's document is simply awaiting approval: an invoice that is
    unposted and not retracted, or a pending voucher, has unposted entries by
    design. The first run on a production copy (29 Sep 2026) would otherwise have
    reported invoice 3158 -- a paid sale waiting to be approved -- as damage.
    What stays: a rejected or cancelled invoice's entries (3132), entries whose
    document is gone (3123's payments), and unposted entries of a posted invoice.
    """
    awaiting_approval = or_(
        and_(JournalEntry.reference_type.in_(['invoice', 'invoice_payments']),
             exists().where(and_(
                 Invoice.id == JournalEntry.reference_id,
                 func.coalesce(Invoice.is_posted, False) == False,  # noqa: E712
                 func.coalesce(Invoice.status, '').notin_(list(RETRACTED_INVOICE_STATUSES)),
             ))),
        # A pending voucher awaits approval -- unless the invoice it pays has been
        # retracted or is gone: rejecting 3132 reset its payment vouchers to
        # 'pending', and their entries 7411 and 7414 kept moving supplier 15.
        and_(JournalEntry.reference_type == 'voucher',
             exists().where(and_(
                 Voucher.id == JournalEntry.reference_id,
                 Voucher.status == 'pending',
                 # coalesce: a voucher with no reference makes the comparison NULL,
                 # and NOT(NULL) would silently drop it from 'awaiting approval'.
                 ~and_(func.coalesce(Voucher.reference_type, '') == 'invoice', or_(
                     ~exists().where(Invoice.id == Voucher.reference_id),
                     exists().where(and_(
                         Invoice.id == Voucher.reference_id,
                         func.coalesce(Invoice.status, '').in_(list(RETRACTED_INVOICE_STATUSES)),
                     )),
                 )),
             ))),
    )
    rows = (
        db.session.query(JournalEntry.id, JournalEntry.entry_number,
                         JournalEntry.reference_type, JournalEntry.reference_id)
        .filter(func.coalesce(JournalEntry.is_deleted, False) == False)  # noqa: E712
        .filter(func.coalesce(JournalEntry.is_posted, False) == False)  # noqa: E712
        .filter(func.coalesce(JournalEntry.is_draft, False) == False)  # noqa: E712
        .filter(~awaiting_approval)
        .all()
    )
    cash = _entry_cash([r.id for r in rows])
    return [
        Fact(UNPOSTED_ENTRY_IN_LIMBO, f'journal_entry:{r.id}', cash.get(int(r.id), 0.0), {
            'entry_number': r.entry_number,
            'reference': f'{r.reference_type}:{r.reference_id}',
            'cash_debit': cash.get(int(r.id), 0.0),
        })
        for r in rows
    ]


def check_posted_entries_of_unposted_invoices() -> list:
    """posted=True while its invoice is not posted -- the mirror of limbo.

    It counts in every balance for a sale or purchase that never happened, or
    has not been approved. On 28 Sep 2026 a settings save posted rejected
    invoice 2821's entry: 5,700 g of 21k out of display inventory, 5,700 of
    sales and 102,600 of wages -- the year's weight profit fell 219 g -- and
    rejected 3123's, counting a re-entered sale twice (SETTINGS-001).
    """
    rows = (
        db.session.query(JournalEntry.id, JournalEntry.entry_number, JournalEntry.reference_type,
                         JournalEntry.reference_id, Invoice.status)
        .join(Invoice, Invoice.id == JournalEntry.reference_id)
        .filter(JournalEntry.reference_type.in_(['invoice', 'invoice_payments']))
        .filter(func.coalesce(JournalEntry.is_deleted, False) == False)  # noqa: E712
        .filter(func.coalesce(JournalEntry.is_posted, False) == True)  # noqa: E712
        .filter(func.coalesce(Invoice.is_posted, False) == False)  # noqa: E712
        .filter(_not_reversed())
        .all()
    )
    cash = _entry_cash([r.id for r in rows])
    return [
        Fact(POSTED_ENTRY_OF_UNPOSTED_INVOICE, f'journal_entry:{r.id}', cash.get(int(r.id), 0.0), {
            'entry_number': r.entry_number,
            'reference': f'{r.reference_type}:{r.reference_id}',
            'invoice_status': r.status,
            'cash_debit': cash.get(int(r.id), 0.0),
        })
        for r in rows
    ]


def check_gold_attribution_missing() -> list:
    """An approved gold payment to a supplier, declared for an invoice, that
    recorded no attribution.

    Above the historical boundary, the attribution row is the ONLY evidence of
    whom the gold paid, and the shared ceiling reads nothing else. The table held
    zero rows in production for its whole life because auto-approve skipped the
    hook -- so nothing could refuse a second 24.2 g payment against invoice
    3132's single 24.2 g obligation. PV-2026-01230 (voucher 4309) is the live
    instance on the 28 Sep snapshot.
    """
    from pricing.karat_service import convert_to_main_karat, line_karat
    from services.gold_allocation_service import historical_attribution_boundary

    boundary = historical_attribution_boundary()
    rows = (
        db.session.query(Voucher.id, Voucher.voucher_number, Voucher.reference_id,
                         Voucher.supplier_id)
        .filter(Voucher.status == 'approved')
        .filter(Voucher.reference_type == 'invoice')
        .filter(Voucher.reference_id.isnot(None))
        .filter(Voucher.supplier_id.isnot(None))
        .filter(Voucher.id > boundary)
        .filter(exists().where(and_(
            VoucherAccountLine.voucher_id == Voucher.id,
            VoucherAccountLine.amount_type == 'gold',
            VoucherAccountLine.line_type == 'debit',
        )))
        .filter(~exists().where(VoucherInvoiceGoldAttribution.voucher_id == Voucher.id))
        .all()
    )
    facts = []
    for r in rows:
        lines = VoucherAccountLine.query.filter_by(
            voucher_id=r.id, amount_type='gold', line_type='debit').all()
        weight = round(sum(
            float(convert_to_main_karat(float(l.amount or 0.0), line_karat(l.karat, f'سند {r.id}')))
            for l in lines), 3)
        facts.append(Fact(GOLD_ATTRIBUTION_MISSING, f'voucher:{r.id}', weight, {
            'voucher_number': r.voucher_number,
            'invoice_id': r.reference_id,
            'supplier_id': r.supplier_id,
            'gold_main_karat': weight,
        }))
    return facts


def check_safebox_subledger_drift(threshold: float = DRIFT_THRESHOLD) -> list:
    """A safe box whose statement disagrees with its ledger.

    The one-sided class: a writer updates one record and not the other. Unpost
    wrote reversal movements and re-post restored only the ledger, so 92,385.00
    of posted receipts read as zero in the statements from May to September.
    Uses services/safebox_subledger.py, the same computation behind
    /safe-boxes/reconciliation.
    """
    # A stopped safe's ledger is no longer its own (ADR-052's old office safes
    # sit on their suppliers' live accounts): the active safes are read.
    boxes = SafeBox.query.with_entities(SafeBox.id, SafeBox.name).filter(SafeBox.is_active.is_(True)).all()
    totals = subledger_totals_by_box([b.id for b in boxes])
    names = {int(b.id): b.name for b in boxes}
    facts = []
    for sid, t in totals.items():
        diff = round(float(t['sb_total']) - float(t['gl_total']), 2)
        if abs(diff) > threshold:
            facts.append(Fact(SAFEBOX_SUBLEDGER_DRIFT, f'safe_box:{sid}', diff, {
                'safe_box_name': names.get(sid),
                'statement_total': round(float(t['sb_total']), 2),
                'ledger_total': round(float(t['gl_total']), 2),
                'difference': diff,
            }))
    return facts


def check_safebox_gold_drift(threshold: float = GOLD_DRIFT_THRESHOLD) -> list:
    """A gold safe whose statement disagrees with its ledger, karat by karat.

    Gold was compared by nothing (SAFEBOX-001 S0): a supplier purchase posted
    at creation wrote no row for five months (9,528.5 g never in the display
    safe's statement) and a reservation's purchase wrote a row into it that no
    entry made (3,388.8 g). One fact per safe and karat, keyed
    'safe_box:<id>:<karat>k'; the metric is statement minus ledger, in grams.
    """
    # The active safes only, as the statement rows are written (a stopped safe's
    # ledger is no longer its own -- ADR-052).
    names = {int(b.id): b.name for b in SafeBox.query.with_entities(SafeBox.id, SafeBox.name)
             .filter(SafeBox.is_active.is_(True)).all()}
    facts = []
    for sid, by_karat in gold_subledger_by_box().items():
        if int(sid) not in names:
            continue
        for karat, (statement, ledger) in by_karat.items():
            diff = round(statement - ledger, 3)
            if abs(diff) > threshold:
                facts.append(Fact(SAFEBOX_GOLD_DRIFT, f'safe_box:{sid}:{karat}', diff, {
                    'safe_box_name': names.get(sid),
                    'karat': karat,
                    'statement_grams': round(statement, 3),
                    'ledger_grams': round(ledger, 3),
                    'difference_grams': diff,
                }))
    return facts


def check_retracted_invoices_posted() -> list:
    """A rejected invoice that is posted: a sale or purchase that was withdrawn
    counts again, in every balance. The posting screen listed rejected invoices
    and posted them (3303 on a copy, 10 Oct 2026) -- and the check above, which
    asks for a posted entry under an UNPOSTED invoice, could not see it."""
    rows = (Invoice.query
            .filter(func.coalesce(Invoice.is_posted, False) == True)  # noqa: E712
            .filter(func.coalesce(Invoice.status, '').in_(list(RETRACTED_INVOICE_STATUSES)))
            .all())
    return [
        Fact(RETRACTED_INVOICE_POSTED, f'invoice:{inv.id}', round(float(inv.total or 0.0), 2), {
            'invoice_type': inv.invoice_type, 'number': inv.invoice_type_id, 'status': inv.status,
            'total': round(float(inv.total or 0.0), 2),
        })
        for inv in rows
    ]


def check_posted_invoices_without_entry() -> list:
    """A posted invoice that no posted entry books: it counts in every reader
    of invoices -- the purchases report, a supplier's invoices -- while the
    books hold nothing of it (the owner, 4 Dec 2026). An entry naming it books
    it, or, for a purchase an office reservation's settlement made, its
    reservation's entry. A retracted invoice books nothing by design. On the
    4 Dec copy: #32 and #36, their entries deleted on 9 Feb by the old delete
    path while they stayed posted, and #511 and #570, their reservation
    entries deleted on 30 Jul for one manual entry that names neither. It
    replaces the monthly acquisition comparison, which netted balanced
    entries and so alerted minus every month's purchases."""
    from models import OfficeReservation
    booked = exists().where(
        JournalEntry.reference_type == 'invoice', JournalEntry.reference_id == Invoice.id,
        func.coalesce(JournalEntry.is_posted, False) == True,  # noqa: E712
        func.coalesce(JournalEntry.is_deleted, False) == False)  # noqa: E712
    by_reservation = exists().where(
        OfficeReservation.purchase_invoice_id == Invoice.id,
        JournalEntry.reference_type == 'office_reservation', JournalEntry.reference_id == OfficeReservation.id,
        func.coalesce(JournalEntry.is_posted, False) == True,  # noqa: E712
        func.coalesce(JournalEntry.is_deleted, False) == False)  # noqa: E712
    rows = (Invoice.query
            .filter(func.coalesce(Invoice.is_posted, False) == True)  # noqa: E712
            .filter(func.coalesce(Invoice.status, '').notin_(list(RETRACTED_INVOICE_STATUSES)))
            .filter(~booked, ~by_reservation)
            .order_by(Invoice.id).all())
    return [
        Fact(POSTED_INVOICE_WITHOUT_ENTRY, f'invoice:{inv.id}', round(float(inv.total or 0.0), 2), {
            'invoice_type': inv.invoice_type, 'number': inv.invoice_type_id, 'status': inv.status,
            'date': inv.date.date().isoformat() if inv.date else None, 'total': round(float(inv.total or 0.0), 2),
        })
        for inv in rows
    ]


def check_open_closings_of_retracted_invoices() -> list:
    """A weight-closing order still open for an invoice that does not stand.

    Purchases close gold against open orders oldest first and book its cost of
    sale; an order of a rejected sale would take real gold for a sale that never
    was. Rejected 2821, 3123 and 3303 kept 5,706 g open (10 Oct 2026)."""
    rows = (db.session.query(WeightClosingOrder, Invoice)
            .join(Invoice, Invoice.id == WeightClosingOrder.invoice_id)
            .filter(WeightClosingOrder.status.in_(['open', 'partially_closed']))
            .filter(func.coalesce(Invoice.status, '').in_(list(RETRACTED_INVOICE_STATUSES)))
            .all())
    return [
        Fact(OPEN_CLOSING_OF_RETRACTED_INVOICE, f'invoice:{inv.id}',
             round(float(order.remaining_weight_main_karat or 0.0), 3), {
                 'order_number': order.order_number, 'invoice_type': inv.invoice_type,
                 'number': inv.invoice_type_id, 'status': inv.status,
                 'remaining_main_karat': round(float(order.remaining_weight_main_karat or 0.0), 3),
             })
        for order, inv in rows
    ]



def check_commissions_not_written() -> list:
    """A posted invoice or an approved voucher whose karat-difference commission
    has no entry (item 9's second net). Invoice 3020 -- posted at creation,
    whose path wrote no commission -- lost 307.37 for a month unseen. One fact
    per document, keyed 'invoice:<id>' or 'voucher:<id>'; the metric is what is
    missing, earned plus paid."""
    from accounting.karat_diff_commission import CENT, EXPENSE_ROLE, REVENUE_ROLE
    from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE, get_account_id_for_mapping
    # An unmapped role is ROLE_NOT_MAPPED's to report; here its commissions count as unwritten.
    accounts = {role: get_account_id_for_mapping(DEFAULT_MAPPING_OPERATION_TYPE, role)
                for role in (REVENUE_ROLE, EXPENSE_ROLE)}

    def missing(reference_type, doc_id, earn, pay):
        amount = 0.0
        for value, number in ((earn, REVENUE_ROLE), (pay, EXPENSE_ROLE)):
            if float(value or 0) < CENT:
                continue
            written = accounts.get(number) and db.session.query(JournalEntry.id).join(
                JournalEntryLine, JournalEntryLine.journal_entry_id == JournalEntry.id).filter(
                JournalEntry.reference_type == reference_type, JournalEntry.reference_id == doc_id,
                JournalEntry.is_posted.is_(True), JournalEntry.is_deleted.is_(False),
                JournalEntryLine.is_deleted.is_(False),
                JournalEntryLine.account_id == accounts[number]).first()
            if not written:
                amount += float(value)
        return round(amount, 2)

    facts = []
    invoices = (db.session.query(Invoice.id, Invoice.karat_diff_earn_total, Invoice.karat_diff_pay_total)
                .filter(Invoice.is_posted.is_(True), Invoice.status.notin_(['rejected', 'cancelled']),
                        or_(Invoice.karat_diff_earn_total > CENT, Invoice.karat_diff_pay_total > CENT)).all())
    for doc_id, earn, pay in invoices:
        amount = missing('invoice', doc_id, earn, pay)
        if amount:
            facts.append(Fact(COMMISSION_NOT_WRITTEN, f'invoice:{doc_id}', amount, {'invoice_id': doc_id,
                              'earn': float(earn or 0), 'pay': float(pay or 0)}))
    vouchers = (db.session.query(Voucher.id, Voucher.voucher_number, Voucher.karat_diff_earn_total,
                                 Voucher.karat_diff_pay_total)
                .filter(Voucher.status == 'approved',
                        or_(Voucher.karat_diff_earn_total > CENT, Voucher.karat_diff_pay_total > CENT)).all())
    for doc_id, number, earn, pay in vouchers:
        amount = missing('voucher', doc_id, earn, pay)
        if amount:
            facts.append(Fact(COMMISSION_NOT_WRITTEN, f'voucher:{doc_id}', amount, {'voucher_number': number,
                              'earn': float(earn or 0), 'pay': float(pay or 0)}))
    return facts



WEIGHT_COLUMN_TOLERANCE = 0.001


def check_entries_weight_unbalanced(threshold: float = WEIGHT_COLUMN_TOLERANCE) -> list:
    """A posted entry whose weight-equivalent column (debit_weight / credit_weight,
    the grams at the main karat) does not balance (stage-4 item 11c; the owner,
    12 Oct 2026: «تركه وتسجيله والتأكد من عدم تكرار نفس المشكلة»).

    The karats balance in every entry; 16 entries of 12 Feb - 14 Apr carry the
    derived column on one side only (-5,537.326 g) -- the dual statement and the
    gold acquisition reconciliation read it. Those are accepted; a new one is
    news the next morning. One fact per entry, keyed 'journal_entry:<id>'; the
    metric is debit minus credit."""
    rows = (db.session.query(JournalEntry.id, JournalEntry.entry_number, JournalEntry.date,
                             func.sum(func.coalesce(JournalEntryLine.debit_weight, 0.0)
                                      - func.coalesce(JournalEntryLine.credit_weight, 0.0)))
            .join(JournalEntryLine, JournalEntryLine.journal_entry_id == JournalEntry.id)
            .filter(JournalEntry.is_posted.is_(True), JournalEntry.is_deleted.is_(False),
                    JournalEntryLine.is_deleted.is_(False))
            .group_by(JournalEntry.id, JournalEntry.entry_number, JournalEntry.date)
            .having(func.abs(func.sum(func.coalesce(JournalEntryLine.debit_weight, 0.0)
                                      - func.coalesce(JournalEntryLine.credit_weight, 0.0))) > threshold)
            .all())
    return [Fact(ENTRY_WEIGHT_UNBALANCED, f'journal_entry:{eid}', round(float(net), 3),
                 {'entry_number': number, 'date': str(date)[:10], 'grams': round(float(net), 3)})
            for eid, number, date, net in rows]



def check_stock_allocations() -> list:
    """A stock line's allocations that break the law (ADR-045 A1).

    services/stock_ledger.allocate refuses at writing; a line edited after it,
    or a safe that stops being stock, breaks it silently. Per entry and karat,
    keyed 'journal_entry:<id>:<k>k': allocations heavier than the line, against
    its sign, or on a line that is not a stock safe's. The metric is the
    allocated grams."""
    from models import StockLineAllocation
    from services.stock_ledger import TOLERANCE, line_grams

    stock_accounts = {aid for (aid,) in db.session.query(SafeBox.account_id)
                      .filter(SafeBox.stock_location.isnot(None)).all()}
    rows = (db.session.query(StockLineAllocation.journal_entry_line_id, StockLineAllocation.karat,
                             func.sum(StockLineAllocation.grams))
            .group_by(StockLineAllocation.journal_entry_line_id, StockLineAllocation.karat).all())
    facts = []
    for line_id, karat, allocated in rows:
        line = db.session.get(JournalEntryLine, line_id)
        if line is None:
            continue
        allocated = round(float(allocated or 0.0), 3)
        net = line_grams(line, int(karat))
        reason = None
        if line.account_id not in stock_accounts:
            reason = 'not_stock'
        elif allocated * net < 0:
            reason = 'against_sign'
        elif abs(allocated) > abs(net) + TOLERANCE:
            reason = 'heavier_than_line'
        if reason:
            facts.append(Fact(STOCK_ALLOCATION_INVALID, f'journal_entry:{line.journal_entry_id}:{int(karat)}k',
                              allocated, {'line_id': line.id, 'karat': int(karat), 'allocated_grams': allocated,
                                          'line_grams': round(net, 3), 'reason': reason}))
    return facts


def check_stock_unclassified_negative() -> list:
    """A stock location's «بلا تصنيف» below zero, per karat (the owner, 8 Nov 2026).

    Gold left the location without its category -- a transfer, a gold payment
    voucher, a manual entry -- and the category stayed behind as if held. The
    karat's total is right; its split by category is not, until the count.
    Or the karat's total is itself below zero (the reserve scrap safe on the 5
    Nov copy, −870.49 g of 21k): more left than came in. The detail says which
    (`karat_total_grams`). Keyed 'safe_box:<id>:<k>k', the metric the negative
    grams."""
    from services.stock_ledger import TOLERANCE, stock_balances

    rows = stock_balances()
    totals = {}
    for row in rows:
        key = (row['safe_box_id'], row['karat'])
        totals[key] = totals.get(key, 0.0) + row['grams']
    names = {}
    facts = []
    for row in rows:
        if row['category_id'] is not None or row['grams'] >= -TOLERANCE:
            continue
        box_id = row['safe_box_id']
        if box_id not in names:
            box = db.session.get(SafeBox, box_id)
            names[box_id] = (box.name, box.stock_location) if box else (None, None)
        name, location = names[box_id]
        facts.append(Fact(STOCK_UNCLASSIFIED_NEGATIVE, f"safe_box:{box_id}:{row['karat']}k", row['grams'],
                          {'safe_box_id': box_id, 'safe_box_name': name, 'stock_location': location,
                           'karat': row['karat'], 'unclassified_grams': row['grams'],
                           'karat_total_grams': round(totals[(box_id, row['karat'])], 3)}))
    return facts


def check_roles_not_mapped() -> list:
    """A role the postings ask for that no mapping resolves (CHART-002).

    No number stands in for a role any more: a posting that asks for an
    unmapped role is refused, or -- where the code still tolerates a missing
    account -- drops the line. Keyed 'role:<operation>:<role>'; no metric. The
    first night of a new year's database (ADR-044) says what it lacks."""
    from accounting.mappings import unmapped_roles
    return [Fact(ROLE_NOT_MAPPED, f'role:{op}:{role}', None, {'operation_type': op, 'role': role})
            for op, role in unmapped_roles()]


def check_clearing_due_drift(threshold: float = DRIFT_THRESHOLD) -> list:
    """A card's due against its clearing account in the ledger (ADR-051).

    The due a clearing safe is settled by is built from the card payments,
    their settlement lines and the safe-box rows for transfers -- not from the
    ledger. On the 16 Oct production copy it equals the account on all five
    clearing safes; this says so the night it stops. Keyed 'safe_box:<id>';
    the metric is due minus ledger."""
    from routes.clearing import _compute_clearing_due_amount
    from services.live_balances import safe_box_balance
    facts = []
    for sb in SafeBox.query.filter_by(safe_type='clearing', is_active=True).order_by(SafeBox.id).all():
        due = round(float(_compute_clearing_due_amount(sb.id) or 0.0), 2)
        ledger = round(float(safe_box_balance(sb)['cash'] or 0.0), 2)
        diff = round(due - ledger, 2)
        if abs(diff) > threshold:
            facts.append(Fact(CLEARING_DUE_DRIFT, f'safe_box:{sb.id}', diff,
                              {'safe_box': sb.name, 'due': due, 'ledger': ledger}))
    return facts


def check_gold_cost_drift(tolerance: float = GOLD_COST_TOLERANCE) -> list:
    """A pool's weight and value since the settings' day, in the books against
    the replay of the same movements (ADR-042 phase 3, step 7): a writer valued
    at another average, or not at all. Keyed 'gold_pool:<worked|scrap>'; the
    metric is the books' value less the replay's. Nothing before the day."""
    from services.gold_cost import pools_against_replay
    facts = []
    for p in pools_against_replay():
        diff = round(p['ledger_value'] - p['replay_value'], 2)
        if abs(diff) > tolerance or abs(p['ledger_weight'] - p['replay_weight']) > 0.001:
            facts.append(Fact(GOLD_COST_DRIFT, f"gold_pool:{p['pool']}", diff, p))
    return facts


def check_gold_moved_unvalued() -> list:
    """An entry since the settings' day that moved a pool's gold and wrote no
    value on its stock -- a path no writer values (ADR-042 phase 3, step 7).
    Keyed 'journal_entry:<id>'; the metric is its grams."""
    from services.gold_cost import unvalued_movements
    return [Fact(GOLD_MOVED_UNVALUED, f"journal_entry:{m['entry_id']}", round(sum(m['grams'].values()), 3), m)
            for m in unvalued_movements()]


def check_gold_with_parties_adrift() -> list:
    """A party's grams in the books since the settings' day against the grams
    its value on «ذهب لدى الأطراف» was written for (decision 7): gold passed from
    party to party without a pool. Keyed 'account:<id>'; the metric is books
    less valued grams."""
    from services.gold_cost import parties_adrift
    return [Fact(GOLD_WITH_PARTY_ADRIFT, f"account:{p['account_id']}",
                 round(p['books_grams'] - p['valued_grams'], 3), p) for p in parties_adrift()]


def check_karat_conversion_adrift(tolerance: float = 0.005) -> list:
    """The suppliers' karat conversion account, in the main karat (REPORTS
    ت3-2د): a settlement moves a supplier's grams from one karat to the main
    karat at its purity's equivalent, against this account, so its karats
    together are nothing -- within each conversion's thousandth. Keyed
    'account:<id>'; the metric is its grams of the main karat, debit less
    credit. Silent while the role is not mapped (ROLE_NOT_MAPPED says so)."""
    from accounting.balances import counted_line_filters
    from pricing.karat_service import convert_to_main_karat
    from services.supplier_settlement_adjustment_service import (
        ACCOUNT_TYPE_KARAT_CONVERSION, SETTLEMENT_OPERATION_TYPE)
    from accounting.mappings import get_account_id_for_mapping
    account_id = get_account_id_for_mapping(SETTLEMENT_OPERATION_TYPE, ACCOUNT_TYPE_KARAT_CONVERSION)
    if not account_id:
        return []
    from routes import _resolve_account_id_for_amount_type
    weight_id = int(_resolve_account_id_for_amount_type(int(account_id), 'gold') or account_id)
    sums = (db.session.query(*(func.coalesce(func.sum(getattr(JournalEntryLine, f'debit_{k}k')), 0.0)
                               - func.coalesce(func.sum(getattr(JournalEntryLine, f'credit_{k}k')), 0.0)
                               for k in (18, 21, 22, 24)))
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(*counted_line_filters(), JournalEntryLine.account_id == weight_id).one())
    grams = sum(convert_to_main_karat(float(v or 0.0), k) for v, k in zip(sums, (18, 21, 22, 24)))
    if abs(grams) <= tolerance:
        return []
    return [Fact(KARAT_CONVERSION_ADRIFT, f'account:{weight_id}', round(grams, 3),
                 {'account_id': weight_id, 'by_karat': {f'{k}k': round(float(v or 0.0), 3)
                                                        for v, k in zip(sums, (18, 21, 22, 24))}})]


def check_bonus_runs_failed() -> list:
    """A bonus run whose period has not run well since it failed (bonus study
    م0, ث13): 49 runs failed from May to 19 Sep 2026 -- four months with no
    bonus computed by the scheduler -- and nobody was told. Keyed
    'bonus_run:<period>'; it clears when a run of that period succeeds."""
    from models import BonusCalculationLog
    facts = []
    for (period,) in BonusCalculationLog.query.with_entities(BonusCalculationLog.period_type).distinct():
        last_ok = (BonusCalculationLog.query.filter_by(period_type=period, status='success')
                   .order_by(BonusCalculationLog.run_at.desc()).first())
        failed = BonusCalculationLog.query.filter_by(period_type=period, status='failed')
        if last_ok is not None:
            failed = failed.filter(BonusCalculationLog.run_at > last_ok.run_at)
        failed = failed.order_by(BonusCalculationLog.run_at).all()
        if failed:
            facts.append(Fact(BONUS_RUN_FAILED, f'bonus_run:{period}', len(failed), {
                'period_type': period, 'failures': len(failed), 'since': failed[0].run_at.isoformat(),
                'last_message': failed[-1].message}))
    return facts


def check_period_expense_ledger_drift() -> list:
    """The two accounts of the period expenses in the ledger against the
    expenses' balances as the books hold them (ADR-090, law 8): «مصروفات
    مقدَّمة» the sum of the balances above zero, «مصروفات مستحقة» of those below.
    A manual entry on either, or a writer past the expenses, says so here; a
    payment cancelled after installments says so until its month's run
    reclassifies. Keyed 'account:<id>'; the metric is the ledger less the
    expenses. Nothing while the two roles are unmapped."""
    from services.period_expense import ledger_against_expenses
    facts = []
    for row in ledger_against_expenses():
        if abs(row['ledger'] - row['expenses']) > 0.01:
            facts.append(Fact(PERIOD_EXPENSE_LEDGER_DRIFT, f"account:{row['account_id']}",
                              round(row['ledger'] - row['expenses'], 2), row))
    return facts


def check_period_expense_months_missing() -> list:
    """A period expense whose months the books have moved past are not all
    posted (ADR-090, law 8): the schedule has accrued more by the last month
    over than its month entries say -- the month-end action not run, or run
    before an edit. The books' own last posted entry says which months are
    over, no clock. Keyed 'period_expense:<id>'; the metric is the riyals not
    yet accrued."""
    from services.period_expense import months_behind
    return [Fact(PERIOD_EXPENSE_MONTH_MISSING, f"period_expense:{row['period_expense_id']}",
                 row['behind'], row) for row in months_behind()]


def check_cash_safes_hold_no_gold() -> list:
    """A cash or bank safe whose account's weight twin holds grams (the owner,
    14 Nov 2026: «راجع صندوق النقدية المالي عليه وزن قديم»). The guard
    (cash_safe_gold_guard) refuses a line moving it away from zero; this says
    what is left past it -- an older writer's line, raw SQL. Keyed
    'safe_box:<id>'; the metric is the grams at the main karat."""
    from accounting.balances import counted_line_filters
    from models import Account, JournalEntry, JournalEntryLine, SafeBox, db
    from pricing.gold_price_service import get_main_karat
    main = float(get_main_karat() or 0)
    karats = (18, 21, 22, 24)
    facts = []
    rows = (db.session.query(SafeBox.id, SafeBox.name, Account.memo_account_id)
            .join(Account, Account.id == SafeBox.account_id)
            .filter(SafeBox.safe_type.in_(('cash', 'bank')), Account.memo_account_id.isnot(None)).all())
    for safe_id, name, twin in rows:
        sums = (db.session.query(*[func.coalesce(func.sum(func.coalesce(getattr(JournalEntryLine, f'debit_{k}k'), 0)
                                                           - func.coalesce(getattr(JournalEntryLine, f'credit_{k}k'), 0)), 0)
                                   for k in karats])
                .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
                .filter(*counted_line_filters(), JournalEntryLine.account_id == twin).one())
        grams = {f'{k}k': round(float(v or 0.0), 3) for k, v in zip(karats, sums)}
        if any(abs(v) > 0.0005 for v in grams.values()):
            at_main = round(sum(v * int(k[:-1]) / main for k, v in grams.items()), 3) if main else None
            facts.append(Fact(CASH_SAFE_HOLDS_GOLD, f'safe_box:{safe_id}', at_main,
                              {'safe_box_name': name, 'weight_account_id': twin, 'grams': grams}))
    return facts


def check_group_accounts_posted() -> list:
    """A revenue or expense group that holds riyals or grams of its own -- a
    line booked on the group, not on an account under it (the owner, 17 Nov
    2026: 1,000 riyals of salaries on «5 المصروفات»). Gram profit counts it
    (ADR-092), but no report says what it was. The trading groups are not
    judged: the sales were posted on 41 itself until April 2026. Keyed
    'account:<id>'; the metric is its own riyals, debit less credit."""
    from accounting.balances import counted_line_filters
    from models import Account, JournalEntry, JournalEntryLine, db
    from services.gram_profit_accounts import COUNTED, EXCLUDED, gram_profit_standing
    standing = gram_profit_standing()
    parents = {p for (p,) in db.session.query(Account.parent_id).filter(Account.parent_id.isnot(None)).distinct()}
    groups = [i for i in parents if i in standing and standing[i].state in (COUNTED, EXCLUDED)]
    if not groups:
        return []
    karats = ('18k', '21k', '22k', '24k')

    def net(col):
        return func.coalesce(func.sum(func.coalesce(getattr(JournalEntryLine, f'debit_{col}'), 0)
                                      - func.coalesce(getattr(JournalEntryLine, f'credit_{col}'), 0)), 0)
    rows = (db.session.query(JournalEntryLine.account_id, func.count(), *[net(k) for k in karats],
                             func.coalesce(func.sum(func.coalesce(JournalEntryLine.cash_debit, 0)
                                                    - func.coalesce(JournalEntryLine.cash_credit, 0)), 0))
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(*counted_line_filters(), JournalEntryLine.account_id.in_(groups))
            .group_by(JournalEntryLine.account_id).all())
    names = {a.id: a for a in Account.query.filter(Account.id.in_([r[0] for r in rows] or [-1]))}
    facts = []
    for account_id, lines, *by_karat, cash in rows:
        grams = {k: round(float(v or 0), 3) for k, v in zip(karats, by_karat)}
        if abs(float(cash or 0)) > 0.005 or any(abs(v) > 0.0005 for v in grams.values()):
            a = names[account_id]
            facts.append(Fact(GROUP_ACCOUNT_POSTED, f'account:{account_id}', round(float(cash or 0), 2),
                              {'account_number': a.account_number, 'account_name': a.name, 'lines': int(lines),
                               'grams': grams}))
    return facts


def check_attachments_left_pending() -> list:
    """A photo sent and never saved with its invoice (ADR-094): sent a day or
    more before the books' last posted entry -- their own clock, no other --
    and pending still. Never deleted: said, so its sender can tell why.
    Keyed 'attachment:<id>'; the metric is its bytes."""
    from datetime import timedelta
    from models import Attachment, JournalEntry, db
    last = db.session.query(func.max(JournalEntry.date)).filter(JournalEntry.is_posted.is_(True)).scalar()
    if last is None:
        return []
    return [Fact(ATTACHMENT_LEFT_PENDING, f'attachment:{a.id}', float(a.bytes),
                 {'uploaded_by': a.uploaded_by, 'uploaded_at': a.uploaded_at.isoformat(), 'role': a.role})
            for a in Attachment.query.filter(Attachment.entity_id.is_(None),
                                             Attachment.uploaded_at < last - timedelta(days=1))
            .order_by(Attachment.id).all()]


def check_pieces_beyond_category() -> list:
    """A category tracked by the piece holds less on a stock safe than its
    pieces there (the owner, 18 Nov 2026): its grams under no piece below zero.
    Each piece's grams carry its number, so what carries none is the category's
    rest; it went below zero when gold left without its pieces -- a supplier's
    return of a coded receipt line (44 g of 5467 on the 17 Nov copy: nine
    pieces held 187 g, the category 143 g). Keyed
    'safe_box:<id>:<k>k:category:<id>', the metric the grams below zero."""
    from accounting.balances import counted_line_filters
    from models import Category, JournalEntry, JournalEntryLine, StockLineAllocation
    from services.stock_ledger import TOLERANCE
    piece_categories = {c.id: c.name for c in Category.query.filter(Category.tracking == 'piece')}
    if not piece_categories:
        return []
    safes = {b.account_id: b for b in SafeBox.query.filter(SafeBox.stock_location.isnot(None))}
    rows = (db.session.query(JournalEntryLine.account_id, StockLineAllocation.karat, StockLineAllocation.category_id,
                             func.sum(StockLineAllocation.grams))
            .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(StockLineAllocation.item_id.is_(None),
                    StockLineAllocation.category_id.in_(list(piece_categories)),
                    JournalEntryLine.account_id.in_(list(safes) or [-1]), *counted_line_filters())
            .group_by(JournalEntryLine.account_id, StockLineAllocation.karat, StockLineAllocation.category_id).all())
    facts = []
    for account_id, karat, category_id, grams in rows:
        grams = round(float(grams or 0.0), 3)
        if grams >= -TOLERANCE:
            continue
        box = safes[account_id]
        facts.append(Fact(PIECES_BEYOND_CATEGORY, f'safe_box:{box.id}:{karat}k:category:{category_id}', grams,
                          {'safe_box_id': box.id, 'safe_box_name': box.name, 'karat': int(karat),
                           'category_id': int(category_id), 'category_name': piece_categories[category_id],
                           'grams_under_no_piece': grams}))
    return facts


def check_stock_kind_mixed() -> list:
    """A stock place holding a category of the other kind of gold (ADR-107 §6): worked on the scrap,
    a custody or a deposit, scrap on the showroom, a workshop or in transit -- its balance there not
    nothing. The law at the one writer refuses a new one; this sees what came before it: the 27 Nov
    copy's scrap safe held −34.75 g of «بنجرة كسر عيار 21» and «خاتم كسر عيار 21», worked categories
    named scrap, sold in scrap sales. It reports, it does not repair (ADR-030). Keyed
    'safe_box:<id>:<k>k:category:<id>', the metric the grams held."""
    from accounting.balances import counted_line_filters
    from models import COST_POOL_OF_LOCATION, Category, JournalEntry, JournalEntryLine, StockLineAllocation
    from services.stock_ledger import TOLERANCE, kind_of
    safes = {b.account_id: b for b in SafeBox.query.filter(SafeBox.stock_location.in_(list(COST_POOL_OF_LOCATION)))}
    if not safes:
        return []
    rows = (db.session.query(JournalEntryLine.account_id, StockLineAllocation.karat, StockLineAllocation.category_id,
                             func.sum(StockLineAllocation.grams))
            .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(JournalEntryLine.account_id.in_(list(safes)), *counted_line_filters())
            .group_by(JournalEntryLine.account_id, StockLineAllocation.karat, StockLineAllocation.category_id).all())
    categories = {c.id: c for c in Category.query.filter(Category.id.in_({r[2] for r in rows} or {-1}))}
    words = {'worked': 'مشغول', 'scrap': 'كسر'}
    facts = []
    for account_id, karat, category_id, grams in rows:
        grams = round(float(grams or 0.0), 3)
        box, category = safes[account_id], categories.get(category_id)
        pool = COST_POOL_OF_LOCATION[box.stock_location]
        if category is None or kind_of(category) == pool or abs(grams) <= TOLERANCE:
            continue
        facts.append(Fact(STOCK_KIND_MIXED, f'safe_box:{box.id}:{karat}k:category:{category_id}', grams,
                          {'safe_box_id': box.id, 'safe_box_name': box.name, 'stock_location': box.stock_location,
                           'place_holds': words[pool], 'karat': int(karat), 'category_id': int(category_id),
                           'category_name': category.name, 'category_is': words[kind_of(category)], 'grams': grams}))
    return facts


def check_wages_not_allocated() -> list:
    """A line on the wages' stock (1320), from wage_pools_from, whose
    allocations to categories and pieces are not the line (ADR-096 ت1): a
    writer that left it -- the commit's guard refuses a new one, this sees
    what got past it. Keyed 'journal_entry_line:<id>', the metric the riyals
    not allocated. Nothing before wage_pools_from (2026's books)."""
    from services.wage_ledger import unallocated_lines
    return [Fact(WAGES_NOT_ALLOCATED, f'journal_entry_line:{line.id}', round(riyals - taken, 2),
                 {'journal_entry_id': line.journal_entry_id, 'line_id': line.id, 'riyals': riyals,
                  'allocated': taken})
            for line, riyals, taken in unallocated_lines()]


def check_wage_pools_negative() -> list:
    """A category's pool of wages below zero (ADR-096 §7): more released than
    put in. Keyed 'wage_pool:<k>k:category:<id or none>', the metric its
    riyals. Nothing before wage_pools_from."""
    from services.wage_ledger import CENT, pools, wage_pools_from
    if wage_pools_from() is None:
        return []
    from models import Category
    facts = []
    for (karat, category_id), pool in sorted(pools().items(), key=lambda kv: (kv[0][0], kv[0][1] or 0)):
        if pool['riyals'] >= -CENT:
            continue
        name = getattr(db.session.get(Category, category_id), 'name', None) if category_id else 'بلا تصنيف'
        facts.append(Fact(WAGE_POOL_NEGATIVE, f'wage_pool:{karat}k:category:{category_id or "none"}',
                          pool['riyals'], {'karat': karat, 'category_id': category_id, 'category_name': name,
                                           'riyals': pool['riyals'], 'grams': pool['grams']}))
    return facts


def check_wage_pools_oversold() -> list:
    """A category sold more grams than its pool holds (ADR-096 ت2; the owner,
    19 Nov 2026): the sale gave what the pool held and no more, so its cost is
    short -- the category's gold is classified wrong. Keyed like
    WAGE_POOL_NEGATIVE, the metric its grams below zero."""
    from services.wage_ledger import GRAM, pools, wage_pools_from
    if wage_pools_from() is None:
        return []
    from models import Category
    facts = []
    for (karat, category_id), pool in sorted(pools().items(), key=lambda kv: (kv[0][0], kv[0][1] or 0)):
        if pool['grams'] >= -GRAM:
            continue
        name = getattr(db.session.get(Category, category_id), 'name', None) if category_id else 'بلا تصنيف'
        facts.append(Fact(WAGE_POOL_OVERSOLD, f'wage_pool:{karat}k:category:{category_id or "none"}',
                          pool['grams'], {'karat': karat, 'category_id': category_id, 'category_name': name,
                                          'riyals': pool['riyals'], 'grams': pool['grams']}))
    return facts


def check_piece_splits() -> list:
    """A split (ADR-099) that is not what it says: its entry moves the
    location's gold by more than its difference, its parts do not weigh the
    piece and the difference, their wage is not the piece's, or the piece is
    still held. Keyed 'piece_split:<id>', the metric the grams adrift."""
    from models import Item, PieceSplit, StockLineAllocation
    from services.pieces import GRAM, piece_held, piece_wage
    from services.stock_ledger import KARATS, TOLERANCE
    facts = []
    for split in PieceSplit.query.order_by(PieceSplit.id).all():
        piece = db.session.get(Item, split.piece_id)
        lines = JournalEntryLine.query.filter_by(journal_entry_id=split.journal_entry_id, is_deleted=False).all()
        safe_accounts = {b.account_id for b in SafeBox.query.filter(SafeBox.stock_location.isnot(None))}
        moved = sum(float(getattr(l, f'debit_{k}k') or 0) - float(getattr(l, f'credit_{k}k') or 0)
                    for l in lines if l.account_id in safe_accounts for k in KARATS)
        difference = float(split.difference or 0.0)
        out = float(db.session.query(func.coalesce(func.sum(StockLineAllocation.grams), 0.0))
                    .filter(StockLineAllocation.item_id == piece.id,
                            StockLineAllocation.journal_entry_line_id.in_([l.id for l in lines] or [-1]))
                    .scalar() or 0.0)
        parts = round(sum(float(p.weight) for p in split.parts), 3)
        wage = piece_wage(piece)
        adrift = {
            'entry_moves': round(moved - difference, 3),
            'parts_weigh': round(parts - (-out + difference), 3),
            'wage': round(sum(float(p.wage) for p in split.parts) - float(wage or 0.0), 2),
            'piece_held': round(piece_held(piece.id), 3),
        }
        if (abs(adrift['entry_moves']) > TOLERANCE or abs(adrift['parts_weigh']) > TOLERANCE
                or abs(adrift['wage']) > 0.005 or adrift['piece_held'] > GRAM):
            facts.append(Fact(PIECE_SPLIT_UNBALANCED, f'piece_split:{split.id}',
                              max(abs(adrift['entry_moves']), abs(adrift['parts_weigh'])),
                              {'split_id': split.id, 'item_code': piece.item_code, **adrift}))
    return facts


def check_returned_pieces_unlabeled() -> list:
    """A piece a sale return brought back whose label is not settled (ADR-097,
    the sale return): said missing and no label adopted since, or its printed
    number alone and its tag not read by a count since -- still in the stock.
    Keyed 'invoice:<id>:piece:<id>'."""
    from services.return_tags import unlabeled_returns
    return [Fact(RETURNED_PIECE_UNLABELED, f"invoice:{r['invoice_id']}:piece:{r['item_id']}", 1.0, r)
            for r in unlabeled_returns()]


def _deposit_confirmation_policy():
    """POLICY (ADR-100): the days a settlement may wait for its deposit's
    confirmation, and the day the confirmation is asked from -- the fourth
    quarter of 2026, the first not filed when it began."""
    import os
    from datetime import date as _date
    try:
        grace = max(int(os.getenv('DEPOSIT_CONFIRMATION_GRACE_DAYS', '3')), 0)
    except ValueError:
        grace = 3
    try:
        since = _date.fromisoformat(os.getenv('DEPOSIT_CONFIRMATION_FROM', '2026-10-01'))
    except ValueError:
        since = _date(2026, 10, 1)
    return grace, since


def check_unconfirmed_deposits(now: datetime = None) -> list:
    """A settlement of a method whose deposits are confirmed (ADR-100), its
    deposit day more than the grace past, that no confirmed deposit carries:
    the books hold what the settlement computed, not what the bank received.
    Keyed 'voucher:<id>'; the metric its net."""
    from datetime import timedelta
    from models import PaymentMethod
    from services.clearing_deposit import unconfirmed_settlements
    grace, since = _deposit_confirmation_policy()
    today = (now or datetime.now()).date()
    facts = []
    for pm in PaymentMethod.query.filter_by(deposit_confirmation_required=True).order_by(PaymentMethod.id).all():
        for s in unconfirmed_settlements(pm):
            day = s.voucher.date.date() if s.voucher.date else None
            if day is None or day < since or day + timedelta(days=grace) >= today:
                continue
            facts.append(Fact(UNCONFIRMED_DEPOSIT, f'voucher:{s.voucher.id}', s.net, {
                'payment_method': pm.name, 'voucher_number': s.voucher.voucher_number,
                'deposit_day': day.isoformat(), 'net': s.net, 'grace_days': grace,
            }))
    return facts


def _commission_tax_invoice_grace() -> int:
    """POLICY (ADR-101): the days after a month ends its commissions' tax
    invoice may take to arrive and be entered."""
    import os
    try:
        return max(int(os.getenv('COMMISSION_TAX_INVOICE_GRACE_DAYS', '15')), 0)
    except ValueError:
        return 15


def check_missing_commission_tax_invoices(now: datetime = None) -> list:
    """A month of a method issuing monthly tax invoices (ADR-101), ended more
    than the grace ago, with orders and no invoice entered: its commissions'
    VAT waits outside the return. Keyed 'method:<id>:<YYYY-MM>'; the metric
    the VAT its orders compute to."""
    from models import PaymentMethod
    from services.commission_tax_invoice import missing
    grace = _commission_tax_invoice_grace()
    today = (now or datetime.now()).date()
    facts = []
    for pm in (PaymentMethod.query.filter(PaymentMethod.tax_invoice_from.isnot(None))
               .order_by(PaymentMethod.id).all()):
        for month, figures in missing(pm, today, grace):
            facts.append(Fact(MISSING_COMMISSION_TAX_INVOICE, f'method:{pm.id}:{month:%Y-%m}',
                              figures['computed_vat'], {
                                  'payment_method': pm.name, 'month': f'{month:%Y-%m}',
                                  'orders': figures['orders'], 'computed_fee': figures['computed_fee'],
                                  'computed_vat': figures['computed_vat'], 'grace_days': grace,
                              }))
    return facts


def _tool_major(tool: str):
    """The major version of a PostgreSQL tool on the PATH -- None when it is not there."""
    import re
    import shutil
    import subprocess
    if shutil.which(tool) is None:
        return None
    out = subprocess.run([tool, '--version'], capture_output=True, text=True, timeout=10).stdout
    found = re.search(r'(\d+)(?:\.\d+)?', out or '')
    return int(found.group(1)) if found else None


def check_backup_tools_mismatch(tool_major=_tool_major) -> list:
    """The backup tools are the database's major (the owner, 18 Nov 2026).

    Every production backup since January was written by pg_dump 17 from a 16
    server -- the image's distro client -- and pg_restore 17 on 16 exits 1 on
    transaction_timeout: the in-app restore restored every row, said it had
    failed, and never reached the photos (ADR-094). The image now installs its
    database's major (tests/test_backup_tools_match_the_database.py); this says
    so the day either moves. Keyed 'tool:<name>'; the metric the tool's major."""
    from sqlalchemy import text
    if db.engine.url.get_backend_name() != 'postgresql':
        return []
    server = int(db.session.execute(text('SHOW server_version_num')).scalar()) // 10000
    facts = []
    for tool in ('pg_dump', 'pg_restore'):
        major = tool_major(tool)
        if major is not None and major != server:
            facts.append(Fact(BACKUP_TOOLS_MISMATCH, f'tool:{tool}', float(major),
                              {'tool': tool, 'tool_major': major, 'server_major': server}))
    return facts


CHECKS = {
    ORPHAN_POSTED_ENTRY: check_orphan_posted_entries,
    UNPOSTED_ENTRY_IN_LIMBO: check_unposted_entries_in_limbo,
    POSTED_ENTRY_OF_UNPOSTED_INVOICE: check_posted_entries_of_unposted_invoices,
    GOLD_ATTRIBUTION_MISSING: check_gold_attribution_missing,
    SAFEBOX_SUBLEDGER_DRIFT: check_safebox_subledger_drift,
    SAFEBOX_GOLD_DRIFT: check_safebox_gold_drift,
    RETRACTED_INVOICE_POSTED: check_retracted_invoices_posted,
    OPEN_CLOSING_OF_RETRACTED_INVOICE: check_open_closings_of_retracted_invoices,
    COMMISSION_NOT_WRITTEN: check_commissions_not_written,
    ENTRY_WEIGHT_UNBALANCED: check_entries_weight_unbalanced,
    STOCK_ALLOCATION_INVALID: check_stock_allocations,
    STOCK_UNCLASSIFIED_NEGATIVE: check_stock_unclassified_negative,
    ROLE_NOT_MAPPED: check_roles_not_mapped,
    CLEARING_DUE_DRIFT: check_clearing_due_drift,
    GOLD_COST_DRIFT: check_gold_cost_drift,
    GOLD_MOVED_UNVALUED: check_gold_moved_unvalued,
    GOLD_WITH_PARTY_ADRIFT: check_gold_with_parties_adrift,
    BONUS_RUN_FAILED: check_bonus_runs_failed,
    KARAT_CONVERSION_ADRIFT: check_karat_conversion_adrift,
    PERIOD_EXPENSE_LEDGER_DRIFT: check_period_expense_ledger_drift,
    PERIOD_EXPENSE_MONTH_MISSING: check_period_expense_months_missing,
    CASH_SAFE_HOLDS_GOLD: check_cash_safes_hold_no_gold,
    GROUP_ACCOUNT_POSTED: check_group_accounts_posted,
    ATTACHMENT_LEFT_PENDING: check_attachments_left_pending,
    PIECES_BEYOND_CATEGORY: check_pieces_beyond_category,
    STOCK_KIND_MIXED: check_stock_kind_mixed,
    BACKUP_TOOLS_MISMATCH: check_backup_tools_mismatch,
    WAGES_NOT_ALLOCATED: check_wages_not_allocated,
    WAGE_POOL_NEGATIVE: check_wage_pools_negative,
    WAGE_POOL_OVERSOLD: check_wage_pools_oversold,
    PIECE_SPLIT_UNBALANCED: check_piece_splits,
    RETURNED_PIECE_UNLABELED: check_returned_pieces_unlabeled,
    UNCONFIRMED_DEPOSIT: check_unconfirmed_deposits,
    MISSING_COMMISSION_TAX_INVOICE: check_missing_commission_tax_invoices,
    POSTED_INVOICE_WITHOUT_ENTRY: check_posted_invoices_without_entry,
}


# ======================================================================
# Findings -- the one place their lifecycle is decided
# ======================================================================

def _detail(detail: dict) -> str:
    return json.dumps(detail, ensure_ascii=False, sort_keys=True, default=str)


def _moved(old: Optional[float], new: Optional[float]) -> bool:
    if old is None or new is None:
        return (old is None) != (new is None)
    return abs(float(new) - float(old)) > METRIC_EPSILON


def reconcile_findings(kind: str, source: str, facts, now: datetime = None) -> dict:
    """Bring the open findings of (kind, source) in line with what is true now.

    Opens a finding for each new subject, counts one that persists, reopens one
    whose magnitude moved (closing the old value, which keeps its history), and
    resolves one whose condition cleared. Touches no finding of any other kind
    or source -- STALE_SETTLEMENT belongs to the clearing scheduler.

    Returns the subject keys in each bucket. Caller commits.
    """
    now = now or datetime.utcnow()
    open_rows = {
        r.subject_key: r for r in ReconciliationFinding.query.filter_by(
            kind=kind, source=source, resolved_at=None).all()
        if r.subject_key
    }
    current = {f.subject_key: f for f in facts}
    result = {'opened': [], 'changed': [], 'persisting': [], 'resolved': []}

    for key, row in open_rows.items():
        if key not in current:
            row.resolved_at = now
            result['resolved'].append(key)

    moved = []
    for key, fact in current.items():
        row = open_rows.get(key)
        if row is None:
            continue
        if _moved(row.metric, fact.metric):
            row.resolved_at = now
            moved.append(fact)
            result['changed'].append(key)
        else:
            row.check_count = (row.check_count or 1) + 1
            row.detail = _detail(fact.detail)
            result['persisting'].append(key)

    # The partial unique index allows one OPEN row per (kind, subject): close
    # before reopening.
    db.session.flush()

    for fact in moved:
        db.session.add(ReconciliationFinding(
            kind=kind, source=source, subject_key=fact.subject_key,
            metric=fact.metric, detail=_detail(fact.detail), created_at=now))
    for key, fact in current.items():
        if key not in open_rows:
            db.session.add(ReconciliationFinding(
                kind=kind, source=source, subject_key=key,
                metric=fact.metric, detail=_detail(fact.detail), created_at=now))
            result['opened'].append(key)
    db.session.flush()
    return result


def record_event(kind: str, source: str, subject_key: str, metric=None,
                 detail: dict = None, now: datetime = None) -> Optional[ReconciliationFinding]:
    """Make a write visible: an open finding that a person resolves after review.

    For jobs that DO write and are allowed to -- the safe-box backfill -- so what
    they wrote is on record rather than silent. Idempotent per open subject.
    """
    existing = ReconciliationFinding.query.filter_by(
        kind=kind, source=source, subject_key=subject_key, resolved_at=None).first()
    if existing is not None:
        return existing
    row = ReconciliationFinding(kind=kind, source=source, subject_key=subject_key,
                                metric=metric, detail=_detail(detail or {}),
                                created_at=now or datetime.utcnow())
    db.session.add(row)
    db.session.flush()
    return row


class NothingToAccept(ValueError):
    pass


def accept_finding(kind: str, subject_key: str, *, by: str, reason: str,
                   now: datetime = None) -> ReconciliationFinding:
    """The owner accepts a finding that is true and stays true -- an entry they
    confirmed real though its document is gone (JE-00851, 3 Oct 2026).

    The fact must hold now; its open finding is opened if last night's run has
    not, and marked accepted. It stays open, counted every night, out of the
    news; if its magnitude moves, reconcile_findings closes it and opens a new
    one that nobody has accepted. Caller commits.
    """
    if not (reason or '').strip():
        raise ValueError('an accepted finding needs its reason')
    fact = next((f for f in CHECKS[kind]() if f.subject_key == subject_key), None)
    if fact is None:
        raise NothingToAccept(f'{kind} {subject_key} does not hold now')
    now = now or datetime.utcnow()
    row = ReconciliationFinding.query.filter_by(kind=kind, source=SOURCE, subject_key=subject_key,
                                                resolved_at=None).first()
    if row is None:
        row = ReconciliationFinding(kind=kind, source=SOURCE, subject_key=subject_key, metric=fact.metric,
                                    detail=_detail(fact.detail), created_at=now)
        db.session.add(row)
    row.accepted_at, row.accepted_by, row.accepted_reason = now, by, reason.strip()
    db.session.flush()
    return row


# ======================================================================
# Running
# ======================================================================

def collect_books_facts() -> dict:
    """Every check's facts, writing nothing at all. For the bench and the CLI."""
    return {kind: check() for kind, check in CHECKS.items()}


def run_books_invariants(now: datetime = None) -> dict:
    """Run every check and reconcile its findings. Caller commits.

    Returns {kind: {'opened', 'changed', 'persisting', 'resolved'}} -- the
    morning's news is 'opened' and 'changed'.
    """
    now = now or datetime.utcnow()
    return {
        kind: reconcile_findings(kind, SOURCE, facts, now)
        for kind, facts in collect_books_facts().items()
    }


# ======================================================================
# Reading
# ======================================================================

def _parse_detail(text):
    if not text:
        return None
    try:
        return json.loads(text)
    except (TypeError, ValueError):
        return text  # STALE_SETTLEMENT and other older findings store plain text


def list_findings(*, status: str = 'open', kind: str = None, source: str = None,
                  since: datetime = None, limit: int = 500) -> list:
    """Findings as plain records, newest first.

    status: 'open' (default), 'accepted', 'resolved' or 'all'. An accepted
    finding is open but no longer news: 'open' leaves it out, 'accepted' lists
    it. since filters on created_at -- "what did last night's run open" is
    status='all', since=<last run>.
    """
    q = ReconciliationFinding.query
    if status == 'open':
        q = q.filter(ReconciliationFinding.resolved_at.is_(None), ReconciliationFinding.accepted_at.is_(None))
    elif status == 'accepted':
        q = q.filter(ReconciliationFinding.resolved_at.is_(None), ReconciliationFinding.accepted_at.isnot(None))
    elif status == 'resolved':
        q = q.filter(ReconciliationFinding.resolved_at.isnot(None))
    if kind:
        q = q.filter(ReconciliationFinding.kind == kind)
    if source:
        q = q.filter(ReconciliationFinding.source == source)
    if since is not None:
        q = q.filter(ReconciliationFinding.created_at >= since)
    rows = q.order_by(ReconciliationFinding.created_at.desc(),
                      ReconciliationFinding.id.desc()).limit(max(1, min(int(limit), 5000))).all()
    return [
        {
            'id': r.id,
            'kind': r.kind,
            'source': r.source,
            'subject_key': r.subject_key,
            'metric': r.metric,
            'detail': _parse_detail(r.detail),
            'check_count': r.check_count,
            'created_at': r.created_at.isoformat() if r.created_at else None,
            'resolved_at': r.resolved_at.isoformat() if r.resolved_at else None,
            'accepted_at': r.accepted_at.isoformat() if r.accepted_at else None,
            'accepted_by': r.accepted_by,
            'accepted_reason': r.accepted_reason,
        }
        for r in rows
    ]
