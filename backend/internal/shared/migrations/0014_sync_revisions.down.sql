DROP TRIGGER IF EXISTS notes_sync_revision ON notes;
DROP TRIGGER IF EXISTS files_sync_revision ON files;
DROP FUNCTION IF EXISTS stamp_sync_revision();
ALTER TABLE notes DROP COLUMN sync_revision;
ALTER TABLE files DROP COLUMN sync_revision;
DROP SEQUENCE notes_files_sync_revision;
