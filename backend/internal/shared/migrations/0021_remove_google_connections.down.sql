-- Restores the schema shape of 0020 (not the deleted Google rows).
ALTER TABLE connections
    ADD COLUMN IF NOT EXISTS refresh_token    TEXT,
    ADD COLUMN IF NOT EXISTS token_expires_at TIMESTAMPTZ;

CREATE UNIQUE INDEX IF NOT EXISTS connections_google_unique_idx
    ON connections(application) WHERE application = 'google';
