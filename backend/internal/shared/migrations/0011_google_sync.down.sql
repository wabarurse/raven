DROP INDEX IF EXISTS habit_entries_google_task_id_unique_idx;
DROP INDEX IF EXISTS todos_google_task_id_unique_idx;
DROP INDEX IF EXISTS events_google_event_id_unique_idx;

ALTER TABLE habit_entries DROP COLUMN IF EXISTS google_task_id;
ALTER TABLE todos DROP COLUMN IF EXISTS google_synced_at, DROP COLUMN IF EXISTS google_updated_at;
ALTER TABLE events DROP COLUMN IF EXISTS google_synced_at, DROP COLUMN IF EXISTS google_updated_at;
