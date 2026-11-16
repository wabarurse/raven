-- Dropping the keyset would destroy the only server copy of the wrapped vault
-- keys. Refuse while one exists (or ever existed): export it first
-- (SELECT body FROM keyset; SELECT * FROM keyset_history) and empty both
-- deliberately (DELETE FROM keyset; TRUNCATE keyset_history — the history's
-- append-only trigger blocks row deletes) if rolling the schema back is really
-- intended. A refused down leaves schema_migrations dirty and the API won't
-- start until it is cleared: UPDATE schema_migrations SET
-- version = 20, dirty = false; (plan §9, "E3 recovery SQL").
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM keyset) OR EXISTS (SELECT 1 FROM keyset_history) THEN
        RAISE EXCEPTION 'refusing to drop the keyset: back it up, then DELETE FROM keyset and TRUNCATE keyset_history first';
    END IF;
END $$;

DROP TABLE IF EXISTS keyset_history;
DROP FUNCTION IF EXISTS keyset_history_append_only();
DROP TABLE IF EXISTS keyset;
