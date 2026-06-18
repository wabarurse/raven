-- ─── Recreate category/subcategory tables ─────────────────────────────────────
CREATE TABLE categories (
    id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    name       TEXT NOT NULL,
    icon       TEXT,
    color      TEXT
);

CREATE TABLE subcategories (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    category_id UUID NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
    name        TEXT NOT NULL
);

-- ─── Recreate category/subcategory columns ────────────────────────────────────
ALTER TABLE notes  ADD COLUMN category_id UUID REFERENCES categories(id) ON DELETE SET NULL,
                    ADD COLUMN subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL;
ALTER TABLE hnotes ADD COLUMN category_id UUID REFERENCES categories(id) ON DELETE SET NULL,
                    ADD COLUMN subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL;
ALTER TABLE todos  ADD COLUMN category_id UUID REFERENCES categories(id) ON DELETE SET NULL,
                    ADD COLUMN subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL;
ALTER TABLE events ADD COLUMN category_id UUID REFERENCES categories(id) ON DELETE SET NULL,
                    ADD COLUMN subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL;
ALTER TABLE habits ADD COLUMN category_id UUID REFERENCES categories(id) ON DELETE SET NULL,
                    ADD COLUMN subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL;
ALTER TABLE files  ADD COLUMN category_id UUID REFERENCES categories(id) ON DELETE SET NULL,
                    ADD COLUMN subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL;
ALTER TABLE emails ADD COLUMN category_id UUID REFERENCES categories(id) ON DELETE SET NULL,
                    ADD COLUMN subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL;

-- ─── Recreate indexes ───────────────────────────────────────────────────────────
CREATE INDEX notes_category_id_idx    ON notes(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX notes_subcategory_id_idx ON notes(subcategory_id)  WHERE deleted_at IS NULL;

CREATE INDEX hnotes_category_id_idx    ON hnotes(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX hnotes_subcategory_id_idx ON hnotes(subcategory_id)  WHERE deleted_at IS NULL;

CREATE INDEX todos_category_id_idx    ON todos(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX todos_subcategory_id_idx ON todos(subcategory_id)  WHERE deleted_at IS NULL;

CREATE INDEX events_category_id_idx    ON events(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX events_subcategory_id_idx ON events(subcategory_id)  WHERE deleted_at IS NULL;

CREATE INDEX habits_category_id_idx    ON habits(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX habits_subcategory_id_idx ON habits(subcategory_id)  WHERE deleted_at IS NULL;

CREATE INDEX files_category_id_idx    ON files(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX files_subcategory_id_idx ON files(subcategory_id)  WHERE deleted_at IS NULL;

CREATE INDEX emails_category_id_idx    ON emails(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX emails_subcategory_id_idx ON emails(subcategory_id)  WHERE deleted_at IS NULL;
