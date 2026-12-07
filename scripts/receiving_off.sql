-- Receiving turned off by hand, on code older than its switch (ADR-087 amendment of 7 Dec 2026) -- only with
-- no receipt waiting for its invoice, as the switch itself refuses: with one waiting, nothing is written
-- (UPDATE 0) and the receipts are listed by scripts/receipts_waiting.sql.
UPDATE settings SET receiving_from = NULL
WHERE NOT EXISTS (SELECT 1 FROM invoice WHERE invoice_type = 'شراء' AND receiving_stage = 'received');
