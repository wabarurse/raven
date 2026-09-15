DROP INDEX IF EXISTS connections_linear_account_idx;
ALTER TABLE connections
    DROP COLUMN IF EXISTS workspace,
    DROP COLUMN IF EXISTS account_id;
