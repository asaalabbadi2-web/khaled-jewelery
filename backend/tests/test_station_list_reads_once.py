"""A batch opened at the station reads its pieces once (the owner, 8 Dec 2026: «الاستجابة متأخرة جدا»).

Opening batch #2 (871 pieces) took 8.2 seconds and 8,598 queries on the 8 Dec copy: each piece's wage
read the whole batch again (871 x 871 rows), and each piece asked for its chip, its label and its
grams on its own. The list is now read as a list:

1. opening a batch, or a receipt line, asks the same number of queries for 3 pieces as for 12;
2. what each piece says is what the one piece's reader says -- its wage, chip, label, model, size,
   in stock or not -- the same reader, not a second one;
3. (9 Dec 2026: still above 3 seconds on the shop's device, its 823 KB) it opens with its newest 50
   in full, how many older are left, and each piece's mark -- its model, size and weight, what the
   station counts and checks; the older ones asked 50 at a time.

Run:
    python -m pytest tests/test_station_list_reads_once.py -v
"""
import uuid

from sqlalchemy import event

from models import LabelPrinter, PrintAttempt, PrintJob, db
from services.pieces import epc_of, line_pieces, mount_tag, piece_view
from tests.test_coding_open_batch import _bangles, _behind_the_fence  # noqa: F401
from tests.test_melting_and_renewal_go_one_way import _holds, _safe
from tests.test_piece_transfer import _sold
from tests.test_stock_count import NOW


def _batch(n):
    from services.pieces import open_coding, register_piece
    showroom, bangles = _safe('showroom'), _bangles()
    _holds(showroom, 21, 10.0 * n + 50)
    batch = open_coding(safe_box_id=showroom.id, category_id=bangles.id, weight=None, by='t', now=NOW)
    pieces = [register_piece(batch, weight=5.0 + i / 100, wage=10 + i, by='t', now=NOW) for i in range(n)]
    printer = LabelPrinter(name=f'طابعة {uuid.uuid4().hex[:6]}', host='192.0.2.10', created_at=NOW, created_by='t')
    db.session.add(printer)
    db.session.flush()
    for i, p in enumerate(pieces):
        mount_tag(p, by='t', now=NOW)
        if i % 2:
            job = PrintJob(item_id=p.id, printer_id=printer.id, kind='first', request_key=uuid.uuid4().hex,
                           requested_by='t', requested_at=NOW, status='completed')
            db.session.add(job)
            db.session.flush()
            db.session.add(PrintAttempt(job_id=job.id, generation=1, epc=epc_of(p.item_code, 1), started_by='t',
                                        started_at=NOW, printed=True, written=True, verified=True))
    db.session.flush()
    return batch, pieces, showroom


def _queries(fn):
    count = [0]

    def seen(*_a, **_k):
        count[0] += 1
    event.listen(db.engine, 'before_cursor_execute', seen)
    try:
        fn()
    finally:
        event.remove(db.engine, 'before_cursor_execute', seen)
    return count[0]


def _opened(app, auth_headers, batch):
    from flask import g
    from tests.test_wage_treatment_follows_the_setting import flask_app
    g.pop('current_user', None)
    db.session.expire_all()
    r = flask_app.test_client().get(f'/api/pieces/codings/{batch.id}', headers=auth_headers)
    assert r.status_code == 200, r.get_data(as_text=True)
    return r.get_json()


def test_a_batch_opens_in_as_many_queries_for_3_pieces_as_for_12(app, auth_headers):
    small = _batch(3)[0]
    large = _batch(12)[0]
    _opened(app, auth_headers, small)                       # the first request's own warming, not counted
    few = _queries(lambda: _opened(app, auth_headers, small))
    many = _queries(lambda: _opened(app, auth_headers, large))
    assert many == few, f'3 pieces {few} queries, 12 pieces {many}: the list read piece by piece'


def test_each_piece_says_what_its_own_reader_says(app):
    from services.pieces import piece_views
    batch, pieces, showroom = _batch(5)
    _sold(showroom, pieces[0])
    db.session.expire_all()
    listed = piece_views(line_pieces(batch))
    one_by_one = [piece_view(p) for p in line_pieces(batch)]
    assert listed == one_by_one
    assert listed[0]['in_stock'] is False and listed[1]['in_stock'] is True
    assert listed[1]['label']['status'] == 'completed' and listed[2]['label'] is None
    assert all(v['tag'] for v in listed)
    assert [v['wage'] for v in listed[1:3]] == [round(11 * 5.01, 2), round(12 * 5.02, 2)]


def test_it_opens_with_its_newest_50_in_full_and_every_pieces_mark(app, auth_headers):
    batch, pieces, _ = _batch(53)
    body = _opened(app, auth_headers, batch)
    assert [v['id'] for v in body['pieces']] == [p.id for p in pieces[3:]], 'the newest 50, in their order'
    assert body['more'] == 3
    assert [m['id'] for m in body['marks']] == [p.id for p in pieces]
    by_id = {v['id']: v for v in body['pieces']}
    for mark in body['marks'][3:]:
        view = by_id[mark['id']]
        assert (mark['model'], mark['size']) == (view['model'] and {'id': view['model']['id']},
                                                 view['size'] and {'id': view['size']['id']})
        assert (mark['weight'], mark['standing_weight']) == (view['weight'], view['standing_weight'])


def test_the_older_ones_asked_before_a_piece(app, auth_headers):
    from flask import g
    from tests.test_wage_treatment_follows_the_setting import flask_app
    batch, pieces, _ = _batch(53)
    g.pop('current_user', None)
    r = flask_app.test_client().get(f'/api/pieces/codings/{batch.id}/pieces?before={pieces[3].id}',
                                    headers=auth_headers)
    assert r.status_code == 200, r.get_data(as_text=True)
    assert [v['id'] for v in r.get_json()['pieces']] == [p.id for p in pieces[:3]]
    assert r.get_json()['more'] == 0 and 'marks' not in r.get_json()
    g.pop('current_user', None)
    assert flask_app.test_client().get(f'/api/pieces/codings/{batch.id}/pieces',
                                       headers=auth_headers).status_code == 400
