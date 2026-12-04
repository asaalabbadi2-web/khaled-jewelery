"""A new account is numbered as its database says (ADR-110 law 3; the owner, 4 Dec 2026).

2026's database and 2027's -- built from the system template -- run the same
code, and every account the code makes (a party's, an employee's, a safe's, a
VAT return's, a payment method's pending VAT, an office's deposit, a period
expense's) is numbered by account_number_generator. The template numbers at
fixed lengths -- 1, 2, 3, 5 and a party's 10 -- where 2026 put a party at 7
digits under a 4-digit parent: one rule by the parent's length cannot serve
both (a 3-digit parent: 2026's children have 4 digits, the template's 5). So
the database says which it is, on its settings, and one that does not says so
and makes nothing -- never a default (an archive numbered as the template would
make accounts of the wrong length).

Run:
    python -m pytest tests/test_chart_numbering.py -v
"""
import pytest

from models import Account, Settings, db


@pytest.fixture(autouse=True)
def rollback_after_each(app, db_fence):
    yield


def _numbering(value):
    Settings.query.update({'chart_numbering': value})
    db.session.flush()


def _chain(*numbers, weight=False):
    """A chart's branch -- '9', '91', '911', '91101' -- the template's lengths, outside the test shop's."""
    parent = None
    for n in numbers:
        a = Account(account_number=n, name=f'فرع {n}', type='Asset', parent_id=parent.id if parent else None,
                    tracks_weight=weight, transaction_type='gold' if weight else 'cash')
        db.session.add(a)
        db.session.flush()
        parent = a
    return parent


def test_a_database_that_does_not_say_makes_no_account():
    from account_number_generator import ChartNumberingUnknown, get_next_account_number
    for value in (None, '', 'new'):
        _numbering(value)
        with pytest.raises(ChartNumberingUnknown) as refused:
            get_next_account_number('1200')
        assert 'ترقيم' in str(refused.value)


def test_2026_numbers_as_it_always_has():
    from account_number_generator import get_next_account_number
    _numbering('2026')
    assert len(get_next_account_number('1200')) == 7          # a party under a 4-digit parent
    assert len(get_next_account_number('110', use_spacing=True)) == 4


@pytest.mark.parametrize('parent,length', [('9', 2), ('91', 3), ('911', 5), ('91101', 10)])
def test_the_template_numbers_each_level_at_its_fixed_length(parent, length):
    from account_number_generator import get_next_account_number
    _chain('9', '91', '911', '91101')
    _numbering('template')
    made = get_next_account_number(parent)
    assert len(made) == length and made.startswith(parent)
    assert not Account.query.filter_by(account_number=made).first(), 'the next number is free'


def test_the_template_s_party_and_its_twin():
    """A party under a 5-digit parent: 10 digits; its weight twin under the parent's twin: 7 + those 10."""
    from account_number_generator import get_next_account_number, get_next_party_account_number, \
        suggest_account_number_with_validation
    _chain('9', '91', '911', '91101')
    _chain('79', '791', '7911', '791101', weight=True)
    _numbering('template')
    party = get_next_party_account_number('91101')
    assert party == '9110100001'
    twin = suggest_account_number_with_validation('791101')
    assert twin['suggested_number'] == '79110100001' and twin['is_valid']


def test_the_template_refuses_a_level_it_has_not():
    from account_number_generator import get_next_account_number
    _chain('9', '91', '911', '91101')
    db.session.add(Account(account_number='9110100001', name='طرف', type='Asset'))
    db.session.flush()
    _numbering('template')
    with pytest.raises(ValueError):
        get_next_account_number('9110100001')   # under a party: no level
