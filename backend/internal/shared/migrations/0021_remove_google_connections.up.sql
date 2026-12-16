-- Remove the Google account connection (owner 2026-12-16): the Google OAuth
-- connect flow is gone from the API. Stored Google connections (encrypted
-- tokens) are deleted, the single-account unique index that only served the
-- Google upsert goes, and so do the two token columns nothing but Google used
-- (Linear keeps its key in access_token). Linear rows are untouched.
DELETE FROM connections WHERE application = 'google';

DROP INDEX IF EXISTS connections_google_unique_idx;

ALTER TABLE connections
    DROP COLUMN IF EXISTS refresh_token,
    DROP COLUMN IF EXISTS token_expires_at;
