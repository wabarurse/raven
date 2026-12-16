-- Remove the Google account connection (owner 2026-12-16): the Google OAuth
-- connect flow is gone from the API. Stored Google connections (encrypted
-- tokens) are deleted and the single-account unique index that only served the
-- Google upsert goes. Linear rows are untouched.
--
-- Expand/contract: the `refresh_token` / `token_expires_at` columns STAY for
-- now. The previous API binary still names them in every connections SELECT
-- (list, and the RETURNING of the Linear upsert), and production moves
-- blue/green, so both binaries run against this schema during the switch.
-- A later migration drops the two columns once no old binary is left.
DELETE FROM connections WHERE application = 'google';

DROP INDEX IF EXISTS connections_google_unique_idx;
