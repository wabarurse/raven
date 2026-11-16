-- A stage that isn't finished or aborted may hold the only copy of a blob's
-- previous ciphertext (staging/{id}/old). Refuse to forget it. A refused down
-- leaves schema_migrations dirty: UPDATE schema_migrations SET
-- version = 21, dirty = false; (plan §9, "E3 recovery SQL").
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM blob_stages WHERE state NOT IN ('finished', 'aborted')) THEN
        RAISE EXCEPTION 'refusing to drop blob_stages: finish or abort every open stage first';
    END IF;
END $$;

DROP TABLE IF EXISTS blob_stages;
