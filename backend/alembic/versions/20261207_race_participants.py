"""Who the performance race shows, and to whom (ADR-113; the owner, 7 Dec 2026).

Each employee's place in the race -- visible (everyone who sees the race sees them), hidden (ranked, shown only to
the users chosen, to themselves and to who manages the race), out (never ranked) -- and, for a hidden one, the users
chosen. Sales count in the team summary whatever the place.

Impact: one column on employee, race_mode, 'visible' for every row (the race shows what it shows today), and one
new, empty table, race_viewer. Nothing else changes. Downgrade drops both.

Revision ID: 20261207_race_participants
Revises: 20261207_receiving_pause_days
"""
import sqlalchemy as sa
from alembic import op

revision = '20261207_race_participants'
down_revision = '20261207_receiving_pause_days'
branch_labels = None
depends_on = None


def upgrade():
    bind = op.get_bind()
    inspector = sa.inspect(bind)
    if 'race_mode' not in {c['name'] for c in inspector.get_columns('employee')}:
        op.add_column('employee', sa.Column('race_mode', sa.String(length=10), nullable=False,
                                            server_default='visible'))
    op.execute("ALTER TABLE employee DROP CONSTRAINT IF EXISTS ck_employee_race_mode")
    op.create_check_constraint('ck_employee_race_mode', 'employee', "race_mode IN ('visible', 'hidden', 'out')")
    if 'race_viewer' not in inspector.get_table_names():
        op.create_table(
            'race_viewer',
            sa.Column('id', sa.Integer(), primary_key=True),
            sa.Column('employee_id', sa.Integer(), sa.ForeignKey('employee.id', ondelete='CASCADE'), nullable=False),
            sa.Column('app_user_id', sa.Integer(), sa.ForeignKey('app_user.id', ondelete='CASCADE'), nullable=False),
            sa.UniqueConstraint('employee_id', 'app_user_id', name='uq_race_viewer_once'),
        )
        op.create_index('ix_race_viewer_employee_id', 'race_viewer', ['employee_id'])


def downgrade():
    op.drop_index('ix_race_viewer_employee_id', table_name='race_viewer')
    op.drop_table('race_viewer')
    op.execute("ALTER TABLE employee DROP CONSTRAINT IF EXISTS ck_employee_race_mode")
    op.drop_column('employee', 'race_mode')
