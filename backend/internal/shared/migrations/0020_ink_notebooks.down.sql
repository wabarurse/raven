DROP TRIGGER IF EXISTS ink_notebooks_sync_revision ON ink_notebooks;
DROP TRIGGER IF EXISTS ink_notebooks_updated_at ON ink_notebooks;
DROP FUNCTION IF EXISTS stamp_ink_notebook_revision();
DROP TABLE IF EXISTS ink_notebooks;
DROP SEQUENCE IF EXISTS ink_notebooks_sync_revision;
