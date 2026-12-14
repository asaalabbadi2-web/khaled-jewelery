import sys
import os
import warnings
from datetime import datetime

# Silence a common macOS dev warning when Python is compiled against LibreSSL.
# This warning is noisy but not actionable for local development.
warnings.filterwarnings(
	"ignore",
	message=r"urllib3 v2 only supports OpenSSL 1\.1\.1\+.*LibreSSL.*",
)
# Load environment variables from project root if available (optional).
try:
	from dotenv import load_dotenv
	_backend_dir = os.path.abspath(os.path.dirname(__file__))
	_repo_root = os.path.abspath(os.path.join(_backend_dir, '..'))
	# Support both layouts:
	# - repo root:   <repo>/.env
	# - backend dir: <repo>/backend/.env
	#
	# IMPORTANT: Only load .env.production when the environment is explicitly
	# production. This prevents dev machines from being “locked” just because
	# .env.production exists in the repo.
	load_dotenv(os.path.join(_repo_root, '.env'), override=False)
	load_dotenv(os.path.join(_backend_dir, '.env'), override=False)

	# Before sys.path is set, so core/environment.py cannot be imported yet;
	# the same names, in the same order (its _NAMES).
	_env = (
		(os.getenv('YASAR_ENV') or '').strip().lower()
		or (os.getenv('APP_ENV') or '').strip().lower()
		or (os.getenv('ENV') or '').strip().lower()
		or (os.getenv('FLASK_ENV') or '').strip().lower()
		or (os.getenv('PYTHON_ENV') or '').strip().lower()
	)
	if _env in ('prod', 'production'):
		load_dotenv(os.path.join(_repo_root, '.env.production'), override=False)
		load_dotenv(os.path.join(_backend_dir, '.env.production'), override=False)
except Exception:
	pass
# Ensure the backend package directory is importable as top-level for legacy
# imports like `from models import ...` and `from config import ...`.
sys.path.insert(0, os.path.abspath(os.path.dirname(__file__)))
# Also keep project root available for any scripts that rely on it.
sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), '..')))

# Flask app setup, database connection, and register routes

# Flask app setup with PostgreSQL, db init, register routes, create tables, run debug
try:
	from flask import Flask, jsonify, url_for
	from models import db
	from pricing.gold_price_service import MainKaratNotSet
	from period_lock_guard import PeriodClosed, answered_readably as _period_lock_answered_readably
	from parent_account_guard import GroupAccountPosted, answered_readably as _group_guard_answered_readably
	from wage_allocation_guard import answered_readably as _wage_guard_answered_readably
	from pricing.karat_service import LineKaratMissing
	from services.gold_cost_postings import GoldCostRefused
	from routes import api
	from routes import public_api
	from routes.pricing import pricing_bp
	from routes.customers import customers_bp
	from routes.suppliers import suppliers_bp
	from routes.supplier_settlement_adjustments import supplier_settlement_adjustments_bp
	from routes.reconciliation_findings import reconciliation_findings_bp
	from routes.accounts import accounts_bp
	from routes.invoices import invoices_bp
	from routes.employees import employees_bp
	from routes.reports import reports_bp
	from routes.sales_race import sales_race_bp
	from routes.admin_dashboard import admin_dashboard_bp
	from routes.catalog import catalog_bp
	from routes.safe_boxes import safe_boxes_bp
	from routes.journals import journals_bp
	from routes.vouchers import vouchers_bp
	from routes.clearing import clearing_bp
	from routes.gold_advances import gold_advances_bp
	from routes.office_reservations import office_reservations_bp
	from routes.invoice_corrections import invoice_corrections_bp
	from routes.admin import admin_bp
	from routes.system import system_bp
	from routes.vat_returns import vat_returns_bp
	from routes.period_lock import period_lock_bp
	from routes.period_expenses import period_expenses_bp
	from services.period_expense import PeriodExpenseRefused
except ImportError as exc:
	import traceback as _tb
	print(
		"\n[STARTUP ERROR] ImportError during backend initialisation:\n"
		+ _tb.format_exc()
		+ "\nMissing backend dependencies. Run the backend using the venv:\n"
		"  cd backend && ./venv/bin/python app.py\n"
		"(or activate the venv first: source backend/venv/bin/activate)",
		file=sys.stderr,
		flush=True,
	)
	raise SystemExit(1) from exc

