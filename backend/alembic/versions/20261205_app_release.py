"""The reader app's releases, kept on the server (ADR-112 م4ب; the owner, 5 Dec 2026: «اودع وابدأ م4ب»).

A release is a file under the media folder's app_releases/, named by its fingerprint; this table is its record:
the platform, the fingerprint, the size, the version label read from the file name (shown only), who uploaded
it and when. The last uploaded is what every reader should carry.

Impact: one new, empty table. Nothing existing changes. Downgrade drops it (the files stay on disk).

Revision ID: 20261205_app_release
Revises: 20261204_owner_type
"""
import sqlalchemy as sa
from alembic import op

revision = '20261205_app_release'
down_revision = '20261204_owner_type'
branch_labels = None
depends_on = None


def upgrade():
    if 'app_release' in sa.inspect(op.get_bind()).get_table_names():
        return
    op.create_table(
        'app_release',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('platform', sa.String(length=20), nullable=False),
        sa.Column('sha256', sa.String(length=64), nullable=False),
        sa.Column('bytes', sa.Integer(), nullable=False),
        sa.Column('label', sa.String(length=40), nullable=False, server_default=''),
        sa.Column('file_name', sa.String(length=160), nullable=False, server_default=''),
        sa.Column('uploaded_by', sa.String(length=100), nullable=False),
        sa.Column('uploaded_at', sa.DateTime(), nullable=False),
    )
    op.create_index('ix_app_release_platform', 'app_release', ['platform'])


def downgrade():
    op.drop_index('ix_app_release_platform', table_name='app_release')
    op.drop_table('app_release')
