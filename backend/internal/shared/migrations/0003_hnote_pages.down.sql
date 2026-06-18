ALTER TABLE hnotes ADD COLUMN drawing_key TEXT;

UPDATE hnotes h
SET drawing_key = p.drawing_key
FROM hnote_pages p
WHERE p.hnote_id = h.id AND p.position = 0;

DROP TABLE IF EXISTS hnote_pages CASCADE;
