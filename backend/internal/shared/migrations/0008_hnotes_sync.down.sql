ALTER TABLE hnote_pages DROP CONSTRAINT hnote_pages_hnote_id_position_key;
ALTER TABLE hnote_pages
    ADD CONSTRAINT hnote_pages_hnote_id_position_key
    UNIQUE (hnote_id, position);
