"""The reader app's release, kept on the shop's server (ADR-112 م4ب; the owner, 5 Dec 2026: «اودع وابدأ م4ب»).

The laws:
  - who holds «تحديث تطبيق القارئ» (system.app_release: the owner, the system admin) uploads a release; it is an
    Android package by its own content -- a zip carrying AndroidManifest.xml and classes.dex -- or refused;
  - it is kept by its fingerprint (sha256) under the media folder's app_releases/, its record the fingerprint,
    size, the version label read from its file name (shown only), who sent it and when;
  - the last uploaded is the current one: what every reader should carry -- any signed-in user asks for it
    and downloads it (a reader compares the fingerprint of what it carries);
  - only the last two files stay on disk; their records stay;
  - app_releases/ is not in the backup: a build's output, rebuilt from the code and the release key;
  - (the shop, 5 Dec 2026) a file cut short on its way -- 17.8 MB of 43.8 -- is said so, not «not an APK»; and a
    copy signed with the debug key (a trial build: the 88 MB one became the current release) or not signed at all
    is refused: what every reader installs is the release signed with the shop's key.

Run:
    python -m pytest tests/test_app_release.py -v
"""
import io
import os
import struct
import uuid
import zipfile

import pytest

from models import AppUser, db


@pytest.fixture(scope='module')
def app():
    from app import app as flask_app
    flask_app.config['TESTING'] = True
    with flask_app.app_context():
        yield flask_app


@pytest.fixture(autouse=True)
def fenced(app, db_fence, tmp_path, monkeypatch):
    monkeypatch.setenv('MEDIA_ROOT', str(tmp_path / 'media'))
    monkeypatch.setenv('BYPASS_AUTH_FOR_DEVELOPMENT', '0')
    yield


def signed(raw, signer=b'CN=Khaled Jewels Reader, O=Khaled Jewels, C=SA'):
    """*raw* with an APK Signing Block before its central directory, its certificate naming *signer* -- where
    Android's v2/v3 signature lives (the release and the trial copies alike carry only this)."""
    eocd = raw.rfind(b'PK\x05\x06')
    cd = struct.unpack('<I', raw[eocd + 16:eocd + 20])[0]
    pairs = struct.pack('<Q', 4 + len(signer)) + struct.pack('<I', 0x7109871A) + signer
    size = len(pairs) + 8 + 16
    block = struct.pack('<Q', size) + pairs + struct.pack('<Q', size) + b'APK Sig Block 42'
    tail = bytearray(raw[cd:])
    tail[eocd - cd + 16:eocd - cd + 20] = struct.pack('<I', cd + len(block))
    return raw[:cd] + block + bytes(tail)


