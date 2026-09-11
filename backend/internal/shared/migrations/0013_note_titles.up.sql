BEGIN;
-- Backfilling metadata must not beat pre-upgrade offline edits in LWW. New
-- clients reset their pull cursor to receive these titles even at old timestamps.
SET LOCAL twozero.sync_write = 'on';

ALTER TABLE notes ADD COLUMN title TEXT NOT NULL DEFAULT '';

CREATE SEQUENCE notes_title_seq;
CREATE SEQUENCE hnotes_title_seq;

-- Allocate defaults in the database, including REST and old sync clients.
-- Sequences keep concurrent unnamed creates distinct; named rows are preserved.
CREATE FUNCTION set_note_title() RETURNS trigger AS $$
DECLARE
    kind TEXT;
    taken BOOLEAN;
BEGIN
    IF NEW.title IS NULL OR NEW.title ~ '^[[:space:]]*$' THEN
        kind := CASE TG_TABLE_NAME WHEN 'notes' THEN 'note' ELSE 'hnote' END;
        LOOP
            NEW.title := 'new ' || kind || ' (' || nextval((TG_TABLE_NAME || '_title_seq')::regclass) || ')';
            EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I WHERE title = $1)', TG_TABLE_NAME)
                INTO taken USING NEW.title;
            EXIT WHEN NOT taken;
        END LOOP;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER notes_title BEFORE INSERT OR UPDATE OF title ON notes
    FOR EACH ROW EXECUTE FUNCTION set_note_title();
CREATE TRIGGER hnotes_title BEFORE INSERT OR UPDATE OF title ON hnotes
    FOR EACH ROW EXECUTE FUNCTION set_note_title();

-- Never derive a title from Markdown, or replace an existing handwritten title.
UPDATE notes SET title = '';
UPDATE hnotes SET title = '' WHERE title IS NULL OR title ~ '^[[:space:]]*$';
ALTER TABLE hnotes ALTER COLUMN title SET NOT NULL;

COMMIT;
