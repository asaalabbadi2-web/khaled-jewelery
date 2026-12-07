"""System domain routes — system_bp registered under /api in app.py.

Covers: debug, weight-closing settings/profiles, system-alerts, settings,
        system-reset, backup, statements/qr-sign, rebuild-account-balances,
        add-bank-info, app-config, melting-renewal.
"""
from __future__ import annotations

import hashlib
import hmac
import io
import json
import logging
import os
import shutil
import socket
import sqlite3
import subprocess
import sys
import tempfile
import zipfile
from datetime import datetime

from flask import Blueprint, current_app, g, jsonify, request, send_file
from sqlalchemy import func
from sqlalchemy.orm import joinedload

from models import (
    db,
    Account,
    AccountingMapping,
    Attendance,
    AuditLog,
    BonusInvoiceLink,
    BonusRule,
    Customer,
    Employee,
    EmployeeBonus,
    GoalAchievement,
    GoldPrice,
    Invoice,
    InvoiceItem,
    InvoiceKaratLine,
    InvoicePayment,
    InvoiceWeightSettlement,
    Item,
    JournalEntry,
    JournalEntryLine,
    Office,
    OfficeReservation,
    Payroll,
    SafeBox,
    SafeBoxTransaction,
    PaymentMethod,
    Settings,
    SettlementLine,
    Supplier,
    SupplierGoldTransaction,
    User,
    Voucher,
    VoucherAccountLine,
    WeightClosingExecution,
    WeightClosingOrder,
)

from core.database import _db_has_column
from core.number_helpers import _coerce_float
from core.responses import _wrap_api_exceptions
from auth_decorators import require_permission, require_any_permission


from pricing.gold_price_service import configured_main_karat
from services.stock_ledger import StockAllocationError, spread
from services.attachments import add_media_to_zip, restore_media_from_zip
from pricing.karat_service import get_main_karat
from accounting.voucher_engine import (
    post_entry_of_approved_voucher,
    generate_voucher_number,
)
from accounting.statement_verification import _sign_qr_payload
from accounting.weight_closing import _load_weight_closing_settings
from accounting.wages import (
    WAGE_MODES,
    live_wage_mode,
    manufacturing_wage_inventory_account_id,
    wages_are_capitalized,
)
from services.live_balances import live_balances_by_account_ids
from core.settings import _get_settings_singleton
from accounting.balances import _recalculate_account_balances_for_accounts
from routes import (
    _normalize_fk_ref,
    _try_process_due_auto_clearing_settlements,
    _get_manufacturing_wage_inventory_account_id,
)

from core.environment import is_production

system_bp = Blueprint('system', __name__)

# The one answer to «is this production?» (core/environment.py).
_is_production_env = is_production

@system_bp.route('/debug/db-info', methods=['GET'])
@require_permission('system.settings')
def debug_db_info():
    """Debug-only helper to confirm which DB the running backend is using.

    This is intentionally restricted in production.
    """
    if _is_production_env():
        return jsonify({'error': 'not_found'}), 404

    try:
        configured_uri = current_app.config.get('SQLALCHEMY_DATABASE_URI')
    except Exception:
        configured_uri = None

    try:
        engine_url = str(db.engine.url)
    except Exception:
        engine_url = None

    return jsonify(
        {
            'sqlalchemy_database_uri': configured_uri,
            'engine_url': engine_url,
            'is_sqlite': _is_sqlite_database(),
            'sqlite_path': _sqlite_db_path(),
        }
    )

def _is_sqlite_database() -> bool:
    try:
        return (db.engine.url.get_backend_name() or '').lower().startswith('sqlite')
    except Exception:
        return False

def _is_postgres_database() -> bool:
    try:
        name = (db.engine.url.get_backend_name() or '').lower()
        return name in {'postgresql', 'postgres'}
    except Exception:
        return False

def _sqlite_db_path() -> str | None:
    try:
        if not _is_sqlite_database():
            return None
        path = db.engine.url.database
        if not path:
            return None
        # SQLAlchemy may give relative paths; resolve relative to backend cwd.
        return os.path.abspath(path)
    except Exception:
        return None

def _settings_diag_headers(settings_row: Settings | None) -> dict[str, str]:
    """Return lightweight diagnostics to debug production save/read mismatches.

    These headers help detect traffic hitting different instances or databases.
    """
    try:
        configured_uri = current_app.config.get('SQLALCHEMY_DATABASE_URI')
    except Exception:
        configured_uri = None

    uri_text = str(configured_uri or '')
    db_fingerprint = hashlib.sha1(uri_text.encode('utf-8')).hexdigest()[:12] if uri_text else 'none'

    try:
        backend_name = (db.engine.url.get_backend_name() or '').lower() or 'unknown'
    except Exception:
        backend_name = 'unknown'

    instance_id = (os.getenv('HOSTNAME') or '').strip() or socket.gethostname() or 'unknown'
    row_id = str(getattr(settings_row, 'id', '') or '')

    return {
        'X-Yasar-Instance-Id': instance_id,
        'X-Yasar-DB-Backend': backend_name,
        'X-Yasar-DB-Fingerprint': db_fingerprint,
        'X-Yasar-Settings-Row-Id': row_id,
    }

def _create_sqlite_backup_to_file(dest_path: str) -> None:
    src_path = _sqlite_db_path()
    if not src_path or not os.path.exists(src_path):
        raise FileNotFoundError('SQLite database file not found')

    # Make sure SQLAlchemy releases file locks.
    try:
        db.session.remove()
    except Exception:
        pass
    try:
        db.engine.dispose()
    except Exception:
        pass

    os.makedirs(os.path.dirname(dest_path), exist_ok=True)
    # Use SQLite native backup API (safe while DB is in use).
    src = sqlite3.connect(src_path)
    try:
        dst = sqlite3.connect(dest_path)
        try:
            src.backup(dst)
            dst.commit()
        finally:
            dst.close()
    finally:
        src.close()

def _pg_tools_available() -> tuple[bool, list[str]]:
    missing: list[str] = []
    for tool in ('pg_dump', 'pg_restore', 'psql'):
        if shutil.which(tool) is None:
            missing.append(tool)
    return (len(missing) == 0, missing)

def _postgres_conn_parts() -> dict:
    url = db.engine.url
    return {
        'host': url.host,
        'port': url.port,
        'user': url.username,
        'password': url.password,
        'database': url.database,
    }

def _create_postgres_backup_to_file(dest_path: str) -> None:
    if not _is_postgres_database():
        raise RuntimeError('PostgreSQL backend is not active')

    ok, missing = _pg_tools_available()
    if not ok:
        raise RuntimeError(f"PostgreSQL tools missing: {', '.join(missing)}")

    parts = _postgres_conn_parts()
    if not parts.get('database'):
        raise RuntimeError('PostgreSQL database name is missing')

    os.makedirs(os.path.dirname(dest_path), exist_ok=True)

    env = os.environ.copy()
    if parts.get('password'):
        env['PGPASSWORD'] = str(parts['password'])

    cmd = ['pg_dump', '-Fc', '-f', dest_path]
    if parts.get('host'):
        cmd += ['-h', str(parts['host'])]
    if parts.get('port'):
        cmd += ['-p', str(parts['port'])]
    if parts.get('user'):
        cmd += ['-U', str(parts['user'])]
    cmd.append(str(parts['database']))

    try:
        subprocess.run(cmd, check=True, env=env, capture_output=True, text=True)
    except subprocess.CalledProcessError as exc:
        stderr = (exc.stderr or '').strip()
        raise RuntimeError(
            'فشل إنشاء نسخة PostgreSQL عبر pg_dump.'
            + (f" التفاصيل: {stderr}" if stderr else '')
        ) from exc

def _run_postgres_psql_command(
    parts: dict,
    env: dict,
    *,
    sql: str | None = None,
    file_path: str | None = None,
) -> None:
    cmd = ['psql']
    if parts.get('host'):
        cmd += ['-h', str(parts['host'])]
    if parts.get('port'):
        cmd += ['-p', str(parts['port'])]
    if parts.get('user'):
        cmd += ['-U', str(parts['user'])]
    cmd += ['-d', str(parts['database']), '-v', 'ON_ERROR_STOP=1']

    if sql is not None:
        cmd += ['-c', sql]
    elif file_path is not None:
        cmd += ['-f', file_path]
    else:
        raise ValueError('Either sql or file_path must be provided')

    try:
        subprocess.run(cmd, check=True, env=env, capture_output=True, text=True)
    except subprocess.CalledProcessError as exc:
        stderr = (exc.stderr or '').strip()
        action = 'أمر PostgreSQL' if sql is not None else 'استعادة PostgreSQL عبر psql'
        raise RuntimeError(
            f'{action} فشل.' + (f" التفاصيل: {stderr}" if stderr else '')
        ) from exc

def _terminate_postgres_connections(parts: dict, env: dict) -> None:
    database_name = str(parts.get('database') or '').strip()
    if not database_name:
        raise RuntimeError('PostgreSQL database name is missing')

    safe_database_name = database_name.replace("'", "''")
    sql = (
        "SELECT pg_terminate_backend(pid) "
        "FROM pg_stat_activity "
        f"WHERE datname = '{safe_database_name}' AND pid <> pg_backend_pid();"
    )
    _run_postgres_psql_command(parts, env, sql=sql)

NEWER_ARCHIVE = ('هذه النسخة كتبتها أداة نسخ أحدث من نسخة قاعدة البيانات، فلا تقرؤها أدوات الخادم، '
                 'ولم يُكتب شيء. تُستعاد بأداة PostgreSQL 17 خارج التطبيق، أو تُستعمل نسخة أحدث '
                 'أخذها الخادم بعد إصلاح أدواته.')


def _restore_refusal(stderr: str):
    """What a refused pg_restore says to the owner -- None when it is not one we
    know. A backup written by a newer pg_dump (17: every production backup from
    January to 18 Nov 2026) is refused by the database's own tools before
    anything is written; said, not left in pg_restore's English."""
    lower = (stderr or '').lower()
    if 'unsupported version' in lower and 'file header' in lower:
        return NEWER_ARCHIVE
    return None


def _restore_postgres_from_backup_file(src_backup_path: str) -> None:
    if not _is_postgres_database():
        raise RuntimeError('PostgreSQL backend is not active')
    if not os.path.exists(src_backup_path):
        raise FileNotFoundError('Backup file not found')

    ok, missing = _pg_tools_available()
    if not ok:
        raise RuntimeError(f"PostgreSQL tools missing: {', '.join(missing)}")

    # Ensure we drop connections before restoring.
    try:
        db.session.remove()
    except Exception:
        pass
    try:
        db.engine.dispose()
    except Exception:
        pass

    parts = _postgres_conn_parts()
    if not parts.get('database'):
        raise RuntimeError('PostgreSQL database name is missing')

    env = os.environ.copy()
    if parts.get('password'):
        env['PGPASSWORD'] = str(parts['password'])

    _terminate_postgres_connections(parts, env)

    ext = os.path.splitext(src_backup_path)[1].lower()

    def _run_psql() -> None:
        _run_postgres_psql_command(parts, env, file_path=src_backup_path)

    if ext in {'.sql'}:
        _run_psql()
        return

    # Prefer pg_restore (custom format from pg_dump -Fc)
    cmd = ['pg_restore', '--clean', '--if-exists', '--no-owner', '--no-privileges']
    if parts.get('host'):
        cmd += ['-h', str(parts['host'])]
    if parts.get('port'):
        cmd += ['-p', str(parts['port'])]
    if parts.get('user'):
        cmd += ['-U', str(parts['user'])]
    cmd += ['-d', str(parts['database']), src_backup_path]

    try:
        subprocess.run(cmd, check=True, env=env, capture_output=True, text=True)
    except subprocess.CalledProcessError as exc:
        stderr = (exc.stderr or '').strip()

        # Common case: a plain SQL dump was uploaded but named .dump/.backup.
        # pg_restore will refuse and instruct to use psql.
        lower = stderr.lower()
        if 'text format dump' in lower or 'please use psql' in lower:
            _run_psql()
            return

        said = _restore_refusal(stderr)
        if said:
            raise RuntimeError(said) from exc

        raise RuntimeError(
            'فشل استعادة PostgreSQL عبر pg_restore.'
            + (f" التفاصيل: {stderr}" if stderr else '')
        ) from exc

def _restore_sqlite_from_backup_file(src_backup_path: str) -> None:
    dest_path = _sqlite_db_path()
    if not dest_path:
        raise RuntimeError('SQLite destination path is not available')
    if not os.path.exists(src_backup_path):
        raise FileNotFoundError('Backup file not found')

    # Ensure we drop connections before restoring.
    try:
        db.session.remove()
    except Exception:
        pass
    try:
        db.engine.dispose()
    except Exception:
        pass

def _server_backup_dir() -> str:
    configured = os.getenv('BACKUP_DIR')
    if configured and configured.strip():
        return os.path.abspath(os.path.expanduser(configured.strip()))
    return os.path.abspath(os.path.join(os.path.dirname(__file__), 'backups'))

def _actor_username() -> str:
    try:
        u = getattr(g, 'current_user', None)
        if u is None:
            return 'unknown'
        return (
            getattr(u, 'username', None)
            or getattr(u, 'full_name', None)
            or getattr(u, 'name', None)
            or 'unknown'
        )
    except Exception:
        return 'unknown'

def _append_restore_audit(event: str, success: bool, details: dict | None = None) -> None:
    try:
        os.makedirs(_server_backup_dir(), exist_ok=True)
        path = os.path.join(_server_backup_dir(), 'restore_audit.log')
        payload = {
            'ts_utc': datetime.now().isoformat() + 'Z',
            'event': event,
            'success': bool(success),
            'user': _actor_username(),
            'ip': request.remote_addr,
            'ua': request.headers.get('User-Agent'),
            'details': details or {},
        }
        with open(path, 'a', encoding='utf-8') as f:
            f.write(json.dumps(payload, ensure_ascii=False) + '\n')
    except Exception:
        # Never break restore flow due to audit log write.
        pass

def _create_pre_restore_snapshot_zip() -> str:
    created_at = datetime.now().strftime('%Y%m%d-%H%M%S')
    backup_dir = _server_backup_dir()
    os.makedirs(backup_dir, exist_ok=True)

    filename = f'pre-restore-snapshot-{created_at}.zip'
    out_zip_path = os.path.join(backup_dir, filename)

    if _is_postgres_database():
        with tempfile.TemporaryDirectory(prefix='yasargold-pre-restore-') as tmpdir:
            dump_path = os.path.join(tmpdir, 'database.dump')
            _create_postgres_backup_to_file(dump_path)

            meta = {
                'created_at_utc': datetime.utcnow().isoformat() + 'Z',  # UTC, as labelled
                'purpose': 'pre_restore_snapshot',
                'db_backend': 'postgres',
                'format': 'pg_dump_custom',
            }
            meta_path = os.path.join(tmpdir, 'metadata.json')
            with open(meta_path, 'w', encoding='utf-8') as f:
                json.dump(meta, f, ensure_ascii=False, indent=2)

            with zipfile.ZipFile(out_zip_path, 'w', compression=zipfile.ZIP_DEFLATED) as zf:
                zf.write(dump_path, arcname='database.dump')
                zf.write(meta_path, arcname='metadata.json')
                add_media_to_zip(zf)                 # the photos with the books (ADR-094)

        return out_zip_path

    with tempfile.TemporaryDirectory(prefix='yasargold-pre-restore-') as tmpdir:
        db_path = os.path.join(tmpdir, 'database.sqlite')
        _create_sqlite_backup_to_file(db_path)

        meta = {
            'created_at_utc': datetime.utcnow().isoformat() + 'Z',  # UTC, as labelled
            'purpose': 'pre_restore_snapshot',
            'db_backend': 'sqlite',
        }
        meta_path = os.path.join(tmpdir, 'metadata.json')
        with open(meta_path, 'w', encoding='utf-8') as f:
            json.dump(meta, f, ensure_ascii=False, indent=2)

        with zipfile.ZipFile(out_zip_path, 'w', compression=zipfile.ZIP_DEFLATED) as zf:
            zf.write(db_path, arcname='database.sqlite')
            zf.write(meta_path, arcname='metadata.json')
            add_media_to_zip(zf)

    return out_zip_path


@system_bp.route('/weight-closing/settings', methods=['GET'])
@require_permission('system.settings')
def get_weight_closing_settings():
    """Return weight closing settings payload (merged with defaults)."""
    return jsonify(_load_weight_closing_settings()), 200

