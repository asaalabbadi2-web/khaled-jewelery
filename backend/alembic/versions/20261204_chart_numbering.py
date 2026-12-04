"""How a database numbers a new account, said on its settings (ADR-110 law 3; the owner, 4 Dec 2026).

The system template numbers its chart at fixed lengths (1, 2, 3, 5 and a
party's 10); 2026's database was built with its own (a party's 7 digits under a
4-digit parent). The same code runs on both -- 2026's archive and 2027's
database -- so a database says which it is, and one that does not refuses to
make an account (account_number_generator.chart_numbering). Never assumed: this
database, 2026's, is set to '2026' here; a database built from the template is
set to 'template' by its build (services/transition_2027.opening_settings).

Impact: one nullable column on `settings`; production's row set to '2026' --
every account it makes is numbered as before. Downgrade drops the column.

Revision ID: 20261204_chart_numbering
Revises: 20261203_safe_row_voucher
"""
import sqlalchemy as sa
from alembic import op

revision = '20261204_chart_numbering'
down_revision = '20261203_safe_row_voucher'
branch_labels = None
depends_on = None


def upgrade():
    columns = {c['name'] for c in sa.inspect(op.get_bind()).get_columns('settings')}
    if 'chart_numbering' not in columns:
        op.add_column('settings', sa.Column('chart_numbering', sa.String(length=16), nullable=True))
    op.execute("UPDATE settings SET chart_numbering = '2026' WHERE chart_numbering IS NULL")


def downgrade():
    op.drop_column('settings', 'chart_numbering')
