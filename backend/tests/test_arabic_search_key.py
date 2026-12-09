"""A name searched as the shop writes it (the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف»).

«بنجره الشمس» did not find «بنجرة الشمس» on the server: the models' search and the pieces' compared
letters as typed. And a model's name taken was checked the same, so «بنجره الشمس» could be added
beside «بنجرة الشمس». services/arabic_text.search_key reads a string as the screens' search does
(frontend/lib/utils/arabic_search.dart, normalizeForSearch) -- the same samples, one file both
sides read; search_key_sql is the same reading in the database:

1. each sample read as the frontend reads it;
2. the database reads each the same;
3. the models' search, the pieces' search and a model's name taken use it.

Run:
    python -m pytest tests/test_arabic_search_key.py -v
"""
import json
import pathlib
import uuid
from datetime import datetime

import pytest
from sqlalchemy import literal, select

from models import Category, db
from services.arabic_text import search_key, search_key_sql

ROOT = pathlib.Path(__file__).resolve().parents[2]
SAMPLES = json.loads((ROOT / 'frontend' / 'test' / 'fixtures' / 'arabic_search_samples.json')
                     .read_text(encoding='utf-8'))['samples']
NOW = datetime(2026, 12, 9, 12, 0)


@pytest.fixture
def bangles(db_fence):
    c = Category(name=f'بنجرة {uuid.uuid4().hex[:6]} 21', karat='21', tracking='piece')
    db.session.add(c)
    db.session.flush()
    return c


@pytest.mark.parametrize('typed, key', SAMPLES)
def test_each_sample_read_as_the_screens_read_it(typed, key):
    assert search_key(typed) == key


@pytest.mark.parametrize('typed, key', SAMPLES)
def test_the_database_reads_it_the_same(app, typed, key):
    assert db.session.execute(select(search_key_sql(literal(typed)))).scalar() == key


def test_a_model_found_however_its_letters_are_written(app, bangles):
    from services.piece_models import create_model, list_models
    create_model(category_id=bangles.id, name='بنجرة الشمس', by='t', now=NOW)
    for typed in ('بنجره الشمس', 'بنجرة', 'الشمس', 'بنجـرة'):
        assert [m['name'] for m in list_models(category_id=bangles.id, q=typed)] == ['بنجرة الشمس'], typed


def test_a_name_taken_however_its_letters_are_written(app, bangles):
    from services.piece_models import ModelRefused, create_model
    create_model(category_id=bangles.id, name='بنجرة الشمس', by='t', now=NOW)
    with pytest.raises(ModelRefused) as refused:
        create_model(category_id=bangles.id, name='بنجره الشمس', by='t', now=NOW)
    assert refused.value.code == 'model_name_taken'
