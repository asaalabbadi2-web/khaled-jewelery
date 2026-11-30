"""Reading the scale (ADR-106; the owner, 30 Nov 2026: «نعم، ابدأ»).

settings.scale_baud_rate / scale_frame / scale_flow_control -- the scale's
port as its menu says, read by the browser on the scale's computer; their
defaults the JE3002GE's factory frame (9600, 8N1, no flow control).

item.weight_source and invoice_item.weight_source -- where a piece's or a
scrap purchase line's weight came from: 'scale' or 'typed', as the screen
said; NULL for every row before -- not known, never guessed. A CHECK holds
the two words.

Impact: three columns with defaults on the one settings row; two nullable
columns, nothing rewritten. Downgrade drops them.

Revision ID: 20261130_scale_reading
Revises: 20261128_piece_uncode
"""
import sqlalchemy as sa
from alembic import op

revision = '20261130_scale_reading'
down_revision = '20261128_piece_uncode'
branch_labels = None
depends_on = None


def upgrade():
    op.add_column('settings', sa.Column('scale_baud_rate', sa.Integer(), nullable=False, server_default='9600'))
    op.add_column('settings', sa.Column('scale_frame', sa.String(4), nullable=False, server_default='8N1'))
    op.add_column('settings', sa.Column('scale_flow_control', sa.String(10), nullable=False, server_default='none'))
    for table in ('item', 'invoice_item'):
        op.add_column(table, sa.Column('weight_source', sa.String(8), nullable=True))
        op.create_check_constraint(f'ck_{table}_weight_source', table,
                                   "weight_source IS NULL OR weight_source IN ('scale', 'typed')")


def downgrade():
    for table in ('invoice_item', 'item'):
        op.drop_constraint(f'ck_{table}_weight_source', table, type_='check')
        op.drop_column(table, 'weight_source')
    op.drop_column('settings', 'scale_flow_control')
    op.drop_column('settings', 'scale_frame')
    op.drop_column('settings', 'scale_baud_rate')
