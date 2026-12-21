DROP INDEX IF EXISTS ink_notebooks_folder_idx;
ALTER TABLE ink_notebooks DROP COLUMN IF EXISTS folder_id;
DROP TRIGGER IF EXISTS ink_folders_sync_revision ON ink_folders;
DROP TRIGGER IF EXISTS ink_folders_updated_at ON ink_folders;
DROP TABLE IF EXISTS ink_folders;
