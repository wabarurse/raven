-- Local-first delta sync support (plan 2026-07-10-local-first-notes-sync).
--
-- Clients keep an on-device SQLite mirror and sync with these tables via
-- GET /api/sync/pull (rows where updated_at > cursor) and POST /api/sync/push
-- (client-authored rows, resolved Last-Write-Wins on updated_at).

-- 1. Cheap delta-pull scans: order/filter by updated_at.
--    NOT partial on deleted_at IS NULL — pull must also return soft-deleted
--    rows so clients can hide/remove them locally.
CREATE INDEX IF NOT EXISTS notes_updated_at_idx  ON notes(updated_at);
CREATE INDEX IF NOT EXISTS files_updated_at_idx  ON files(updated_at);
CREATE INDEX IF NOT EXISTS hnotes_updated_at_idx ON hnotes(updated_at);

-- 2. Let the sync push write client-authored updated_at verbatim (required for
--    LWW). The BEFORE UPDATE trigger normally stamps NOW(); it now yields to a
--    transaction-local GUC that the sync path sets via `SET LOCAL`. Every other
--    write path leaves the GUC unset (current_setting(..., true) => NULL) and
--    keeps the server-clock invariant unchanged.
CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    IF current_setting('twozero.sync_write', true) = 'on' THEN
        RETURN NEW; -- trust the client-authored updated_at (LWW)
    END IF;
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