@system_bp.route('/weight-closing/settings', methods=['PUT'])
@require_permission('system.settings')
def update_weight_closing_settings():
    """Update weight closing settings (stored in Settings.weight_closing_settings JSON)."""
    refused = _financial_refusal(['weight_closing_settings'])   # level 3 (ADR-103)
    if refused:
        return refused
    payload = request.get_json(silent=True) or {}
    if not isinstance(payload, dict):
        return jsonify({'error': 'invalid_payload'}), 400

    # Load current + defaults
    merged = _load_weight_closing_settings()

    # Normalize supported keys (keep it permissive, but sane)
    if 'enabled' in payload:
        merged['enabled'] = bool(payload.get('enabled') is True)

    if 'allow_override' in payload:
        merged['allow_override'] = bool(payload.get('allow_override') is True)

    if 'price_source' in payload:
        src = (str(payload.get('price_source') or '').strip().lower())
        if src in {'live', 'average', 'invoice'}:
            merged['price_source'] = src

    if 'shift_close_cash_deficit_threshold' in payload:
        merged['shift_close_cash_deficit_threshold'] = max(
            0.0,
            float(_coerce_float(payload.get('shift_close_cash_deficit_threshold'), 50.0)),
        )

    if 'shift_close_gold_pure_deficit_threshold_grams' in payload:
        merged['shift_close_gold_pure_deficit_threshold_grams'] = max(
            0.0,
            float(_coerce_float(payload.get('shift_close_gold_pure_deficit_threshold_grams'), 0.10)),
        )

    if 'position_oldest_alert_days' in payload:
        raw = payload.get('position_oldest_alert_days')
        days = raw if isinstance(raw, int) and not isinstance(raw, bool) else None
        if days is None or not 1 <= days <= 365:
            return jsonify({'error': 'invalid_alert_days',
                            'message': 'أيام التنبيه عدد صحيح من 1 إلى 365'}), 400
        merged['position_oldest_alert_days'] = days

    # No cash account by number: a reservation's payment leaves its payment
    # method's safe (17 Oct 2026). The gold inventory is no setting either: its
    # accounts are the mapped roles gold_inventory_new / gold_inventory_scrap.
    merged.pop('cash_account_id', None)

    # Preferred settlement safebox (nullable)
    if 'cash_safe_box_id' in payload:
        v = _normalize_fk_ref(payload.get('cash_safe_box_id'))
        if v is None:
            merged['cash_safe_box_id'] = None
        elif v > 0:
            merged['cash_safe_box_id'] = v

    # Persist
    settings_row = Settings.query.first()
    if not settings_row:
        settings_row = Settings()
        db.session.add(settings_row)
        db.session.flush()

    settings_row.weight_closing_settings = json.dumps(merged, ensure_ascii=False)
    db.session.commit()
    return jsonify(_load_weight_closing_settings()), 200

@system_bp.route('/system-alerts', methods=['GET'])
@require_permission('reports.financial')
def list_system_alerts():
    """List system alerts (MVP: filterable by reviewed/severity)."""
    from models import SystemAlert

    severity = (request.args.get('severity') or '').strip().lower() or None
    reviewed = request.args.get('reviewed')

    q = SystemAlert.query
    if severity in {'critical', 'warning', 'info'}:
        q = q.filter(SystemAlert.severity == severity)

    if reviewed is not None:
        s = str(reviewed).strip().lower()
        if s in {'0', 'false', 'no', 'n'}:
            q = q.filter(SystemAlert.is_reviewed.is_(False))
        elif s in {'1', 'true', 'yes', 'y'}:
            q = q.filter(SystemAlert.is_reviewed.is_(True))

    rows = q.order_by(SystemAlert.created_at.desc()).limit(50).all()
    return jsonify({'success': True, 'count': len(rows), 'alerts': [r.to_dict() for r in rows]}), 200

@system_bp.route('/system-alerts/<int:alert_id>/review', methods=['PUT'])
@require_permission('reports.financial')
def review_system_alert(alert_id: int):
    from models import SystemAlert

    row = SystemAlert.query.get_or_404(alert_id)
    if row.is_reviewed:
        return jsonify({'success': True, 'alert': row.to_dict()}), 200

    user_name = None
    try:
        user_name = getattr(getattr(g, 'current_user', None), 'username', None)
    except Exception:
        user_name = None
    user_name = user_name or 'system'

    row.is_reviewed = True
    row.reviewed_at = datetime.now()
    row.reviewed_by = user_name
    db.session.commit()
    return jsonify({'success': True, 'alert': row.to_dict()}), 200

def _settings_actor() -> str:
    from flask import g
    actor = getattr(g, 'current_user', None)
    return getattr(actor, 'username', None) or 'system'


@system_bp.route('/settings', methods=['GET'])
def get_settings():
    settings = _get_settings_singleton(create_if_missing=True)
    from services.vat_policy import periods as _vat_periods
    # Receiving works today or not -- the server's day, not the screen's (ADR-087 R2).
    from services.receiving import (coding_from, coding_on, receipts_taken, receiving_from, receiving_on,
                                    receiving_paused_from)
    from services.wage_ledger import wage_pools_on as _wage_pools_on
    from services.main_karat_lock import locked as _main_karat_locked
    _start = receiving_from()
    _coding = coding_from()
    response = jsonify({**settings.to_dict(), 'vat_periods': _vat_periods(),
                        'receiving_from': _start.isoformat() if _start else None,
                        'receiving_active': receiving_on(datetime.now()),
                        # the year's last days without a receipt, and whether one is taken today
                        # (the owner, 7 Dec 2026: «وقف الاستلام آخر الشهر»)
                        'receiving_pause_days': settings.receiving_pause_days,
                        'receiving_paused_from': (lambda d: d.isoformat() if d else None)(
                            receiving_paused_from(datetime.now().year)),
                        'receipts_taken': receipts_taken(datetime.now(), datetime.now()),
                        # coding the stock on hand, on its own day (the owner, 19 Nov 2026)
                        'coding_from': _coding.isoformat() if _coding else None,
                        'coding_active': coding_on(datetime.now()),
                        # a sale's wage cost is its pool's, the server's (ADR-096 ت2; 2027's opening)
                        'wage_pools_from': settings.wage_pools_from.isoformat() if settings.wage_pools_from else None,
                        'wage_pools_active': _wage_pools_on(datetime.now()),
                        # after the books' first weight, the main karat is not changed (D9, ADR-105)
                        'main_karat_locked': _main_karat_locked()})
    response.headers['Cache-Control'] = 'no-store, no-cache, must-revalidate, max-age=0'
    response.headers['Pragma'] = 'no-cache'
    response.headers['Expires'] = '0'
    response.headers.update(_settings_diag_headers(settings))
    return response

@system_bp.route('/settings/vat-periods', methods=['POST'])
@require_permission('system.settings')
def add_vat_period():
    """A VAT period from a day on (ADR-043): input VAT recovered, sales VAT charged."""
    refused = _financial_refusal(['sales_vat_enabled'])      # a VAT policy is a level-3 setting (ADR-103)
    if refused:
        return refused
    from datetime import date as _date
    from services.vat_policy import PeriodRefused, add_period
    data = request.get_json(silent=True) or {}
    try:
        effective_from = _date.fromisoformat(str(data.get('effective_from') or ''))
    except ValueError:
        return jsonify({'error': 'INVALID_DATE', 'message': 'تاريخ النفاذ غير صالح'}), 400
    try:
        period = add_period(effective_from=effective_from, input_vat_recoverable=data.get('input_vat_recoverable'),
                            sales_vat_charged=data.get('sales_vat_charged'), by=_settings_actor(),
                            today=_date.today(), note=data.get('note'))
        db.session.commit()
    except PeriodRefused as refused:
        db.session.rollback()
        return jsonify({'error': refused.code, 'message': refused.message}), 400
    return jsonify(period.to_dict()), 201


@system_bp.route('/settings/wage-treatment', methods=['GET'])
@require_permission('system.settings')
def get_wage_treatment():
    """The wage treatment, and what changing it would leave behind (ADR-039).

    The account capitalized wages sit on, and its posted balance: a change of
    treatment leaves that balance unmatched, and the owner zeroes it by an entry
    (to expense when positive, to revenue when negative).
    """
    account_id = manufacturing_wage_inventory_account_id()
    account = db.session.get(Account, account_id) if account_id else None
    wage_inventory = None
    if account is not None:
        live = live_balances_by_account_ids([account.id]).get(account.id) or {}
        wage_inventory = {
            'id': account.id,
            'account_number': account.account_number,
            'name': account.name,
            'balance': round(float(live.get('cash') or 0.0), 2),
        }
    return jsonify({'mode': live_wage_mode(), 'wage_inventory_account': wage_inventory})


# Who changes a level-3 setting, and with what (ADR-103): one law, services/financial_settings.
from services.financial_settings import reason_refusal as _reason_refusal  # noqa: E402
from services.financial_settings import refusal as _financial_refusal  # noqa: E402


def _owner_only_refusal(settings, data):
    """Posting manual entries at creation is the system admin's to turn on or
    off (the owner, 9 Oct 2026) -- even for a user granted system.settings or
    the financial settings. Sending the value unchanged, as the settings screen
    does, is not a change. The narrower law speaks before the financial one."""
    if 'auto_post_entries' in data and bool(data['auto_post_entries']) != bool(settings.auto_post_entries):
        from services.approval_policy import may_approve_own
        if not may_approve_own():
            return jsonify({
                'error': 'auto_post_entries_owner_only',
                'message': 'ترحيل القيود اليدوية تلقائيًا يغيّره مسؤول النظام وحده',
            }), 403
    return None


def _financial_keys_changed(settings, data) -> list:
    """The level-3 keys of *data* whose value differs, by its type, from the row's."""
    from services.settings_policy import level, same
    return [k for k, v in data.items()
            if level(_version_key(k)) == 3 and not (hasattr(Settings, k) and same(k, getattr(settings, k), v))]


@system_bp.route('/settings', methods=['PUT'])
@require_permission('system.settings')
def update_settings():
    """The settings screen's save: the keys sent, written as they come. Every
    change is recorded (ADR-102); PATCH /settings is the save that also refuses
    a key moved since it was seen."""
    data = request.get_json(silent=True) or {}
    if not isinstance(data, dict):
        return jsonify({'error': 'invalid_payload'}), 400
    data = dict(data)
    reason = str(data.pop('reason', '') or '').strip()
    current = _get_settings_singleton(create_if_missing=True)
    changed = _financial_keys_changed(current, data)
    # A level-3 change wants its reason here too (SETTINGS-REASON-001): no screen
    # sends one through PUT any more -- the center and the posting page PATCH.
    refused = (_owner_only_refusal(current, data) or _financial_refusal(changed)
               or _reason_refusal(changed, reason))
    if refused:
        return refused
    import settings_audit
    settings_audit.set_context(reason=reason or None)
    return _apply_settings(data)


# A key whose save writes another column: its version is that column's (ADR-102).
_VERSION_COLUMN = {'coding_on': 'coding_from', 'receiving_on': 'receiving_from'}


def _version_key(key: str) -> str:
    return _VERSION_COLUMN.get(key, key)


@system_bp.route('/settings/versions', methods=['GET'])
@require_permission('system.settings')
def settings_versions():
    """{key: the id of its last change} -- what a PATCH names as seen (ADR-102)."""
    from settings_audit import versions
    return jsonify({'versions': versions()})


@system_bp.route('/settings', methods=['PATCH'])
@require_permission('system.settings')
def patch_settings():
    """Save what changed, at the version seen (ADR-102).

    Body: changes {key: value}, versions {key: id of the key's last change as
    seen -- 0 if never changed}, reason (required for a level-3 key), source
    {device?}. Under the Settings row's lock: a key whose last change is not
    the one seen refuses the whole save (409 settings_conflict, nothing
    written) -- even if its value is back to what was seen. A value equal by
    its type to the current one is not written. The rest is the settings
    route's own law, unchanged (_apply_settings)."""
    from flask import make_response
    from models import SettingsChange
    from services.settings_policy import level, same
    import settings_audit

    body = request.get_json(silent=True) or {}
    changes, seen = body.get('changes'), body.get('versions')
    if not isinstance(changes, dict) or not changes:
        return jsonify({'error': 'no_changes', 'message': 'لا تغيير يُحفظ'}), 400
    if not isinstance(seen, dict) or any(k not in seen for k in changes):
        return jsonify({'error': 'versions_required',
                        'message': 'لكل إعداد يُحفظ إصداره كما رآه المستخدم',
                        'keys': sorted(k for k in changes if not isinstance(seen, dict) or k not in seen)}), 400

    row = _get_settings_singleton(create_if_missing=True)
    settings = Settings.query.filter_by(id=row.id).with_for_update().one()
    current = settings_audit.versions([_version_key(k) for k in changes])
    conflicts = []
    for key in sorted(changes):
        vkey = _version_key(key)
        try:
            seen_version = int(seen[key] or 0)
        except (TypeError, ValueError):
            seen_version = -1
        if seen_version != current[vkey]:
            last = db.session.get(SettingsChange, current[vkey]) if current[vkey] else None
            conflicts.append({'key': key, 'seen_version': seen_version, 'current_version': current[vkey],
                              'current': settings.to_dict().get(key, getattr(settings, vkey, None)),
                              'yours': changes[key],
                              'changed_by': last.actor if last else None,
                              'changed_at': last.changed_at.isoformat() if last and last.changed_at else None})
    if conflicts:
        db.session.rollback()
        return jsonify({'error': 'settings_conflict',
                        'message': 'غيّر مستخدم آخر بعض هذه الإعدادات بعد أن فتحتها: راجعها ثم احفظ',
                        'conflicts': conflicts}), 409

    effective = {k: v for k, v in changes.items()
                 if not (hasattr(Settings, k) and same(k, getattr(settings, k), v))}
    if not effective:
        db.session.rollback()
        return jsonify({'settings': settings.to_dict(), 'versions': current, 'written': []})
    refused = _owner_only_refusal(settings, effective) or _financial_refusal(_financial_keys_changed(settings, effective))
    if refused:
        db.session.rollback()
        return refused
    reason = str(body.get('reason') or '').strip()
    refused = _reason_refusal([k for k in effective if level(_version_key(k)) == 3], reason)
    if refused:
        db.session.rollback()
        return refused
    source = body.get('source') if isinstance(body.get('source'), dict) else None
    settings_audit.set_context(reason=reason or None, source=source)

    resp = make_response(_apply_settings(effective))
    if resp.status_code >= 400:
        db.session.rollback()
        return resp
    written = sorted(effective)
    db.session.expire_all()
    saved = db.session.get(Settings, row.id)
    return jsonify({'settings': saved.to_dict() if saved else resp.get_json(), 'written': written,
                    'versions': settings_audit.versions([_version_key(k) for k in written])})


_DEFAULT_SAFE_TYPES = {
    'main_cash_safe_box_id': ('cash', 'الصندوق النقدي الرئيسي خزينة نقدية'),
    'sale_gold_safe_box_id': ('gold', 'خزينة الذهب المعروض للبيع خزينة ذهب'),
    'main_scrap_gold_safe_box_id': ('gold', 'خزينة الكسر الرئيسية خزينة ذهب'),
}


def _default_safes_refusal(settings, data):
    """A default safe sent is none, or a safe of its type -- and active, unless it is the one
    already set (a safe deactivated after it was set is not refused when sent again)."""
    from models import SafeBox
    for key, (safe_type, said) in _DEFAULT_SAFE_TYPES.items():
        if key not in data:
            continue
        raw = data.get(key)
        if raw in (None, '', 0, '0', False):
            continue
        try:
            safe_id = int(raw)
        except (TypeError, ValueError):
            safe_id = None
        safe = db.session.get(SafeBox, safe_id) if safe_id else None
        if safe is None:
            return jsonify({'error': 'invalid_default_safe', 'key': key,
                            'message': f'لا توجد خزينة بالرقم {raw}'}), 400
        if (safe.safe_type or '').lower() != safe_type:
            return jsonify({'error': 'invalid_default_safe', 'key': key,
                            'message': f'«{safe.name}» ليست من نوعها: {said}'}), 400
        if not safe.is_active and getattr(settings, key, None) != safe_id:
            return jsonify({'error': 'invalid_default_safe', 'key': key,
                            'message': f'«{safe.name}» موقوفة: فعّلها من شاشة الخزائن أو اختر غيرها'}), 400
    return None


