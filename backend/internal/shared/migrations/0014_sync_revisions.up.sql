-- Delivery order is independent of the device-authored edit clock. An offline
-- edit made yesterday but uploaded today must reach a device that synced today.
CREATE SEQUENCE notes_files_sync_revision;
ALTER TABLE notes ADD COLUMN sync_revision BIGINT NOT NULL DEFAULT nextval('notes_files_sync_revision');
ALTER TABLE files ADD COLUMN sync_revision BIGINT NOT NULL DEFAULT nextval('notes_files_sync_revision');
CREATE INDEX notes_sync_revision_idx ON notes(sync_revision);
CREATE INDEX files_sync_revision_idx ON files(sync_revision);

CREATE FUNCTION stamp_sync_revision() RETURNS TRIGGER AS $$
BEGIN
    NEW.sync_revision = nextval('notes_files_sync_revision');
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER notes_sync_revision BEFORE UPDATE ON notes FOR EACH ROW EXECUTE FUNCTION stamp_sync_revision();
CREATE TRIGGER files_sync_revision BEFORE UPDATE ON files FOR EACH ROW EXECUTE FUNCTION stamp_sync_revision();