_log_startup_imports = os.getenv('LOG_STARTUP_IMPORTS', '0') in ('1', 'true', 'True')
if _log_startup_imports:
	print("DEBUG: Imported api blueprint from routes")
from payment_methods_routes import payment_methods_api, ensure_default_payment_types  # 🆕 استيراد payment methods routes
if _log_startup_imports:
	print("DEBUG: Imported payment_methods_api blueprint")
from offices_routes import offices_bp  # 🆕 استيراد offices routes
if _log_startup_imports:
	print("DEBUG: Imported offices_bp blueprint")
from branches_routes import branches_bp  # 🆕 استيراد branches routes
if _log_startup_imports:
	print("DEBUG: Imported branches_bp blueprint")
from posting_routes import posting_bp  # 🆕 استيراد posting routes
if _log_startup_imports:
	print("DEBUG: Imported posting_bp blueprint")
from auth_routes import auth_bp  # 🆕 استيراد auth routes
if _log_startup_imports:
	print("DEBUG: Imported auth_bp blueprint")
from permissions_routes import permissions_bp  # 🆕 استيراد permissions routes
if _log_startup_imports:
	print("DEBUG: Imported permissions_bp blueprint")
from setup_routes import setup_bp  # 🆕 Setup wizard routes
if _log_startup_imports:
	print("DEBUG: Imported setup_bp blueprint")
from inventory_routes import inventory_bp  # Inventory Engine API
from opening_routes import opening_bp  # a new year's opening figures (ADR-044, TR-2)
from internal_routes import internal_bp   # ERP Sync internal API (machine-to-machine only)
if _log_startup_imports:
	print("DEBUG: Imported inventory_bp blueprint")
bonus_bp = None
try:
	from bonus_routes import bonus_bp  # 🆕 استيراد bonus routes
	if _log_startup_imports:
		print("DEBUG: Imported bonus_bp blueprint")
except ImportError as exc:
	# Bonus routes are optional; avoid noisy warnings on every startup.
	if _log_startup_imports:
		print(f"[WARNING] Bonus routes disabled: {exc}")
from schema_guard import (
	ensure_profit_weight_columns,
	ensure_invoice_item_scrap_columns,
	ensure_settings_columns,
	ensure_voucher_print_columns,
	ensure_journal_entry_columns,
	ensure_app_user_security_columns,
	ensure_auth_security_columns,
	ensure_weight_closing_columns,
	ensure_invoice_tax_columns,
	ensure_invoice_barter_columns,
	ensure_invoice_branch_columns,
	ensure_invoice_employee_columns,
	ensure_employee_gold_safe_columns,
	ensure_employee_cash_safe_columns,
	ensure_app_user_photo_column,
	ensure_employee_photo_column,
	ensure_employee_goal_columns,
	ensure_journal_line_dimension_columns,
	ensure_supplier_columns,
	ensure_payment_method_columns,
	ensure_account_columns,
	ensure_safe_box_transaction_stones_columns,
	ensure_goal_achievement_columns,
	ensure_employee_bonus_audit_columns,
	ensure_unique_reservation_invoice_index,
	ensure_category_wage_column,
	ensure_invoice_gold24k_columns,
	ensure_invoice_karat_diff_columns,
	ensure_dashboard_performance_indexes,
	ensure_account_memo_pair_constraints,
	ensure_all_model_columns,
	ensure_invoice_online_sale_columns,
)

import os
from flask_cors import CORS
app = Flask(__name__)
# Flask secret key (used by some Flask features). Keep separate from JWT secret.
app.config['SECRET_KEY'] = (os.getenv('FLASK_SECRET_KEY') or os.getenv('SECRET_KEY') or 'yasar-gold-dev-flask-secret').strip()

# Swagger UI — available at /apidocs (local/dev only; no auth bypass)
app.config['SWAGGER'] = {
    'title': 'YasarGold ERP API',
    'uiversion': 3,
    'openapi': '3.0.3',
}
from flasgger import Swagger as _Swagger
_swagger = _Swagger(app, template={
    'info': {'title': 'YasarGold ERP API', 'version': '1.0'},
    'servers': [{'url': '/'}],
})


