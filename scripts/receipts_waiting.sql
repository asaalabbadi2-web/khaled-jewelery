-- The supplier's receipts waiting for their invoice (ADR-087 amendment of 7 Dec 2026): received, not invoiced
-- nor cancelled -- what services/receiving.waiting_receipts says, read before rolling back a release that
-- turned receiving on (docs/runbooks/release-rehearsal.md). Each is completed, or its receipt cancelled,
-- while the release that turned it on still runs. Reads only.
SELECT id, invoice_type_id, date
FROM invoice
WHERE invoice_type = 'شراء' AND receiving_stage = 'received'
ORDER BY id;
