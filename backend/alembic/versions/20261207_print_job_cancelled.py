"""An uncoded piece's print job ended, «cancelled» (ADR-097; the owner, 7 Dec 2026: «البطاقه رقم ٢٥٥ الغي ترميزها
وما زالت عالقه كمجهوله وليست موجوده في قائمة القطع»).

Uncoding a piece ends its open print job (services/pieces.uncode_piece): its job's status «cancelled», out of the
labels waiting, never run again. The jobs left open by the pieces uncoded before -- on the backup of 7 Dec 18:23,
one: KJ-000255's, failed after a second label printed for it uncoded -- are ended here the same way.

Impact: the check on print_job.status takes «cancelled»; the open jobs (pending, printing, verifying, failed,
needs_attention) of pieces uncoded -- one row on 7 Dec -- set «cancelled». Their attempts are untouched. Nothing
else changes. Downgrade sets them back to «failed» and the check as it was.

Revision ID: 20261207_print_job_cancelled
Revises: 20261207_race_participants
"""
from alembic import op

revision = '20261207_print_job_cancelled'
down_revision = '20261207_race_participants'
branch_labels = None
depends_on = None

_OPEN = "('pending', 'printing', 'verifying', 'failed', 'needs_attention')"


def upgrade():
    op.execute("ALTER TABLE print_job DROP CONSTRAINT IF EXISTS ck_print_job_status")
    op.create_check_constraint('ck_print_job_status', 'print_job',
                               "status IN ('pending', 'printing', 'verifying', 'completed', 'failed', "
                               "'needs_attention', 'cancelled')")
    op.execute(f"UPDATE print_job SET status = 'cancelled' WHERE status IN {_OPEN} "
               "AND item_id IN (SELECT id FROM item WHERE uncoded_at IS NOT NULL)")


def downgrade():
    op.execute("UPDATE print_job SET status = 'failed' WHERE status = 'cancelled'")
    op.execute("ALTER TABLE print_job DROP CONSTRAINT IF EXISTS ck_print_job_status")
    op.create_check_constraint('ck_print_job_status', 'print_job',
                               "status IN ('pending', 'printing', 'verifying', 'completed', 'failed', "
                               "'needs_attention')")
