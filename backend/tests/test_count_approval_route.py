"""A count approved from the screen (POST /api/inventory/count/<id>/approve) -- the owner, 16 Dec 2026: «تعذر اعتماد
الجرد بملاحظة "تعذر اعتماد الجرد ب other يتطلب ملاحظه توضيحية"».

The screen approves a classification count, and an opening one, with a confirm alone -- no reason asked -- and its
service sent its default reason «OTHER», which asks a note: the classification of «سلسال 21» on the 16 Dec copy
(session 10, 270.47 g) could not be approved. A classification count's reason is itself, whatever is sent; a note
is asked of a periodic count alone, where the reason is the counter's choice.

Run:
    python -m pytest tests/test_count_approval_route.py -v
"""
import pytest

from app import app as flask_app
from models import InventoryCountSession, JournalEntry, db
from services.inventory_count_service import InventoryCountService as S
from tests.test_classification_count import _open, _weigh
from tests.test_stock_count import NOW, _category, _safe, _stock, app, roles, rollback_after_each  # noqa: F401


def _approve(headers, session, body):
    return flask_app.test_client().post(f'/api/inventory/count/{session.id}/approve', headers=headers, json=body)


@pytest.fixture
def classified(app, roles):
    box, chains = _safe(), _category()
    _stock(box, 1000.0)
    session = _open(box)
    _weigh(session, box, chains, 270.47)
    S.close_session(session, now=NOW)
    db.session.commit()
    return session


@pytest.mark.parametrize('body', [{'reason_code': 'OTHER'}, {}, {'reason_code': 'LOSS'}],
                         ids=['what the screen sent', 'nothing', 'another reason'])
def test_a_classification_is_approved_from_the_screen_its_reason_itself(classified, auth_headers, body):
    r = _approve(auth_headers, classified, body)
    assert r.status_code == 200, r.get_data(as_text=True)[:300]
    session = db.session.get(InventoryCountSession, classified.id)
    assert session.status == 'approved'
    entry = db.session.get(JournalEntry, session.entry_id)
    assert 'تصنيف المخزون' in entry.description, 'a classification, whatever the screen sent'


def test_a_periodic_count_still_asks_its_reason_and_the_note_its_reason_needs(app, roles, auth_headers):
    box, bangles = _safe(), _category()
    _stock(box, 100.0, bangles)
    session = S.open_session(branch_id=None, safe_box_id=box.id, opened_by='t', now=NOW)
    S.populate_lines(session)
    _weigh(session, box, bangles, 99.0)
    S.close_session(session, force=True, now=NOW)
    db.session.commit()
    assert _approve(auth_headers, session, {}).status_code == 400, 'its reason the counter\'s choice'
    refused = _approve(auth_headers, session, {'reason_code': 'OTHER'})
    assert refused.status_code == 400 and 'ملاحظة' in refused.get_json()['error' if 'error' in refused.get_json()
                                                                           else 'message']
    assert _approve(auth_headers, session, {'reason_code': 'OTHER', 'note': 'سقطت قطعة'}).status_code == 200


def test_an_opening_count_is_approved_from_the_screen_with_its_confirm_alone(app, roles, auth_headers):
    box, bangles = _safe(), _category()
    _stock(box, 100.0, bangles)
    session = S.open_session(branch_id=None, safe_box_id=box.id, opened_by='t', now=NOW, session_type='opening')
    S.populate_lines(session)
    _weigh(session, box, bangles, 100.0)
    S.close_session(session, zero_uncounted=True, now=NOW)
    db.session.commit()
    r = _approve(auth_headers, session, {'reason_code': 'OTHER'})       # what the screen sends
    assert r.status_code == 200, r.get_data(as_text=True)[:300]