def _normalize_database_url(raw: str) -> str:
	"""Normalize DATABASE_URL to avoid surprises with Flask's instance/ path.

	Flask-SQLAlchemy resolves relative SQLite paths under the app's `instance/`
	directory. Historically this project uses `backend/app.db`, so we normalize
	common relative SQLite URLs (e.g. sqlite:///app.db) to point to backend/app.db.
	"""
	value = (raw or '').strip()
	if not value:
		return value
	if value.startswith('sqlite:///') and not value.startswith('sqlite:////'):
		sqlite_path = value[len('sqlite:///'):]
		# Absolute paths are already fine (they end up as sqlite:////abs/path)
		# Only normalize the simplest relative filename (e.g. "app.db").
		# If the value includes path separators (e.g. "../app.db"), respect it.
		if (
			sqlite_path
			and not sqlite_path.startswith('/')
			and '/' not in sqlite_path
			and '\\' not in sqlite_path
		):
			backend_dir = os.path.dirname(os.path.abspath(__file__))
			abs_path = os.path.abspath(os.path.join(backend_dir, sqlite_path))
			return f"sqlite:///{abs_path}"
	return value


# Configure DB connection
_default_db = f"sqlite:///{os.path.join(os.path.dirname(os.path.abspath(__file__)), 'app.db')}"
app.config['SQLALCHEMY_DATABASE_URI'] = _normalize_database_url(os.getenv('DATABASE_URL', _default_db))
app.config['SQLALCHEMY_TRACK_MODIFICATIONS'] = False


def _env_str(name: str, default: str = '') -> str:
	value = os.getenv(name)
	if value is None:
		return default
	return str(value)


def _is_production() -> bool:
	# The one answer (core/environment.py).
	from core.environment import is_production
	return is_production()


def _parse_cors_origins(raw: str):
	# Comma-separated list. Examples:
	# - "http://example.com,https://example.com"
	# - "*" (dev only)
	value = (raw or '').strip()
	if not value:
		return []
	if value == '*':
		return '*'
	return [o.strip() for o in value.split(',') if o.strip()]


def _default_local_cors_origins():
	# Allow common local dev origins (Flutter web, etc.)
	# Use regex so any port is accepted.
	return [
		r"^https?://(localhost|127\\.0\\.0\\.1)(:\\d+)?$",
	]


# CORS policy:
# - Use CORS_ORIGINS to explicitly allow origins (comma-separated), or "*" for dev.
# - If unset, allow localhost by default so Flutter web can call the API.
_cors_origins_raw = _env_str('CORS_ORIGINS', '').strip()
_cors_origins = _parse_cors_origins(_cors_origins_raw)
if _cors_origins == '*':
	# Wildcard cannot be combined with credentials.
	CORS(app, resources={r"/api/.*": {"origins": "*"}})
elif _cors_origins:
	CORS(app, resources={r"/api/.*": {"origins": _cors_origins}}, supports_credentials=True)
else:
	# Dev-friendly default: allow cross-origin requests.
	# (Flutter web runs on a different origin/port like http://localhost:8080)
	CORS(app)

db.init_app(app)


def _compute_backend_build() -> str:
	"""Best-effort build identifier for troubleshooting deployments.

	Prefer explicit env vars; fall back to git (if available); otherwise 'unknown'.
	"""
	build = (os.getenv('APP_BUILD') or os.getenv('BACKEND_BUILD') or os.getenv('GIT_SHA') or '').strip()
	if build:
		return build
	try:
		# Don't fail app startup if git isn't available in production.
		import subprocess
		out = subprocess.check_output(
			['git', 'rev-parse', '--short', 'HEAD'],
			stderr=subprocess.DEVNULL,
			cwd=os.path.dirname(__file__),
			timeout=0.5,
		)
		sha = out.decode('utf-8').strip()
		return sha or 'unknown'
	except Exception:
		return 'unknown'


