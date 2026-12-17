"""«تحليل القطع والمخزون»: the showroom's categories at a glance (the owner, 18 Dec 2026).

The owner approved one entry to the analysis of the pieces: a summary of each category, each figure opening the
report that explains it -- the reports stay where they are in the centre. The summary reckons nothing of its own:

  - its pieces and what sits: «القطع الراكدة» (model_stock.slow_pieces) on today -- the pieces in the stock, each
    from its birth (model_movement._entries);
  - its grams: the showroom's books of the category (stock_ledger.stock_balances), coded or not;
  - what sold of it: «تحليل المبيعات» by category (sales_analysis) -- in the lines' own grams, not the main
    karat's: an 18 category's stock and its sales both in 18;
  - how long it lasts: its grams over its daily sales in the pace read -- short when less than the pace (as
    «ما يُطلب من المورد» judges a model), more than the year chosen is a year's stock. The pace, the year and
    the days a piece sits are the report's choices: no number of the shop's is written here.

uncoded_gold: the showroom's gold with no piece -- its books less its pieces' grams, in the parts that sum to it:
under no category, on a category with no piece for it, a category less than nothing (sold out of it more than
was put on it: the count corrects it).
"""
from __future__ import annotations

import collections
import datetime as dt

from services.reports.contract import Column, Report

GRAM = 0.0005
PACES, YEARS, SITS = (30, 60, 90), (180, 365, 730), (30, 60, 90, 180)
ENOUGH, SHORT, A_YEAR, NONE_SOLD, RUN_OUT = 'مناسب', 'قليل', 'أكثر من سنة', 'لا بيع', 'نفد'


def lasts(weight: float, sold: float, *, pace: int, year: int) -> tuple:
    """(days its *weight* lasts at *sold* grams in *pace* days, its state) -- None days when none sold."""
    if sold <= GRAM:
        return None, NONE_SOLD
    if weight <= GRAM:
        return 0, RUN_OUT
    days = round(weight / (sold / pace))
    return days, SHORT if days < pace else A_YEAR if days > year else ENOUGH


def _showrooms() -> dict:
    from models import SafeBox
    return {s.id: s for s in SafeBox.query.filter(SafeBox.stock_location == 'showroom')}


def _sold(now: dt.datetime, start, end) -> dict:
    """{category id: its sales by category's row} -- the analysis's own reading."""
    from services.reports.sales_analysis import sales_analysis
    return {r['group_id']: r for r in sales_analysis(now=now, start=start, end=end, by='category').rows
            if r['group_id'] is not None}


def pieces_summary(*, now: dt.datetime, pace: int = 90, year: int = 365, slow_days: int = 90) -> Report:
    """*now*: the caller's clock (ADR-015) -- the summary is of today."""
    from models import Category
    from services.reports.model_stock import slow_pieces
    from services.stock_ledger import stock_balances
    if pace not in PACES or year not in YEARS or slow_days not in SITS:
        raise ValueError(f'pace {PACES}, year {YEARS}, slow_days {SITS}')
    today = now.date()
    from_30, from_pace = today - dt.timedelta(days=29), today - dt.timedelta(days=pace - 1)

    showrooms = _showrooms()
    weight = collections.Counter()
    for row in stock_balances():
        if row['safe_box_id'] in showrooms and row['category_id'] is not None:
            weight[row['category_id']] += row['grams']
    categories = {c.id: c for c in Category.query.filter(Category.is_scrap.is_(False))}
    by_name = {c.name: c.id for c in categories.values()}
    pieces, sitting = collections.Counter(), collections.Counter()
    for row in slow_pieces(now=now, as_of=today, min_days=0).to_dict()['rows']:
        category_id = by_name.get(row['category'])
        pieces[category_id] += 1
        sitting[category_id] += row['days'] >= slow_days
    sold_30, sold_pace, ever = _sold(now, from_30, today), _sold(now, from_pace, today), _sold(now, None, today)

    rows = []
    for category_id, category in categories.items():
        grams = round(weight.get(category_id, 0.0), 3)
        in_30 = round((sold_30.get(category_id) or {}).get('grams') or 0.0, 3)
        in_pace = round((sold_pace.get(category_id) or {}).get('grams') or 0.0, 3)
        if abs(grams) <= GRAM and not pieces.get(category_id) and abs(in_pace) <= GRAM:
            continue
        cover, state = lasts(grams, in_pace, pace=pace, year=year)
        rows.append({'category_id': category_id, 'category': category.name, 'pieces': pieces.get(category_id, 0),
                     'weight': grams, 'sold_30': in_30, 'sold_pace': in_pace, 'cover': cover, 'state': state,
                     'slow': sitting.get(category_id, 0),
                     'last': (ever.get(category_id) or {}).get('last')})
    rows.sort(key=lambda r: (-r['weight'], r['category']))

    def total(key):
        return round(sum(r[key] for r in rows), 3)
    totals = {'pieces': int(total('pieces')), 'weight': total('weight'), 'sold_30': total('sold_30'),
              'sold_pace': total('sold_pace'), 'slow': int(total('slow')),
              'short': sum(r['state'] == SHORT for r in rows),
              # sold in the pace with nothing on the books: most a category sold out of the unclassified
              'run_out': sum(r['state'] == RUN_OUT for r in rows),
              'a_year': sum(r['state'] == A_YEAR for r in rows),
              'none_sold': sum(r['state'] == NONE_SOLD for r in rows),
              # the windows the figures read, for the page to say (yyyy-MM-dd)
              'from_30': from_30.isoformat(), 'from_pace': from_pace.isoformat()}
    columns = [Column('category', 'التصنيف'), Column('pieces', 'القطع', 'count'),
               Column('weight', 'الوزن في المعروض', 'grams'), Column('sold_30', 'بِيع 30 يومًا', 'grams'),
               Column('sold_pace', f'بِيع {pace} يومًا', 'grams'), Column('cover', 'يكفي (يوم)', 'count'),
               Column('state', 'الحال'), Column('slow', f'راكدة +{slow_days} يومًا', 'count'),
               Column('last', 'آخر بيع', 'date')]
    return Report(id='pieces_summary', title='تحليل القطع والمخزون', basis='posted_entries', columns=columns,
                  rows=rows, totals=totals, checks=[], start=from_pace, end=today, read_at=now)


