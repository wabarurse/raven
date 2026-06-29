ALTER TABLE hnote_pages ADD COLUMN background_key TEXT;

CREATE TABLE hnote_page_images (
    id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    hnote_page_id UUID NOT NULL REFERENCES hnote_pages(id) ON DELETE CASCADE,
    storage_key   TEXT NOT NULL,
    x             DOUBLE PRECISION NOT NULL,
    y             DOUBLE PRECISION NOT NULL,
    width         DOUBLE PRECISION NOT NULL,
    height        DOUBLE PRECISION NOT NULL,
    rotation      DOUBLE PRECISION NOT NULL DEFAULT 0,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_hnote_page_images_hnote_page_id ON hnote_page_images(hnote_page_id);

CREATE TRIGGER hnote_page_images_updated_at
    BEFORE UPDATE ON hnote_page_images
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
