-- WAB-234: remove todos, events and habits from TwoZero.
--
-- The app keeps notes, handwritten notes and files; the three task-style
-- entities and their Google Calendar/Tasks delivery are gone. Links pointing at
-- them are deleted first, then the CHECK constraints are narrowed to the entity
-- types that still exist, then the tables (and their triggers) are dropped.

DELETE FROM links
WHERE entity_a_type IN ('todo', 'event', 'habit')
   OR entity_b_type IN ('todo', 'event', 'habit');

ALTER TABLE links DROP CONSTRAINT links_entity_a_type_check;
ALTER TABLE links DROP CONSTRAINT links_entity_b_type_check;
ALTER TABLE links
    ADD CONSTRAINT links_entity_a_type_check CHECK (entity_a_type IN ('note','hnote','file','email')),
    ADD CONSTRAINT links_entity_b_type_check CHECK (entity_b_type IN ('note','hnote','file','email'));

DROP TRIGGER IF EXISTS habits_updated_at ON habits;
DROP TRIGGER IF EXISTS events_updated_at ON events;
DROP TRIGGER IF EXISTS todos_updated_at ON todos;

DROP TABLE IF EXISTS habit_entries CASCADE;
DROP TABLE IF EXISTS habits CASCADE;
DROP TABLE IF EXISTS events CASCADE;
DROP TABLE IF EXISTS todos CASCADE;
