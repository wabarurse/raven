DROP TRIGGER IF EXISTS connections_updated_at ON connections;
DROP TRIGGER IF EXISTS emails_updated_at ON emails;
DROP TRIGGER IF EXISTS files_updated_at ON files;
DROP TRIGGER IF EXISTS habits_updated_at ON habits;
DROP TRIGGER IF EXISTS events_updated_at ON events;
DROP TRIGGER IF EXISTS todos_updated_at ON todos;
DROP TRIGGER IF EXISTS hnotes_updated_at ON hnotes;
DROP TRIGGER IF EXISTS notes_updated_at ON notes;

DROP FUNCTION IF EXISTS set_updated_at();