_BACKEND_BUILD = _compute_backend_build()
_BACKEND_STARTED_AT = datetime.now().isoformat(timespec='seconds') + 'Z'


@app.errorhandler(LineKaratMissing)
def _line_karat_missing(exc):
	"""A gold line with no valid karat: refused, never posted on an assumed 21."""
	db.session.rollback()
	return jsonify({'error': 'line_karat_missing', 'message': str(exc)}), 400


@app.errorhandler(GoldCostRefused)
def _gold_cost_refused(exc):
	"""The gold's cost refuses a posting (ADR-042 phase 3), saying why."""
	db.session.rollback()
	return jsonify({'error': exc.code, 'message': exc.message}), 400


@app.errorhandler(PeriodExpenseRefused)
def _period_expense_refused(exc):
	"""A payment on a period expense refused by name (ADR-090): overpaid, or
	its two accounts not mapped -- saying why."""
	db.session.rollback()
	return jsonify({'error': exc.code, 'message': exc.message}), 400


@app.errorhandler(GroupAccountPosted)
def _group_account_posted(exc):
	"""A posting on an account with accounts under it (the owner, 18 Nov 2026):
	refused, saying to post on one of them."""
	db.session.rollback()
	return jsonify({'error': exc.code, 'message': exc.message}), 400


@app.after_request
def _group_account_posted_readably(response):
	"""Whatever a route made of a refusal by the group guard (a 500 from a broad
	except, a rolled-back session), the request answers 400 group_account_posted
	with the refusal's words (the owner, 18 Nov 2026)."""
	return _group_guard_answered_readably(response, logger=app.logger)


@app.after_request
def _wage_not_allocated_readably(response):
	"""A commit refused by the wages' guard (ADR-096 ت1) answers 400
	wage_not_allocated with the refusal's words, whatever the route made of it."""
	return _wage_guard_answered_readably(response, logger=app.logger)


@app.errorhandler(PeriodClosed)
def _period_closed(exc):
	"""A write into a closed month (ADR-090 law 9): refused, saying where it
	may go -- the first open month, or an authorised move of the lock."""
	db.session.rollback()
	return jsonify({'error': exc.code, 'message': exc.message}), 409


@app.after_request
def _period_closed_readably(response):
	"""Whatever a route made of a refusal by the period lock (a 500 from a
	broad except, a 400 with its text), the request answers 409 period_closed
	with the refusal's words (ADR-090 law 9)."""
	return _period_lock_answered_readably(response, logger=app.logger)


@app.errorhandler(MainKaratNotSet)
def _main_karat_not_set(exc):
	"""No main karat in the settings: the request is refused, saying where it
	is set (the owner, 20 Oct 2026) -- never weighed on a guessed 21."""
	db.session.rollback()
	return jsonify({'error': 'main_karat_not_set', 'message': str(exc)}), 409


@app.after_request
def _ensure_cors_headers(response):
	"""Ensure CORS headers exist for Flutter web (dev usage).

	Some environments may have strict/odd CORS settings; this keeps `/api/*`
	callable from a browser origin (e.g. http://localhost:8080).
	"""
	# Debug marker (safe to keep; helps verify proxy/browser issues)
	response.headers.setdefault('X-Backend-AfterRequest', '1')
	response.headers.setdefault('X-Backend-Build', _BACKEND_BUILD)
	response.headers.setdefault('X-Backend-Started-At', _BACKEND_STARTED_AT)
	try:
		from flask import request
		origin = request.headers.get('Origin')
		path = request.path or ''
		if origin and path.startswith('/api/'):
			response.headers.setdefault('Access-Control-Allow-Origin', origin)
			# Ensure caches don't mix origins.
			response.headers.setdefault('Vary', 'Origin')
			response.headers.setdefault(
				'Access-Control-Allow-Headers',
				'Authorization, Content-Type, Accept',
			)
			response.headers.setdefault(
				'Access-Control-Allow-Methods',
				'GET, POST, PUT, PATCH, DELETE, OPTIONS',
			)
	except Exception:
		pass
	return response

