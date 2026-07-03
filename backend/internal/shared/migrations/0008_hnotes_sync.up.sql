-- The sync push endpoint applies a whole device manifest (creates, moves,
-- reorders) in one transaction. Page positions can legitimately pass through
-- duplicate states mid-transaction (two pages swapping positions, a page
-- moving between hnotes), so the uniqueness check must run at COMMIT, not per
-- statement. The constraint name is Postgres's default for the inline
-- UNIQUE (hnote_id, position) in 0003_hnote_pages.
ALTER TABLE hnote_pages DROP CONSTRAINT hnote_pages_hnote_id_position_key;
ALTER TABLE hnote_pages
    ADD CONSTRAINT hnote_pages_hnote_id_position_key
    UNIQUE (hnote_id, position) DEFERRABLE INITIALLY DEFERRED;
