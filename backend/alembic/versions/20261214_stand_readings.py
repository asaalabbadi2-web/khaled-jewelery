"""A count by the stands: each stand weighed, its empty weight off (ADR-114 س4; the owner, 14 Dec 2026).

Impact: one new table, empty -- inventory_count_stand_reading (a count line's readings: its stand or none for what
is off the stands, the gross weighed, the empty weight then, the net, from the scale or typed). A line's counted
weight stays where it is; its readings say what it is made of. No existing row is read or changed. Downgrade drops
the table.

Revision ID: 20261214_stand_readings
Revises: 20261214_stock_stand
"""
import sqlalchemy as sa
from alembic import op

revision = '20261214_stand_readings'
down_revision = '20261214_stock_stand'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        'inventory_count_stand_reading',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('line_id', sa.Integer(), sa.ForeignKey('inventory_count_line.id', ondelete='CASCADE'),
                  nullable=False),
        sa.Column('stand_id', sa.Integer(), sa.ForeignKey('stock_stand.id', ondelete='RESTRICT'), nullable=True),
        sa.Column('gross_grams', sa.Float(), nullable=False),
        sa.Column('tare_grams', sa.Float(), nullable=False),
        sa.Column('net_grams', sa.Float(), nullable=False),
        sa.Column('source', sa.String(8), nullable=False),
        sa.Column('read_at', sa.DateTime(), nullable=False),
        sa.Column('read_by', sa.String(100), nullable=True),
        sa.CheckConstraint("source IN ('scale', 'typed')", name='ck_count_stand_reading_source'),
    )
    op.create_index('ix_inventory_count_stand_reading_line_id', 'inventory_count_stand_reading', ['line_id'])


def downgrade():
    op.drop_index('ix_inventory_count_stand_reading_line_id', table_name='inventory_count_stand_reading')
    op.drop_table('inventory_count_stand_reading')
