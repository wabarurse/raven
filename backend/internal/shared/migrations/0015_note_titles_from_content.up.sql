BEGIN;
-- Before migration 0013 a note's name was its first text line: the list label
-- skipped wiki-link-only lines and stripped heading markers. Lift that line into
-- the stored title once, for rows still carrying a numbered default. A heading
-- or a short paragraph moves out of the body; a list item, quote, table row or
-- long paragraph stays in place and only lends a 60-character excerpt, so the
-- document structure survives. Edit clocks are preserved for LWW and the 0014
-- trigger stamps a fresh sync_revision, so every client pulls the result.
SET LOCAL twozero.sync_write = 'on';

DO $$
DECLARE
    r RECORD;
    lines TEXT[];
    n INT;
    i INT;
    pos INT;
    k INT;
    line TEXT;
    text_ TEXT;
    candidate TEXT;
    base TEXT;
    moved BOOLEAN;
BEGIN
    FOR r IN SELECT id, content FROM notes WHERE title ~ '^new note \(\d+\)$' ORDER BY created_at, id LOOP
        lines := regexp_split_to_array(r.content, E'\n');
        n := coalesce(array_length(lines, 1), 0);
        candidate := NULL;
        moved := FALSE;
        FOR i IN 1..n LOOP
            line := rtrim(lines[i], E'\r');
            CONTINUE WHEN line ~ '^\s*$';
            -- Reference-only lines: wiki links and embeds carry no name.
            CONTINUE WHEN line ~ '^\s*((!?\[\[[^\]]*\]\]|!\[[^\]]*\]\([^)]*\))\s*)+$';
            -- Structural-only lines: fences, rules, bare HTML tags.
            CONTINUE WHEN line ~ '^\s*(```.*|~~~.*|-{3,}|\*{3,}|_{3,}|<[^>]*>)\s*$';
            IF line ~ '^\s*#{1,6}(\s|$)' THEN
                text_ := regexp_replace(line, '^\s*#{1,6}\s*', '');
                moved := TRUE;
            ELSIF line !~ '^\s*(([-*+]|\d+[.)])\s|>|\|)' AND length(btrim(line)) <= 60 THEN
                text_ := line;
                moved := TRUE;
            ELSE
                text_ := regexp_replace(line, '^\s*(>\s*)*(([-*+]|\d+[.)])\s+)?(\[[ xX]\]\s+)?', '');
                IF length(btrim(text_)) > 60 THEN
                    text_ := coalesce(substring(btrim(text_) from '^(.{1,60})\s'), left(btrim(text_), 60));
                END IF;
                moved := FALSE;
            END IF;
            -- '/' is the folder separator of title paths; body text must not create folders.
            text_ := btrim(regexp_replace(replace(text_, '/', '-'), '\s+', ' ', 'g'));
            CONTINUE WHEN text_ = '';
            candidate := text_;
            pos := i; -- the FOR counter is loop-local
            EXIT;
        END LOOP;
        CONTINUE WHEN candidate IS NULL;

        base := candidate;
        k := 1;
        WHILE EXISTS (SELECT 1 FROM notes WHERE title = candidate AND id <> r.id) LOOP
            k := k + 1;
            candidate := base || ' (' || k || ')';
        END LOOP;

        IF moved THEN
            lines := lines[1:pos-1] || lines[pos+1:n];
            -- Drop the blank lines that separated the name from the body.
            WHILE pos <= coalesce(array_length(lines, 1), 0) AND lines[pos] ~ '^\s*$' LOOP
                lines := lines[1:pos-1] || lines[pos+1:array_length(lines, 1)];
            END LOOP;
            UPDATE notes SET title = candidate, content = array_to_string(lines, E'\n') WHERE id = r.id;
        ELSE
            UPDATE notes SET title = candidate WHERE id = r.id;
        END IF;
    END LOOP;
END $$;

COMMIT;
