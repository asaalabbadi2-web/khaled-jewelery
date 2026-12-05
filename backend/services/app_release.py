"""The reader app's releases, kept on the shop's server (ADR-112 م4ب; the owner, 5 Dec 2026: «اودع وابدأ م4ب»).

The owner and the system admin upload a release (system.app_release); every reader asks the server for the current
one -- the last uploaded -- compares its fingerprint with what it carries, and offers the update. So:
  - a release is an Android package by its own content: a zip carrying AndroidManifest.xml and classes.dex;
  - it is kept once by its fingerprint (sha256) under the media folder's app_releases/ -- a volume in production
    (ADR-094), so it outlives an update of the server;
  - its version label is read from its file name (scripts/build_reader_release.sh names it
    khaledjewels-reader-<version>.apk) and shown only: what a reader compares is the fingerprint;
  - only the last KEEP_FILES files stay on disk -- a reader mid-download of the previous one finishes -- their
    records stay as the history;
  - app_releases/ is left out of the backup (services/attachments.add_media_to_zip): a build's output, rebuilt
    from the code and the release key; after a restore, the current record says its file is to be uploaded again;
  - (the shop, 5 Dec 2026) a file cut short on its way is said so; a copy signed with the debug key -- a trial
    build -- or not signed at all is refused: the certificate is read from the APK Signing Block (Android's v2/v3
    signature, the only one our builds carry), where the debug key's names itself «Android Debug».
"""
from __future__ import annotations

import hashlib
import io
import os
import re
import struct
import zipfile
from datetime import datetime

from models import AppRelease, db
from services.attachments import AttachmentRefused, media_root

ANDROID = 'android'
FOLDER = 'app_releases'
MAX_BYTES = 200_000_000            # nginx takes 200 MB (ops/nginx/app.conf); a release is ~45 MB
KEEP_FILES = 2
MIME = 'application/vnd.android.package-archive'

_LABEL = re.compile(r'(\d+\.\d+\.\d+)[-+](\d+)')


class ReleaseRefused(ValueError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code, self.message = code, message


def _folder() -> str:
    try:
        return os.path.join(media_root(), FOLDER)
    except AttachmentRefused as refused:
        raise ReleaseRefused(refused.code, refused.message) from refused


_SIGNING_MAGIC = b'APK Sig Block 42'
_DEBUG_SIGNER = b'Android Debug'


def signing_block(raw: bytes) -> bytes | None:
    """The APK Signing Block -- just before the central directory, ending in its magic -- or None."""
    eocd = raw.rfind(b'PK\x05\x06')
    if eocd < 0 or eocd + 20 > len(raw):
        return None
    cd = struct.unpack('<I', raw[eocd + 16:eocd + 20])[0]
    if cd < 24 or cd > len(raw) or raw[cd - 16:cd] != _SIGNING_MAGIC:
        return None
    size = struct.unpack('<Q', raw[cd - 24:cd - 16])[0]
    start = cd - size - 8
    return raw[start:cd] if start >= 0 else None


def refusal(raw: bytes) -> tuple[str, str] | None:
    """Why *raw* cannot be the release every reader installs, in the user's words; None when it can."""
    if raw[:4] != b'PK\x03\x04':
        return 'app_release_not_apk', 'الملف ليس تطبيق أندرويد (APK)'
    try:
        with zipfile.ZipFile(io.BytesIO(raw)) as z:
            names = set(z.namelist())
    except zipfile.BadZipFile:
        return 'app_release_damaged', 'الملف ناقص أو تالف؛ انسخه من جديد وتأكد أن حجمه كاملًا'
    if not ('AndroidManifest.xml' in names and 'classes.dex' in names):
        return 'app_release_not_apk', 'الملف ليس تطبيق أندرويد (APK)'
    block = signing_block(raw)
    if block is None:
        return 'app_release_unsigned', 'الملف غير موقّع؛ ارفع نسخة الإصدار الموقّعة بمفتاح المحل'
    if _DEBUG_SIGNER in block:
        return ('app_release_debug_signed',
                'هذه نسخة تجربة موقّعة بمفتاح التطوير؛ ارفع نسخة الإصدار الموقّعة بمفتاح المحل')
    return None


def label_of(file_name: str) -> str:
    """«1.0.0+2» from khaledjewels-reader-1.0.0-2.apk; empty when the name says none."""
    m = _LABEL.search(file_name or '')
    return f'{m.group(1)}+{m.group(2)}' if m else ''


def store(raw: bytes, *, file_name: str, by: str, now: datetime, platform: str = ANDROID) -> AppRelease:
    """Keeps *raw* as the current release -- or ReleaseRefused, nothing written."""
    if not raw:
        raise ReleaseRefused('app_release_empty', 'لا ملف في الطلب')
    if len(raw) > MAX_BYTES:
        raise ReleaseRefused('app_release_too_large', 'الملف أكبر من الحدّ (200 ميجا)')
    refused = refusal(raw)
    if refused is not None:
        raise ReleaseRefused(*refused)
    sha = hashlib.sha256(raw).hexdigest()
    folder = _folder()
    os.makedirs(folder, exist_ok=True)
    path = os.path.join(folder, f'{sha}.apk')
    if not os.path.isfile(path):
        part = f'{path}.part-{os.getpid()}'
        with open(part, 'wb') as f:
            f.write(raw)
        os.replace(part, path)
    row = AppRelease(platform=platform, sha256=sha, bytes=len(raw), label=label_of(file_name),
                     file_name=os.path.basename(file_name or '')[:160], uploaded_by=by, uploaded_at=now)
    db.session.add(row)
    db.session.flush()
    _prune(platform, folder)
    return row


def _prune(platform: str, folder: str) -> None:
    """Only the last KEEP_FILES releases' files stay on disk; their records stay."""
    rows = AppRelease.query.filter_by(platform=platform).order_by(AppRelease.id.desc()).all()
    keep = {r.sha256 for r in rows[:KEEP_FILES]}
    for row in rows[KEEP_FILES:]:
        if row.sha256 in keep:
            continue
        path = os.path.join(folder, f'{row.sha256}.apk')
        if os.path.isfile(path):
            os.remove(path)


def current(platform: str = ANDROID) -> AppRelease | None:
    return AppRelease.query.filter_by(platform=platform).order_by(AppRelease.id.desc()).first()


def file_of(row: AppRelease) -> str:
    """The release's file on disk -- or ReleaseRefused when it is not there (after a restore)."""
    path = os.path.join(_folder(), f'{row.sha256}.apk')
    if not os.path.isfile(path):
        raise ReleaseRefused('app_release_file_missing', 'ملف النسخة غير موجود على الخادم: ارفعه من جديد')
    return path


def view(row: AppRelease) -> dict:
    return {
        'platform': row.platform,
        'sha256': row.sha256,
        'bytes': row.bytes,
        'label': row.label,
        'file_name': row.file_name,
        'uploaded_by': row.uploaded_by,
        'uploaded_at': row.uploaded_at.isoformat(timespec='seconds'),
    }
