"""Every route that writes declares WHO may call it -- or is on this list, with the reason.

api_auth_guard settles that a caller is signed in. It does not settle what that
caller may do: that is each route's @require_permission. When the guard went in
(ADR-031), 44 write routes declared no permission and checked none in their
body -- among them the hard delete of journal entries, PUT /settings, approving
and cancelling vouchers, deleting suppliers, customers and payment methods, and
resetting gold costing. Any signed-in employee can do those. Which role may do
each is a business decision, so they are recorded here as SEC-007 debt instead
of being guessed; the ratchet fails on any NEW write route that declares no
permission, and on any entry here that no longer matches (debt paid: remove it).
The owner decided the roles on 2 Oct 2026 (ADR-036) and the debt is paid: what
remains is the sign-in routes, the first-run wizard, and records that are the
caller's own.

Static by nature: it reads each route's decorator stack in the source.

Run:
    python -m pytest tests/test_write_routes_declare_permission.py -v
"""
import ast
import pathlib
import re

BACKEND = pathlib.Path(__file__).resolve().parents[1]
DECLARES = re.compile(r'@(require_permission|require_any_permission|require_admin|admin_required|require_role)\b')
SKIP = ('tests/', '.pytest_db', 'devtools/', 'tools/', 'alembic/', 'venv/', '/test_')

ALLOWED = {
    ('internal_routes.py', 'sync_online_order'):
        'service-to-service: no user, the view checks X-Internal-Secret (SEC-003)',
    ('auth_routes.py', 'change_password'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'confirm_password_reset'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'disable_2fa'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'enable_2fa'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'forgot_password'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'forgot_username'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'login'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'logout'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'refresh_access_token'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'revoke_session'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'setup_2fa'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'setup_initial_admin'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'smtp_test'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'terminate_all_sessions'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'terminate_session'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'update_current_user_photo'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('auth_routes.py', 'verify_2fa'):
        "sign-in and own-account actions (public, or acting on the caller's own session)",
    ('bonus_routes.py', 'check_employee_personal_goals'):
        "the caller's own goals; another's need employees.bonuses (refuse_unless_self in its body)",
    ('bonus_routes.py', 'mark_goal_achievement_seen'):
        "the caller's own achievement; another's needs employees.bonuses (refuse_unless_self in its body)",
    ('permissions_routes.py', 'update_user_permissions'):
        'checks users.change_permissions in its body; the decorator would make it visible',
    ('permissions_routes.py', 'update_user_role'):
        'checks users.change_permissions in its body; the decorator would make it visible',
    ('routes/employees.py', 'check_goal_progress'):
        "the caller's own: it reads the signed-in user's employee and nobody else's",
    ('routes/employees.py', 'request_my_leave'):
        "the caller's own leave request: the session's employee, always a request (EMP-PORTAL-1)",
    ('routes/employees.py', 'cancel_my_leave'):
        "the caller's own request, undecided; another's not found (EMP-PORTAL-1)",
    ('routes/employees.py', 'mark_achievement_seen'):
        "the caller's own achievement; another's needs employees.bonuses (refuse_unless_self in its body)",
    ('setup_routes.py', 'save_store_settings'):
        'first-run wizard; refuses (403) once setup is locked',
    ('setup_routes.py', 'test_db_connection'):
        'first-run wizard; refuses (403) once setup is locked',
    ('setup_routes.py', 'write_env_production'):
        'first-run wizard; refuses (403) once setup is locked',
}


def _python_sources():
    """Walks the backend without descending into virtualenvs or caches."""
    import os
    for root, dirs, files in os.walk(BACKEND):
        dirs[:] = [d for d in dirs if d not in ('venv', '.venv', '__pycache__', '.pytest_db', 'node_modules')]
        for name in files:
            if name.endswith('.py'):
                yield pathlib.Path(root) / name


WRITE_METHODS = {'POST', 'PUT', 'PATCH', 'DELETE'}


def _decorator_name(d):
    f = d.func if isinstance(d, ast.Call) else d
    return f.attr if isinstance(f, ast.Attribute) else getattr(f, 'id', '')


def _routes_a_write(d):
    """`@bp.route(..., methods=[... a write ...])` -- on one line or many, its path '' too -- or `@bp.post(...)`."""
    if not isinstance(d, ast.Call) or not isinstance(d.func, ast.Attribute):
        return False
    if d.func.attr in ('post', 'put', 'patch', 'delete'):
        return True
    if d.func.attr != 'route':
        return False
    return any(k.arg == 'methods' and any(isinstance(e, ast.Constant) and str(e.value).upper() in WRITE_METHODS
                                          for e in ast.walk(k.value))
               for k in d.keywords)


def write_routes_without_permission():
    """Reads each function's decorators by the parser, not by the line: until 4 Dec 2026 a line pattern
    missed a blueprint's root path ('') -- creating an office and a branch went unseen (OPEN-WRITE-1) --
    and would have missed a decorator over several lines or the `.post(...)` form."""
    found = set()
    for p in sorted(_python_sources()):
        rel = str(p.relative_to(BACKEND))
        if any(s in '/' + rel for s in SKIP) or rel.startswith('test_'):
            continue
        for node in ast.walk(ast.parse(p.read_text(encoding='utf-8'))):
            if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                continue
            if not any(_routes_a_write(d) for d in node.decorator_list):
                continue
            if any(DECLARES.search('@' + _decorator_name(d)) for d in node.decorator_list):
                continue
            found.add((rel, node.name))
    return found


def test_a_new_write_route_declares_its_permission():
    new = sorted(k for k in write_routes_without_permission() if k not in ALLOWED)
    assert new == [], (
        'write routes that declare no permission -- add @require_permission(...) '
        '(or, if it truly must not have one, an entry in ALLOWED with the reason):\n  '
        + '\n  '.join(f'{f}::{fn}' for f, fn in new))


def test_the_allowlist_has_no_stale_entries():
    stale = sorted(k for k in ALLOWED if k not in write_routes_without_permission())
    assert stale == [], f'entries that now declare a permission (debt paid) -- remove them: {stale}'


def test_every_entry_says_why():
    assert all((why or '').strip() for why in ALLOWED.values())
