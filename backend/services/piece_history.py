"""A piece's history (ADR-115 م2; the owner, 15 Dec 2026: «وأضيف إليها سجل حركة القطعة»): everything the piece
went through, in its order, each event from its own canonical source -- nothing stored, nothing judged here.

- **its birth** (services/pieces.piece_source): its receipt from a supplier, its coding from a place's gold with
  no number, or its part of a split -- at the piece's own creation, where its gold was placed. The gold a coding
  takes sits on an older line (the opening's of 1 Jan): its day is the coding's, not that line's;
- **its moves in the books**: its allocations on standing lines (accounting/balances.counted_line_filters), one
  event a document -- from a place, to a place, or both (a transfer) -- said by its document: a sale with its
  number and customer, a sale return, a return to its supplier, a transfer voucher, an invoice's correction, a
  split; a document cancelled or deleted is no move. The allocations made with the piece itself are its birth,
  not a move;
- **its label**: each label printed, each chip adopted, each stopped and why;
- **its words edited** and **its coding undone** (the audit log, the piece itself) -- undone, its allocations went
  back to its category under no number (services/pieces.uncode_piece), so its moves before cannot be read again:
  said so;
- **bought back as scrap** (services/pieces.bought_as_scrap);
- **its counts** (services/piece_counts.count_history): each finished scan that counted it or saw it, as frozen.

Each event: {at, date, kind, words, place?, document?, by?}; the earliest first.
"""
from __future__ import annotations

import json
from datetime import datetime, timedelta

from accounting.balances import counted_line_filters
from models import (AuditLog, Customer, Invoice, InvoiceCorrection, Item, JournalEntry, JournalEntryLine, PieceTag,
                    PrintAttempt, PrintJob, SafeBox, StockLineAllocation, Supplier, Voucher, db)
from services.piece_counts import count_history
from services.pieces import GRAM, SPLIT_REFERENCE, bought_as_scrap, piece_source

# an allocation written with the piece itself -- in the same work of its birth -- is where its gold was placed
_BIRTH_WINDOW = timedelta(minutes=2)

_SALE, _SALE_RETURN, _SUPPLIER_RETURN = 'بيع', 'مرتجع بيع', 'مرتجع شراء (مورد)'


def _event(at, kind, words, **facts) -> dict:
    return {'at': at.isoformat() if at else None, 'date': at.date().isoformat() if at else None,
            'kind': kind, 'words': words, **{k: v for k, v in facts.items() if v is not None}}


def _place(safe: SafeBox | None) -> dict | None:
    return None if safe is None else {'id': safe.id, 'name': safe.name}


def _document(entry: JournalEntry) -> tuple[str, dict]:
    """What an entry is, in words, and its document -- invoice, voucher, correction, split, or the entry itself."""
    ref, ref_id = entry.reference_type, entry.reference_id
    if ref == 'invoice' and ref_id:
        invoice = db.session.get(Invoice, ref_id)
        if invoice is not None:
            party = None
            if invoice.customer_id:
                party = getattr(db.session.get(Customer, invoice.customer_id), 'name', None)
            elif invoice.supplier_id:
                party = getattr(db.session.get(Supplier, invoice.supplier_id), 'name', None)
            return invoice.invoice_type, {'type': 'invoice', 'id': invoice.id, 'number': invoice.invoice_number,
                                          'kind': invoice.invoice_type, 'party': party}
    if ref == 'voucher' and ref_id:
        voucher = db.session.get(Voucher, ref_id)
        if voucher is not None:
            return 'سند', {'type': 'voucher', 'id': voucher.id, 'number': voucher.voucher_number,
                           'kind': voucher.voucher_type}
    if ref == 'invoice_correction' and ref_id:
        correction = db.session.get(InvoiceCorrection, ref_id)
        invoice = db.session.get(Invoice, correction.invoice_id) if correction is not None else None
        return 'تصحيح', {'type': 'invoice_correction', 'id': ref_id,
                         'number': getattr(invoice, 'invoice_number', None), 'invoice_id': getattr(invoice, 'id', None)}
    if ref == SPLIT_REFERENCE:
        return 'تفكيك', {'type': 'piece_split', 'id': ref_id, 'number': entry.entry_number}
    return 'قيد', {'type': 'entry', 'id': entry.id, 'number': entry.entry_number}


