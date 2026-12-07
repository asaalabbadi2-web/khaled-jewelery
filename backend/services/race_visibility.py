"""Who sees what of the race (bonus study م3ي).

The race's settings say, per period, whether its amounts, points, shares and
team summary are for everyone or for the manager alone; a user with the
financial reports sees all. The race card obeyed them and «هدفي» -- inside
the same card -- did not: it said the bonus so far in riyals to whoever was
signed in. One reading of them now, for the race and for the goals.
"""
from __future__ import annotations

import json

#: A goal's period as the race names it.
RACE_PERIOD_OF_GOAL = {'daily': 'today', 'weekly': 'week', 'monthly': 'month'}


def race_config() -> dict:
    """The race's settings as saved (sales_race_settings)."""
    from core.settings import _get_settings_singleton
    try:
        row = _get_settings_singleton(create_if_missing=False)
        raw = getattr(row, 'sales_race_settings', None) if row else None
        parsed = raw if isinstance(raw, dict) else json.loads(raw) if raw else {}
        return parsed if isinstance(parsed, dict) else {}
    except Exception:
        return {}


def sees_all(user) -> bool:
    """The manager: an admin, or a user with the financial reports."""
    if user is None:
        return False
    if getattr(user, 'is_admin', False):
        return True
    try:
        return bool(user.has_permission('reports.financial'))
    except Exception:
        return False


def race_visibility(user, period: str, config: dict | None = None) -> dict:
    """{'admin', 'amounts', 'points', 'share', 'team_summary'} for *user* in the
    race's *period* ('today' | 'week' | 'month'): per period first, then the
    flat setting, 'all' by default."""
    config = race_config() if config is None else config
    admin = sees_all(user)
    per_period = (config.get('period_visibility') or {}).get(period, {}) or {}

    def visible(key: str) -> bool:
        if per_period.get(key):
            return per_period[key] == 'all'
        return config.get(f'{key}_visibility', 'all') == 'all'

    return {'admin': admin, **{key: admin or visible(key) for key in ('amounts', 'points', 'share', 'team_summary')}}


# ── who is shown in the race, and to whom (ADR-113) ─────────────────────────────────────────────────────────────

#: An employee's place in the race: everyone who sees the race sees them; ranked but shown only to the users
#: chosen, to themselves and to who manages the race; never ranked. Sales count in the team summary whatever.
RACE_MODES = ('visible', 'hidden', 'out')


def manages_race(user) -> bool:
    """The owner, or who sets the race's settings (system.settings): they see every employee in it."""
    if user is None:
        return False
    if getattr(user, 'is_admin', False):
        return True
    try:
        return bool(user.has_permission('system.settings'))
    except Exception:
        return False


def chosen_viewers(employee_ids) -> dict:
    """{employee_id: {app_user_id, ...}} -- the users chosen to see each hidden employee."""
    from models import RaceViewer
    ids = [int(i) for i in employee_ids if i is not None]
    out: dict = {}
    if not ids:
        return out
    for row in RaceViewer.query.filter(RaceViewer.employee_id.in_(ids)).all():
        out.setdefault(row.employee_id, set()).add(row.app_user_id)
    return out


def shown_to(user, rows: list, employees_by_id: dict) -> list:
    """The race's rows *user* is shown, in their order: out of the race dropped for everyone; a hidden employee
    kept for the users chosen, for themselves and for who manages the race. A row of no employee (an unattributed
    one) is not this rule's. Done on the server: a hidden employee's name and figures never leave it otherwise."""
    modes = {i: getattr(e, 'race_mode', 'visible') or 'visible' for i, e in employees_by_id.items()}
    hidden = [i for i, m in modes.items() if m == 'hidden']
    viewers = chosen_viewers(hidden)
    manager = manages_race(user)
    own = getattr(user, 'employee_id', None) if user is not None else None
    user_id = getattr(user, 'id', None) if user is not None else None

    def shown(row) -> bool:
        mode = modes.get(row.get('id'), 'visible')
        if mode == 'out':
            return False
        if mode == 'hidden':
            return manager or row.get('id') == own or user_id in viewers.get(row.get('id'), set())
        return True

    return [r for r in rows if shown(r)]