# A closed year's archive writes nothing (ADR-044 phase 2): services/fiscal_year.
@app.before_request
def refuse_writes_in_the_archive():
	from flask import request
	from services.fiscal_year import archive_refusal
	said = archive_refusal(request.method, request.path)
	if said:
		return jsonify({'error': 'archive_read_only', 'message': said}), 403


# 🔓 تعطيل Authentication مؤقتاً لتطوير Flutter (اختياري)
@app.before_request
def bypass_auth_for_development():
	"""تعطيل اختياري للـ authentication في وضع التطوير.

	مهم: هذا يدمّر دقة posted_by وبالتالي حساب المكافآت.
	لذلك أصبح Opt-in عبر env: BYPASS_AUTH_FOR_DEVELOPMENT=1
	ويعمل فقط عند غياب Authorization header.
	"""
	from flask import request, g
	from models import User

	bypass_enabled = os.getenv('BYPASS_AUTH_FOR_DEVELOPMENT', '0') in ('1', 'true', 'True')
	if not bypass_enabled:
		return

	# Defence in depth: the boot guard below already refuses to start a
	# production process with the bypass on, but never apply it in production
	# even if that guard is somehow circumvented.
	if _is_production():
		return

	if not request.path.startswith('/api/'):
		return

	# لا تتدخل في مسارات تسجيل الدخول/الفحص
	if request.path in ('/api/auth/login', '/api/auth/check-setup'):
		return

	# إذا كان هناك توكن، اتركه يُحدد المستخدم الحقيقي
	if request.headers.get('Authorization'):
		return

	admin = User.query.filter_by(username='admin').first()
	if admin:
		g.current_user = admin


def _assert_auth_bypass_not_in_production() -> None:
	"""Refuse to boot a production process with authentication disabled.

	BYPASS_AUTH_FOR_DEVELOPMENT serves any /api/ request that carries no
	Authorization header as `admin`, which defeats authentication and every
	permission check built on top of it. In development that is a deliberate
	convenience; in production it is a total authorization bypass.

	Failing at boot is the same fail-closed choice the platform makes for
	financial adapters: a refused start is immediately visible, whereas a
	silently unauthenticated API is invisible until it is abused.
	"""
	bypass_enabled = os.getenv('BYPASS_AUTH_FOR_DEVELOPMENT', '0') in ('1', 'true', 'True')
	if bypass_enabled and _is_production():
		raise RuntimeError(
			'BYPASS_AUTH_FOR_DEVELOPMENT=1 is set while running in production '
			f"(YASAR_ENV/FLASK_ENV={_env_str('YASAR_ENV', '') or _env_str('FLASK_ENV', '')!r}). "
			'This serves unauthenticated /api/ requests as admin and disables every '
			'permission check. Unset BYPASS_AUTH_FOR_DEVELOPMENT (or set it to 0) '
			'in the production environment before starting the application.'
		)


_assert_auth_bypass_not_in_production()

# Deny by default: every /api request needs a session unless its route is listed
# as public in api_auth_guard.py. Registered AFTER the development bypass above,
# so a bypassed request already carries its user when the guard runs.
import api_auth_guard
api_auth_guard.install(app)

with app.app_context():
	ensure_profit_weight_columns(db.engine)
	ensure_invoice_item_scrap_columns(db.engine)
	ensure_settings_columns(db.engine)
	ensure_voucher_print_columns(db.engine)
	ensure_journal_entry_columns(db.engine)
	ensure_app_user_security_columns(db.engine)
	ensure_auth_security_columns(db.engine)
	ensure_weight_closing_columns(db.engine)
	ensure_invoice_tax_columns(db.engine)
	ensure_invoice_barter_columns(db.engine)
	ensure_invoice_branch_columns(db.engine)
	ensure_invoice_employee_columns(db.engine)
	ensure_employee_gold_safe_columns(db.engine)
	ensure_employee_cash_safe_columns(db.engine)
	ensure_app_user_photo_column(db.engine)
	ensure_employee_photo_column(db.engine)
	ensure_employee_goal_columns(db.engine)
	ensure_journal_line_dimension_columns(db.engine)
	ensure_supplier_columns(db.engine)
	ensure_payment_method_columns(db.engine)
	ensure_account_columns(db.engine)
	ensure_safe_box_transaction_stones_columns(db.engine)
	ensure_goal_achievement_columns(db.engine)
	ensure_employee_bonus_audit_columns(db.engine)
	ensure_unique_reservation_invoice_index(db.engine)
	ensure_category_wage_column(db.engine)
	ensure_invoice_gold24k_columns(db.engine)
	ensure_invoice_karat_diff_columns(db.engine)
	ensure_dashboard_performance_indexes(db.engine)
	ensure_account_memo_pair_constraints(db.engine)
	ensure_invoice_online_sale_columns(db.engine)