def _move_words(kind: str, doc: dict, out_of, into) -> tuple[str, str]:
    """(event kind, its words) of a document's move: its kind, and the piece leaving, entering, or both."""
    number = doc.get('number') or ''
    party = f' — {doc["party"]}' if doc.get('party') else ''
    if out_of is not None and into is not None:
        return 'moved', f'نُقلت من «{out_of["name"]}» إلى «{into["name"]}» ({kind} {number})'.replace(' )', ')')
    if out_of is not None:
        if kind == _SALE:
            return 'sold', f'بيعت بفاتورة {number}{party}'
        if kind == _SUPPLIER_RETURN:
            return 'returned_to_supplier', f'رُدّت إلى المورد بمرتجع {number}{party}'
        if kind == 'تفكيك':
            return 'split', 'فُكِّكت إلى أجزائها'
        return 'out', f'خرجت من «{out_of["name"]}» ({kind} {number}{party})'
    if kind == _SALE_RETURN:
        return 'sale_returned', f'عادت إلى «{into["name"]}» بمرتجع البيع {number}{party}'
    if kind == _SALE:
        return 'back', f'عادت إلى «{into["name"]}» بعكس فاتورة البيع {number}'
    return 'in', f'دخلت «{into["name"]}» ({kind} {number}{party})'


def born_at(piece: Item, source=None):
    """When the piece was born -- registered from its receipt, coded, split, or carried: its own time, a split
    part's the split's. The one reading of a piece's birth: its history, and the slow pieces' (model_stock)."""
    from models import PieceSplitPart
    if piece.created_at is not None:
        return piece.created_at
    source = source if source is not None else piece_source(piece)
    return source.split.split_at if isinstance(source, PieceSplitPart) else None


def _birth(piece: Item, places_of_birth: list) -> dict:
    from models import InvoiceItem, PieceSplitPart, StockCoding
    source = piece_source(piece)
    place = places_of_birth[0] if len(places_of_birth) == 1 else None
    at = born_at(piece, source)
    if isinstance(source, InvoiceItem):
        invoice = db.session.get(Invoice, source.invoice_id)
        supplier = db.session.get(Supplier, invoice.supplier_id) if invoice and invoice.supplier_id else None
        words = f'استُلمت من المورد {getattr(supplier, "name", "")} بالمستند {getattr(invoice, "invoice_number", "")}'
        doc = {'type': 'invoice', 'id': source.invoice_id, 'number': getattr(invoice, 'invoice_number', None),
               'kind': getattr(invoice, 'invoice_type', None), 'party': getattr(supplier, 'name', None)}
    elif isinstance(source, StockCoding):
        coded_from = _place(db.session.get(SafeBox, source.safe_box_id))
        words = f'رُمّزت من ذهب «{coded_from["name"] if coded_from else ""}» بلا رقم (دفعة ترميز {source.id})'
        doc = {'type': 'stock_coding', 'id': source.id, 'number': f'#{source.id}'}
        place = place or coded_from
    elif isinstance(source, PieceSplitPart):
        whole = db.session.get(Item, source.split.piece_id)
        words = f'وُلدت من تفكيك القطعة {whole.item_code}'
        doc = {'type': 'piece_split', 'id': source.split.id, 'number': whole.item_code}
    else:
        words, doc = 'سُجّلت قطعة', None
    if place is not None:
        words += f'، في «{place["name"]}»'
    return _event(at, 'born', words, place=place, document=doc, by=piece.created_by)


