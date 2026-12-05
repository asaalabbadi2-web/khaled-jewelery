"""The reader app's releases (ADR-112 م4ب): uploaded by who holds «تحديث تطبيق القارئ», asked for and downloaded by
any signed-in user -- a reader compares the current release's fingerprint with what it carries.

POST /api/app/android        -- multipart: file (the APK); kept as the current release.   system.app_release
GET  /api/app/android        -- the current release: fingerprint, size, label, who, when; 404 when none.
GET  /api/app/android/file   -- the current release's file, through the server (the token checked).

The laws are services/app_release.py's; these only carry them.
"""
from datetime import datetime

from flask import Blueprint, g, jsonify, request, send_file

from auth_decorators import require_permission
from models import db
from services.app_release import MAX_BYTES, MIME, ReleaseRefused, current, file_of, store, view

app_release_bp = Blueprint('app_release', __name__)


def _by():
    return getattr(getattr(g, 'current_user', None), 'username', None) or 'system'


@app_release_bp.route('/app/android', methods=['POST'])
@require_permission('system.app_release')
def app_release_upload():
    upload = request.files.get('file')
    if upload is None:
        return jsonify({'error': 'app_release_empty', 'message': 'لا ملف في الطلب'}), 400
    raw = upload.read(MAX_BYTES + 1)
    try:
        row = store(raw, file_name=upload.filename or '', by=_by(), now=datetime.now())
    except ReleaseRefused as refused:
        db.session.rollback()
        return jsonify({'error': refused.code, 'message': refused.message}), 400
    db.session.commit()
    return jsonify(view(row)), 201


@app_release_bp.route('/app/android', methods=['GET'])
def app_release_current():
    row = current()
    if row is None:
        return jsonify({'error': 'no_release', 'message': 'لم تُرفع نسخة من تطبيق القارئ بعد'}), 404
    return jsonify(view(row))


@app_release_bp.route('/app/android/file', methods=['GET'])
def app_release_file():
    row = current()
    if row is None:
        return jsonify({'error': 'no_release', 'message': 'لم تُرفع نسخة من تطبيق القارئ بعد'}), 404
    try:
        path = file_of(row)
    except ReleaseRefused as refused:
        return jsonify({'error': refused.code, 'message': refused.message}), 404
    name = f"khaledjewels-reader-{row.label.replace('+', '-') or row.sha256[:8]}.apk"
    reply = send_file(path, mimetype=MIME, as_attachment=True, download_name=name, etag=row.sha256,
                      conditional=True, max_age=0)
    reply.headers['Cache-Control'] = 'private, no-cache'
    return reply
