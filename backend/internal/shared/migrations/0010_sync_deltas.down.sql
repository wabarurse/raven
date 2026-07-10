CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP INDEX IF EXISTS notes_updated_at_idx;
DROP INDEX IF EXISTS files_updated_at_idx;
DROP INDEX IF EXISTS hnotes_updated_at_idx;
