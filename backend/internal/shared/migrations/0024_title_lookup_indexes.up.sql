-- Title lookup for the read-only MCP server (internal/reader): "find a note or a notebook by its title".
--
-- notes.title already exists and is kept by the database since 0013 (an unnamed note gets "new note (n)" from a trigger; the apps own a real
-- title, independent of the Markdown body, and 0015 lifted the old first-line names into it), so there is no column to add and nothing to
-- backfill here. This migration only adds the lookup indexes. It is expand-only: two indexes, no column, no data change, nothing the previous
-- binary reads or writes differently, so blue/green can run both binaries across it.
--
-- lower(title) with text_pattern_ops: an exact title ("lower(title) = $1") and a title that starts with the query ("LIKE 'abc%'") use the index
-- whatever the database collation; a title that merely contains the query is a scan of the live rows, which is cheap for a personal library.
-- Live rows only (every list query filters deleted_at IS NULL), so tombstones stay out of the index.
CREATE INDEX IF NOT EXISTS notes_title_lower_idx ON notes (lower(title) text_pattern_ops) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS ink_notebooks_title_lower_idx ON ink_notebooks (lower(title) text_pattern_ops) WHERE deleted_at IS NULL;