# ⚠️ ترتيب التسجيل مهم: auth_bp يجب أن يُسجل قبل api لأن auth_bp.login له أولوية
app.register_blueprint(auth_bp, url_prefix='/api')  # 🆕 تسجيل auth & permissions routes (أولاً!)
app.register_blueprint(permissions_bp, url_prefix='/api')  # 🆕 تسجيل permissions routes
app.register_blueprint(setup_bp, url_prefix='/api')  # 🆕 تسجيل setup wizard routes
app.register_blueprint(posting_bp, url_prefix='/api')  # 🆕 تسجيل posting routes
app.register_blueprint(payment_methods_api, url_prefix='/api')  # 🆕 تسجيل payment methods routes
if bonus_bp:
	app.register_blueprint(bonus_bp, url_prefix='/api')  # 🆕 تسجيل bonus routes
app.register_blueprint(offices_bp)  # 🆕 تسجيل offices routes (has its own prefix /api/offices)
app.register_blueprint(branches_bp)  # 🆕 تسجيل branches routes (has its own prefix /api/branches)
app.register_blueprint(public_api, url_prefix='/api')  # 🆕 Public (unauthenticated) API
app.register_blueprint(inventory_bp)               # Inventory Engine (/api/inventory/*)
app.register_blueprint(opening_bp)                 # Opening figures (/api/opening/*)
app.register_blueprint(pricing_bp, url_prefix='/api')    # Pricing domain (gold price + costing)
app.register_blueprint(customers_bp, url_prefix='/api')  # Customers domain
app.register_blueprint(suppliers_bp, url_prefix='/api')  # Suppliers domain
app.register_blueprint(supplier_settlement_adjustments_bp, url_prefix='/api')  # SAD (ADR-025)
app.register_blueprint(reconciliation_findings_bp, url_prefix='/api')  # books invariants (ADR-030)
app.register_blueprint(accounts_bp, url_prefix='/api')   # Accounts domain
app.register_blueprint(invoices_bp, url_prefix='/api')   # Invoices domain
app.register_blueprint(employees_bp, url_prefix='/api')  # Employees domain
app.register_blueprint(reports_bp, url_prefix='/api')    # Reports domain
app.register_blueprint(sales_race_bp, url_prefix='/api')  # the sales race's settings, the home leaderboard
app.register_blueprint(admin_dashboard_bp, url_prefix='/api')  # the manager's dashboard
app.register_blueprint(catalog_bp, url_prefix='/api')    # Catalog domain (items, categories)
app.register_blueprint(safe_boxes_bp, url_prefix='/api') # Safe-boxes domain
app.register_blueprint(journals_bp, url_prefix='/api')  # Journal-entries domain
app.register_blueprint(vouchers_bp, url_prefix='/api')  # Vouchers domain
app.register_blueprint(clearing_bp, url_prefix='/api')  # Clearing & weight-closing domain
app.register_blueprint(gold_advances_bp, url_prefix='/api')  # Gold Advance & Allocation domain (Phase 15C)
app.register_blueprint(office_reservations_bp, url_prefix='/api')  # Office reservations domain
app.register_blueprint(invoice_corrections_bp, url_prefix='/api')  # «تصحيح فاتورة» (ت-1)
from routes.purchase_receipts import purchase_receipts_bp
app.register_blueprint(purchase_receipts_bp, url_prefix='/api')  # الاستلام قبل الفاتورة (ADR-087 R2)
from routes.pieces import pieces_bp
app.register_blueprint(pieces_bp, url_prefix='/api')  # محطة ترميز القطع (ADR-087 R3.4)
from routes.stands import stands_bp
app.register_blueprint(stands_bp, url_prefix='/api')  # ستاندات التصنيف الوزني (ADR-114)
from routes.piece_scans import piece_scans_bp
app.register_blueprint(piece_scans_bp, url_prefix='/api')  # الجرد بالمسح (ADR-085 ت2)
from routes.size_systems import size_systems_bp
app.register_blueprint(size_systems_bp, url_prefix='/api')  # أنظمة المقاسات (ADR-093 M0)
from routes.piece_models import piece_models_bp
app.register_blueprint(piece_models_bp, url_prefix='/api')  # الموديلات (ADR-093 M1)
from routes.attachments import attachments_bp
app.register_blueprint(attachments_bp, url_prefix='/api')  # المرفقات: صور شراء الكسر (ADR-094)
from routes.app_release import app_release_bp
app.register_blueprint(app_release_bp, url_prefix='/api')  # نسخ تطبيق القارئ (ADR-112 م4ب)
app.register_blueprint(admin_bp, url_prefix='/api')     # Admin & temp-pdf domain
app.register_blueprint(system_bp, url_prefix='/api')    # System domain (debug, settings, reset, backup)
app.register_blueprint(vat_returns_bp, url_prefix='/api')  # VAT returns (ADR-043 rule 5)
app.register_blueprint(period_lock_bp, url_prefix='/api')  # the period lock (ADR-090 law 9)
app.register_blueprint(period_expenses_bp, url_prefix='/api')  # period expenses (ADR-090)
app.register_blueprint(internal_bp)             # ERP Sync internal API (/api/internal/*)
app.register_blueprint(api, url_prefix='/api')  # ✅ API الرئيسي (أخيراً)

