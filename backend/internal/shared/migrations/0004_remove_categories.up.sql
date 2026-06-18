-- ─── Drop category/subcategory indexes ────────────────────────────────────────
DROP INDEX IF EXISTS notes_category_id_idx;
DROP INDEX IF EXISTS notes_subcategory_id_idx;
DROP INDEX IF EXISTS hnotes_category_id_idx;
DROP INDEX IF EXISTS hnotes_subcategory_id_idx;
DROP INDEX IF EXISTS todos_category_id_idx;
DROP INDEX IF EXISTS todos_subcategory_id_idx;
DROP INDEX IF EXISTS events_category_id_idx;
DROP INDEX IF EXISTS events_subcategory_id_idx;
DROP INDEX IF EXISTS habits_category_id_idx;
DROP INDEX IF EXISTS habits_subcategory_id_idx;
DROP INDEX IF EXISTS files_category_id_idx;
DROP INDEX IF EXISTS files_subcategory_id_idx;
DROP INDEX IF EXISTS emails_category_id_idx;
DROP INDEX IF EXISTS emails_subcategory_id_idx;

-- ─── Drop category/subcategory columns ────────────────────────────────────────
ALTER TABLE notes  DROP COLUMN category_id, DROP COLUMN subcategory_id;
ALTER TABLE hnotes DROP COLUMN category_id, DROP COLUMN subcategory_id;
ALTER TABLE todos  DROP COLUMN category_id, DROP COLUMN subcategory_id;
ALTER TABLE events DROP COLUMN category_id, DROP COLUMN subcategory_id;
ALTER TABLE habits DROP COLUMN category_id, DROP COLUMN subcategory_id;
ALTER TABLE files  DROP COLUMN category_id, DROP COLUMN subcategory_id;
ALTER TABLE emails DROP COLUMN category_id, DROP COLUMN subcategory_id;

-- ─── Drop category/subcategory tables ──────────────────────────────────────────
DROP TABLE subcategories;
DROP TABLE categories;
