"""Stands of a weight-tracked category: a label and an empty weight (ADR-114).

Set up and kept by whoever keeps the categories (items.edit); read by any
who sees the items (items.view) -- a sale and a count read its label.
"""
from datetime import datetime

from flask import Blueprint, g, jsonify, request

from auth_decorators import require_permission
from models import StockStand, db

stands_bp = Blueprint('stands', __name__)


def _by():
    user = getattr(g, 'current_user', None)
    return getattr(user, 'username', None) or 'system'


def _refusal(refused):
    db.session.rollback()
    return jsonify({'error': refused.code, 'message': refused.message}), 400


@stands_bp.route('/stands', methods=['GET'])
@require_permission('items.view')
def stands_index():
    from services.stands import stand_view, stands_of
    args = request.args
    try:
        stands = stands_of(category_id=args.get('category_id') or None, safe_box_id=args.get('safe_box_id') or None,
                           with_stopped=args.get('all') in ('1', 'true'))
    except (TypeError, ValueError):
        return jsonify({'error': 'stands_filter_invalid', 'message': 'التصنيف والخزينة أرقام'}), 400
    return jsonify({'stands': [stand_view(s) for s in stands]}), 200


@stands_bp.route('/stands', methods=['POST'])
@require_permission('items.edit')
def stands_create():
    from services.stands import StandRefused, create_stand, stand_view
    data = request.get_json(silent=True) or {}
    try:
        stand = create_stand(category_id=data.get('category_id'), safe_box_id=data.get('safe_box_id'),
                             name=data.get('name'), tare=data.get('tare_grams'), tare_source=data.get('tare_source'),
                             by=_by(), now=datetime.now())
    except StandRefused as refused:
        return _refusal(refused)
    db.session.commit()
    return jsonify({'stand': stand_view(stand)}), 201


@stands_bp.route('/stands/lookup', methods=['GET'])
@require_permission('items.view')
def stands_lookup():
    from services.stands import stand_by_code, stand_code, stand_view
    typed = (request.args.get('code') or '').strip()
    stand = stand_by_code(typed)
    if stand is None:
        return jsonify({'error': 'stand_unknown', 'message': f'لا ستاند بالرمز {stand_code(typed) or typed.upper()}'}), 404
    if not stand.is_active:
        return jsonify({'error': 'stand_stopped', 'message': f'الستاند {stand.code} موقوف'}), 400
    return jsonify({'stand': stand_view(stand)}), 200


@stands_bp.route('/stands/<int:stand_id>', methods=['PATCH'])
@require_permission('items.edit')
def stands_update(stand_id):
    from services.stands import StandRefused, rename, set_active, stand_view
    stand = db.session.get(StockStand, stand_id)
    if stand is None:
        return jsonify({'error': 'stand_unknown', 'message': 'الستاند غير موجود'}), 404
    data = request.get_json(silent=True) or {}
    try:
        if 'name' in data:
            rename(stand, data.get('name'))
        if 'is_active' in data:
            set_active(stand, bool(data.get('is_active')), by=_by(), now=datetime.now())
    except StandRefused as refused:
        return _refusal(refused)
    db.session.commit()
    return jsonify({'stand': stand_view(stand)}), 200


@stands_bp.route('/stands/<int:stand_id>/tare', methods=['POST'])
@require_permission('items.edit')
def stands_tare(stand_id):
    from services.stands import StandRefused, set_tare, stand_view
    stand = db.session.get(StockStand, stand_id)
    if stand is None:
        return jsonify({'error': 'stand_unknown', 'message': 'الستاند غير موجود'}), 404
    data = request.get_json(silent=True) or {}
    try:
        set_tare(stand, tare=data.get('tare_grams'), source=data.get('tare_source'), reason=data.get('reason'),
                 by=_by(), now=datetime.now())
    except StandRefused as refused:
        return _refusal(refused)
    db.session.commit()
    return jsonify({'stand': stand_view(stand)}), 200


@stands_bp.route('/stands/<int:stand_id>/label-preview', methods=['GET'])
@require_permission('items.view')
def stands_label_preview(stand_id):
    from services.stands import stand_label_faces
    stand = db.session.get(StockStand, stand_id)
    if stand is None:
        return jsonify({'error': 'stand_unknown', 'message': 'الستاند غير موجود'}), 404
    return jsonify({'faces': stand_label_faces(stand)}), 200


@stands_bp.route('/stands/<int:stand_id>/print', methods=['POST'])
@require_permission('items.edit')
def stands_print(stand_id):
    """Its label on the shop's printer, in the printer's turn as any talk with it
    (routes.pieces._printer_call): the printer not ready, nothing sent. No chip,
    no job -- nothing of it is recorded but on the label."""
    from routes.pieces import _printer_call
    from services.label_printing import PrintRefused, default_printer
    from services.stands import stand_label_zpl
    stand = db.session.get(StockStand, stand_id)
    if stand is None:
        return jsonify({'error': 'stand_unknown', 'message': 'الستاند غير موجود'}), 404
    if not stand.is_active:
        return jsonify({'error': 'stand_stopped', 'message': f'الستاند {stand.code} موقوف'}), 400
    data = request.get_json(silent=True) or {}
    try:
        printer_id = int(data['printer_id']) if data.get('printer_id') else default_printer().id
    except PrintRefused as refused:
        return jsonify({'error': refused.code, 'message': refused.message}), 400
    except (TypeError, ValueError):
        return jsonify({'error': 'printer_unknown', 'message': 'الطابعة غير موجودة'}), 404
    label = stand_label_zpl(stand)

    def send(link, printer):
        state = link.status()
        if not state['ready']:
            return state['message']
        link.exchange(label, wait=3.0)
        return f'طُبعت بطاقة {stand.code}'
    return _printer_call(printer_id, send)
