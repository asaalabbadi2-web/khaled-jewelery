"""The owner is a user type of its own (ADR-110 §5; the owner, 4 Dec 2026: «saleh»).

Until now the system admin held every permission by the code, and «saleh», who
works the shop every day, was a manager -- the financial settings, the period
lock and the restore out of his reach unless he signed in as «admin». ADR-110
splits them: the owner holds everything and alone the financial settings, the
lock, the restore and the granting of types; the system admin is technical (its
list in permissions.ROLE_PERMISSIONS). The owner named his account: «saleh».

Impact: one row's role. «saleh» gains every permission; «admin» keeps the
system admin's role, now its technical list -- no financial settings, no lock,
no restore, no money operation. Nothing else changes. A database without
«saleh» changes nothing (a new shop's first user is made the owner at setup).
Downgrade: the owner back to a manager, as he was.

Revision ID: 20261204_owner_type
Revises: 20261204_chart_numbering
"""
from alembic import op

revision = '20261204_owner_type'
down_revision = '20261204_chart_numbering'
branch_labels = None
depends_on = None

OWNER = 'saleh'


def upgrade():
    op.execute(f"UPDATE app_user SET role = 'owner' WHERE username = '{OWNER}'")


def downgrade():
    op.execute(f"UPDATE app_user SET role = 'manager' WHERE username = '{OWNER}' AND role = 'owner'")
