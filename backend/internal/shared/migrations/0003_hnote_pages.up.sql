CREATE TABLE hnote_pages (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    hnote_id    UUID NOT NULL REFERENCES hnotes(id) ON DELETE CASCADE,
    position    INT NOT NULL,
    drawing_key TEXT,
    preview_key TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (hnote_id, position)
);

CREATE INDEX idx_hnote_pages_hnote_id ON hnote_pages(hnote_id);

CREATE TRIGGER hnote_pages_updated_at
    BEFORE UPDATE ON hnote_pages
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Every existing hnote becomes a 1-page notebook, carrying its drawing/preview to page 0.
INSERT INTO hnote_pages (hnote_id, position, drawing_key, preview_key)
SELECT id, 0, drawing_key, preview_key FROM hnotes;

-- Drawings now live on pages; hnotes.preview_key stays as a denormalized cover thumbnail.
ALTER TABLE hnotes DROP COLUMN drawing_key;
