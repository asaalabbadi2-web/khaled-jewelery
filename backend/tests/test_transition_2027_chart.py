"""2027's chart is the system template (ADR-110; the owner, 4 Dec 2026: «اعتمد»).

The move builds 2027's database from templates/system/chart.json -- each account
and, where gold can be, its twin -- and our 2026 accounts' destinations
(templates/transition/2026-2027.json). The template's own laws are
tests/test_template_chart_laws.py; these hold the move's reading of it.

Run:
    python -m pytest tests/test_transition_2027_chart.py -v
"""
import pytest

from services.transition_2027 import (TransitionRefused, build_chart_and_roles, chart_rows, child_number, numbering,
                                      role_rows, template_accounts, translation)


def test_the_chart_is_the_template_each_twin_beside_its_account():
    rows = chart_rows()
    by = {r['account_number']: r for r in rows}
    assert len(by) == len(rows), 'no number twice'
    tpl = template_accounts()
    for n, a in tpl.items():
        if a['gold'] != 'weight_only':
            assert by[n]['tracks_weight'] is False and by[n]['parent_account_number'] == a['parent']
        if a['gold'] != 'cash':
            twin = by['7' + n]
            assert twin['tracks_weight'] is True
            assert twin['parent_account_number'] == ('7' + a['parent'] if a['parent'] else None)
            if a['gold'] == 'twin':
                assert (by[n]['memo_account_number'], twin['memo_account_number']) == ('7' + n, n)
        else:
            assert '7' + n not in by, f'{n}: no gold, no twin (law 2)'


def test_a_role_sits_where_the_template_puts_it_and_2026_s_others_follow_their_accounts():
    rows, later = role_rows([
        ('افتراضي', 'salary_expense', '5410', True),            # the template's own: 52308
        ('مرتجع بيع', 'cash', '1100', True),                     # an operation's own: by its account
        ('افتراضي', 'cash', '1100000', True),                    # on the main cash safe: once it is made
    ])
    assert ('افتراضي', 'salary_expense', '52308', True) in rows
    assert ('افتراضي', 'gold_inventory_scrap', '11602', True) in rows
    assert ('افتراضي', 'employee_gold_custody_parent', '711602', True) in rows, 'a weight role on the twin'
    assert ('مرتجع بيع', 'cash', '11101', True) in rows
    assert later == [('افتراضي', 'cash', '1100000', True)]


def test_a_database_with_a_chart_is_not_built_into(app, db_fence):
    with pytest.raises(TransitionRefused):
        build_chart_and_roles(source_engine=None)


def test_a_party_takes_the_next_number_at_the_template_s_lengths():
    assert child_number('11401', ['1140100001', '1140100002'], weight=False) == '1140100003'
    assert child_number('11401', [], weight=False) == '1140100001'
    assert child_number('711602', ['71160200001'], weight=True) == '71160200002', 'a weight one by its financial level'
    assert child_number('117', ['11701', '11702'], weight=False) == '11703', 'a made account under a 3-digit group'
    with pytest.raises(TransitionRefused):
        child_number('1140100001', [], weight=False)               # under a party: no level


def test_the_translation_names_every_destination_once():
    tr = translation()
    tpl = template_accounts()
    assert all(d in tpl for d in tr['to'].values())
    assert all(d in tpl for d in tr['parties_under'].values())
    assert all(d in tpl and tpl[d]['group'] for d in tr['made_under'].values())
    assert not set(tr['to']) & set(tr['not_carried'])
    assert numbering() == tr['to']
