"""The voucher that wrote a safe row, said on the row (VOUCHER-CANCEL-SAFE-1; the owner, 3 Dec 2026: «أوافق
على إضافة العمود voucher_id والترحيل»).

safe_box_transaction.ref_id is a voucher's id on the rows a voucher writes and a payment's id on the rows
an invoice writes for its payment, and the two id spaces coincide -- on a new database (2027's, ADR-044)
from the first day. Whose row it is was guessed from ref_id; a voucher's cancellation could take a
payment's row for its own. safe_box_transaction.voucher_id says it.

The old rows are filled only where a voucher is PROVEN to have written them -- never from a matching
ref_id alone (the owner's first condition):

- a 'voucher' row: the voucher of that id exists, and its own entry has a line on that safe's account, on
  the row's side (a debit for money or gold in, a credit for out);
- an 'invoice_payment' row keyed by a voucher (ref_id other than its payment's id): that voucher names
  the payment -- the payment's source_voucher_id, or the voucher's notes -- and its entry has the line;
- a 'voucher_reversal' row: that voucher's reversal entry (reference 'voucher_reversal' -> the voucher,
  the cancellation's or a repair's) stands and has a line on that safe's account, on the row's side.

An 'invoice_payment' row keyed by its own payment's id is left empty: an invoice wrote it, or a voucher
whose id happened to equal the payment's -- not provable, so not filled. Every other row is no voucher's.

Impact: additive. One nullable column (FK to voucher, SET NULL on a voucher's delete, indexed); no
amount, weight, type or reference of any row is changed (the owner's second condition). prove_voucher_rows
writes only into rows still empty, so running it again changes nothing. Downgrade drops the column.

Revision ID: 20261203_safe_row_voucher
Revises: 20261203_count_weight_source
"""
import sqlalchemy as sa
from alembic import op

revision = '20261203_safe_row_voucher'
down_revision = '20261203_count_weight_source'
branch_labels = None
depends_on = None


def _side(t: str, l: str) -> str:
    """The line is on the row's side: in = a debit, out = a credit (money or any karat)."""
    debit = ' + '.join(f'coalesce({l}.{c}, 0)' for c in (
        'cash_debit', 'debit_18k', 'debit_21k', 'debit_22k', 'debit_24k', 'debit_weight'))
    credit = ' + '.join(f'coalesce({l}.{c}, 0)' for c in (
        'cash_credit', 'credit_18k', 'credit_21k', 'credit_22k', 'credit_24k', 'credit_weight'))
    return f"(({t}.direction = 'in' AND ({debit}) > 0) OR ({t}.direction = 'out' AND ({credit}) > 0))"


_ENTRY_HAS_ITS_LINE = f"""
    v.journal_entry_id IS NOT NULL
    AND EXISTS (
        SELECT 1 FROM journal_entry_line l
        JOIN safe_box sb ON sb.id = t.safe_box_id
        WHERE l.journal_entry_id = v.journal_entry_id
          AND l.account_id = sb.account_id
          AND NOT coalesce(l.is_deleted, false)
          AND {_side('t', 'l')}
    )"""

_NAMES_THE_PAYMENT = """
    (
        EXISTS (SELECT 1 FROM invoice_payment p
                WHERE p.id = t.invoice_payment_id AND p.source_voucher_id = v.id)
        OR (v.notes IS NOT NULL AND pg_input_is_valid(v.notes, 'jsonb')
            AND jsonb_typeof(v.notes::jsonb) = 'object'
            AND (v.notes::jsonb ->> 'invoice_payment_id') = t.invoice_payment_id::text)
    )"""

