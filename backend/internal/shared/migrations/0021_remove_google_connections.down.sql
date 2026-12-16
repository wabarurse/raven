-- Restores the schema shape of 0020 (not the deleted Google rows).
CREATE UNIQUE INDEX IF NOT EXISTS connections_google_unique_idx
    ON connections(application) WHERE application = 'google';