def _apply_settings(data):
    """The settings' own law, key by key, then one commit -- shared by PUT and PATCH."""
    import json
    settings = _get_settings_singleton(create_if_missing=True)

    # The wage treatment is one of two (ADR-039); anything else is refused, not
    # read later as the default.
    if 'manufacturing_wage_mode' in data:
        wage_mode = str(data.get('manufacturing_wage_mode') or '').strip().lower()
        if wage_mode not in WAGE_MODES:
            return jsonify({
                'error': 'invalid_manufacturing_wage_mode',
                'message': 'معالجة أجور المصنعية إما رسملة (inventory) أو مصروفات (expense)',
                'allowed': list(WAGE_MODES),
            }), 400
        data['manufacturing_wage_mode'] = wage_mode

    # Fail fast for unknown top-level keys to avoid silent drops.
    allowed_keys = {
        'main_karat',
        'currency_symbol',
        'tax_rate',
        'tax_enabled',
        'sales_vat_enabled',
        'vat_exempt_karats',
        'invoice_prefix',
        'show_company_logo',
        'company_name',
        'company_logo_base64',
        'company_address',
        'company_phone',
        'company_tax_number',
        'company_cr_number',
        'print_template_by_invoice_type',
        'decimal_places',
        'date_format',
        'default_discount_rate',
        'allow_discount',
        'allow_manual_invoice_items',
        'employee_cash_safes_enabled',
        'employee_gold_safes_enabled',
        'main_cash_safe_box_id',
        'sale_gold_safe_box_id',
        'main_scrap_gold_safe_box_id',
        'stones_pending_account_id',
        'stones_display_revenue_account_id',
        'manufacturing_wage_mode',
        'voucher_auto_post',
        'gold_settlement_tolerance_grams',
        'buy_price_ratio',
        'office_main_fees_usd',
        'office_custom_fees_usd',
        'office_discount_21',
        'office_discount_18',
        'accountant_approval_limit_cash',
        'accountant_approval_limit_gold_grams',
        'auto_post_invoices',
        'auto_post_entries',
        'require_approval_before_post',
        'allow_unposting',
        'require_auth_for_invoice_create',
        'idle_timeout_enabled',
        'idle_timeout_minutes',
        'allow_partial_invoice_payments',
        'weekly_sales_target_weight',
        'monthly_sales_target_weight',
        'sales_race_settings',
        'gold_price_auto_update_enabled',
        'gold_price_auto_update_time',
        'gold_price_auto_update_mode',
        'gold_price_auto_update_interval_minutes',
        'gold_price_auto_update_interval_seconds',
        'backup_auto_enabled',
        'backup_auto_mode',
        'backup_auto_time',
        'backup_auto_interval_minutes',
        'backup_retention_count',
        'coding_on',
        'receiving_on',
        'receiving_pause_days',
        'piece_label_code',
        'scale_baud_rate', 'scale_frame', 'scale_flow_control',
    }
    unknown_keys = sorted(set(data.keys()) - allowed_keys)
    if unknown_keys:
        return jsonify({
            'error': 'unknown_settings_keys',
            'message': 'تحتوي الحمولة على مفاتيح إعدادات غير مدعومة',
            'unknown_keys': unknown_keys,
        }), 400
    
    # Coding the stock on hand into pieces (the owner, 19 Nov 2026): turned on, it
    # opens on the server's day -- not the screen's -- and keeps its first day;
    # turned off, no batch opens until it is on again (the pieces coded stay).
    if 'coding_on' in data:
        if not isinstance(data['coding_on'], bool):
            return jsonify({'error': 'invalid_coding_on', 'message': 'coding_on: true أو false'}), 400
        if data['coding_on']:
            settings.coding_from = settings.coding_from or datetime.now().date()
        else:
            settings.coding_from = None

    # Receiving turned on in 2026 (the owner, 7 Dec 2026: «تشغيله الآن في 2026»; ADR-087 §8's amendment):
    # on the server's day, its first day kept; a supplier's new gold received first from it. Turned off,
    # refused while a receipt waits for its invoice -- left with no way to its cash.
    if 'receiving_on' in data:
        if not isinstance(data['receiving_on'], bool):
            return jsonify({'error': 'invalid_receiving_on', 'message': 'receiving_on: true أو false'}), 400
        if data['receiving_on']:
            settings.receiving_from = settings.receiving_from or datetime.now().date()
        else:
            from services.receiving import waiting_receipts
            waiting = waiting_receipts(db.session.connection())
            if waiting:
                return jsonify({'error': 'receiving_receipts_waiting',
                                'message': f'لا يُطفأ الاستلام وفاتورة استلام تنتظر: {"، ".join(waiting)} — '
                                           'تُستكمل فاتورتها أو يُلغى استلامها أولًا',
                                'receipts': waiting}), 400
            settings.receiving_from = None

    # The year's last days in which no receipt is taken, so none waits at the close (the owner, 7 Dec 2026:
    # «وقف الاستلام آخر الشهر»، «24 ديسمبر» -- 8): a whole number of days, 0 to 31 -- anything else refused.
    if 'receiving_pause_days' in data:
        days = data['receiving_pause_days']
        if isinstance(days, bool) or not isinstance(days, int) or not 0 <= days <= 31:
            return jsonify({'error': 'invalid_receiving_pause_days',
                            'message': 'أيام وقف الاستلام: عدد صحيح من 0 إلى 31'}), 400
        settings.receiving_pause_days = days

    # The code a piece's label prints its number in (the owner, 27 Nov 2026): one of the kinds the
    # label's face holds -- anything else refused, not printed as the default.
    if 'piece_label_code' in data:
        from services.piece_label import CODE_KINDS, code_kind
        try:
            settings.piece_label_code = code_kind(data['piece_label_code'] or 'x')
        except ValueError:
            return jsonify({'error': 'invalid_piece_label_code',
                            'message': 'نوع رمز البطاقة: DataMatrix أو QR أو Aztec أو Code 128',
                            'allowed': list(CODE_KINDS)}), 400

    # The scale's port, as its menu says (ADR-106): what the scale and Web Serial cannot speak is
    # refused in words, never saved as a default.
    if any(k in data for k in ('scale_baud_rate', 'scale_frame', 'scale_flow_control')):
        from services.scale import FLOW_CONTROLS, FRAMES, BAUD_RATES, scale_settings
        try:
            for _key, _value in scale_settings(data).items():
                setattr(settings, _key, _value)
        except ValueError as refused:
            return jsonify({'error': 'invalid_scale_settings', 'message': str(refused),
                            'allowed': {'scale_baud_rate': list(BAUD_RATES), 'scale_frame': list(FRAMES),
                                        'scale_flow_control': list(FLOW_CONTROLS)}}), 400

    # هامش فرق سداد الذهب (services/settlement_tolerance.py): غرامات، غير سالب، ومعقول
    for _key, _limit in (('gold_settlement_tolerance_grams', 5.0),):
        if _key in data:
            try:
                _value = float(data[_key])
            except (TypeError, ValueError):
                return jsonify({'error': 'invalid_tolerance', 'message': f'{_key} يجب أن يكون رقمًا'}), 400
            if _value < 0 or _value > _limit:
                return jsonify({'error': 'invalid_tolerance',
                                'message': f'{_key} بين 0 و{_limit}'}), 400
            setattr(settings, _key, _value)

    # نسبة سعر الشراء من سعر السوق (PRICE-BUY-1): أكبر من صفر ولا تتجاوز واحدًا
    if 'buy_price_ratio' in data:
        try:
            _ratio = float(data['buy_price_ratio'])
        except (TypeError, ValueError):
            return jsonify({'error': 'invalid_buy_price_ratio', 'message': 'نسبة سعر الشراء يجب أن تكون رقمًا'}), 400
        if not (0.5 <= _ratio <= 1.0):
            return jsonify({'error': 'invalid_buy_price_ratio',
                            'message': 'نسبة سعر الشراء بين 0.50 و1.00 من سعر السوق'}), 400
        settings.buy_price_ratio = _ratio

    # شروط سعر مكتب التسكير (OFFICE-PRICE-1): رسوم بالدولار للأونصة وخصما عياري 21 و18
    # بالريال للغرام، غير سالبة. يُحفظ سعر جديد بها فيقرأ به البيع التالي فورًا، وتبقى
    # الأسعار السابقة بشروطها.
    _terms = ('office_main_fees_usd', 'office_custom_fees_usd', 'office_discount_21', 'office_discount_18')
    _terms_changed = False
    for _key in _terms:
        if _key in data:
            try:
                _value = float(data[_key])
            except (TypeError, ValueError):
                _value = None
            if _value is None or not (0 <= _value <= (500 if _key.endswith('_usd') else 50)):
                return jsonify({'error': 'invalid_office_price_terms',
                                'message': 'رسوم المكتب بين 0 و500 دولار للأونصة، وخصم العيار بين 0 و50 ريالًا للغرام'}), 400
            _terms_changed = _terms_changed or getattr(settings, _key, None) != _value
            setattr(settings, _key, _value)
    if _terms_changed:
        from models import GoldPrice
        from pricing.office_price import stamp, settings_terms
        db.session.flush()
        _latest = GoldPrice.query.order_by(GoldPrice.date.desc()).first()
        if _latest is not None and _latest.price:
            from pricing import price_clock
            db.session.add(stamp(GoldPrice(price=_latest.price, date=price_clock.utc_now()), settings_terms()))

    # حدّ اعتماد المحاسب (ADR-036 R4): غير سالب؛ 0 = لا يعتمد شيئًا
    for _key in ('accountant_approval_limit_cash', 'accountant_approval_limit_gold_grams'):
        if _key in data:
            try:
                _value = float(data[_key])
            except (TypeError, ValueError):
                return jsonify({'error': 'invalid_approval_limit', 'message': f'{_key} يجب أن يكون رقمًا'}), 400
            if _value < 0:
                return jsonify({'error': 'invalid_approval_limit', 'message': f'{_key} لا يكون سالبًا'}), 400
            setattr(settings, _key, _value)

    # إعدادات أساسية
    if 'main_karat' in data:
        from pricing.gold_price_service import KARATS
        try:
            chosen = int(data['main_karat'])
        except (TypeError, ValueError):
            chosen = None
        if chosen not in KARATS:
            return jsonify({'error': 'invalid_main_karat',
                            'message': 'العيار الرئيسي واحد من 18 أو 21 أو 22 أو 24'}), 400
        # Every weight the books equate is in it, never rewritten: after the first,
        # another would mix two units in one ledger (D9, ADR-105).
        from services.main_karat_lock import locked as _main_karat_locked
        if settings.main_karat is not None and chosen != settings.main_karat and _main_karat_locked():
            return jsonify({'error': 'main_karat_locked',
                            'message': f'العيار الرئيسي عيار {settings.main_karat} لا يُغيَّر بعد أول قيد بوزن: '
                                       'كل وزن معادل في الدفاتر كُتب به، وتغييره يخلط وحدتين'}), 409
        settings.main_karat = chosen
        from pricing.gold_price_service import forget_main_karat
        forget_main_karat()
    if 'currency_symbol' in data:
        settings.currency_symbol = data['currency_symbol']
    
    # إعدادات الضريبة
    if 'tax_rate' in data:
        settings.tax_rate = data['tax_rate']
    if 'tax_enabled' in data:
        settings.tax_enabled = data['tax_enabled']
    if 'sales_vat_enabled' in data:
        if not isinstance(data['sales_vat_enabled'], bool):
            return jsonify({'error': 'invalid_sales_vat_enabled',
                            'message': 'ضريبة المبيعات إما مفعّلة (true) أو لا (false)'}), 400
        # The switch is a dated policy (ADR-043): turning it is a period from today on.
        from datetime import date as _date
        from services.vat_policy import add_period, policy_on
        _today = _date.today()
        if policy_on(_today).sales_vat_charged != data['sales_vat_enabled']:
            add_period(effective_from=_today, input_vat_recoverable=policy_on(_today).input_vat_recoverable,
                       sales_vat_charged=data['sales_vat_enabled'], by=_settings_actor(), today=_today)

    # 🆕 إعفاء العيارات من ضريبة الذهب
    if 'vat_exempt_karats' in data:
        raw = data.get('vat_exempt_karats')
        values = []

        if isinstance(raw, (list, tuple, set)):
            candidates = list(raw)
        elif isinstance(raw, str):
            s = raw.strip()
            candidates = []
            if s:
                try:
                    decoded = json.loads(s)
                    if isinstance(decoded, (list, tuple, set)):
                        candidates = list(decoded)
                    else:
                        candidates = [decoded]
                except Exception:
                    # Fallback: comma/space separated
                    candidates = [part for part in s.replace(';', ',').split(',')]
        else:
            candidates = []

        for v in candidates:
            try:
                k = int(str(v).strip())
            except Exception:
                continue
            if k in (18, 21, 22, 24):
                values.append(str(k))

        values = sorted(set(values), key=lambda x: int(x))
        settings.vat_exempt_karats = json.dumps(values, ensure_ascii=False) if values else None
    
    # إعدادات الفواتير
    if 'invoice_prefix' in data:
        settings.invoice_prefix = data['invoice_prefix']
    if 'show_company_logo' in data:
        settings.show_company_logo = data['show_company_logo']
    if 'company_name' in data:
        settings.company_name = data['company_name']
    if 'company_logo_base64' in data:
        settings.company_logo_base64 = data['company_logo_base64']
    if 'company_address' in data:
        settings.company_address = data['company_address']
    if 'company_phone' in data:
        settings.company_phone = data['company_phone']
    if 'company_tax_number' in data:
        settings.company_tax_number = data['company_tax_number']
    if 'company_cr_number' in data:
        settings.company_cr_number = data['company_cr_number']

    # 🆕 افتراضي قالب الطباعة حسب نوع الفاتورة
    if 'print_template_by_invoice_type' in data:
        try:
            settings.print_template_by_invoice_type = json.dumps(
                data['print_template_by_invoice_type'],
                ensure_ascii=False,
            )
        except Exception:
            settings.print_template_by_invoice_type = None
    
    # إعدادات التنسيق
    if 'decimal_places' in data:
        settings.decimal_places = data['decimal_places']
    if 'date_format' in data:
        settings.date_format = data['date_format']
    
    # إعدادات الخصم
    if 'default_discount_rate' in data:
        settings.default_discount_rate = data['default_discount_rate']
    if 'allow_discount' in data:
        settings.allow_discount = data['allow_discount']

    # 🆕 إعدادات إضافية كانت تُرسل من الواجهة دون أن تُحفظ
    if 'allow_manual_invoice_items' in data:
        settings.allow_manual_invoice_items = data['allow_manual_invoice_items']

    # ==========================================
    # 🆕 Feature Toggles لمسار خزائن الموظفين + خزائن افتراضية
    # ==========================================
    if 'employee_cash_safes_enabled' in data:
        settings.employee_cash_safes_enabled = bool(data.get('employee_cash_safes_enabled'))
    if 'employee_gold_safes_enabled' in data:
        settings.employee_gold_safes_enabled = bool(data.get('employee_gold_safes_enabled'))

    # Default safes (the owner, 26 Nov 2026): a safe of its type, active when newly set --
    # posting skips one that is not, in silence, and takes the next in its order.
    refused = _default_safes_refusal(settings, data)
    if refused:
        return refused

    # Default SafeBoxes + Stones Accounts
    for key in (
        'main_cash_safe_box_id', 'sale_gold_safe_box_id', 'main_scrap_gold_safe_box_id',
        'stones_pending_account_id', 'stones_display_revenue_account_id',
    ):
        if key in data:
            raw = data.get(key)
            if raw in (None, '', 0, '0', False):
                setattr(settings, key, None)
            else:
                try:
                    setattr(settings, key, int(raw))
                except Exception:
                    pass
    if 'manufacturing_wage_mode' in data:
        settings.manufacturing_wage_mode = data['manufacturing_wage_mode']
    if 'voucher_auto_post' in data:
        settings.voucher_auto_post = data['voucher_auto_post']

    refused = _owner_only_refusal(settings, data)
    if refused:
        return refused

    # 🆕 إعدادات الترحيل (Posting Preferences)
    for _pk in ('auto_post_invoices', 'auto_post_entries', 'require_approval_before_post', 'allow_unposting'):
        if _pk in data:
            setattr(settings, _pk, bool(data[_pk]))

    # 🆕 إعدادات الأمان
    if 'require_auth_for_invoice_create' in data:
        settings.require_auth_for_invoice_create = data['require_auth_for_invoice_create']

    # 🆕 إنهاء الجلسة عند عدم النشاط
    if 'idle_timeout_enabled' in data:
        raw = data['idle_timeout_enabled']
        if isinstance(raw, bool):
            settings.idle_timeout_enabled = raw
        elif isinstance(raw, (int, float)):
            settings.idle_timeout_enabled = bool(raw)
        elif isinstance(raw, str):
            s = raw.strip().lower()
            settings.idle_timeout_enabled = s in {'1', 'true', 'yes', 'y', 'on'}
        else:
            settings.idle_timeout_enabled = True

    if 'idle_timeout_minutes' in data:
        raw = data.get('idle_timeout_minutes')
        minutes = None
        try:
            minutes = int(raw)
        except Exception:
            try:
                minutes = int(str(raw).strip())
            except Exception:
                minutes = None

        if minutes is None:
            # keep existing value
            pass
        else:
            if minutes < 1:
                minutes = 1
            if minutes > 10080:
                minutes = 10080
            settings.idle_timeout_minutes = minutes

    # 🆕 إعدادات الدفع الجزئي/البيع الآجل
    if 'allow_partial_invoice_payments' in data:
        settings.allow_partial_invoice_payments = data['allow_partial_invoice_payments']

    # 🆕 أهداف المبيعات وإعدادات سباق الأداء
    if 'weekly_sales_target_weight' in data:
        try:
            settings.weekly_sales_target_weight = max(0.0, float(data['weekly_sales_target_weight'] or 0.0))
        except Exception:
            pass
    if 'monthly_sales_target_weight' in data:
        try:
            settings.monthly_sales_target_weight = max(0.0, float(data['monthly_sales_target_weight'] or 0.0))
        except Exception:
            pass
    if 'sales_race_settings' in data:
        race_data = data['sales_race_settings']
        if isinstance(race_data, str):
            try:
                race_data = json.loads(race_data)
            except Exception:
                race_data = None
        if isinstance(race_data, dict):
            existing_raw = getattr(settings, 'sales_race_settings', None)
            existing: dict = {}
            if existing_raw:
                try:
                    existing = json.loads(existing_raw) if isinstance(existing_raw, str) else existing_raw
                    if not isinstance(existing, dict):
                        existing = {}
                except Exception:
                    existing = {}
            existing.update(race_data)
            from sqlalchemy.orm.attributes import flag_modified as _flag_modified_race
            settings.sales_race_settings = json.dumps(existing, ensure_ascii=False)
            _flag_modified_race(settings, 'sales_race_settings')

    # 🆕 تحديث سعر الذهب تلقائياً حسب توقيت معين
    if 'gold_price_auto_update_enabled' in data:
        raw = data['gold_price_auto_update_enabled']
        if isinstance(raw, bool):
            settings.gold_price_auto_update_enabled = raw
        elif isinstance(raw, (int, float)):
            settings.gold_price_auto_update_enabled = bool(raw)
        elif isinstance(raw, str):
            s = raw.strip().lower()
            settings.gold_price_auto_update_enabled = s in {'1', 'true', 'yes', 'y', 'on'}
        else:
            settings.gold_price_auto_update_enabled = False
    if 'gold_price_auto_update_time' in data:
        raw = data['gold_price_auto_update_time']
        settings.gold_price_auto_update_time = (str(raw).strip() if raw is not None else None)

    # 🆕 تحديث سعر الذهب تلقائياً حسب فترة (دقيقة/5 دقائق/ساعة...)
    if 'gold_price_auto_update_mode' in data:
        raw = data['gold_price_auto_update_mode']
        mode = (str(raw).strip().lower() if raw is not None else 'interval')
        settings.gold_price_auto_update_mode = mode if mode in {'interval', 'daily'} else 'interval'
    if 'gold_price_auto_update_interval_minutes' in data:
        raw = data['gold_price_auto_update_interval_minutes']
        minutes = None
        try:
            minutes = int(raw)
        except Exception:
            try:
                minutes = int(str(raw).strip())
            except Exception:
                minutes = None

        if minutes is None:
            settings.gold_price_auto_update_interval_minutes = None
        else:
            if minutes < 1:
                minutes = 1
            if minutes > 10080:
                minutes = 10080
            settings.gold_price_auto_update_interval_minutes = minutes
            # The interval is in seconds (PRICE-LIVE-1): an older screen's minutes are those.
            if 'gold_price_auto_update_interval_seconds' not in data:
                settings.gold_price_auto_update_interval_seconds = minutes * 60
    # فترة تحديث سعر الذهب بالثواني (PRICE-LIVE-1): 10 ثوانٍ على الأقل -- المصدر خدمة عامة
    if 'gold_price_auto_update_interval_seconds' in data:
        try:
            _seconds = int(data['gold_price_auto_update_interval_seconds'])
        except (TypeError, ValueError):
            _seconds = None
        if _seconds is None or not (10 <= _seconds <= 7 * 24 * 3600):
            return jsonify({'error': 'invalid_gold_price_interval',
                            'message': 'فترة تحديث السعر بين 10 ثوانٍ وأسبوع'}), 400
        settings.gold_price_auto_update_interval_seconds = _seconds

    # 🆕 النسخ الاحتياطي التلقائي (على السيرفر)
    if 'backup_auto_enabled' in data:
        raw = data['backup_auto_enabled']
        if isinstance(raw, bool):
            settings.backup_auto_enabled = raw
        elif isinstance(raw, (int, float)):
            settings.backup_auto_enabled = bool(raw)
        elif isinstance(raw, str):
            s = raw.strip().lower()
            settings.backup_auto_enabled = s in {'1', 'true', 'yes', 'y', 'on'}
        else:
            settings.backup_auto_enabled = False

    if 'backup_auto_mode' in data:
        raw = data['backup_auto_mode']
        mode = (str(raw).strip().lower() if raw is not None else 'daily')
        settings.backup_auto_mode = mode if mode in {'interval', 'daily'} else 'daily'

    if 'backup_auto_time' in data:
        raw = data['backup_auto_time']
        settings.backup_auto_time = (str(raw).strip() if raw is not None else None)

    if 'backup_auto_interval_minutes' in data:
        raw = data['backup_auto_interval_minutes']
        minutes = None
        try:
            minutes = int(raw)
        except Exception:
            try:
                minutes = int(str(raw).strip())
            except Exception:
                minutes = None
        if minutes is None:
            # keep existing value
            pass
        else:
            if minutes < 1:
                minutes = 1
            if minutes > 10080:
                minutes = 10080
            settings.backup_auto_interval_minutes = minutes

    if 'backup_retention_count' in data:
        raw = data.get('backup_retention_count')
        count = None
        try:
            count = int(raw)
        except Exception:
            try:
                count = int(str(raw).strip())
            except Exception:
                count = None
        if count is None:
            pass
        else:
            if count < 1:
                count = 1
            if count > 365:
                count = 365
            settings.backup_retention_count = count
    
    # Capture the primary key BEFORE any session manipulation so we can
    # re-query safely after commit (avoiding DetachedInstanceError).
    settings_id = settings.id

    # A setting says how FUTURE documents are posted; it never posts existing
    # ones. This route used to post every unposted invoice and voucher entry on
    # each save while auto-post was on -- rejected and awaiting-approval ones
    # included (SETTINGS-001): on 28 Sep 2026 it put rejected invoice 2821's
    # 5,700 g and 102,600 of wages into the books. An entry is posted by its own
    # document's posting, which knows whether the document stands.

    try:
        db.session.commit()
    except Exception as commit_err:
        db.session.rollback()
        return jsonify({'error': 'commit_failed', 'message': str(commit_err)}), 500

    # Re-read using a completely independent session so we are 100% guaranteed
    # to see the committed data and never return a stale cached value.
    # This is critical in PostgreSQL multi-worker (Gunicorn) production where
    # the request-scoped session may have a stale identity map after commit.
    result_dict = None
    try:
        from sqlalchemy.orm import Session as _IndependentSession
        with _IndependentSession(db.engine) as _s:
            _fresh = _s.query(Settings).filter_by(id=settings_id).first()
            if _fresh is not None:
                result_dict = _fresh.to_dict()
    except Exception:
        result_dict = None

    if result_dict is None:
        # Fallback: expire the request session and re-query from it.
        try:
            db.session.expire_all()
            _fallback = db.session.query(Settings).filter_by(id=settings_id).first()
            result_dict = _fallback.to_dict() if _fallback else settings.to_dict()
        except Exception:
            result_dict = settings.to_dict()

    response = jsonify(result_dict)
    response.headers['Cache-Control'] = 'no-store, no-cache, must-revalidate, max-age=0'
    response.headers['Pragma'] = 'no-cache'
    response.headers['Expires'] = '0'
    response.headers.update(_settings_diag_headers(settings))
    return response