def _moves(piece: Item) -> tuple[list, list]:
    """(the places its gold was placed at its birth, its moves after) -- its allocations on standing lines, one
    event a document."""
    account_of_safe = {s.account_id: s for s in SafeBox.query.filter(SafeBox.account_id.isnot(None))}
    rows = (db.session.query(StockLineAllocation, JournalEntryLine.account_id, JournalEntry)
            .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
            .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
            .filter(StockLineAllocation.item_id == piece.id, *counted_line_filters())
            .order_by(JournalEntry.date, StockLineAllocation.id).all())
    birth_places, by_entry = [], {}
    born = piece.created_at
    for allocation, account_id, entry in rows:
        made = allocation.created_at
        if born is not None and made is not None and abs(made - born) <= _BIRTH_WINDOW and allocation.grams > GRAM:
            safe = account_of_safe.get(account_id)
            if safe is not None and _place(safe) not in birth_places:
                birth_places.append(_place(safe))
            continue
        net = by_entry.setdefault(entry.id, {'entry': entry, 'accounts': {}, 'made': made})
        net['accounts'][account_id] = net['accounts'].get(account_id, 0.0) + float(allocation.grams or 0.0)
    events = []
    for net in by_entry.values():
        entry = net['entry']
        out_of = into = None
        for account_id, grams in net['accounts'].items():
            safe = _place(account_of_safe.get(account_id)) or {'id': None, 'name': 'حساب آخر'}
            if grams < -GRAM:
                out_of = safe
            elif grams > GRAM:
                into = safe
        if out_of is None and into is None:
            continue                                   # in and out within one entry: no move of the piece
        kind, doc = _document(entry)
        event_kind, words = _move_words(kind, doc, out_of, into)
        events.append(_event(entry.date, event_kind, words, place=into or out_of, document=doc,
                             by=getattr(entry, 'created_by', None)))
    return birth_places, events


def _label_events(piece: Item) -> list:
    events = []
    printed = (db.session.query(PrintAttempt, PrintJob)
               .join(PrintJob, PrintJob.id == PrintAttempt.job_id)
               .filter(PrintJob.item_id == piece.id, PrintAttempt.printed.is_(True)).all())
    for attempt, job in printed:
        again = ' (إعادة طباعة)' if job.kind not in (None, 'first') else ''
        events.append(_event(attempt.printed_at or attempt.started_at, 'label_printed',
                             f'طُبعت بطاقتها، الجيل {attempt.generation:04d}{again}', by=attempt.started_by))
    for tag in PieceTag.query.filter_by(item_id=piece.id).order_by(PieceTag.id):
        events.append(_event(tag.mounted_at, 'tag_adopted', f'اعتُمدت رقاقتها، الجيل {tag.generation:04d}',
                             by=tag.mounted_by))
        if tag.stopped_at is not None:
            events.append(_event(tag.stopped_at, 'tag_stopped',
                                 f'أُوقفت رقاقة الجيل {tag.generation:04d}: {tag.stop_reason or ""}'.rstrip(': '),
                                 by=tag.stopped_by))
    return events


_FACTS = {'name': 'الاسم', 'description': 'الوصف', 'model': 'الموديل', 'size': 'المقاس'}


def _uncoded_to(piece: Item):
    """Where its uncoding sent its gold, as its audit row says: 'unclassified' or 'category' (17 Dec 2026);
    an older row says nothing -- its category's, as every uncoding was then."""
    log = (AuditLog.query.filter_by(entity_type='Item', entity_id=piece.id, action='piece_uncoded')
           .order_by(AuditLog.id.desc()).first())
    try:
        details = json.loads(log.details or '{}') if log is not None else {}
    except ValueError:
        details = {}
    return details.get('grams_to', 'category') if isinstance(details, dict) else 'category'


