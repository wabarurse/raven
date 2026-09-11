DROP TRIGGER notes_title ON notes;
DROP TRIGGER hnotes_title ON hnotes;
DROP FUNCTION set_note_title();
DROP SEQUENCE notes_title_seq;
DROP SEQUENCE hnotes_title_seq;
ALTER TABLE notes DROP COLUMN title;
ALTER TABLE hnotes ALTER COLUMN title DROP NOT NULL;