from auth_decorators import require_permission  # noqa: E402


@app.route("/routes")
@require_permission('system.settings')   # the map of every route (SEC-008)
def list_routes():
	# Disable route listing in production unless explicitly enabled.
	if _is_production() and os.getenv('ENABLE_ROUTE_LISTING', '0') not in ('1', 'true', 'True'):
		from flask import jsonify
		return jsonify({'error': 'Not Found'}), 404
	output = []
	for rule in app.url_map.iter_rules():
		methods = ','.join(rule.methods)
		line = "{:50s} {:20s} {}".format(rule.endpoint, methods, rule.rule)
		output.append(line)
	return "<br>".join(sorted(output))


@app.get('/health')
def healthcheck():
	from flask import jsonify
	return jsonify({'status': 'ok', 'env': os.getenv('YASAR_ENV', '')}), 200


@app.get('/ready')
def readinesscheck():
	from flask import jsonify
	try:
		with db.engine.connect() as conn:
			conn.exec_driver_sql('SELECT 1')
		return jsonify({'status': 'ready'}), 200
	except Exception as exc:
		return jsonify({'status': 'not_ready', 'error': str(exc)}), 503

def create_tables():
	with app.app_context():
		db.create_all()
		ensure_all_model_columns(db.engine, db.metadata)
		ensure_profit_weight_columns(db.engine)
		ensure_invoice_item_scrap_columns(db.engine)
		ensure_settings_columns(db.engine)
		ensure_voucher_print_columns(db.engine)
		ensure_journal_entry_columns(db.engine)
		ensure_app_user_security_columns(db.engine)
		ensure_auth_security_columns(db.engine)
		ensure_weight_closing_columns(db.engine)
		ensure_invoice_tax_columns(db.engine)
		ensure_invoice_barter_columns(db.engine)
		ensure_invoice_branch_columns(db.engine)
		ensure_invoice_employee_columns(db.engine)
		ensure_employee_gold_safe_columns(db.engine)
		ensure_employee_cash_safe_columns(db.engine)
		ensure_app_user_photo_column(db.engine)
		ensure_employee_photo_column(db.engine)
		ensure_employee_goal_columns(db.engine)
		ensure_journal_line_dimension_columns(db.engine)
		ensure_supplier_columns(db.engine)
		ensure_payment_method_columns(db.engine)
		ensure_account_columns(db.engine)
		ensure_safe_box_transaction_stones_columns(db.engine)
		ensure_goal_achievement_columns(db.engine)
		ensure_unique_reservation_invoice_index(db.engine)
		ensure_invoice_gold24k_columns(db.engine)
		ensure_invoice_karat_diff_columns(db.engine)
		ensure_dashboard_performance_indexes(db.engine)
		ensure_account_memo_pair_constraints(db.engine)