def apk(salt=b'', signer=b'CN=Khaled Jewels Reader, O=Khaled Jewels, C=SA'):
    """An Android package's shape: a zip with its manifest and its code, signed."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, 'w') as z:
        z.writestr('AndroidManifest.xml', b'\x03\x00\x08\x00' + salt)
        z.writestr('classes.dex', b'dex\n035\x00' + salt)
    raw = buf.getvalue()
    return signed(raw, signer) if signer else raw


def _user(role):
    u = AppUser(username=f'{role}-{uuid.uuid4().hex[:6]}', full_name=role, role=role, is_active=True,
                password_hash='x')
    db.session.add(u)
    db.session.flush()
    return u


def _call(method, url, user, **kw):
    from app import app as flask_app
    from auth_decorators import generate_token
    from flask import g
    g.pop('current_user', None)
    return getattr(flask_app.test_client(), method)(url, headers={'Authorization': f'Bearer {generate_token(user)}'},
                                                     **kw)


def _upload(user, raw, name='khaledjewels-reader-1.0.0-2.apk'):
    return _call('post', '/api/app/android', user, data={'file': (io.BytesIO(raw), name)},
                 content_type='multipart/form-data')


def test_the_system_admin_uploads_a_release_kept_by_its_fingerprint():
    import hashlib
    raw = apk()
    resp = _upload(_user('system_admin'), raw)
    assert resp.status_code == 201, resp.get_json()
    body = resp.get_json()
    assert body['sha256'] == hashlib.sha256(raw).hexdigest()
    assert (body['bytes'], body['label']) == (len(raw), '1.0.0+2')
    assert os.path.isfile(os.path.join(os.environ['MEDIA_ROOT'], 'app_releases', f"{body['sha256']}.apk"))


def test_the_owner_uploads_too_and_a_seller_may_not():
    assert _upload(_user('owner'), apk(b'o')).status_code == 201
    resp = _upload(_user('employee'), apk(b'e'))
    assert resp.status_code == 403 and resp.get_json()['required_permission'] == 'system.app_release'


@pytest.mark.parametrize('raw', [b'not a package', zipfile.ZipFile.__name__.encode()])
def test_not_an_android_package_is_refused_in_words(raw):
    resp = _upload(_user('system_admin'), raw)
    assert resp.status_code == 400
    assert resp.get_json()['error'] == 'app_release_not_apk'


def test_a_zip_without_its_manifest_is_refused():
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, 'w') as z:
        z.writestr('readme.txt', 'x')
    assert _upload(_user('system_admin'), buf.getvalue()).get_json()['error'] == 'app_release_not_apk'


def test_a_file_cut_short_on_its_way_is_said_so():
    whole = apk(b'whole' * 1000)
    resp = _upload(_user('system_admin'), whole[:len(whole) * 4 // 10])
    assert resp.status_code == 400
    body = resp.get_json()
    assert body['error'] == 'app_release_damaged'
    assert body['message'] == 'الملف ناقص أو تالف؛ انسخه من جديد وتأكد أن حجمه كاملًا'


def test_a_trial_copy_signed_with_the_debug_key_is_refused():
    resp = _upload(_user('system_admin'), apk(b't', signer=b'C=US, O=Android, CN=Android Debug'))
    assert resp.status_code == 400
    assert resp.get_json()['error'] == 'app_release_debug_signed'


def test_an_unsigned_package_is_refused():
    resp = _upload(_user('system_admin'), apk(b'u', signer=None))
    assert resp.status_code == 400
    assert resp.get_json()['error'] == 'app_release_unsigned'


def test_any_signed_in_user_asks_for_the_current_release_and_downloads_it():
    admin, seller = _user('system_admin'), _user('employee')
    assert _call('get', '/api/app/android', seller).status_code == 404, 'none uploaded yet'
    first, second = apk(b'1'), apk(b'2')
    _upload(admin, first, 'khaledjewels-reader-1.0.0-2.apk')
    _upload(admin, second, 'khaledjewels-reader-1.0.1-3.apk')
    current = _call('get', '/api/app/android', seller).get_json()
    assert current['label'] == '1.0.1+3', 'the last uploaded is the current one'
    resp = _call('get', '/api/app/android/file', seller)
    assert resp.status_code == 200 and resp.data == second
    assert resp.mimetype == 'application/vnd.android.package-archive'


def test_only_the_last_two_files_stay_on_disk_their_records_stay():
    from models import AppRelease
    admin = _user('system_admin')
    shas = [_upload(admin, apk(bytes([i]))).get_json()['sha256'] for i in range(3)]
    folder = os.path.join(os.environ['MEDIA_ROOT'], 'app_releases')
    assert sorted(os.listdir(folder)) == sorted(f'{s}.apk' for s in shas[1:])
    assert AppRelease.query.filter(AppRelease.sha256.in_(shas)).count() == 3


def test_the_releases_are_not_in_the_backup():
    from services.attachments import add_media_to_zip
    _upload(_user('system_admin'), apk(b'b'))
    photos = os.path.join(os.environ['MEDIA_ROOT'], 'ab')
    os.makedirs(photos, exist_ok=True)
    with open(os.path.join(photos, 'photo.jpg'), 'wb') as f:
        f.write(b'\xff\xd8\xff')
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, 'w') as z:
        add_media_to_zip(z)
        names = z.namelist()
    assert any(n.endswith('photo.jpg') for n in names), 'the photos still are'
    assert not any('app_releases' in n for n in names), 'a build output, rebuilt from the code and the key'
