"""receiving_pause_days: the year's last days in which no receipt is taken (ADR-087's amendment of 7 Dec 2026).

Revision ID: 20261207_receiving_pause_days
Revises: 20261205_app_release

Impact: one integer on settings, 8 on every row -- the owner's (7 Dec 2026: «وقف الاستلام آخر الشهر»،
«24 ديسمبر»): from 24 Dec to the close no supplier's gold is received before its invoice. It changes
nothing while receiving is off (Settings.receiving_from NULL, as on every database today); on, a
purchase dated in those days posts whole, as it did before receiving. Downgrade drops it.
"""
from alembic import op
import sqlalchemy as sa

revision = '20261207_receiving_pause_days'
down_revision = '20261205_app_release'
branch_labels = None
depends_on = None


def upgrade():
    op.add_column('settings', sa.Column('receiving_pause_days', sa.Integer(), nullable=False,
                                        server_default='8'))


def downgrade():
    op.drop_column('settings', 'receiving_pause_days')
