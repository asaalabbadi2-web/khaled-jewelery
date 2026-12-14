"""Stands of a weight-tracked category: a label and an empty weight (ADR-114; the owner, 14 Dec 2026: «ما عندي
مثلا ٤ استندات حلق صغير اعطي كل ستاند بطاقة»).

Impact: two new tables, empty -- stock_stand (its code KJS-000001, name, category, place, empty weight and where it
was taken from, active) and stock_stand_tare (each empty weight a stand was given, with its reason after the
first). No existing row is read or changed. Downgrade drops both.

Revision ID: 20261214_stock_stand
Revises: 20261207_print_job_cancelled
"""
import sqlalchemy as sa
from alembic import op

revision = '20261214_stock_stand'
down_revision = '20261207_print_job_cancelled'
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        'stock_stand',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('code', sa.String(12), nullable=False, unique=True),
        sa.Column('name', sa.String(100), nullable=False),
        sa.Column('category_id', sa.Integer(), sa.ForeignKey('category.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('safe_box_id', sa.Integer(), sa.ForeignKey('safe_box.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('tare_grams', sa.Float(), nullable=False),
        sa.Column('tare_source', sa.String(8), nullable=False),
        sa.Column('is_active', sa.Boolean(), nullable=False, server_default=sa.true()),
        sa.Column('created_at', sa.DateTime(), nullable=False),
        sa.Column('created_by', sa.String(100), nullable=True),
        sa.CheckConstraint('tare_grams > 0', name='ck_stock_stand_tare'),
        sa.CheckConstraint("tare_source IN ('scale', 'typed')", name='ck_stock_stand_tare_source'),
    )
    op.create_index('ix_stock_stand_category_id', 'stock_stand', ['category_id'])
    op.create_index('ix_stock_stand_safe_box_id', 'stock_stand', ['safe_box_id'])
    op.create_table(
        'stock_stand_tare',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('stand_id', sa.Integer(), sa.ForeignKey('stock_stand.id', ondelete='RESTRICT'), nullable=False),
        sa.Column('tare_grams', sa.Float(), nullable=False),
        sa.Column('source', sa.String(8), nullable=False),
        sa.Column('reason', sa.String(200), nullable=True),
        sa.Column('at', sa.DateTime(), nullable=False),
        sa.Column('by', sa.String(100), nullable=True),
        sa.CheckConstraint('tare_grams > 0', name='ck_stock_stand_tare_grams'),
        sa.CheckConstraint("source IN ('scale', 'typed')", name='ck_stock_stand_tare_from'),
    )
    op.create_index('ix_stock_stand_tare_stand_id', 'stock_stand_tare', ['stand_id'])


def downgrade():
    op.drop_index('ix_stock_stand_tare_stand_id', table_name='stock_stand_tare')
    op.drop_table('stock_stand_tare')
    op.drop_index('ix_stock_stand_safe_box_id', table_name='stock_stand')
    op.drop_index('ix_stock_stand_category_id', table_name='stock_stand')
    op.drop_table('stock_stand')
