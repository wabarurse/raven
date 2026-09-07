-- WAB-188: TwoZero is the source of truth for events and todos; the worker
-- only pushes them to Google Calendar / Google Tasks. The WAB-177 merge also
-- imported every Google-native item. Delete those rows.
--
-- An imported row is the only kind whose created_at equals its
-- google_synced_at: ImportGoogleEvent / ImportGoogleTask stamped both with the
-- same NOW() in one INSERT, whereas a row created in TwoZero is inserted by the
-- API and marked synced by a later worker cycle. Imported rows that were edited
-- or completed after import lost that fingerprint; the worker removes those
-- from Google's side (a linked item without TwoZero's marker was never created
-- by TwoZero — see internal/googlesync/service.go).
--
-- Soft delete (the app's own delete semantics) and clear the Google link in the
-- same statement: a deleted row that still carries its Google ID would make the
-- worker delete the original from the user's Google account.
UPDATE events
SET deleted_at = NOW(), google_event_id = NULL, google_updated_at = NULL
WHERE deleted_at IS NULL
  AND google_event_id IS NOT NULL AND google_event_id <> ''
  AND google_synced_at = created_at;

UPDATE todos
SET deleted_at = NOW(), google_task_id = NULL, google_updated_at = NULL
WHERE deleted_at IS NULL
  AND google_task_id IS NOT NULL AND google_task_id <> ''
  AND google_synced_at = created_at;