def _audit_events(piece: Item) -> list:
    events = []
    for log in (AuditLog.query.filter_by(entity_type='Item', entity_id=piece.id, action='piece_words_edited')
                .order_by(AuditLog.id)):
        try:
            details = json.loads(log.details or '{}') or {}
        except ValueError:
            details = {}
        changed = details.get('changed') or {} if isinstance(details, dict) else {}
        try:                               # the edit's own moment, as it was written; the log's when it was not
            at = datetime.fromisoformat(details['at'])
        except (KeyError, TypeError, ValueError):
            at = log.timestamp
        said = [f'{_FACTS.get(fact, fact)}: {(pair or [None, None])[0] or "—"} ← {(pair or [None, None])[1] or "—"}'
                for fact, pair in changed.items()]
        events.append(_event(at, 'edited', 'عُدّلت بياناتها' + (f' ({"، ".join(said)})' if said else ''),
                             by=log.user_name))
    if piece.uncoded_at is not None:
        reason = f': {piece.uncode_reason}' if piece.uncode_reason else ''
        went = 'إلى «بلا تصنيف» من عياره في مكانه' if _uncoded_to(piece) == 'unclassified' else 'إلى تصنيفه بلا رقم'
        events.append(_event(piece.uncoded_at, 'uncoded',
                             f'أُلغي ترميزها{reason} — عاد ذهبها {went}، '
                             'وحركاتها قبل الإلغاء لا تُقرأ من الدفاتر بعده', by=piece.uncoded_by))
    return events


def _count_events(piece: Item) -> list:
    events = []
    for row in count_history(piece.id):
        when = datetime.fromisoformat(row['at'])
        place = row['place']
        kind_words = row.get('kind_words') or 'جرد'
        early = '' if row.get('complete') else ' (أُنهي مبكرًا)'
        if row['counted'] is not None:
            seen = '' if row['seen'] is None or row['counted']['verdict'] == 'found' else \
                f'، ورُئيت: {row["seen"]["verdict_words"]}'
            words = f'{kind_words} في «{place["name"]}»{early}: {row["counted"]["verdict_words"]}{seen}'
            kind = 'counted'
        else:
            words = f'رُئيت في {kind_words} «{place["name"]}»{early}: {row["seen"]["verdict_words"]}'
            if row['seen']['verdict'] == 'elsewhere' and row['seen'].get('words'):
                words += f' — {row["seen"]["words"]}'
            kind = 'seen'
        events.append(_event(when, kind, words, place=place, document={'type': 'piece_scan', 'id': row['scan_id']},
                             verdict=(row['counted'] or row['seen'])['verdict']))
    return events


def piece_history(piece: Item) -> list:
    """Everything the piece went through, the earliest first (see the module)."""
    birth_places, moves = _moves(piece)
    events = [_birth(piece, birth_places), *moves, *_label_events(piece), *_audit_events(piece),
              *_count_events(piece)]
    scrap = bought_as_scrap([piece.id]).get(piece.id)
    if scrap is not None:
        events.append(_event(scrap, 'bought_as_scrap', 'اشتُريت من العميل كسرًا: لا تُباع ثانية برقمها'))
    # nothing of a piece comes before its birth: a document dated before it (a transfer backdated) after it all
    # the same; the rest by their moment
    events.sort(key=lambda e: (e['kind'] != 'born', e['at'] or ''))
    return _merged_sightings(events)


def _merged_sightings(events: list) -> list:
    """Sightings one after another on a day, in a place, with one verdict -- a category's count reads the whole
    showroom, several a day -- one line, how many times said: «رُئيت 3 مرات …»; each kept as the first."""
    merged: list = []
    for event in events:
        last = merged[-1] if merged else None
        if (event['kind'] == 'seen' and last is not None and last['kind'] == 'seen'
                and (last['date'], (last.get('place') or {}).get('id'), last.get('verdict'))
                == (event['date'], (event.get('place') or {}).get('id'), event.get('verdict'))):
            last['times'] = last.get('times', 1) + 1
            continue
        merged.append(dict(event))
    for event in merged:
        if event.get('times', 1) > 1:
            event['words'] = event['words'].replace('رُئيت في', f'رُئيت {event["times"]} مرات في', 1)
    return merged
