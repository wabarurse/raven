-- Recreate the todo/event/habit tables as they stood after migration 0011
-- (post-0004: no category/subcategory columns) and widen the link CHECK
-- constraints again. The rows themselves are gone for good — a down migration
-- restores the schema, not the data.

CREATE TABLE todos (
    id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    is_pinned         BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at        TIMESTAMPTZ,
    name              TEXT NOT NULL,
    due_date          DATE,
    is_completed      BOOLEAN NOT NULL DEFAULT FALSE,
    google_task_id    TEXT,
    google_updated_at TIMESTAMPTZ,
    google_synced_at  TIMESTAMPTZ
);

CREATE TABLE events (
    id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    is_pinned         BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at        TIMESTAMPTZ,
    name              TEXT NOT NULL,
    start_date        TIMESTAMPTZ NOT NULL,
    end_date          TIMESTAMPTZ,
    is_all_day        BOOLEAN NOT NULL DEFAULT FALSE,
    google_event_id   TEXT,
    recurrence_rule   TEXT,
    google_updated_at TIMESTAMPTZ,
    google_synced_at  TIMESTAMPTZ
);

CREATE TABLE habits (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    is_pinned   BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at  TIMESTAMPTZ,
    name        TEXT NOT NULL,
    target_days SMALLINT[]
);

CREATE TABLE habit_entries (
    id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    habit_id       UUID NOT NULL REFERENCES habits(id) ON DELETE CASCADE,
    logged_date    DATE NOT NULL,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    google_task_id TEXT,
    UNIQUE (habit_id, logged_date)
);

CREATE INDEX todos_created_at_idx  ON todos(created_at DESC)  WHERE deleted_at IS NULL;
CREATE INDEX events_created_at_idx ON events(created_at DESC) WHERE deleted_at IS NULL;
CREATE INDEX habits_created_at_idx ON habits(created_at DESC) WHERE deleted_at IS NULL;
CREATE INDEX habit_entries_habit_id_idx    ON habit_entries(habit_id);
CREATE INDEX habit_entries_logged_date_idx ON habit_entries(logged_date DESC);

CREATE UNIQUE INDEX events_google_event_id_unique_idx
    ON events (google_event_id)
    WHERE google_event_id IS NOT NULL AND google_event_id <> '';
CREATE UNIQUE INDEX todos_google_task_id_unique_idx
    ON todos (google_task_id)
    WHERE google_task_id IS NOT NULL AND google_task_id <> '';
CREATE UNIQUE INDEX habit_entries_google_task_id_unique_idx
    ON habit_entries (google_task_id)
    WHERE google_task_id IS NOT NULL AND google_task_id <> '';

CREATE TRIGGER todos_updated_at
    BEFORE UPDATE ON todos
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER events_updated_at
    BEFORE UPDATE ON events
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER habits_updated_at
    BEFORE UPDATE ON habits
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

ALTER TABLE links DROP CONSTRAINT links_entity_a_type_check;
ALTER TABLE links DROP CONSTRAINT links_entity_b_type_check;
ALTER TABLE links
    ADD CONSTRAINT links_entity_a_type_check CHECK (entity_a_type IN ('note','hnote','todo','event','habit','file','email')),
    ADD CONSTRAINT links_entity_b_type_check CHECK (entity_b_type IN ('note','hnote','todo','event','habit','file','email'));