# In production Docker we run under Gunicorn (`backend.wsgi:app`).
# In that mode `__main__` is not executed, so we must bootstrap DB tables here
# to avoid 500s on first-load routes like `/api/auth/check-setup`.
try:
	create_tables()
	with app.app_context():
		# Allow admin tooling (Full System Wipe) to intentionally keep the system empty
		# without auto-creating COA/support accounts on worker restart.
		bootstrap_disabled = False
		try:
			from models import Settings
			s = Settings.query.first()
			bootstrap_disabled = bool(getattr(s, 'disable_startup_bootstrap', False)) if s else False
		except Exception as exc:
			db.session.rollback()
			print(f"[WARNING] Bootstrap flag read failed: {exc}")
			bootstrap_disabled = False

		# The chart is data: no account is created at startup -- not from the
		# standard chart file, the weight-closing support list, the VAT accounts or
		# the employee custody group (CHART-002 step 4c2). An empty database imports
		# its chart (coa_seed); production's has been the owner's since 2026.
		if bootstrap_disabled:
			print('[INFO] Startup bootstrap disabled by settings; skipping default payment types.')
		else:
			try:
				ensure_default_payment_types()
			except Exception as exc:
				print(f"[WARNING] Default payment types bootstrap failed: {exc}")

except Exception as exc:
	print(f"[WARNING] Startup DB bootstrap failed: {exc}")


def reset_database():
	"""إعادة تهيئة قاعدة البيانات بالكامل (حذف وإنشاء جميع الجداول من جديد)."""
	with app.app_context():
		# نضمن إغلاق أي جلسات نشطة قبل إعادة التهيئة
		db.session.remove()
		# حذف جميع الجداول ثم إعادة إنشائها
		db.drop_all()
		db.create_all()
		db.session.commit()


def reset_database_preserve_accounts():
	"""إعادة تهيئة النظام بالكامل مع الحفاظ على شجرة الحسابات.

	- يتم حذف/إعادة إنشاء جميع جداول النظام ما عدا جدول الحسابات (account).
	- هذا يحقق طلب استثناء شجرة الحسابات من "إعادة تهيئة كاملة".
	"""
	with app.app_context():
		db.session.remove()
		engine = db.engine

		# Drop all tables defined in metadata except the account table.
		# This preserves the chart of accounts rows.
		tables_to_drop = [
			t
			for t in db.metadata.sorted_tables
			if t.name != 'account'
		]
		if tables_to_drop:
			# Flask-SQLAlchemy's db.drop_all() doesn't support tables= in some versions.
			# Use SQLAlchemy MetaData directly.
			db.metadata.drop_all(bind=engine, tables=tables_to_drop)

		# Recreate everything that was dropped (keep account as-is).
		if tables_to_drop:
			db.metadata.create_all(bind=engine, tables=tables_to_drop)
		db.session.commit()

if __name__ == "__main__":
	port = int(os.getenv("PORT", 8001))
	debug_mode = os.getenv("FLASK_DEBUG", "0") in ("1", "true", "True")
	print(f"\n[INFO] 🚀 Starting Flask server on http://0.0.0.0:{port} (CORS enabled for all origins)...")
	print("[INFO] إذا كنت تستخدم جدار حماية أو VPN، أوقفه مؤقتاً.")
	print(f"[INFO] افتح الرابط التالي من أي جهاز على الشبكة: http://<IP-الجهاز>:{port}/customers")
	print(f"[INFO] Debug mode: {'ON' if debug_mode else 'OFF'}")
	create_tables()
	
	# تفعيل مجدول المكافآت التلقائي
	try:
		from schedulers import start_all_schedulers
		start_all_schedulers(app)
	except Exception as e:
		print(f"[WARNING] فشل تشغيل المجدولات: {e}")
	
	app.run(host="0.0.0.0", port=port, debug=debug_mode, threaded=True)
