-- Dropping the keyset would destroy the only server copy of the wrapped vault
-- keys. Refuse while one exists (or ever existed): export it first
-- (SELECT body FROM keyset; SELECT * FROM keyset_history) and empty both
-- deliberately (DELETE FROM keyset; TRUNCATE keyset_history — the history's
-- append-only trigger blocks row deletes) if rolling the schema back is really
-- intended. golang-migrate then needs `force 20` to clear the dirty flag a
-- refused down leaves.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM keyset) OR EXISTS (SELECT 1 FROM keyset_history) THEN
        RAISE EXCEPTION 'refusing to drop the keyset: back it up, then DELETE FROM keyset and TRUNCATE keyset_history first';
    END IF;
END $$;

DROP TABLE IF EXISTS keyset_history;
DROP FUNCTION IF EXISTS keyset_history_append_only();
DROP TABLE IF EXISTS keyset;