def uncoded_gold(*, now: dt.datetime) -> Report:
    """The showroom's gold with no piece, by place and karat, in its parts."""
    from sqlalchemy import func

    from accounting.balances import counted_line_filters
    from models import Category, JournalEntry, JournalEntryLine, StockLineAllocation, db
    from services.stock_ledger import stock_balances
    showrooms = _showrooms()
    by_account = {s.account_id: s.id for s in showrooms.values()}
    coded = collections.Counter()
    query = (db.session.query(JournalEntryLine.account_id, StockLineAllocation.karat, StockLineAllocation.category_id,
                              func.sum(StockLineAllocation.grams))
             .join(JournalEntryLine, JournalEntryLine.id == StockLineAllocation.journal_entry_line_id)
             .join(JournalEntry, JournalEntry.id == JournalEntryLine.journal_entry_id)
             .filter(StockLineAllocation.item_id.isnot(None), JournalEntryLine.account_id.in_(list(by_account) or [-1]),
                     *counted_line_filters())
             .group_by(JournalEntryLine.account_id, StockLineAllocation.karat, StockLineAllocation.category_id))
    for account_id, karat, category_id, grams in query:
        coded[(by_account[account_id], int(karat), category_id)] += float(grams or 0.0)
    names = {c.id: c.name for c in Category.query}

    places = collections.OrderedDict()
    for row in stock_balances():
        if row['safe_box_id'] not in showrooms:
            continue
        key = (row['safe_box_id'], row['karat'])
        p = places.setdefault(key, {'books': 0.0, 'coded': 0.0, 'unclassified': 0.0, 'on': [], 'below': []})
        p['books'] += row['grams']
        if row['category_id'] is None:
            p['unclassified'] += row['grams']
            continue
        mine = coded.get((*key, row['category_id']), 0.0)
        p['coded'] += mine
        free = round(row['grams'] - mine, 3)
        if free > GRAM:
            p['on'].append({'category': names.get(row['category_id']), 'grams': free})
        elif free < -GRAM:
            p['below'].append({'category': names.get(row['category_id']), 'grams': free})

    rows = []
    for (safe_id, karat), p in sorted(places.items(), key=lambda kv: (showrooms[kv[0][0]].name, kv[0][1])):
        on, below = sorted(p['on'], key=lambda c: -c['grams']), sorted(p['below'], key=lambda c: c['grams'])
        rows.append({'place': showrooms[safe_id].name, 'karat': karat, 'books': round(p['books'], 3),
                     'coded': round(p['coded'], 3), 'uncoded': round(p['books'] - p['coded'], 3),
                     'unclassified': round(p['unclassified'], 3),
                     'on_category': round(sum(c['grams'] for c in on), 3),
                     'below_zero': round(sum(c['grams'] for c in below), 3),
                     'on_category_by': on, 'below_zero_by': below})
    keys = ('books', 'coded', 'uncoded', 'unclassified', 'on_category', 'below_zero')
    totals = {k: round(sum(r[k] for r in rows), 3) for k in keys}
    columns = [Column('place', 'المكان'), Column('karat', 'العيار', 'count'), Column('books', 'رصيد الدفاتر', 'grams'),
               Column('coded', 'قطع مرمّزة', 'grams'), Column('uncoded', 'بلا رقم', 'grams'),
               Column('unclassified', 'منه بلا تصنيف', 'grams'),
               Column('on_category', 'منه على تصنيف بلا قطعة', 'grams'),
               Column('below_zero', 'منه سالب', 'grams', signed=True)]
    return Report(id='uncoded_gold', title='ذهب المعروض بلا رقم قطعة', basis='posted_entries', columns=columns,
                  rows=rows, totals=totals, checks=[], start=None, end=now.date(), read_at=now)
