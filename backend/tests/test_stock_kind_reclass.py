"""The gold held under a category of the other kind is reclassified to its place's kind (ADR-107 خ5).

On the 27 Nov copy the main scrap safe held −34.75 g of «بنجرة كسر عيار 21»
and «خاتم كسر عيار 21» -- worked categories named scrap, sold in scrap sales --
while «كسر 21» read 515.39 g as if none was sold. The owner (30 Nov 2026):
«يُوقفان». One entry on the place, zero net in every karat and riyal: a line
bringing the mixed category to nothing, a line taking the same grams from the
karat's «كسر». The place's gold is as it was; the books' only change is the
split by category. Dry run by default; a second run finds nothing. A worked
place holding scrap is said, never guessed: which worked category is not the
tool's to choose.

Run:
    python -m pytest tests/test_stock_kind_reclass.py -v
"""
import importlib
import uuid
from datetime import datetime

from models import Category, JournalEntry, JournalEntryLine, StockLineAllocation, db
from services.stock_ledger import category_held
from tests.test_gold_kinds_do_not_mix import _behind_the_fence  # noqa: F401 (fixture)
from tests.test_gold_kinds_do_not_mix import _category, _line
from tests.test_melting_and_renewal_go_one_way import _safe
from tests.test_stock_count import NOW


def _tool():
    return importlib.import_module('services.repair.stock_kind_reclass')


def _held_before(box, karat, category, grams):
    """Grams of a category on a place, as data of before ADR-107 -- the law refuses writing them now."""
    line = _line(box, karat, grams)
    db.session.add(StockLineAllocation(journal_entry_line_id=line.id, karat=karat, category_id=category.id,
                                       grams=grams, created_by='before', created_at=NOW))
    db.session.flush()


def _net(box, karat=21):
    lines = JournalEntryLine.query.filter_by(account_id=box.account_id, is_deleted=False).all()
    return round(sum(float(getattr(l, f'debit_{karat}k') or 0) - float(getattr(l, f'credit_{karat}k') or 0)
                     for l in lines), 3)


def _scrap_safe_as_on_27_nov():
    scrap = _safe('scrap')
    kasr, bangles, rings = _category(21, scrap=True), _category(), _category()
    line = _line(scrap, 21, 600.0)                        # «كسر 21» bought in
    from services.stock_ledger import allocate
    allocate(line, 21, kasr.id, 600.0, by='t', now=NOW)
    _held_before(scrap, 21, bangles, -29.5)               # sold in scrap sales under worked categories
    _held_before(scrap, 21, rings, -5.25)
    return scrap, kasr, bangles, rings


def test_a_dry_run_says_what_it_would_write_and_writes_nothing():
    scrap, kasr, bangles, rings = _scrap_safe_as_on_27_nov()
    entries = JournalEntry.query.count()
    said = _tool().reclassify(by='t', now=NOW, dry_run=True)
    assert JournalEntry.query.count() == entries, 'nothing written'
    moves = {(m['category_id'], m['to_category_id']): m['grams'] for m in said['moves']}
    assert moves == {(bangles.id, kasr.id): -29.5, (rings.id, kasr.id): -5.25}
    assert said['skipped'] == []


def test_applied_the_place_holds_each_kind_its_own_its_gold_as_it_was():
    scrap, kasr, bangles, rings = _scrap_safe_as_on_27_nov()
    before = _net(scrap)
    said = _tool().reclassify(by='t', now=NOW, dry_run=False)
    assert len(said['entries']) == 1, 'one entry for the place'
    assert (category_held(scrap, 21, bangles.id), category_held(scrap, 21, rings.id)) == (0.0, 0.0)
    assert category_held(scrap, 21, kasr.id) == round(600.0 - 34.75, 3), '«كسر 21» takes what was sold'
    assert _net(scrap) == before, 'the place\'s gold as it was: zero net'
    entry = db.session.get(JournalEntry, said['entries'][0]['id'])
    assert entry.is_posted and entry.reference_type == 'stock_kind_reclass'
    from services.books_invariants import check_stock_kind_mixed
    assert not [f for f in check_stock_kind_mixed() if f.subject_key.startswith(f'safe_box:{scrap.id}:')]
    again = _tool().reclassify(by='t', now=NOW, dry_run=False)
    assert again['moves'] == [] and again['entries'] == [], 'a second run finds nothing'


def test_a_worked_place_holding_scrap_is_said_never_guessed():
    showroom = _safe('showroom')
    kasr = _category(21, scrap=True)
    _held_before(showroom, 21, kasr, 3.0)
    entries = JournalEntry.query.count()
    said = _tool().reclassify(by='t', now=NOW, dry_run=False)
    assert JournalEntry.query.count() == entries
    assert [(s['safe_box_id'], s['category_id']) for s in said['skipped']] == [(showroom.id, kasr.id)]
    assert 'أي تصنيف مشغول' in said['skipped'][0]['why']