# Each: (its name in the report, the UPDATE).
PROOFS = (
    ('voucher', f"""
        UPDATE safe_box_transaction t SET voucher_id = v.id
        FROM voucher v
        WHERE t.voucher_id IS NULL AND t.ref_type = 'voucher' AND v.id = t.ref_id
          AND {_ENTRY_HAS_ITS_LINE}"""),
    ('invoice_payment_by_voucher', f"""
        UPDATE safe_box_transaction t SET voucher_id = v.id
        FROM voucher v
        WHERE t.voucher_id IS NULL AND t.ref_type = 'invoice_payment'
          AND t.invoice_payment_id IS NOT NULL AND t.ref_id <> t.invoice_payment_id
          AND v.id = t.ref_id
          AND {_NAMES_THE_PAYMENT}
          AND {_ENTRY_HAS_ITS_LINE}"""),
    ('voucher_reversal', f"""
        UPDATE safe_box_transaction t SET voucher_id = v.id
        FROM voucher v
        WHERE t.voucher_id IS NULL AND t.ref_type = 'voucher_reversal' AND v.id = t.ref_id
          AND EXISTS (
              SELECT 1 FROM journal_entry r
              JOIN journal_entry_line l ON l.journal_entry_id = r.id
              JOIN safe_box sb ON sb.id = t.safe_box_id
              WHERE r.reference_type = 'voucher_reversal' AND r.reference_id = v.id
                AND NOT coalesce(r.is_deleted, false) AND NOT coalesce(l.is_deleted, false)
                AND l.account_id = sb.account_id
                AND {_side('t', 'l')}
          )"""),
    # The second level -- proven by the record, not by an entry line: the row's own note names the
    # voucher, or the voucher names the row's payment, or a reversal entry of that voucher was written
    # (even since deleted). For the rows an entry cannot prove: the voucher's entry deleted or on another
    # safe (stage-4 damage); each shown apart in the report.
    ('voucher_by_its_note', """
        UPDATE safe_box_transaction t SET voucher_id = v.id
        FROM voucher v
        WHERE t.voucher_id IS NULL AND t.ref_type = 'voucher' AND v.id = t.ref_id
          AND v.voucher_number IS NOT NULL AND t.notes LIKE '%' || v.voucher_number || '%'"""),
    ('invoice_payment_named_by_voucher', f"""
        UPDATE safe_box_transaction t SET voucher_id = v.id
        FROM voucher v
        WHERE t.voucher_id IS NULL AND t.ref_type = 'invoice_payment'
          AND t.invoice_payment_id IS NOT NULL AND t.ref_id <> t.invoice_payment_id
          AND v.id = t.ref_id
          AND {_NAMES_THE_PAYMENT}"""),
    ('voucher_reversal_by_its_record', """
        UPDATE safe_box_transaction t SET voucher_id = v.id
        FROM voucher v
        WHERE t.voucher_id IS NULL AND t.ref_type = 'voucher_reversal' AND v.id = t.ref_id
          AND (
              (v.voucher_number IS NOT NULL AND t.notes LIKE '%' || v.voucher_number || '%')
              OR EXISTS (SELECT 1 FROM journal_entry r
                         WHERE r.reference_type = 'voucher_reversal' AND r.reference_id = v.id)
          )"""),
)


def prove_voucher_rows(bind) -> dict:
    """Fills voucher_id on the rows proven a voucher's, the empty ones alone; returns what each proof
    filled. Again on the same rows: nothing (the owner's sixth condition)."""
    return {name: bind.execute(sa.text(sql)).rowcount for name, sql in PROOFS}


def upgrade():
    op.add_column('safe_box_transaction', sa.Column('voucher_id', sa.Integer(), nullable=True))
    op.create_foreign_key('fk_safe_box_transaction_voucher_id', 'safe_box_transaction', 'voucher',
                          ['voucher_id'], ['id'], ondelete='SET NULL')
    op.create_index('ix_safe_box_transaction_voucher_id', 'safe_box_transaction', ['voucher_id'])
    prove_voucher_rows(op.get_bind())


def downgrade():
    op.drop_index('ix_safe_box_transaction_voucher_id', table_name='safe_box_transaction')
    op.drop_constraint('fk_safe_box_transaction_voucher_id', 'safe_box_transaction', type_='foreignkey')
    op.drop_column('safe_box_transaction', 'voucher_id')