@system_bp.route('/system/reset', methods=['POST'])
@require_permission('system.settings')
def system_reset():
    """System reset with multiple safety levels.

    Body Parameters (JSON):
      - reset_type: str
        Backward-compatible:
          * "transactions" - حذف العمليات فقط (القيود، الفواتير، السندات)
          * "nuclear" - تصفير شامل للعمليات (يشمل دفتر الخزائن + التنبيهات + السجل) مع إبقاء الهيكل الأساسي
          * "customers_suppliers" - حذف/مسح بيانات العملاء والموردين
          * "settings" - إعادة تعيين الإعدادات للقيم الافتراضية
          * "all" - إعادة تهيئة كاملة مع الحفاظ على شجرة الحسابات
          * "all_with_accounts" - إعادة تهيئة كاملة (بما في ذلك شجرة الحسابات)

        Leveled (recommended):
          * "balances_only" - تصفير الأرصدة التشغيلية فقط (SafeBoxTransaction)
          * "oversight_only" - تصفير الرقابة (SystemAlert + AuditLog)
          * "factory_data" - مسح كل البيانات التشغيلية + العملاء/الموردين مع إبقاء (الخزائن/الموظفين/الفروع/الحسابات)
          * "full_wipe" - Full System Wipe (حذف كل شيء بما فيه الخزائن/الموظفين/الفروع/المكاتب) مع استثناء الأدمن

      - confirm: str (required for dangerous actions)
    """
    try:
        data = request.get_json(silent=True) or {}
        # No implicit type: an empty request was «all» -- a full re-initialisation.
        reset_type = (data.get('reset_type') or '').strip()
        if not reset_type:
            return jsonify({'status': 'error', 'message': 'نوع التصفير مطلوب (reset_type)'}), 400

        def _actor_is_system_admin() -> bool:
            try:
                actor = getattr(g, 'current_user', None)
                return bool(getattr(actor, 'is_admin', False))
            except Exception:
                return False

        # 🔒 Production Lock -- a law, not a switch (RESET-1, the owner 14 Oct
        # 2026): on production no wipe runs, whatever the environment says.
        # ALLOW_DANGEROUS_RESETS opens the backup restore only; trying a reset
        # is done on a restored copy.
        if _is_production_env() and reset_type not in {'settings'}:
            return jsonify({
                'status': 'error',
                'message': (
                    'هذا الإجراء مقفّل على نسخة الإنتاج (Production Lock). '
                    'لا يُسمح بأي تصفير أو حذف على الإنتاج؛ يُجرَّب على نسخة مُستعادة.'
                ),
                'error': 'production_lock',
                'reset_type': reset_type,
            }), 403
        
        if reset_type in {'transactions', 'operations_only', 'operations'}:
            # حذف العمليات فقط (القيود، الفواتير، السندات، المدفوعات)
            _reset_transactions()
            message = 'تم حذف جميع العمليات بنجاح (القيود، الفواتير، السندات)'

        elif reset_type in {'balances_only', 'balances'}:
            confirm = (data.get('confirm') or '').strip()
            if confirm != 'BALANCES':
                return jsonify({
                    'status': 'error',
                    'message': 'تأكيد غير صحيح. ارسل confirm=BALANCES لتصفير الأرصدة (دفتر الخزائن فقط).',
                }), 400
            _reset_balances_only()
            message = 'تم تصفير الأرصدة التشغيلية للخزائن (SafeBoxTransaction) بنجاح.'

        elif reset_type in {'oversight_only', 'oversight'}:
            confirm = (data.get('confirm') or '').strip()
            if confirm != 'AUDIT':
                return jsonify({
                    'status': 'error',
                    'message': 'تأكيد غير صحيح. ارسل confirm=AUDIT لمسح التنبيهات وسجل التدقيق.',
                }), 400
            _reset_oversight_only()
            message = 'تم مسح التنبيهات وسجل النشاط (Audit) بنجاح.'

        elif reset_type == 'nuclear':
            if not _actor_is_system_admin():
                return jsonify({
                    'status': 'error',
                    'message': 'هذا الإجراء مسموح فقط لمسؤول النظام (system admin).',
                }), 403
            confirm = (data.get('confirm') or '').strip()
            if confirm != 'RESET':
                return jsonify({
                    'status': 'error',
                    'message': 'تأكيد غير صحيح. ارسل confirm=RESET لتنفيذ التصفير الشامل.',
                }), 400

            _reset_nuclear_transactions()
            message = (
                'تم تنفيذ التصفير الشامل بنجاح: تم مسح دفتر الخزائن والعمليات والقيود '
                'والفواتير والتنبيهات والسجل، مع إبقاء الخزائن/الموظفين/الفروع/الحسابات.'
            )
            
        elif reset_type in {'customers_suppliers', 'customers_only', 'customers'}:
            # حذف العملاء والموردين
            confirm = (data.get('confirm') or '').strip()
            # customers_suppliers historically had no confirm; keep it optional but allow enforcing it in UI.
            if reset_type in {'customers_only', 'customers'} and confirm != 'CUSTOMERS':
                return jsonify({
                    'status': 'error',
                    'message': 'تأكيد غير صحيح. ارسل confirm=CUSTOMERS لمسح بيانات العملاء والموردين.',
                }), 400
            _reset_customers_suppliers()
            message = 'تم حذف جميع بيانات العملاء والموردين بنجاح'

        elif reset_type in {'factory_data', 'factory'}:
            if not _actor_is_system_admin():
                return jsonify({
                    'status': 'error',
                    'message': 'هذا الإجراء مسموح فقط لمسؤول النظام (system admin).',
                }), 403

            confirm = (data.get('confirm') or '').strip()
            if confirm != 'FACTORY':
                return jsonify({
                    'status': 'error',
                    'message': 'تأكيد غير صحيح. ارسل confirm=FACTORY لتنفيذ إعادة ضبط المصنع (بيانات).',
                }), 400

            _reset_factory_data()
            message = (
                'تم تنفيذ إعادة ضبط المصنع (بيانات) بنجاح: تم مسح العمليات ودفتر الخزائن والتنبيهات والسجل '
                'ومسح العملاء/الموردين، مع إبقاء الخزائن/الموظفين/الفروع/شجرة الحسابات.'
            )

        elif reset_type in {'full_wipe', 'full_system_wipe'}:
            if not _actor_is_system_admin():
                return jsonify({
                    'status': 'error',
                    'message': 'هذا الإجراء مسموح فقط لمسؤول النظام (system admin).',
                }), 403

            confirm = (data.get('confirm') or '').strip()
            if confirm != 'WIPE-ALL':
                return jsonify({
                    'status': 'error',
                    'message': 'تأكيد غير صحيح. ارسل confirm=WIPE-ALL لتنفيذ Full System Wipe.',
                }), 400

            _reset_full_system_wipe()
            message = (
                'تم تنفيذ Full System Wipe بنجاح: تم حذف كل البيانات بما فيها الخزائن/الموظفين/الفروع/المكاتب '
                'مع استثناء مستخدم الأدمن الرئيسي.'
            )
            
        elif reset_type == 'settings':
            # إعادة تعيين الإعدادات
            _reset_settings()
            message = 'تم إعادة تعيين الإعدادات للقيم الافتراضية'
            
        elif reset_type == 'all':
            # إعادة تهيئة كاملة مع الحفاظ على شجرة الحسابات (السلوك الافتراضي)
            # The currently-running app module: `from app import` would run app.py a
            # second time under gunicorn, which loads it as backend.app (EDIT-002).
            sys.modules[current_app.import_name].reset_database_preserve_accounts()
            message = 'تم إعادة تهيئة النظام بالكامل بنجاح مع الحفاظ على شجرة الحسابات.'

        elif reset_type == 'all_with_accounts':
            # إعادة تهيئة كاملة (بما في ذلك شجرة الحسابات)
            # The currently-running app module, never a second load (EDIT-002).
            sys.modules[current_app.import_name].reset_database()

            # Defensive: ensure the account table is empty before rebuilding the COA.
            # Some bootstraps may auto-create support accounts immediately after a reset.
            try:
                from models import Account
                if getattr(db.engine.dialect, 'name', '') == 'sqlite':
                    db.session.execute(db.text('PRAGMA foreign_keys=OFF'))
                Account.query.delete()
                if getattr(db.engine.dialect, 'name', '') == 'sqlite':
                    db.session.execute(db.text('PRAGMA foreign_keys=ON'))
                db.session.commit()
            except Exception:
                db.session.rollback()

            # The chart is data: imported from the standard chart file, never built
            # by the code (CHART-002 step 4c2 -- renumber_accounts and the support
            # account list are gone).
            try:
                from coa_seed import STANDARD_CHART, seed_chart_of_accounts_if_empty
                seed_chart_of_accounts_if_empty(db, STANDARD_CHART)
            except Exception as exc:
                return jsonify({
                    'status': 'error',
                    'message': f'فشل استيراد شجرة الحسابات من ملفها: {str(exc)}',
                    'reset_type': reset_type,
                }), 500

            message = 'تم إعادة تهيئة النظام بالكامل بنجاح (بما في ذلك شجرة الحسابات).'
            
        else:
            return jsonify({
                'status': 'error', 
                'message': (
                    f'نوع إعادة التهيئة غير صحيح: {reset_type}. '
                    'الخيارات: balances_only, transactions, oversight_only, customers_suppliers, nuclear, '
                    'factory_data, full_wipe, settings, all, all_with_accounts'
                )
            }), 400
        
        return jsonify({
            'status': 'success',
            'message': message,
            'reset_type': reset_type,
        }), 200

    except Exception as e:
        return jsonify({'status': 'error', 'message': str(e)}), 500

def _system_purge(reason):
    """The system reset/wipe exception to the posted-entry and document-entry
    guards (UNPOST-001 U3): these functions delete entries, invoices and
    vouchers wholesale. Confined to them by tests/test_posted_entry_immutable.py."""
    def wrap(fn):
        import functools

        @functools.wraps(fn)
        def inner(*args, **kwargs):
            from journal_entry_guard import system_purge
            with system_purge(db.session, reason):
                return fn(*args, **kwargs)
        return inner
    return wrap


@_system_purge('reset: transactions')
def _reset_transactions():
    """حذف جميع العمليات (القيود، الفواتير، السندات) مع إعادة ضبط الأرصدة"""
    try:
        # حذف السجلات المرتبطة بالموظفين أولاً لتفادي تعارض العلاقات
        Attendance.query.delete()
        Payroll.query.delete()

        # حذف مكافآت الموظفين المرتبطة بالفواتير/الحضور (نواتج عمليات)
        BonusInvoiceLink.query.delete()
        EmployeeBonus.query.delete()

        # ✅ Weight-closing tables reference Invoice/JournalEntry via FK (PostgreSQL will enforce).
        # IMPORTANT: query.delete() bypasses ORM cascades, so delete children first.
        try:
            WeightClosingExecution.query.delete()
        except Exception:
            pass
        try:
            WeightClosingOrder.query.delete()
        except Exception:
            pass
        try:
            InvoiceWeightSettlement.query.delete()
        except Exception:
            pass

        # حذف القيود المحاسبية وسطورها
        JournalEntryLine.query.delete()
        JournalEntry.query.delete()

        # حذف الفواتير وعناصرها ومدفوعاتها
        InvoicePayment.query.delete()
        InvoiceKaratLine.query.delete()
        InvoiceItem.query.delete()
        Invoice.query.delete()

        # حذف السندات وسطورها
        VoucherAccountLine.query.delete()
        Voucher.query.delete()

        # إعادة ضبط أرصدة الحسابات لتتوافق مع قاعدة البيانات الفارغة
        db.session.query(Account).update({
            Account.balance_cash: 0.0,
            Account.balance_18k: 0.0,
            Account.balance_21k: 0.0,
            Account.balance_22k: 0.0,
            Account.balance_24k: 0.0,
        }, synchronize_session=False)

        # إعادة ضبط أرصدة العملاء والموردين بعد حذف العمليات
        db.session.query(Customer).update({
            Customer.balance_cash: 0.0,
            Customer.balance_gold_18k: 0.0,
            Customer.balance_gold_21k: 0.0,
            Customer.balance_gold_22k: 0.0,
            Customer.balance_gold_24k: 0.0,
        }, synchronize_session=False)

        # No supplier balance to reset: a supplier's cash/gold balance is
        # derived from the ledger (compute_live_supplier_balances), so zeroing
        # the journal above already zeroes it. Customer still has its own
        # cached columns and is reset just above.

        db.session.commit()

    except Exception as e:
        db.session.rollback()
        raise e

