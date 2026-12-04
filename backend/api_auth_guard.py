"""Every /api request needs a session -- unless its route is listed here as public.

Deny by default. Until September 2026 authentication was opt-in per route: a
route was protected only if its function carried @require_auth or
@require_permission, or if it lived on the legacy `api` blueprint, whose
before_request enforced a session for everything under it. The July 2026 routes
migration (c1195c4 .. 0232533) moved the routes into per-domain blueprints and
the protection did not travel with them: 111 route-methods reached their view
with no authentication, and a request carrying no token deleted a journal
entry, a voucher, a supplier and a customer.

Authentication only: WHO is calling. WHAT a signed-in caller may do remains
each route's @require_permission.

tests/test_api_authentication_by_default.py asks every /api route in the url
map, so a route added or moved later is covered the day it exists.
"""
from __future__ import annotations

from flask import request

from auth_decorators import require_auth

# (rule, method) -> why it must answer before sign-in. Anything not here needs a
# session. Adding a line is a security decision: say why, in the entry itself.
PUBLIC_API_ROUTES: dict[tuple[str, str], str] = {
    ('/api/auth/login', 'POST'): 'signing in',
    ('/api/auth/refresh', 'POST'): 'renews an expired access token; the refresh token is the credential',
    ('/api/auth/check-setup', 'GET'): 'the app asks it at start-up, before anyone can sign in',
    ('/api/auth/setup-initial', 'POST'): 'creates the first admin; refuses (403/409) once any active user exists',
    ('/api/auth/forgot-password', 'POST'): 'password recovery happens before sign-in',
    ('/api/auth/forgot-username', 'POST'): 'username recovery happens before sign-in',
    ('/api/auth/password-reset/confirm', 'POST'): 'completes a recovery; its one-time code is the credential',
    ('/api/setup/status', 'GET'): 'first-run wizard, before any account exists',
    ('/api/setup/test-db', 'POST'): 'first-run wizard; refuses (403) once setup is locked',
    ('/api/setup/store-settings', 'POST'): 'first-run wizard; refuses (403) once setup is locked',
    ('/api/public/gold_price', 'GET'): 'the gold price is public by design',
    ('/api/temp-pdf/<string:token>', 'GET'):
        'a browser opens it without headers; the random 24-hour token in the URL is the credential',
    ('/api/internal/online-orders', 'POST'): 'service-to-service; the view checks X-Internal-Secret (SEC-003)',
    ('/api/internal/item-sale/<int:item_id>', 'GET'): 'service-to-service; the view checks X-Internal-Secret (SEC-003)',
    ('/api/internal/order-reconcile/<order_id>', 'GET'):
        'service-to-service; the view checks X-Internal-Secret (SEC-003)',
}


def _nothing():
    return None


# The session check itself is require_auth's -- token, blacklist, idle timeout,
# and the 401 bodies the app already understands -- not a second copy of it.
_require_session = require_auth(_nothing)


# ADR-110 law 9 (the owner, 4 Dec 2026): the auditor reads and prints -- the chartered accountant,
# the zakat auditor, a partner -- and writes nothing, on any route, whatever its permission: a
# permission to read guards some writes (an invoice's print template, an alert's review). Only
# its own sign-in's acts, and readings sent by POST, each named with why.
AUDITOR = 'auditor'
WRITES = frozenset({'POST', 'PUT', 'PATCH', 'DELETE'})
AUDITOR_MAY_WRITE = {
    ('/api/auth/logout', 'POST'): 'its own sign-out',
    ('/api/auth/change-password', 'POST'): 'its own password',
    ('/api/auth/2fa/setup', 'POST'): 'its own second factor',
    ('/api/auth/2fa/enable', 'POST'): 'its own second factor',
    ('/api/auth/2fa/disable', 'POST'): 'its own second factor',
    ('/api/auth/2fa/verify', 'POST'): 'its own second factor',
    ('/api/auth/sessions/<int:session_id>/revoke', 'POST'): 'its own sessions',
    ('/api/auth/sessions/<int:session_id>', 'DELETE'): 'its own sessions',
    ('/api/auth/sessions/all', 'DELETE'): 'its own sessions',
    ('/api/auth/me/photo', 'PATCH'): 'its own photo',
    ('/api/vat-returns/preview', 'POST'): 'a reading sent by POST: the return computed, nothing written',
    ('/api/statements/qr-sign', 'POST'): 'the verification code of a statement it prints',
    ('/api/temp-pdf', 'POST'): 'a PDF it prints, held for the printer',
}


def refuse_auditor_write(rule, method):
    """A response refusing the auditor's write (law 9), or None."""
    from flask import g, jsonify
    user = getattr(g, 'current_user', None)
    if (getattr(user, 'role', None) or '').lower() != AUDITOR or method not in WRITES:
        return None
    if (rule, method) in AUDITOR_MAY_WRITE:
        return None
    return jsonify({'success': False, 'error': 'auditor_reads_only',
                    'message': 'المراجع يقرأ ويطبع ولا يكتب'}), 403


def enforce_session_for_api():
    """before_request: refuse any /api request without a session, unless public; and the auditor's writes."""
    if request.method == 'OPTIONS':
        return None  # a CORS preflight carries no credentials by design
    if not (request.path or '').startswith('/api/'):
        return None
    rule = request.url_rule.rule if request.url_rule is not None else None
    method = 'GET' if request.method == 'HEAD' else request.method
    if rule is not None and (rule, method) in PUBLIC_API_ROUTES:
        return None
    refused = _require_session()
    if refused is not None:
        return refused
    return refuse_auditor_write(rule, method)


def install(app) -> None:
    """Register the guard. Call it after the development-bypass hook, so that in
    development a bypassed request already carries its user when this runs."""
    app.before_request(enforce_session_for_api)
