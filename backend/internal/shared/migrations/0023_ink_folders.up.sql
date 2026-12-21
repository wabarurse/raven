-- Folders for ravenink's library (mobile/ink). Expand-only: the previous binary never reads or writes
-- the new table or column, and its notebook queries (explicit column lists, no folder_id) keep working
-- while blue/green runs both. Nothing here is dropped, rewritten or backfilled.
--
-- A folder is a row like a notebook is: a client-generated UUID, the device's edit clock (edited_at,
-- last-writer-wins), updated_at from the trigger, a tombstone (deleted_at) and sync_revision.
--
-- sync_revision comes from the SAME sequence as ink_notebooks (ink_notebooks_sync_revision), on purpose:
-- a device pulls "everything after the revision I last saw" in one request and keeps one integer as its
-- cursor. Two sequences would need a pair of cursors (and two consistency waits); one sequence makes the
-- folders and the notebooks of a pull one consistent, totally ordered stream. The sequence is shared, not
-- renamed, because renaming it would break the previous binary's column default.
--
-- The tree is flat in storage (parent_id) and is NEVER walked on a read: a device gets the flat list of
-- folders in the pull and builds the tree itself. A recursive CTE runs only when a folder is written
-- (cycle check, depth cap, delete-with-contents), see internal/inknotes/folders_repository.go.
CREATE TABLE ink_folders (
    id            UUID PRIMARY KEY,
    parent_id     UUID REFERENCES ink_folders(id) ON DELETE SET NULL,
    name          TEXT NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    edited_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at    TIMESTAMPTZ,
    sync_revision BIGINT NOT NULL DEFAULT nextval('ink_notebooks_sync_revision'),
    CONSTRAINT ink_folders_name_length CHECK (char_length(name) BETWEEN 1 AND 200),
    CONSTRAINT ink_folders_not_own_parent CHECK (parent_id IS NULL OR parent_id <> id)
);

-- The pull: `WHERE sync_revision > $since AND sync_revision <= $highest ORDER BY sync_revision`, live rows
-- and tombstones alike, and MAX(sync_revision) for the cursor (an index-only backward scan: O(1)).
CREATE INDEX ink_folders_sync_revision_idx ON ink_folders(sync_revision);

-- Two live siblings never share a name, whatever the case. NULLS NOT DISTINCT (PostgreSQL 15+) makes the
-- root level (parent_id NULL) one sibling group instead of letting NULL parents all differ. A tombstone
-- frees its name. Its leading column is parent_id and it holds exactly the live rows, so it is also the
-- index of "the children of a folder" (a folder listing, what a delete re-parents, the subtree walk): a
-- separate partial index on parent_id would be a second copy of the same rows to maintain on every write
-- (EXPLAIN in the PR shows the listing and the walk using this one).
CREATE UNIQUE INDEX ink_folders_sibling_name_uniq ON ink_folders (parent_id, lower(name)) NULLS NOT DISTINCT WHERE deleted_at IS NULL;

CREATE TRIGGER ink_folders_updated_at
    BEFORE UPDATE ON ink_folders
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- stamp_ink_notebook_revision() (migration 0020) only assigns nextval('ink_notebooks_sync_revision'), so it
-- serves the folders too.
CREATE TRIGGER ink_folders_sync_revision
    BEFORE UPDATE ON ink_folders
    FOR EACH ROW EXECUTE FUNCTION stamp_ink_notebook_revision();

-- NULL: the notebook is at the top of the library (every existing row). ON DELETE SET NULL only matters
-- if a folder row is ever removed by hand: the application tombstones folders and moves their notebooks.
ALTER TABLE ink_notebooks ADD COLUMN folder_id UUID REFERENCES ink_folders(id) ON DELETE SET NULL;

-- The notebooks of one folder (the library's open folder, the delete's re-parenting). Live rows only; the
-- top level is `folder_id IS NULL` and is read through the pull, never by this index.
CREATE INDEX ink_notebooks_folder_idx ON ink_notebooks(folder_id) WHERE deleted_at IS NULL AND folder_id IS NOT NULL;
