-- ravenink's notebooks (the Swift + Metal ink engine app, mobile/ink). Deliberately NOT the hnotes
-- tables: ravenh reads hnotes / hnote_pages and a ravenink notebook there would break it.
--
-- One row per notebook. The notebook's bytes (its manifest, one file per page, its image / PDF
-- assets, its cover) live in object storage under inknotes/<id>/…; the row carries what a device
-- needs to decide what to download (the content hash of every file) and the sync bookkeeping:
--   * sync_revision  delivery order, stamped from a sequence on every insert and update, so a
--                    device pulls "everything after the last revision I saw" whatever its clock says;
--   * edited_at      the DEVICE's edit clock: the last-writer-wins comparison when two devices
--                    edited from the same base. (updated_at stays the trigger's NOW(), never
--                    application-controlled.)
CREATE SEQUENCE ink_notebooks_sync_revision;

CREATE TABLE ink_notebooks (
    id            UUID PRIMARY KEY,
    title         TEXT NOT NULL DEFAULT '',
    bookmarked    BOOLEAN NOT NULL DEFAULT FALSE,
    page_count    INT NOT NULL DEFAULT 1,
    cover_tone    TEXT NOT NULL DEFAULT 'dark' CHECK (cover_tone IN ('dark', 'light')),
    has_cover     BOOLEAN NOT NULL DEFAULT FALSE,
    manifest_hash TEXT NOT NULL DEFAULT '',
    pages         JSONB NOT NULL DEFAULT '[]'::jsonb,
    assets        JSONB NOT NULL DEFAULT '[]'::jsonb,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    edited_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at    TIMESTAMPTZ,
    sync_revision BIGINT NOT NULL DEFAULT nextval('ink_notebooks_sync_revision')
);

CREATE INDEX ink_notebooks_sync_revision_idx ON ink_notebooks(sync_revision);

CREATE TRIGGER ink_notebooks_updated_at
    BEFORE UPDATE ON ink_notebooks
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE FUNCTION stamp_ink_notebook_revision() RETURNS TRIGGER AS $$
BEGIN
    NEW.sync_revision = nextval('ink_notebooks_sync_revision');
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER ink_notebooks_sync_revision
    BEFORE UPDATE ON ink_notebooks
    FOR EACH ROW EXECUTE FUNCTION stamp_ink_notebook_revision();