def _reset_nuclear_transactions():
    """☢️ تصفير شامل للعمليات مع إبقاء الهيكل الأساسي (testing only).

    يشمل:
      - SafeBoxTransaction (دفتر الخزائن/الذهب)
      - JournalEntry + JournalEntryLine
      - Invoice + InvoiceItem + InvoicePayment + InvoiceKaratLine
      - Voucher + VoucherAccountLine
      - SystemAlert + AuditLog
      - WeightClosingLog + SupplierGoldTransaction + InventoryCostingConfig
    """
    try:
        from models import (
            AuditLog,
            InventoryCostingConfig,
            SafeBoxTransaction,
            SupplierGoldTransaction,
            SystemAlert,
            WeightClosingLog,
        )

        # Operational logs / alerts
        try:
            WeightClosingLog.query.delete()
        except Exception:
            pass
        try:
            SystemAlert.query.delete()
        except Exception:
            pass
        try:
            AuditLog.query.delete()
        except Exception:
            pass

        # Clear ledger first so dashboard balances become zero
        try:
            SafeBoxTransaction.query.delete()
        except Exception:
            pass

        # Other operational subsystems
        try:
            SupplierGoldTransaction.query.delete()
        except Exception:
            pass

        # Costing snapshots/config
        try:
            InventoryCostingConfig.query.delete()
        except Exception:
            pass

        # Core operations (journals/invoices/vouchers/payroll/etc)
        _reset_transactions()

        # Ensure balances are zeroed (in case _reset_transactions was adjusted in future)
        db.session.query(Account).update({
            Account.balance_cash: 0.0,
            Account.balance_18k: 0.0,
            Account.balance_21k: 0.0,
            Account.balance_22k: 0.0,
            Account.balance_24k: 0.0,
        }, synchronize_session=False)

        db.session.query(Customer).update({
            Customer.balance_cash: 0.0,
            Customer.balance_gold_18k: 0.0,
            Customer.balance_gold_21k: 0.0,
            Customer.balance_gold_22k: 0.0,
            Customer.balance_gold_24k: 0.0,
        }, synchronize_session=False)

        # No supplier balance to reset: a supplier's cash/gold balance is
        # derived from the ledger (compute_live_supplier_balances), so zeroing
        # the journal above already zeroes it. Customer still has its own
        # cached columns and is reset just above.

        db.session.commit()

    except Exception as e:
        db.session.rollback()
        raise e

def _reset_balances_only():
    """Reset only SafeBox ledger movements (opening custody to zero)."""
    try:
        SafeBoxTransaction.query.delete()
        db.session.commit()
    except Exception as e:
        db.session.rollback()
        raise e

def _reset_oversight_only():
    """Reset oversight tables only (SystemAlert + AuditLog)."""
    try:
        from models import AuditLog, SystemAlert
        try:
            SystemAlert.query.delete()
        except Exception:
            pass
        try:
            AuditLog.query.delete()
        except Exception:
            pass
        db.session.commit()
    except Exception as e:
        db.session.rollback()
        raise e

def _reset_customers_suppliers():
    """حذف العملاء والموردين بأمان.

    ملاحظة: قد توجد علاقات عبر فواتير/سندات/قيود. لضمان عدم فشل IntegrityError:
      - نفصل الروابط (set NULL) حيثما أمكن
      - نحذف العمليات المرتبطة غير القابلة للفصل (مثل SupplierGoldTransaction)
    """
    try:
        # Detach FK references to allow deletion
        try:
            db.session.query(Invoice).update({
                Invoice.customer_id: None,
                Invoice.supplier_id: None,
            }, synchronize_session=False)
        except Exception:
            pass

        try:
            db.session.query(Voucher).update({
                Voucher.customer_id: None,
                Voucher.supplier_id: None,
            }, synchronize_session=False)
        except Exception:
            pass

        try:
            db.session.query(JournalEntryLine).update({
                JournalEntryLine.customer_id: None,
                JournalEntryLine.supplier_id: None,
            }, synchronize_session=False)
        except Exception:
            pass

        try:
            db.session.query(Office).update({
                Office.supplier_id: None,
            }, synchronize_session=False)
        except Exception:
            pass

        # Supplier gold ledger depends on supplier_id (NOT NULL)
        try:
            from models import SupplierGoldTransaction
            SupplierGoldTransaction.query.delete()
        except Exception:
            pass

        # Delete customers/suppliers
        Customer.query.delete()
        Supplier.query.delete()

        db.session.commit()
        
    except Exception as e:
        db.session.rollback()
        raise e

def _reset_factory_data():
    """Factory reset (data): wipes operational data + customers/suppliers; keeps master structure."""
    try:
        from models import (
            AuditLog,
            InventoryCostingConfig,
            SupplierGoldTransaction,
            SystemAlert,
            WeightClosingLog,
        )

        # Oversight first
        try:
            SystemAlert.query.delete()
        except Exception:
            pass
        try:
            AuditLog.query.delete()
        except Exception:
            pass
        try:
            WeightClosingLog.query.delete()
        except Exception:
            pass

        # Weight-closing operational entities
        try:
            WeightClosingExecution.query.delete()
        except Exception:
            pass
        try:
            WeightClosingOrder.query.delete()
        except Exception:
            pass

        # Office reservations are operational
        try:
            OfficeReservation.query.delete()
        except Exception:
            pass

        # Ledger
        try:
            SafeBoxTransaction.query.delete()
        except Exception:
            pass

        # Supplier gold movements (operational)
        try:
            SupplierGoldTransaction.query.delete()
        except Exception:
            pass

        # Costing snapshots/config
        try:
            InventoryCostingConfig.query.delete()
        except Exception:
            pass

        # Core operations
        _reset_transactions()

        # Detach office↔supplier link (Office keeps existing, supplier is wiped)
        try:
            db.session.query(Office).update({
                Office.supplier_id: None,
            }, synchronize_session=False)
        except Exception:
            pass

        # Wipe customers/suppliers
        Customer.query.delete()
        Supplier.query.delete()

        db.session.commit()
    except Exception as e:
        db.session.rollback()
        raise e

@_system_purge('reset: full system wipe')
def _reset_full_system_wipe():
    """Full System Wipe (Level 6).

    Root-cause fix (PostgreSQL):
    - Do not swallow FK/constraint errors and still return "success".
    - Explicitly delete/clear *all* SafeBox/Account dependency tables first.

    Ordering:
      1) Operational/transaction tables (incl. SafeBoxTransaction + CategoryWeightMovement)
      2) Parties/master-data (customers/suppliers/items/categories/payment)
      3) Structure (employees/users/branches/offices/safebox)
      4) Chart of accounts (mappings -> accounts)
    """

    from models import (
        AppUser,
        AuditLog,
        Branch,
        BonusRule,
        Category,
        CategoryWeightMovement,
        GoldPrice,
        InventoryCostingConfig,
        InvoiceWeightSettlement,
        Item,
        PaymentType,
        SupplierGoldTransaction,
        SystemAlert,
        WeightClosingLog,
    )

    def _step(label: str, fn, required: bool = True) -> None:
        try:
            with db.session.begin_nested():
                fn()
                db.session.flush()
        except Exception as e:
            # Savepoint is rolled back automatically; make the failure explicit.
            msg = f"{label}: {str(e)}"
            if required:
                raise Exception(msg)
            print(f"⚠️ {msg}")

    # 1) Transactions/operational tables that block SafeBox/Account deletion
    _step('Delete CategoryWeightMovement (blocks SafeBox)', lambda: CategoryWeightMovement.query.delete())
    _step('Delete SafeBoxTransaction (blocks SafeBox)', lambda: SafeBoxTransaction.query.delete())

    # Core operations (children first)
    _step('Delete WeightClosingExecution', lambda: WeightClosingExecution.query.delete())
    _step('Delete WeightClosingOrder', lambda: WeightClosingOrder.query.delete())
    _step('Delete InvoiceWeightSettlement', lambda: InvoiceWeightSettlement.query.delete())

    _step('Delete JournalEntryLine', lambda: JournalEntryLine.query.delete())
    _step('Delete JournalEntry', lambda: JournalEntry.query.delete())

    _step('Delete InvoicePayment', lambda: InvoicePayment.query.delete())
    _step('Delete InvoiceKaratLine', lambda: InvoiceKaratLine.query.delete())
    _step('Delete InvoiceItem', lambda: InvoiceItem.query.delete())
    _step('Delete Invoice', lambda: Invoice.query.delete())

    _step('Delete VoucherAccountLine', lambda: VoucherAccountLine.query.delete())
    _step('Delete Voucher', lambda: Voucher.query.delete())

    _step('Delete OfficeReservation', lambda: OfficeReservation.query.delete())
    _step('Delete Payroll', lambda: Payroll.query.delete())
    _step('Delete Attendance', lambda: Attendance.query.delete())
    _step('Delete Employee bonuses', lambda: EmployeeBonus.query.delete())
    _step('Delete BonusInvoiceLink', lambda: BonusInvoiceLink.query.delete())

    # Oversight/logging
    _step('Delete SystemAlert', lambda: SystemAlert.query.delete())
    _step('Delete AuditLog', lambda: AuditLog.query.delete())
    _step('Delete WeightClosingLog', lambda: WeightClosingLog.query.delete())
    _step('Delete SupplierGoldTransaction', lambda: SupplierGoldTransaction.query.delete())
    _step('Delete InventoryCostingConfig', lambda: InventoryCostingConfig.query.delete())

    # 2) Master data that can reference safebox/account
    _step('Detach PaymentMethod -> SafeBox (default/settlement)', lambda: PaymentMethod.query.update({
        PaymentMethod.default_safe_box_id: None,
        PaymentMethod.settlement_bank_safe_box_id: None,
    }, synchronize_session=False), required=False)
    _step('Delete PaymentMethod', lambda: PaymentMethod.query.delete())
    _step('Delete PaymentType', lambda: PaymentType.query.delete(), required=False)

    # A piece's label history (ADR-097): its attempts, jobs and tags, then the
    # printers -- inside the purge, the history trigger lets the wipe through.
    from models import LabelPrinter, PieceTag, PrintAttempt, PrintJob
    _step('Delete PrintAttempt', lambda: PrintAttempt.query.delete())
    _step('Delete PrintJob', lambda: PrintJob.query.delete())
    _step('Delete PieceTag', lambda: PieceTag.query.delete())
    _step('Delete LabelPrinter', lambda: LabelPrinter.query.delete())
    _step('Delete Item', lambda: Item.query.delete())
    _step('Delete Category', lambda: Category.query.delete())
    _step('Delete GoldPrice', lambda: GoldPrice.query.delete(), required=False)
    _step('Delete BonusRule', lambda: BonusRule.query.delete(), required=False)

    # 3) Structure: clear FK references that are RESTRICT before deleting
    def _detach_settings_refs() -> None:
        settings_row = Settings.query.first()
        if not settings_row:
            settings_row = Settings()
            db.session.add(settings_row)
            db.session.flush()

        settings_row.main_cash_safe_box_id = None
        settings_row.sale_gold_safe_box_id = None
        settings_row.main_scrap_gold_safe_box_id = None
        try:
            settings_row.disable_startup_bootstrap = True
        except Exception:
            # Column may not exist on legacy DBs until schema_guard runs.
            pass

    _step('Detach Settings -> SafeBox', _detach_settings_refs, required=False)

    _step('Detach Employee -> SafeBox', lambda: db.session.query(Employee).update({
        Employee.gold_safe_box_id: None,
        Employee.cash_safe_box_id: None,
    }, synchronize_session=False), required=False)

    _step('Detach AppUser -> Employee', lambda: db.session.query(AppUser).update({
        AppUser.employee_id: None,
    }, synchronize_session=False), required=False)

    # Delete SafeBoxes now (SafeBox.account_id blocks Account deletion)
    _step('Delete SafeBox', lambda: SafeBox.query.delete())

    # Now delete parties + structure
    _step('Delete Customer', lambda: Customer.query.delete())
    _step('Delete Supplier', lambda: Supplier.query.delete())

    _step('Delete Employee', lambda: Employee.query.delete())
    _step('Delete User (non-admin)', lambda: User.query.filter(User.is_admin.is_(False)).delete(synchronize_session=False), required=False)
    _step('Delete AppUser (non-system_admin)', lambda: AppUser.query.filter(func.lower(AppUser.role) != 'system_admin').delete(synchronize_session=False), required=False)

    _step('Delete Branch', lambda: Branch.query.delete())
    _step('Delete Office', lambda: Office.query.delete())

    # 4) Chart of accounts
    _step('Delete AccountingMapping', lambda: AccountingMapping.query.delete())
    _step('Detach Account self-references', lambda: db.session.query(Account).update({
        Account.parent_id: None,
        Account.memo_account_id: None,
    }, synchronize_session=False), required=False)
    _step('Delete Account', lambda: Account.query.delete())

    def _verify_post_wipe_counts() -> None:
        # Ensure all counts used by /system/reset/info are actually cleared.
        remaining = {
            'safe_box_transactions': SafeBoxTransaction.query.count(),
            'system_alerts': SystemAlert.query.count(),
            'audit_logs': AuditLog.query.count(),
            'weight_closing_logs': WeightClosingLog.query.count(),
            'office_reservations': OfficeReservation.query.count(),
            'payroll_entries': Payroll.query.count(),
            'attendance_records': Attendance.query.count(),
            'employee_bonuses': EmployeeBonus.query.count(),
            'bonus_invoice_links': BonusInvoiceLink.query.count(),
            'weight_closing_orders': WeightClosingOrder.query.count(),
            'weight_closing_executions': WeightClosingExecution.query.count(),
            'invoice_weight_settlements': InvoiceWeightSettlement.query.count(),
            'customers': Customer.query.count(),
            'suppliers': Supplier.query.count(),
            'items': Item.query.count(),
            'categories': Category.query.count(),
            'gold_prices': GoldPrice.query.count(),
            'payment_methods': PaymentMethod.query.count(),
            'safe_boxes': SafeBox.query.count(),
            'employees': Employee.query.count(),
            'branches': Branch.query.count(),
            'offices': Office.query.count(),
            'accounting_mappings': AccountingMapping.query.count(),
            'accounts': Account.query.count(),
            'bonus_rules': BonusRule.query.count(),
        }

        not_empty = {k: v for k, v in remaining.items() if int(v or 0) != 0}
        if not_empty:
            raise Exception(f"Post-wipe verification failed; remaining rows: {not_empty}")

    _step('Verify post-wipe counts are zero', _verify_post_wipe_counts)

    try:
        db.session.commit()
    except Exception as e:
        db.session.rollback()
        raise e

def _reset_settings():
    """إعادة تعيين الإعدادات للقيم الافتراضية"""
    try:
        # العيار الرئيسي ليس تفضيلًا يُعاد إلى قيمة افتراضية: تُوزن به كل أرصدة
        # الذهب، فيبقى كما ضبطه المحل (20 أكتوبر 2026؛ كانت تكتب 21 فوقه).
        kept_main_karat = configured_main_karat()

        # حذف الإعدادات الحالية
        Settings.query.delete()
        
        # إنشاء إعدادات جديدة بالقيم الافتراضية
        default_settings = Settings(
            main_karat=kept_main_karat,
            currency_symbol='ريال',
            tax_rate=0.0,
            tax_enabled=False,
            invoice_prefix='INV-',
            decimal_places=3,
            date_format='yyyy-MM-dd',
            default_discount_rate=0.0,
            allow_discount=True,
            show_company_logo=False,
            company_name='مجوهرات خالد',
            company_address='',
            company_phone='',
            company_tax_number=''
        )
        
        db.session.add(default_settings)
        db.session.commit()
        
    except Exception as e:
        db.session.rollback()
        raise e

@system_bp.route('/system/reset/info', methods=['GET'])
@require_permission('system.settings')
def get_reset_info():
    """
    الحصول على معلومات عن البيانات الحالية في النظام
    
    Returns:
    - counts: عدد السجلات في كل جدول
    """
    try:
        from models import AppUser, AuditLog, Branch, SafeBoxTransaction, SystemAlert, WeightClosingLog
        def _dangerous_resets_allowed() -> bool:
            val = os.getenv('ALLOW_DANGEROUS_RESETS')
            return str(val or '').strip().lower() in {'1', 'true', 'yes', 'y', 'on'}

        info = {
            'safety': {
                # The lock is the environment itself: no switch opens a wipe on
                # production (RESET-1). dangerous_resets_allowed concerns restore.
                'production_lock': _is_production_env(),
                'is_production': _is_production_env(),
                'dangerous_resets_allowed': _dangerous_resets_allowed(),
            },
            'transactions': {
                'journal_entries': JournalEntry.query.count(),
                'journal_entry_lines': JournalEntryLine.query.count(),
                'invoices': Invoice.query.count(),
                'invoice_items': InvoiceItem.query.count(),
                'invoice_karat_lines': InvoiceKaratLine.query.count(),
                'invoice_payments': InvoicePayment.query.count(),
                'vouchers': Voucher.query.count(),
                'voucher_lines': VoucherAccountLine.query.count(),
                'employee_bonuses': EmployeeBonus.query.count(),
                'bonus_invoice_links': BonusInvoiceLink.query.count(),
                'payroll_entries': Payroll.query.count(),
                'attendance_records': Attendance.query.count(),
                'office_reservations': OfficeReservation.query.count(),
                'weight_closing_orders': WeightClosingOrder.query.count(),
                'weight_closing_executions': WeightClosingExecution.query.count(),
                'safe_box_transactions': SafeBoxTransaction.query.count(),
                'system_alerts': SystemAlert.query.count(),
                'audit_logs': AuditLog.query.count(),
                'weight_closing_logs': WeightClosingLog.query.count(),
            },
            'customers_suppliers': {
                'customers': Customer.query.count(),
                'suppliers': Supplier.query.count(),
            },
            'master_data': {
                'accounts': Account.query.count(),
                'items': Item.query.count(),
                'gold_prices': GoldPrice.query.count(),
                'payment_methods': PaymentMethod.query.count(),
                'safe_boxes': SafeBox.query.count(),
                'employees': Employee.query.count(),
                'app_users': AppUser.query.count(),
                'users': User.query.count(),
                'branches': Branch.query.count(),
                'offices': Office.query.count(),
                'accounting_mappings': AccountingMapping.query.count(),
                'bonus_rules': BonusRule.query.count(),
            },
            'settings': {
                'has_settings': Settings.query.count() > 0,
            }
        }
        
        return jsonify({
            'status': 'success',
            'data': info
        }), 200
        
    except Exception as e:
        return jsonify({'status': 'error', 'message': str(e)}), 500

