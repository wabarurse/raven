-- WAB-45: a note is private until the user publishes it. The share page at
-- /share/note/{id} serves only rows where this is true; everything else 404s,
-- so a link that was copied before the note was un-published stops working.
ALTER TABLE notes ADD COLUMN is_public BOOLEAN NOT NULL DEFAULT FALSE;
