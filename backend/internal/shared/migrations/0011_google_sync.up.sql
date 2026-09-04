-- Conflict metadata lets the worker distinguish a local edit from the metadata
-- update performed after a successful Google write.
ALTER TABLE events
    ADD COLUMN google_updated_at TIMESTAMPTZ,
    ADD COLUMN google_synced_at TIMESTAMPTZ;

ALTER TABLE todos
    ADD COLUMN google_updated_at TIMESTAMPTZ,
    ADD COLUMN google_synced_at TIMESTAMPTZ;

-- A Google task ID is the durable delivery receipt for a completed habit day.
ALTER TABLE habit_entries
    ADD COLUMN google_task_id TEXT;

CREATE UNIQUE INDEX events_google_event_id_unique_idx
    ON events (google_event_id)
    WHERE google_event_id IS NOT NULL AND google_event_id <> '';

CREATE UNIQUE INDEX todos_google_task_id_unique_idx
    ON todos (google_task_id)
    WHERE google_task_id IS NOT NULL AND google_task_id <> '';

CREATE UNIQUE INDEX habit_entries_google_task_id_unique_idx
    ON habit_entries (google_task_id)
    WHERE google_task_id IS NOT NULL AND google_task_id <> '';