@system_bp.route('/system/backup/download', methods=['GET'])
@require_permission('system.settings')
def system_backup_download():
    """Download a system backup as a ZIP file.
    Supports SQLite and PostgreSQL.
    """

    if not (_is_sqlite_database() or _is_postgres_database()):
        return jsonify({
            'status': 'error',
            'message': 'نوع قاعدة البيانات الحالية غير مدعوم للنسخ الاحتياطي من داخل الواجهة.',
            'error': 'not_supported',
            'db': (db.engine.url.get_backend_name() if db.engine else None),
        }), 501

    created_at = datetime.now().strftime('%Y%m%d-%H%M%S')
    filename = f'yasargold-backup-{created_at}.zip'

    with tempfile.TemporaryDirectory(prefix='yasargold-backup-') as tmpdir:
        if _is_postgres_database():
            db_path = os.path.join(tmpdir, 'database.dump')
            try:
                _create_postgres_backup_to_file(db_path)
            except Exception as exc:
                return jsonify({
                    'status': 'error',
                    'message': f'فشل إنشاء نسخة PostgreSQL: {exc}',
                    'error': 'backup_failed',
                }), 500

            meta = {
                'created_at_utc': datetime.utcnow().isoformat() + 'Z',  # UTC, as labelled
                'db_backend': 'postgres',
                'format': 'pg_dump_custom',
            }
            archive_name = 'database.dump'
        else:
            db_path = os.path.join(tmpdir, 'database.sqlite')
            _create_sqlite_backup_to_file(db_path)

            meta = {
                'created_at_utc': datetime.utcnow().isoformat() + 'Z',  # UTC, as labelled
                'db_backend': 'sqlite',
            }
            archive_name = 'database.sqlite'
        meta_path = os.path.join(tmpdir, 'metadata.json')
        with open(meta_path, 'w', encoding='utf-8') as f:
            json.dump(meta, f, ensure_ascii=False, indent=2)

        zip_path = os.path.join(tmpdir, filename)
        with zipfile.ZipFile(zip_path, 'w', compression=zipfile.ZIP_DEFLATED) as zf:
            zf.write(db_path, arcname=archive_name)
            zf.write(meta_path, arcname='metadata.json')
            add_media_to_zip(zf)                     # the photos with the books (ADR-094)

        with open(zip_path, 'rb') as f:
            data = f.read()

    return send_file(
        io.BytesIO(data),
        mimetype='application/zip',
        as_attachment=True,
        download_name=filename,
    )

def _drive_sa_available() -> bool:
    # Minimal check; actual validation happens in the service module.
    if (os.getenv('GOOGLE_DRIVE_BACKUP_FOLDER_ID') or '').strip() == '':
        return False
    if (os.getenv('GOOGLE_DRIVE_SERVICE_ACCOUNT_JSON') or '').strip():
        return True
    if (os.getenv('GOOGLE_DRIVE_SERVICE_ACCOUNT_FILE') or '').strip():
        return True
    return False

def _drive_user_facing_error(exc: Exception) -> str:
    """Return a concise Arabic message for common Google Drive errors.

    In production, googleapiclient HttpError messages can be extremely verbose.
    This helper keeps UI output readable and actionable.
    """

    try:
        # Only import when available.
        from googleapiclient.errors import HttpError  # type: ignore
    except Exception:
        HttpError = None  # type: ignore

    # Best-effort parsing of HttpError JSON payload.
    if HttpError is not None and isinstance(exc, HttpError):
        try:
            raw = getattr(exc, "content", None)
            if isinstance(raw, (bytes, bytearray)):
                raw = raw.decode("utf-8", errors="ignore")
            payload = json.loads(raw) if isinstance(raw, str) and raw.strip() else {}
            err = payload.get("error") if isinstance(payload, dict) else None
            message = (err.get("message") if isinstance(err, dict) else None) or ""
            errors = (err.get("errors") if isinstance(err, dict) else None) or []
            reason = ""
            if isinstance(errors, list) and errors:
                first = errors[0] if isinstance(errors[0], dict) else {}
                reason = (first.get("reason") or "") if isinstance(first, dict) else ""

            # Common production blocker: Service Accounts have no personal Drive quota.
            if reason == "storageQuotaExceeded" or ("Service Accounts do not have storage quota" in message):
                return (
                    "فشل رفع النسخة إلى Google Drive: حساب الخدمة (Service Account) لا يملك سعة تخزين على Google Drive. "
                    "الحلول: استخدم Google Workspace Shared Drive وضمّ الحساب له، أو فعّل Domain-wide Delegation وحدد GOOGLE_DRIVE_IMPERSONATE_USER، "
                    "أو استخدم طريقة OAuth/Rclone (Option D)."
                )

            if message:
                return f"فشل عملية Google Drive: {message}"
        except Exception:
            # Fall through to generic error.
            pass

    # Default fallback.
    return f"فشل عملية Google Drive: {exc}"

@system_bp.route('/system/backup/drive/status', methods=['GET'])
@require_any_permission('system.backup', 'system.settings')
def system_backup_drive_status():
    """Return whether server-side Google Drive backups are configured."""
    return jsonify({
        'enabled': bool(_drive_sa_available()),
        'folder_id_set': bool((os.getenv('GOOGLE_DRIVE_BACKUP_FOLDER_ID') or '').strip()),
        'sa_json_set': bool((os.getenv('GOOGLE_DRIVE_SERVICE_ACCOUNT_JSON') or '').strip()),
        'sa_file_set': bool((os.getenv('GOOGLE_DRIVE_SERVICE_ACCOUNT_FILE') or '').strip()),
    })

@system_bp.route('/system/backup/drive/upload', methods=['POST'])
@require_any_permission('system.backup', 'system.settings')
def system_backup_drive_upload():
    """Create a fresh system backup ZIP on the server and upload it to Google Drive.

    Uses a Google Service Account configured via env vars.
    """
    if not _drive_sa_available():
        return jsonify({
            'status': 'error',
            'error': 'drive_not_configured',
            'message': (
                'Google Drive (Service Account) غير مُعد على السيرفر. '
                'اضبط GOOGLE_DRIVE_BACKUP_FOLDER_ID و GOOGLE_DRIVE_SERVICE_ACCOUNT_FILE/JSON.'
            ),
        }), 400

    if not (_is_sqlite_database() or _is_postgres_database()):
        return jsonify({
            'status': 'error',
            'message': 'نوع قاعدة البيانات الحالية غير مدعوم للنسخ الاحتياطي.',
            'error': 'not_supported',
            'db': (db.engine.url.get_backend_name() if db.engine else None),
        }), 501

    try:
        from google_drive_service_account import upload_bytes
    except Exception as exc:
        return jsonify({
            'status': 'error',
            'error': 'drive_dependency_missing',
            'message': f'تعذر تحميل مكتبات Google Drive على السيرفر: {exc}',
        }), 500

    created_at = datetime.now().strftime('%Y%m%d-%H%M%S')
    filename = f'yasargold-backup-{created_at}.zip'

    with tempfile.TemporaryDirectory(prefix='yasargold-backup-') as tmpdir:
        if _is_postgres_database():
            db_path = os.path.join(tmpdir, 'database.dump')
            try:
                _create_postgres_backup_to_file(db_path)
            except Exception as exc:
                return jsonify({
                    'status': 'error',
                    'message': f'فشل إنشاء نسخة PostgreSQL: {exc}',
                    'error': 'backup_failed',
                }), 500

            meta = {
                'created_at_utc': datetime.utcnow().isoformat() + 'Z',  # UTC, as labelled
                'db_backend': 'postgres',
                'format': 'pg_dump_custom',
            }
            archive_name = 'database.dump'
        else:
            db_path = os.path.join(tmpdir, 'database.sqlite')
            _create_sqlite_backup_to_file(db_path)

            meta = {
                'created_at_utc': datetime.utcnow().isoformat() + 'Z',  # UTC, as labelled
                'db_backend': 'sqlite',
            }
            archive_name = 'database.sqlite'

        meta_path = os.path.join(tmpdir, 'metadata.json')
        with open(meta_path, 'w', encoding='utf-8') as f:
            json.dump(meta, f, ensure_ascii=False, indent=2)

        zip_path = os.path.join(tmpdir, filename)
        with zipfile.ZipFile(zip_path, 'w', compression=zipfile.ZIP_DEFLATED) as zf:
            zf.write(db_path, arcname=archive_name)
            zf.write(meta_path, arcname='metadata.json')
            add_media_to_zip(zf)                     # the photos with the books (ADR-094)

        with open(zip_path, 'rb') as f:
            data = f.read()

    try:
        info = upload_bytes(filename=filename, content=data, mime_type='application/zip')
    except Exception as exc:
        return jsonify({
            'status': 'error',
            'error': 'drive_upload_failed',
            'message': _drive_user_facing_error(exc),
        }), 500

    return jsonify({
        'status': 'success',
        'message': 'تم رفع النسخة إلى Google Drive (Service Account).',
        'file': {
            'id': info.id,
            'name': info.name,
            'mimeType': info.mimeType,
            'createdTime': info.createdTime,
            'size': info.size,
        },
    })

@system_bp.route('/system/backup/drive/list', methods=['GET'])
@require_any_permission('system.backup', 'system.settings')
def system_backup_drive_list():
    if not _drive_sa_available():
        return jsonify({
            'status': 'error',
            'error': 'drive_not_configured',
            'message': 'Google Drive (Service Account) غير مُعد على السيرفر.',
        }), 400

    try:
        from google_drive_service_account import list_backups
        files = list_backups(page_size=int(request.args.get('page_size') or 20))
    except Exception as exc:
        return jsonify({
            'status': 'error',
            'error': 'drive_list_failed',
            'message': _drive_user_facing_error(exc),
        }), 500

    return jsonify({
        'status': 'success',
        'files': [
            {
                'id': f.id,
                'name': f.name,
                'mimeType': f.mimeType,
                'createdTime': f.createdTime,
                'size': f.size,
            }
            for f in files
        ],
    })

@system_bp.route('/system/backup/drive/download/<string:file_id>', methods=['GET'])
@require_any_permission('system.backup', 'system.settings')
def system_backup_drive_download(file_id: str):
    if not _drive_sa_available():
        return jsonify({
            'status': 'error',
            'error': 'drive_not_configured',
            'message': 'Google Drive (Service Account) غير مُعد على السيرفر.',
        }), 400

    try:
        from google_drive_service_account import download_bytes
        data, info = download_bytes(file_id)
    except Exception as exc:
        return jsonify({
            'status': 'error',
            'error': 'drive_download_failed',
            'message': _drive_user_facing_error(exc),
        }), 500

    name = (info.name or f'{file_id}.zip').strip() or f'{file_id}.zip'
    return send_file(
        io.BytesIO(data),
        mimetype=(info.mimeType or 'application/octet-stream'),
        as_attachment=True,
        download_name=name,
    )

@system_bp.route('/system/backup/restore', methods=['POST'])
@require_permission('system.restore')      # the owner's alone: it replaces the whole books (ADR-110 law 7)
def system_backup_restore():
    """Restore a system backup from an uploaded ZIP.

    Safety:
    - Blocked in production unless ALLOW_DANGEROUS_RESETS=true.
    - Requires confirm=RESTORE in form data.
    """

    def _dangerous_actions_allowed() -> bool:
        val = os.getenv('ALLOW_DANGEROUS_RESETS')
        return str(val or '').strip().lower() in {'1', 'true', 'yes', 'y', 'on'}

    if _is_production_env() and not _dangerous_actions_allowed():
        _append_restore_audit(
            event='system_backup_restore_blocked',
            success=False,
            details={
                'reason': 'production_lock',
                'is_production': True,
                'dangerous_resets_allowed': False,
            },
        )
        return jsonify({
            'status': 'error',
            'message': (
                'هذا الإجراء مقفّل على نسخة الإنتاج (Production Lock). '
                'فعّل ALLOW_DANGEROUS_RESETS=true إذا كنت متأكدًا.'
            ),
            'error': 'production_lock',
        }), 403

    confirm = (request.form.get('confirm') or '').strip()
    if confirm != 'RESTORE':
        _append_restore_audit(
            event='system_backup_restore_rejected',
            success=False,
            details={
                'reason': 'invalid_confirm',
                'confirm': confirm,
            },
        )
        return jsonify({
            'status': 'error',
            'message': 'تأكيد غير صحيح. ارسل confirm=RESTORE لتنفيذ الاستعادة.',
        }), 400

    uploaded = request.files.get('file')
    if uploaded is None:
        _append_restore_audit(
            event='system_backup_restore_rejected',
            success=False,
            details={
                'reason': 'missing_file',
            },
        )
        return jsonify({
            'status': 'error',
            'message': 'الملف مطلوب (multipart field name: file)',
        }), 400

    if not _is_sqlite_database():
        if not _is_postgres_database():
            _append_restore_audit(
                event='system_backup_restore_rejected',
                success=False,
                details={
                    'reason': 'not_supported',
                    'db': (db.engine.url.get_backend_name() if db.engine else None),
                },
            )
            return jsonify({
                'status': 'error',
                'message': 'نوع قاعدة البيانات الحالية غير مدعوم للاستعادة من داخل الواجهة.',
                'error': 'not_supported',
            }), 501

    with tempfile.TemporaryDirectory(prefix='yasargold-restore-') as tmpdir:
        zip_path = os.path.join(tmpdir, 'upload.zip')
        uploaded.save(zip_path)

        try:
            with zipfile.ZipFile(zip_path, 'r') as zf:
                if _is_postgres_database():
                    candidates = [
                        'database.dump',
                        'database.backup',
                        'database.sql',
                    ]
                else:
                    candidates = [
                        'database.sqlite',
                        'app.db',
                        'app.sqlite',
                    ]
                member = None
                for c in candidates:
                    if c in zf.namelist():
                        member = c
                        break
                if member is None:
                    return jsonify({
                        'status': 'error',
                        'message': 'لم يتم العثور على ملف قاعدة البيانات داخل ملف النسخة الاحتياطية.',
                        'error': 'invalid_backup',
                    }), 400

                extracted_ext = os.path.splitext(member)[1].lower()
                extracted_path = os.path.join(
                    tmpdir,
                    'restored' + (extracted_ext if extracted_ext else ''),
                )
                with zf.open(member) as src, open(extracted_path, 'wb') as dst:
                    dst.write(src.read())
        except zipfile.BadZipFile:
            _append_restore_audit(
                event='system_backup_restore_failed',
                success=False,
                details={
                    'reason': 'invalid_zip',
                    'filename': getattr(uploaded, 'filename', None),
                },
            )
            return jsonify({
                'status': 'error',
                'message': 'ملف النسخة الاحتياطية غير صالح (ليس ZIP).',
                'error': 'invalid_zip',
            }), 400

        # Mandatory: create a pre-restore snapshot on the server file system.
        try:
            snapshot_path = _create_pre_restore_snapshot_zip()
            _append_restore_audit(
                event='system_backup_restore_snapshot_created',
                success=True,
                details={
                    'snapshot': snapshot_path,
                    'filename': getattr(uploaded, 'filename', None),
                },
            )
        except Exception as exc:
            _append_restore_audit(
                event='system_backup_restore_failed',
                success=False,
                details={
                    'reason': 'snapshot_failed',
                    'error': str(exc),
                    'filename': getattr(uploaded, 'filename', None),
                },
            )
            return jsonify({
                'status': 'error',
                'message': 'تعذر أخذ نسخة طوارئ (Snapshot) قبل الاستعادة. تم إيقاف العملية للحماية.',
                'error': 'snapshot_failed',
            }), 500

        try:
            if _is_postgres_database():
                _restore_postgres_from_backup_file(extracted_path)
            else:
                _restore_sqlite_from_backup_file(extracted_path)
            # the photos come back with the books (ADR-094): what is missing written
            with zipfile.ZipFile(zip_path, 'r') as zf:
                restore_media_from_zip(zf)
        except Exception as exc:
            try:
                db.session.rollback()
            except Exception:
                pass

            _append_restore_audit(
                event='system_backup_restore_failed',
                success=False,
                details={
                    'reason': 'restore_failed',
                    'error': str(exc),
                    'filename': getattr(uploaded, 'filename', None),
                },
            )
            return jsonify({
                'status': 'error',
                'message': f'فشل الاستعادة: {exc}',
                'error': 'restore_failed',
            }), 500

    _append_restore_audit(
        event='system_backup_restore_success',
        success=True,
        details={
            'filename': getattr(uploaded, 'filename', None),
        },
    )

    return jsonify({
        'status': 'success',
        'message': 'تمت الاستعادة بنجاح. قد تحتاج لإعادة تشغيل التطبيق/الخادم لتحديث البيانات.',
    })

@system_bp.route('/statements/qr-sign', methods=['POST'])
@require_permission('print.statements')
@_wrap_api_exceptions('statement_qr_sign_failed', 'Failed to sign statement QR payload')
def sign_statement_qr_payload():
    """Sign a provided QR payload using the server-side secret.

    Request:
      {"signed": { ... }}

    Response:
      {"algo":"HS256","signature":"..."}
    """
    data = request.get_json(silent=True) or {}
    signed = data.get('signed')
    if not isinstance(signed, dict) or not signed:
        return jsonify({'error': 'invalid_payload'}), 400

    sig = _sign_qr_payload(signed)
    if not sig:
        return jsonify({'error': 'qr_signature_disabled'}), 400

    return jsonify({'algo': 'HS256', 'signature': sig})

