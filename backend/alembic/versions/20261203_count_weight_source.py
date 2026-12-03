"""A count's weight from the scale (ADR-106; the owner, 3 Dec 2026: «نعم، ابنه»).

inventory_count_line.weight_source -- where a line's counted weight came
from: 'scale' or 'typed', as the count screen said; NULL for every line
before, a «بلا تصنيف» line a classification count derives, and an uncounted
line zeroed at closing -- not known, never guessed. A CHECK holds the two
words, as on item and invoice_item.

Impact: one nullable column, nothing rewritten. Downgrade drops it.

Revision ID: 20261203_count_weight_source
Revises: 20261130_scale_reading
"""
import sqlalchemy as sa
from alembic import op

revision = '20261203_count_weight_source'
down_revision = '20261130_scale_reading'
branch_labels = None
depends_on = None


def upgrade():
    op.add_column('inventory_count_line', sa.Column('weight_source', sa.String(8), nullable=True))
    op.create_check_constraint('ck_inventory_count_line_weight_source', 'inventory_count_line',
                               "weight_source IS NULL OR weight_source IN ('scale', 'typed')")


def downgrade():
    op.drop_constraint('ck_inventory_count_line_weight_source', 'inventory_count_line', type_='check')
    op.drop_column('inventory_count_line', 'weight_source')
