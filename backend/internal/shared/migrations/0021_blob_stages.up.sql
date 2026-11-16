-- E2E encryption, SPEC §5.7.3 step 4 ("the upload MUST NOT overwrite the old
-- ciphertext: the server keeps both"): the lost-device re-key uploads a blob's
-- new ciphertext to a staging object, commits it over the live key, and only
-- deletes the old ciphertext after the client has read the new one back.
-- One row per staged upload (id chosen by the client and kept in its re-key
-- ledger, so every step can be retried after a crash). States:
--   staged    → new bytes at staging/{id}/new, live object untouched
--   backed_up → live object copied to staging/{id}/old (if it existed)
--   committed → staging/{id}/new copied over the live key
--   finished  → old copy deleted (after the client confirmed the new blob)
--   aborted   → staged copies deleted, live untouched
-- See internal/blobstage and plan §9.
CREATE TABLE blob_stages (
    id         UUID        PRIMARY KEY,
    target_key TEXT        NOT NULL,
    state      TEXT        NOT NULL CHECK (state IN ('staged', 'backed_up', 'committed', 'finished', 'aborted')),
    has_old    BOOLEAN     NOT NULL DEFAULT FALSE,
    -- ETag of the live object when the stage was (last) uploaded, NULL when it
    -- didn't exist. Commit and abort refuse to touch a live object that has
    -- changed since (another device's upload is never lost).
    live_etag  TEXT,
    size_bytes BIGINT      NOT NULL CHECK (size_bytes > 0),
    sha256     TEXT        NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- At most one in-flight (not yet committed) stage per live object, so the
-- backup a commit takes is never ambiguous.
CREATE UNIQUE INDEX blob_stages_one_open_per_target ON blob_stages (target_key)
    WHERE state IN ('staged', 'backed_up');

CREATE TRIGGER blob_stages_updated_at BEFORE UPDATE ON blob_stages
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