def _rebuild_all_account_balances() -> dict:
    """Rebuild stored Account balances from journal + voucher lines.

    This is intended as an operational repair tool when DB was migrated/restored
    and stored balances were not backfilled.
    """

    # 1) Reset all balances.
    db.session.query(Account).update({
        Account.balance_cash: 0.0,
        Account.balance_18k: 0.0,
        Account.balance_21k: 0.0,
        Account.balance_22k: 0.0,
        Account.balance_24k: 0.0,
    }, synchronize_session=False)

    # 2) Aggregate journal deltas.
    jl_filters = [
        JournalEntry.is_deleted == False,
        JournalEntryLine.is_deleted == False,
    ]
    if _db_has_column('journal_entry', 'is_posted'):
        jl_filters.append(JournalEntry.is_posted == True)
    if _db_has_column('journal_entry', 'is_draft'):
        jl_filters.append(JournalEntry.is_draft == False)

    journal_rows = (
        db.session.query(
            JournalEntryLine.account_id.label('account_id'),
            (func.coalesce(func.sum(JournalEntryLine.cash_debit), 0.0) - func.coalesce(func.sum(JournalEntryLine.cash_credit), 0.0)).label('cash'),
            (func.coalesce(func.sum(JournalEntryLine.debit_18k), 0.0) - func.coalesce(func.sum(JournalEntryLine.credit_18k), 0.0)).label('b18'),
            (func.coalesce(func.sum(JournalEntryLine.debit_21k), 0.0) - func.coalesce(func.sum(JournalEntryLine.credit_21k), 0.0)).label('b21'),
            (func.coalesce(func.sum(JournalEntryLine.debit_22k), 0.0) - func.coalesce(func.sum(JournalEntryLine.credit_22k), 0.0)).label('b22'),
            (func.coalesce(func.sum(JournalEntryLine.debit_24k), 0.0) - func.coalesce(func.sum(JournalEntryLine.credit_24k), 0.0)).label('b24'),
        )
        .join(JournalEntry)
        .filter(*jl_filters)
        .group_by(JournalEntryLine.account_id)
        .all()
    )

    # Note: deliberately NOT adding VoucherAccountLine amounts here.
    # Approved vouchers already get an automatic journal entry whose lines
    # are counted via journal_rows above, so summing voucher lines too would
    # double-count their cash effect. Keeping balance_cash derived purely
    # from journal lines also keeps it consistent with the account statement
    # (كشف الحساب), which is computed the same way.

    # 3) Apply updates (bulk).
    updates: list[dict] = []
    for r in journal_rows:
        acc_id = int(r.account_id)
        updates.append({
            'id': acc_id,
            'balance_cash': float(r.cash or 0.0),
            'balance_18k': float(r.b18 or 0.0),
            'balance_21k': float(r.b21 or 0.0),
            'balance_22k': float(r.b22 or 0.0),
            'balance_24k': float(r.b24 or 0.0),
        })

    if updates:
        db.session.bulk_update_mappings(Account, updates)

    db.session.commit()

    return {
        'updated_accounts': len(updates),
        'journal_accounts': len(journal_rows),
        'used_is_draft_filter': _db_has_column('journal_entry', 'is_draft'),
    }

@system_bp.route('/system/rebuild-account-balances', methods=['POST'])
@require_permission('system.settings')
def system_rebuild_account_balances():
    """Admin: rebuild stored account balances from transactions."""
    stats = _rebuild_all_account_balances()
    return jsonify({
        'status': 'success',
        'message': 'Rebuilt account balances',
        **stats,
    })

@system_bp.route('/add-bank-info-to-accounts', methods=['POST'])
@require_permission('system.settings')
def add_bank_info_to_accounts():
    """
    إضافة معلومات البنوك إلى الحسابات الموجودة
    """
    try:
        updates = [
            {
                'account_number': '1112.1',
                'bank_name': 'بنك الرياض',
                'account_type': 'bank_account',
                'account_number_external': 'يرجى تحديث رقم الحساب'
            },
            {
                'account_number': '1112.2',
                'bank_name': 'بنك الراجحي',
                'account_type': 'bank_account',
                'account_number_external': 'يرجى تحديث رقم الحساب'
            },
            {
                'account_number': '1112.3',
                'bank_name': 'بنك الراجحي',
                'account_type': 'bank_account',
                'account_number_external': 'يرجى تحديث رقم الحساب'
            },
            {
                'account_number': '1112.4',
                'bank_name': 'STC Pay',
                'account_type': 'digital_wallet',
                'account_number_external': 'يرجى تحديث رقم المحفظة'
            },
            {
                'account_number': '1112.5',
                'bank_name': 'Apple',
                'account_type': 'digital_wallet',
                'account_number_external': 'يرجى تحديث معلومات Apple Pay'
            },
            {
                'account_number': '1115',
                'bank_name': 'تابي (Tabby)',
                'account_type': 'bnpl',
                'account_number_external': 'رقم التاجر: يرجى التحديث'
            },
            {
                'account_number': '1116',
                'bank_name': 'تمارا (Tamara)',
                'account_type': 'bnpl',
                'account_number_external': 'رقم التاجر: يرجى التحديث'
            },
            {
                'account_number': '1111',
                'bank_name': None,
                'account_type': 'cash',
                'account_number_external': None
            },
        ]
        
        updated_accounts = []
        for update_data in updates:
            account = Account.query.filter_by(account_number=update_data['account_number']).first()
            if account:
                account.bank_name = update_data['bank_name']
                account.account_type = update_data['account_type']
                account.account_number_external = update_data['account_number_external']
                updated_accounts.append({
                    'account_number': account.account_number,
                    'name': account.name,
                    'bank_name': account.bank_name,
                    'account_type': account.account_type
                })
        
        db.session.commit()
        
        return jsonify({
            'status': 'success',
            'message': 'تم تحديث معلومات البنوك بنجاح',
            'updated_count': len(updated_accounts),
            'accounts': updated_accounts
        }), 200
        
    except Exception as e:
        db.session.rollback()
        return jsonify({
            'status': 'error',
            'message': str(e)
        }), 500

@system_bp.route('/app-config', methods=['GET'])
@require_permission('vouchers.view')
def get_app_config():
    """Return small configuration payload needed by client screens.

    This endpoint is intentionally lightweight and safe for non-admin users.
    It exposes only the aggregate accounts used by vouchers as a fallback when
    a party (customer/supplier) has no dedicated account linked.
    """
    try:
        from models import Settings, AccountingMapping, Account

        settings = Settings.query.first()

        def _account_payload(account: Account | None):
            if not account:
                return None
            return {
                'account_id': account.id,
                'account_number': account.account_number,
                'name': account.name,
            }

        def _resolve_aggregate(account_type: str):
            # The mapping under operation_type='سندات', or none: no account by number
            # (the customers' fell back on 1100 «النقدية» on production; CHART-002).
            mapping = AccountingMapping.query.filter_by(
                operation_type='سندات',
                account_type=account_type,
                is_active=True,
            ).first()
            return _account_payload(mapping.account) if mapping and mapping.account else None

        customers_agg = _resolve_aggregate('customers')
        suppliers_agg = _resolve_aggregate('suppliers')

        # The groups a screen filters its accounts by -- each a mapped role and the
        # ids under it, so no screen reads an account number (CHART-002 release 5c).
        # An unmapped role is null: the screen says so instead of guessing.
        from accounting.chart_tree import EXPENSES_ROOT, OPERATING_EXPENSES_ROOT, subtree_ids
        from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE, get_account_id_for_mapping

        def _group(role):
            account_id = get_account_id_for_mapping(DEFAULT_MAPPING_OPERATION_TYPE, role)
            account = db.session.get(Account, account_id) if account_id else None
            if account is None:
                return None
            return {**_account_payload(account), 'subtree_ids': sorted(subtree_ids(account.id))}

        account_groups = {name: _group(role) for name, role in (
            ('employee_personal', 'employee_personal_parent'),
            ('employee_salary_payable', 'employee_salary_payable_parent'),
            ('employee_bonus_payable', 'employee_bonus_payable_parent'),
            ('expenses', EXPENSES_ROOT),
            ('operating_expenses', OPERATING_EXPENSES_ROOT))}

        return jsonify({
            'main_karat': configured_main_karat(),   # None until set: a request that needs it is refused
            'currency_symbol': getattr(settings, 'currency_symbol', 'ر.س') if settings else 'ر.س',
            'aggregate_accounts': {
                'customers': customers_agg,
                'suppliers': suppliers_agg,
            },
            'account_groups': account_groups,
        }), 200

    except Exception as e:
        return jsonify({'error': str(e)}), 500

@system_bp.route('/melting-renewal', methods=['POST'])
@require_permission('safe_boxes.transfer')
def create_melting_renewal():
    return _melting_renewal(preview=False)


@system_bp.route('/melting-renewal/preview', methods=['POST'])
@require_permission('safe_boxes.transfer')
def preview_melting_renewal():
    """The operation's entry before it is saved (ت2, as ADR-050 §3 for the
    clearing settlement): the same body through the same code -- the voucher is
    built, its lines read, and all of it rolled back before the answer leaves.
    It refuses as the operation refuses."""
    return _melting_renewal(preview=True)


