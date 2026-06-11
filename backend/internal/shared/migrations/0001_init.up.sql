-- ─── Categories ───────────────────────────────────────────────────────────────
CREATE TABLE categories (
    id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    name       TEXT NOT NULL,
    icon       TEXT,
    color      TEXT
);

-- ─── Subcategories ────────────────────────────────────────────────────────────
CREATE TABLE subcategories (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    category_id UUID NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
    name        TEXT NOT NULL
);

-- ─── Notes ────────────────────────────────────────────────────────────────────
CREATE TABLE notes (
    id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    category_id    UUID REFERENCES categories(id) ON DELETE SET NULL,
    subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL,
    is_pinned      BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at     TIMESTAMPTZ,
    content        TEXT NOT NULL DEFAULT ''
);

-- ─── Handwritten Notes ────────────────────────────────────────────────────────
CREATE TABLE hnotes (
    id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    category_id    UUID REFERENCES categories(id) ON DELETE SET NULL,
    subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL,
    is_pinned      BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at     TIMESTAMPTZ,
    title          TEXT,
    drawing_key    TEXT,
    preview_key    TEXT
);

-- ─── Todos ────────────────────────────────────────────────────────────────────
CREATE TABLE todos (
    id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    category_id    UUID REFERENCES categories(id) ON DELETE SET NULL,
    subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL,
    is_pinned      BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at     TIMESTAMPTZ,
    name           TEXT NOT NULL,
    due_date       DATE,
    is_completed   BOOLEAN NOT NULL DEFAULT FALSE,
    google_task_id TEXT
);

-- ─── Events ───────────────────────────────────────────────────────────────────
CREATE TABLE events (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    category_id      UUID REFERENCES categories(id) ON DELETE SET NULL,
    subcategory_id   UUID REFERENCES subcategories(id) ON DELETE SET NULL,
    is_pinned        BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at       TIMESTAMPTZ,
    name             TEXT NOT NULL,
    start_date       TIMESTAMPTZ NOT NULL,
    end_date         TIMESTAMPTZ,
    is_all_day       BOOLEAN NOT NULL DEFAULT FALSE,
    google_event_id  TEXT,
    recurrence_rule  TEXT
);

-- ─── Habits ───────────────────────────────────────────────────────────────────
CREATE TABLE habits (
    id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    category_id    UUID REFERENCES categories(id) ON DELETE SET NULL,
    subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL,
    is_pinned      BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at     TIMESTAMPTZ,
    name           TEXT NOT NULL,
    target_days    SMALLINT[]
);

-- ─── Habit Entries ────────────────────────────────────────────────────────────
CREATE TABLE habit_entries (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    habit_id    UUID NOT NULL REFERENCES habits(id) ON DELETE CASCADE,
    logged_date DATE NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (habit_id, logged_date)
);

-- ─── Files ────────────────────────────────────────────────────────────────────
CREATE TABLE files (
    id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    category_id    UUID REFERENCES categories(id) ON DELETE SET NULL,
    subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL,
    is_pinned      BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at     TIMESTAMPTZ,
    name           TEXT NOT NULL,
    storage_key    TEXT NOT NULL,
    thumbnail_key  TEXT,
    mime_type      TEXT NOT NULL,
    size_bytes     INTEGER NOT NULL
);

-- ─── Connections ──────────────────────────────────────────────────────────────
CREATE TABLE connections (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    application      TEXT NOT NULL,
    scopes           TEXT[] NOT NULL,
    display_name     TEXT,
    access_token     TEXT,
    refresh_token    TEXT,
    token_expires_at TIMESTAMPTZ,
    imap_host        TEXT,
    imap_port        INTEGER,
    imap_username    TEXT,
    imap_password    TEXT
);

-- ─── Emails ───────────────────────────────────────────────────────────────────
CREATE TABLE emails (
    id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    category_id    UUID REFERENCES categories(id) ON DELETE SET NULL,
    subcategory_id UUID REFERENCES subcategories(id) ON DELETE SET NULL,
    is_pinned      BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at     TIMESTAMPTZ,
    connection_id  UUID NOT NULL REFERENCES connections(id) ON DELETE CASCADE,
    message_id     TEXT NOT NULL,
    subject        TEXT,
    from_address   TEXT NOT NULL,
    to_addresses   TEXT[] NOT NULL,
    cc_addresses   TEXT[],
    body_text      TEXT,
    body_html      TEXT,
    is_read        BOOLEAN NOT NULL DEFAULT FALSE,
    sent_at        TIMESTAMPTZ
);

-- ─── Email Attachments ────────────────────────────────────────────────────────
CREATE TABLE email_attachments (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    email_id    UUID NOT NULL REFERENCES emails(id) ON DELETE CASCADE,
    filename    TEXT NOT NULL,
    storage_key TEXT NOT NULL,
    mime_type   TEXT NOT NULL,
    size_bytes  INTEGER NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ─── Indexes ──────────────────────────────────────────────────────────────────

-- notes
CREATE INDEX notes_category_id_idx    ON notes(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX notes_subcategory_id_idx ON notes(subcategory_id)  WHERE deleted_at IS NULL;
CREATE INDEX notes_created_at_idx     ON notes(created_at DESC) WHERE deleted_at IS NULL;

-- hnotes
CREATE INDEX hnotes_category_id_idx    ON hnotes(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX hnotes_subcategory_id_idx ON hnotes(subcategory_id)  WHERE deleted_at IS NULL;
CREATE INDEX hnotes_created_at_idx     ON hnotes(created_at DESC) WHERE deleted_at IS NULL;

-- todos
CREATE INDEX todos_category_id_idx    ON todos(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX todos_subcategory_id_idx ON todos(subcategory_id)  WHERE deleted_at IS NULL;
CREATE INDEX todos_created_at_idx     ON todos(created_at DESC) WHERE deleted_at IS NULL;

-- events
CREATE INDEX events_category_id_idx    ON events(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX events_subcategory_id_idx ON events(subcategory_id)  WHERE deleted_at IS NULL;
CREATE INDEX events_created_at_idx     ON events(created_at DESC) WHERE deleted_at IS NULL;

-- habits
CREATE INDEX habits_category_id_idx    ON habits(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX habits_subcategory_id_idx ON habits(subcategory_id)  WHERE deleted_at IS NULL;
CREATE INDEX habits_created_at_idx     ON habits(created_at DESC) WHERE deleted_at IS NULL;

-- files
CREATE INDEX files_category_id_idx    ON files(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX files_subcategory_id_idx ON files(subcategory_id)  WHERE deleted_at IS NULL;
CREATE INDEX files_created_at_idx     ON files(created_at DESC) WHERE deleted_at IS NULL;

-- emails
CREATE INDEX emails_category_id_idx    ON emails(category_id)     WHERE deleted_at IS NULL;
CREATE INDEX emails_subcategory_id_idx ON emails(subcategory_id)  WHERE deleted_at IS NULL;
CREATE INDEX emails_created_at_idx     ON emails(created_at DESC) WHERE deleted_at IS NULL;
CREATE INDEX emails_connection_id_idx  ON emails(connection_id)   WHERE deleted_at IS NULL;
CREATE UNIQUE INDEX emails_message_id_idx ON emails(connection_id, message_id);

-- habit_entries
CREATE INDEX habit_entries_habit_id_idx    ON habit_entries(habit_id);
CREATE INDEX habit_entries_logged_date_idx ON habit_entries(logged_date DESC);