def _melting_renewal(*, preview: bool):
    """تسجيل عملية تكسير أو تجديد (أو معاينتها).

    Body JSON:
        operation_type : str   — 'melting' | 'renewal'
        from_safe_box_id : int — الخزينة المصدر (للتكسير: خزينة الذهب المعروض)
        to_safe_box_id   : int — الخزينة الوجهة  (للتكسير: صندوق الكسر)
        from_karat       : int — عيار الذهب المكسَّر  (18|21|22|24)
        to_karat         : int — عيار الذهب الناتج   (18|21|22|24)  [اختياري ← يساوي from_karat إن لم يُحدَّد]
        gold_weight      : float — وزن الذهب (جم)
        stones_weight    : float — وزن الفصوص (جم)  [اختياري]
        damage_wage_amount         : float — مبلغ المصنعية التالفة (نقد) [اختياري، تكسير فقط]
                                     حسابه دور «المصنعية التالفة بالتكسير» في الربط المحاسبي (ت2)
        notes            : str — ملاحظات       [اختياري]
        lines            : list — بدل from_karat/to_karat/gold_weight/stones_weight:
                           [{karat, to_karat?, gold_weight, stones_weight?}, ...]
                           سند واحد لكل الأسطر، والمصنعية التالفة مرة واحدة (ADR-050)
    """
    data = request.get_json(silent=True) or {}

    operation_type = (data.get('operation_type') or '').strip().lower()
    if operation_type not in ('melting', 'renewal'):
        return jsonify({'error': 'invalid_operation_type', 'allowed': ['melting', 'renewal']}), 400

    _valid_karats = {18, 21, 22, 24}

    try:
        from_safe_id = int(data['from_safe_box_id'])
        to_safe_id   = int(data['to_safe_box_id'])
    except (KeyError, TypeError, ValueError):
        return jsonify({'error': 'missing_safe_box_ids'}), 400

    # One operation is one voucher (ADR-050): `lines` carries every karat the
    # screen holds, and the operation's damage wage is posted once for all of
    # them. The screen sent one request per line, the wage with each -- three
    # lines posted it three times, and a refused second line left the first
    # posted. A body without `lines` is one line, as before.
    raw_lines = data.get('lines')
    if raw_lines is None:
        raw_lines = [{
            'karat': data.get('from_karat'),
            'to_karat': data.get('to_karat'),
            'gold_weight': data.get('gold_weight'),
            'stones_weight': data.get('stones_weight'),
            'category_id': data.get('category_id'),
        }]
    if not isinstance(raw_lines, list) or not raw_lines:
        return jsonify({'error': 'invalid_lines'}), 400

    op_lines = []
    try:
        for raw in raw_lines:
            karat = int(raw.get('karat'))
            op_lines.append({
                'karat': karat,
                'to_karat': int(raw.get('to_karat') or karat),
                'category_id': raw.get('category_id'),
            })
    except (AttributeError, TypeError, ValueError):
        return jsonify({'error': 'invalid_karat'}), 400

    if any(l['karat'] not in _valid_karats or l['to_karat'] not in _valid_karats for l in op_lines):
        return jsonify({'error': 'invalid_karat', 'allowed': list(_valid_karats)}), 400
    # The karat stays (ت1): the same grams under another karat were gold made
    # or lost from nothing. A karat is corrected by the safes' own correction.
    if any(l['to_karat'] != l['karat'] for l in op_lines):
        return jsonify({'error': 'karat_change_refused',
                        'message': 'التكسير والتجديد لا يغيّران العيار؛ يُصحَّح العيار من شاشة الخزائن «تصحيح العيار»'}), 400

    # What is not gold says its kind (ت6ب, ADR-055's words): counted as gold
    # (today's -- into the showroom's gold, against the weight revenue) or
    # sold by its value (stones: counter to counter, nothing posted; the sale
    # sells them by their value, ت6ج).
    for line, raw in zip(op_lines, raw_lines):
        line['stones_kind'] = raw.get('stones_kind') or 'as_gold'
    if any(l['stones_kind'] not in ('as_gold', 'priced') for l in op_lines):
        return jsonify({'error': 'invalid_stones_kind',
                        'message': 'غير الذهب يُحسب ذهبًا أو يُباع بقيمته'}), 400
    if operation_type == 'melting' and any(l['stones_kind'] == 'priced' for l in op_lines):
        return jsonify({'error': 'priced_stones_melting_not_built',
                        'message': 'تكسير قطعة أحجارها تُباع بقيمتها لم يُبنَ بعد'}), 400

    try:
        for line, raw in zip(op_lines, raw_lines):
            line['gold_weight'] = float(raw.get('gold_weight') or 0)
            line['stones_weight'] = float(raw.get('stones_weight') or 0)
        damage_wage_amount = float(data.get('damage_wage_amount') or data.get('damage_wage_weight') or 0)
    except (TypeError, ValueError):
        return jsonify({'error': 'invalid_weight'}), 400

    if any(l['gold_weight'] <= 0 for l in op_lines):
        return jsonify({'error': 'invalid_gold_weight'}), 400

    from_karat = op_lines[0]['karat']
    to_karat = op_lines[0]['to_karat']
    gold_weight = sum(l['gold_weight'] for l in op_lines)
    stones_weight = sum(l['stones_weight'] for l in op_lines)

    # From 2027's opening a melting's wage is its pools' own, at their average
    # -- the server's, not one written (ADR-096 ت3).
    melting_wage_parts = None
    if operation_type == 'melting' and wages_are_capitalized(live_wage_mode()):
        from services.wage_ledger import melting_wage, wage_pools_on
        if wage_pools_on(datetime.now()):
            damage_wage_amount, melting_wage_parts = melting_wage(
                [(l['karat'], l['category_id'], l['gold_weight']) for l in op_lines])

    # The damaged wage's account is its role's, chosen once in «الربط المحاسبي»
    # (ت2): it was picked from every expense account each time (on the 17 Oct
    # copy two accounts for three meltings), and dropped unsaid without one.
    damage_wage_account_id = None
    if damage_wage_amount > 0 and operation_type == 'melting' and wages_are_capitalized(live_wage_mode()):
        from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE, AccountNotMapped, require_account
        try:
            damage_wage_account_id = require_account(DEFAULT_MAPPING_OPERATION_TYPE, 'melting_damaged_wage')
        except AccountNotMapped:
            return jsonify({'error': 'account_not_mapped', 'role': 'melting_damaged_wage',
                            'message': 'حساب «المصنعية التالفة بالتكسير» غير مربوط: يُضبط في «الربط المحاسبي»، '
                                       'ولا تُقيَّد مصنعية تالفة دونه'}), 400

    # A renewal's stones enter the showroom as gold, against a weight revenue
    # (ت5أ, the owner: «فصوص التجديد تدخل مدين المعروض ودائن إيرادات وزنية»):
    # bought free with the scrap's net gold, sold as gold by the standing weight.
    # And a melting's stones leave the showroom as gold, written off as a
    # weight expense (ت5, the owner: «تُعدم مصروفًا»): the scrap takes the net
    # gold alone -- the mirror of the renewal's.
    stones_expense_account_id = None
    if operation_type == 'melting' and any(l['stones_weight'] > 0 for l in op_lines):
        from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE, AccountNotMapped, require_account
        try:
            stones_expense_account_id = require_account(DEFAULT_MAPPING_OPERATION_TYPE, 'melting_stones_expense')
        except AccountNotMapped:
            return jsonify({'error': 'account_not_mapped', 'role': 'melting_stones_expense',
                            'message': 'حساب «غير الذهب في التكسير» غير مربوط: يُضبط في «الربط المحاسبي»، '
                                       'ولا يُعدم ما ليس ذهبًا (فصوص، حديد…) دونه'}), 400

    stones_revenue_account_id = None
    if operation_type == 'renewal' and any(l['stones_weight'] > 0 and l['stones_kind'] == 'as_gold'
                                           for l in op_lines):
        from accounting.mappings import DEFAULT_MAPPING_OPERATION_TYPE, AccountNotMapped, require_account
        try:
            stones_revenue_account_id = require_account(DEFAULT_MAPPING_OPERATION_TYPE, 'renewal_stones_revenue')
        except AccountNotMapped:
            return jsonify({'error': 'account_not_mapped', 'role': 'renewal_stones_revenue',
                            'message': 'حساب «إيراد غير الذهب في التجديد» غير مربوط: يُضبط في «الربط المحاسبي»، '
                                       'ولا يدخل ما ليس ذهبًا (فصوص، حديد…) المعروضَ دونه'}), 400

    notes = (data.get('notes') or '').strip() or None

    # Validate safe boxes + available balance
    try:
        from_safe = SafeBox.query.filter_by(id=from_safe_id).first()
        to_safe   = SafeBox.query.filter_by(id=to_safe_id).first()
        if not from_safe:
            return jsonify({'error': 'from_safe_not_found'}), 404
        if not to_safe:
            return jsonify({'error': 'to_safe_not_found'}), 404
        if from_safe_id == to_safe_id:
            return jsonify({'error': 'same_safe_box'}), 400
        # Melting and renewal move the shop's own gold: not a party's (ADR-051 §5ب).
        from services.party_gold import transfer_refusal
        refused = transfer_refusal(from_safe, to_safe)
        if refused:
            return jsonify(refused), 400
        # One way each, by the safe's stock location -- not by a name with «كسر»
        # in it (ت1): melting takes the showroom's jewellery to the scrap;
        # renewal brings scrap or a custody's gold to the showroom.
        ways = {'melting': (('showroom',), ('scrap',)), 'renewal': (('scrap', 'custody'), ('showroom',))}
        sources, targets = ways[operation_type]
        if from_safe.stock_location not in sources or to_safe.stock_location not in targets:
            return jsonify({'error': 'operation_direction_refused',
                            'message': ('التكسير من خزينة المعروض إلى خزينة كسر'
                                        if operation_type == 'melting' else
                                        'التجديد من خزينة كسر أو عهدة موظف إلى خزينة المعروض'),
                            'from_stock_location': from_safe.stock_location,
                            'to_stock_location': to_safe.stock_location}), 400

        # Each line says its category (ت3): a melting the category it leaves
        # the showroom from, a renewal the one it joins the showroom in; the
        # other side is its karat's scrap category. Their lines fell «بلا تصنيف».
        from services.categories import scrap_category
        from models import Category
        for n, line in enumerate(op_lines, start=1):
            raw_category = line['category_id']
            if raw_category in (None, '', 0, '0'):
                return jsonify({'error': 'category_required', 'line': n,
                                'message': (f'السطر {n}: اختر تصنيف ما يُكسَّر من المعروض' if operation_type == 'melting'
                                            else f'السطر {n}: اختر التصنيف الذي يدخل به المعروض')}), 400
            try:
                category = db.session.get(Category, int(raw_category))
            except (TypeError, ValueError):
                category = None
            if category is None or category.is_active is False:
                return jsonify({'error': 'category_not_found', 'line': n,
                                'message': f'السطر {n}: التصنيف غير موجود أو موقوف'}), 400
            if str(category.karat or '').strip() != str(line['karat']):
                return jsonify({'error': 'category_karat_mismatch', 'line': n,
                                'message': f'السطر {n}: «{category.name}» عيار {category.karat}، والسطر عيار {line["karat"]}'}), 400
            if category.is_scrap:
                return jsonify({'error': 'category_not_for_this_side', 'line': n,
                                'message': (f'السطر {n}: التكسير يُخرج من تصنيف معروض، لا من «{category.name}»'
                                            if operation_type == 'melting' else
                                            f'السطر {n}: التجديد يُدخل المعروض بتصنيف معروض، لا «{category.name}»')}), 400
            scrap = scrap_category(line['karat'])
            if scrap is None:
                return jsonify({'error': 'scrap_category_missing', 'line': n,
                                'message': f'لا تصنيف كسر لعيار {line["karat"]}: يُضاف في التصنيفات'}), 400
            line['category_id'] = category.id
            line['scrap_category_id'] = scrap.id

        # Gold from the ledger -- the balance the screen shows (BALANCE-001 B2);
        # stones have no ledger weight and stay on the safe-box rows below.
        from services.live_balances import safe_gold_available

        # Per karat, all the operation's lines of it together: two lines of
        # 21k each within the balance may not be within it together.
        asked_by_karat = {}
        for line in op_lines:
            # A melting's stones are the showroom's gold (ت5): weighed with it.
            asked = line['gold_weight'] + (line['stones_weight'] if operation_type == 'melting' else 0.0)
            asked_by_karat[line['karat']] = asked_by_karat.get(line['karat'], 0.0) + asked
        for karat, asked in asked_by_karat.items():
            available = round(safe_gold_available(from_safe, karat), 6)
            if asked > available + 1e-6:
                return jsonify({
                    'error': 'insufficient_balance',
                    'karat': karat,
                    'available': round(available, 3),
                }), 400

        # What is not gold is one field (the owner, 23 Oct 2026: «خانة واحدة لكل
        # ما هو غير ذهب سواء بالتجديد أو التكسير») -- stones, iron, a clasp. A
        # renewal's source gives the stones it holds (its rows' weight, never
        # below nothing); the rest is a part added, not a refusal. It refused
        # anything beyond the source's stones.
        source_stones = {}
        if stones_weight > 0 and operation_type == 'renewal':
            from services.safe_stones import stones_of
            source_stones = {int(k): v for k, v in stones_of(from_safe_id).items() if k != 'total'}
            # Stones sold by their value are the source's stones, by karat (ت6ب).
            priced_by_karat = {}
            for line in op_lines:
                if line['stones_kind'] == 'priced':
                    priced_by_karat[line['karat']] = priced_by_karat.get(line['karat'], 0.0) + line['stones_weight']
            for karat, asked in priced_by_karat.items():
                if asked - source_stones.get(karat, 0.0) > 1e-6:
                    return jsonify({'error': f'insufficient_stones_{karat}k',
                                    'available': round(source_stones.get(karat, 0.0), 3),
                                    'message': f'أحجار عيار {karat} في «{from_safe.name}» '
                                               f'{source_stones.get(karat, 0.0):.3f} جم فقط'}), 400
                source_stones[karat] = source_stones.get(karat, 0.0) - asked

        created_by = getattr(getattr(g, 'current_user', None), 'username', None) or 'system'

    except Exception as pre_err:
        import traceback; traceback.print_exc()
        return jsonify({'error': 'pre_validation_failed', 'message': str(pre_err)}), 500

    try:
        op_label = 'تكسير' if operation_type == 'melting' else 'تجديد'
        voucher_dt     = datetime.now()
        voucher_number = generate_voucher_number('adjustment', voucher_date=voucher_dt)

        desc_parts = [
            f'{op_label}: ' + '، '.join(f"{l['gold_weight']:.3f} جم {l['karat']}k" for l in op_lines),
            f'من: {from_safe.name}',
            f'إلى: {to_safe.name}',
        ]
        if stones_weight > 0:
            desc_parts.append(f'غير الذهب: {stones_weight:.3f} جم')
        if damage_wage_amount > 0 and operation_type == 'melting':
            desc_parts.append(f'مصنعية تالفة: {damage_wage_amount:.2f}')

        voucher = Voucher(
            voucher_number=voucher_number,
            voucher_type='adjustment',
            date=voucher_dt,
            description=' | '.join(desc_parts),
            amount_cash=0.0,
            amount_gold=round(gold_weight, 4),
            reference_type='manual',
            notes=notes,
            created_by=created_by,
            status='pending',
        )
        db.session.add(voucher)
        db.session.flush()

        # قيد ذهبي لكل سطر: دائن خزينة المصدر، مدين خزينة الوجهة
        for line in op_lines:
            for lt, acct_id, karat_val in (
                ('credit', from_safe.account_id, float(line['karat'])),
                ('debit',  to_safe.account_id,   float(line['to_karat'])),
            ):
                db.session.add(VoucherAccountLine(
                    voucher_id=voucher.id,
                    account_id=acct_id,
                    line_type=lt,
                    amount_type='gold',
                    amount=line['gold_weight'],
                    karat=karat_val,
                ))

        # A renewal's stones: debit the showroom by their weight at the line's
        # karat, credit the renewal stones revenue -- a weight account (ت5أ).
        # (ت1 took away their gold lines on «stones asset» / «stones revenue»,
        # which no showroom ever held.) A melting's stones stay stones (ت5).
        if stones_expense_account_id:
            for line in op_lines:
                if line['stones_weight'] <= 0:
                    continue
                for lt, acct_id, what in (('credit', from_safe.account_id, 'غير الذهب يخرج من المعروض ذهبًا'),
                                          ('debit', stones_expense_account_id, 'غير الذهب في التكسير يُعدم')):
                    db.session.add(VoucherAccountLine(
                        voucher_id=voucher.id, account_id=acct_id, line_type=lt, amount_type='gold',
                        amount=line['stones_weight'], karat=float(line['karat']),
                        description=f"{what} ({line['stones_weight']:.3f} جم)"))
        if stones_revenue_account_id:
            for line in op_lines:
                if line['stones_weight'] <= 0 or line['stones_kind'] != 'as_gold':
                    continue
                for lt, acct_id, what in (('debit', to_safe.account_id, 'غير الذهب في التجديد يدخل المعروض ذهبًا'),
                                          ('credit', stones_revenue_account_id, 'إيراد غير الذهب في التجديد')):
                    db.session.add(VoucherAccountLine(
                        voucher_id=voucher.id, account_id=acct_id, line_type=lt, amount_type='gold',
                        amount=line['stones_weight'], karat=float(line['to_karat']),
                        description=f"{what} ({line['stones_weight']:.3f} جم)"))

        # قيد المصنعية التالفة (تكسير فقط):
        # مدين: حساب مصروف المصنعية التالفة (نقد)
        # دائن: حساب مخزون أجور المصنعية
        # Under «expense» the wage was charged at purchase: nothing sits on the
        # wage inventory to write off (ADR-039).
        if damage_wage_account_id:   # a melting's wage, capitalized, on its role's account
            wage_inventory_acc_id = _get_manufacturing_wage_inventory_account_id()
            if not wage_inventory_acc_id:
                raise Exception('حساب مخزون أجور المصنعية غير موجود. يرجى إنشاؤه أولاً.')
            db.session.add(VoucherAccountLine(
                voucher_id=voucher.id,
                account_id=damage_wage_account_id,
                line_type='debit',
                amount_type='cash',
                amount=damage_wage_amount,
                karat=None,
                description='مصروف مصنعية تالفة',
            ))
            db.session.add(VoucherAccountLine(
                voucher_id=voucher.id,
                account_id=wage_inventory_acc_id,
                line_type='credit',
                amount_type='cash',
                amount=damage_wage_amount,
                karat=None,
                description='تخفيض مخزون أجور المصنعية - تكسير',
            ))

        # Born approved, born posted (APPROVED-ENTRY-001): raises if no entry.
        journal_entry = post_entry_of_approved_voucher(voucher, posted_by=created_by)

        voucher.status     = 'approved'
        voucher.approved_at = datetime.now()
        voucher.approved_by = created_by
        voucher.journal_entry_id = journal_entry.id

        # The categories' shares of its stock lines, in this transaction (ت3):
        # refused, nothing is posted (ADR-045 -- the invoice's own rule).
        entry_lines = JournalEntryLine.query.filter_by(journal_entry_id=journal_entry.id).order_by(JournalEntryLine.id).all()
        left_cat = 'category_id' if operation_type == 'melting' else 'scrap_category_id'
        joined_cat = 'scrap_category_id' if operation_type == 'melting' else 'category_id'
        for account_id, which in ((from_safe.account_id, left_cat), (to_safe.account_id, joined_cat)):
            on_account = [l for l in entry_lines if l.account_id == account_id]
            for karat in sorted({l['karat'] for l in op_lines}):
                # In the showroom a renewal's stones are gold, with their line (ت5أ).
                # On the showroom a line's stones are gold, with it: entering by
                # a renewal (ت5أ), leaving by a melting (ت5).
                with_stones = ((stones_revenue_account_id and account_id == to_safe.account_id)
                               or (stones_expense_account_id and account_id == from_safe.account_id))
                parts = [(l[which], None, l['gold_weight']
                          + (l['stones_weight'] if with_stones and l['stones_kind'] == 'as_gold' else 0.0))
                         for l in op_lines if l['karat'] == karat]
                spread(on_account, karat, parts, now=voucher_dt, by=created_by, what=f'{op_label} {voucher_number}')
        # The wage lost with it from its categories' pools, by their grams (ADR-096 ت1).
        from services.wage_ledger import allocate_entry_wages
        allocate_entry_wages(journal_entry, melting_wage_parts or [(int(l['karat']), l[left_cat], None,
                                                                     float(l['gold_weight'])) for l in op_lines],
                             now=voucher_dt, by=created_by, what=f'{op_label} {voucher_number}')

        # stones_weight: معلوماتي فقط — لا يؤثر على رصيد الوزن الذهبي
        _stones_raw = data.get('stones') or {}
        _sf = lambda v: max(0.0, float(v or 0))
        _s18 = _sf(_stones_raw.get('18k'))
        _s21 = _sf(_stones_raw.get('21k'))
        _s22 = _sf(_stones_raw.get('22k'))
        _s24 = _sf(_stones_raw.get('24k'))
        _s_total = _s18 + _s21 + _s22 + _s24
        if _s_total > 0:
            _stones_kw = {
                'stones_weight': round(_s_total, 6),
                'stones_18k': round(_s18, 6),
                'stones_21k': round(_s21, 6),
                'stones_22k': round(_s22, 6),
                'stones_24k': round(_s24, 6),
            }
        elif stones_weight > 0:
            _stones_kw = {'stones_weight': round(stones_weight, 6)}
        else:
            _stones_kw = {}

        for line in op_lines:
            # A body of `lines` carries each line's stones; the one-line body
            # keeps its own (the `stones` map or `stones_weight`).
            if 'lines' in data:
                line_stones_kw = (
                    {'stones_weight': round(line['stones_weight'], 6)} if line['stones_weight'] > 0 else {}
                )
            else:
                line_stones_kw = _stones_kw

            # SafeBoxTransaction: خروج من المصدر (وزن صافي + فصوص معلوماتي)؛
            # وفصوص التكسير ذهبُ المعرض (ت5): تخرج وزنًا لا فصوصًا.
            stones_out_as_gold = line['stones_weight'] if stones_expense_account_id else 0.0
            out_stones_kw = {} if stones_out_as_gold else line_stones_kw
            if operation_type == 'renewal' and out_stones_kw.get('stones_weight'):
                # Priced: its stones, checked above. Counted as gold: the
                # source's stones as far as they go, the rest a part added.
                if line['stones_kind'] == 'priced':
                    given = line['stones_weight']
                else:
                    given = max(0.0, min(out_stones_kw['stones_weight'], source_stones.get(line['karat'], 0.0)))
                    source_stones[line['karat']] = source_stones.get(line['karat'], 0.0) - given
                out_stones_kw = ({'stones_weight': round(given, 6), f"stones_{line['karat']}k": round(given, 6)}
                                 if given > 0 else {})
            db.session.add(SafeBoxTransaction(
                safe_box_id=from_safe_id,
                direction='out',
                ref_type='voucher',
                ref_id=voucher.id,
                voucher_id=voucher.id,
                created_by=created_by,
                notes=f"{op_label} — خروج {line['karat']}k",
                amount_cash=0.0,
                **{f"weight_{line['karat']}k": round(line['gold_weight'] + stones_out_as_gold, 6)},
                **out_stones_kw,
            ))

            # SafeBoxTransaction: دخول إلى الوجهة (وزن صافي + فصوص معلوماتي)؛
            # وفصوص التجديد ذهبٌ في المعرض (ت5أ): تدخل وزنًا لا فصوصًا.
            stones_as_gold = (line['stones_weight']
                              if stones_revenue_account_id and line['stones_kind'] == 'as_gold' else 0.0)
            # Sold by their value, they join the showroom's counter (ت6ب).
            if line['stones_kind'] == 'priced' and line['stones_weight'] > 0:
                line_stones_kw = {'stones_weight': round(line['stones_weight'], 6),
                                  f"stones_{line['to_karat']}k": round(line['stones_weight'], 6)}
            db.session.add(SafeBoxTransaction(
                safe_box_id=to_safe_id,
                direction='in',
                ref_type='voucher',
                ref_id=voucher.id,
                voucher_id=voucher.id,
                created_by=created_by,
                notes=f"{op_label} — دخول {line['to_karat']}k",
                amount_cash=0.0,
                **{f"weight_{line['to_karat']}k": round(line['gold_weight'] + stones_as_gold, 6)},
                # The scrap takes a melting's net gold alone; its stones were written off (ت5).
                **({} if (stones_as_gold or stones_expense_account_id) else line_stones_kw),
            ))

        if preview:
            return _melting_preview_of(voucher)
        db.session.commit()

        resp = {
            'message': f'تم تسجيل عملية {op_label} بنجاح',
            'voucher': voucher.to_dict(),
            'operation': {
                'type': operation_type,
                'from_safe': from_safe.name,
                'to_safe': to_safe.name,
                'from_karat': from_karat,
                'to_karat': to_karat,
                'gold_weight': round(gold_weight, 3),
                'stones_weight': round(stones_weight, 3),
                'damage_wage_amount': round(damage_wage_amount, 2),
                'lines': [
                    {
                        'karat': l['karat'],
                        'to_karat': l['to_karat'],
                        'gold_weight': round(l['gold_weight'], 3),
                        'stones_weight': round(l['stones_weight'], 3),
                    }
                    for l in op_lines
                ],
            },
        }
        return jsonify(resp), 201

    except StockAllocationError as refused:
        # The categories' shares refused by their law (ت3): nothing is posted.
        db.session.rollback()
        return jsonify({'error': 'stock_allocation_refused', 'message': str(refused)}), 400
    except Exception as e:
        db.session.rollback()
        import traceback; traceback.print_exc()
        return jsonify({'error': 'melting_renewal_failed', 'message': str(e)}), 500


def _melting_preview_of(voucher):
    """The lines of the voucher just built in this request, then nothing of it
    kept: the session is rolled back before the answer leaves (ت2)."""
    try:
        rows = (db.session.query(VoucherAccountLine, Account)
                .join(Account, Account.id == VoucherAccountLine.account_id)
                .filter(VoucherAccountLine.voucher_id == voucher.id)
                .order_by(VoucherAccountLine.id.asc()).all())
        lines = [{
            'account_id': account.id,
            'account_number': account.account_number,
            'account_name': account.name,
            'side': line.line_type,
            'amount_type': line.amount_type,
            'amount': round(float(line.amount or 0.0), 3),
            'karat': line.karat,
            'description': line.description,
        } for line, account in rows]
    finally:
        db.session.rollback()
        db.session.info.pop('_voucher_number_seq_cache', None)
    return jsonify({'preview': True, 'lines': lines}), 200
