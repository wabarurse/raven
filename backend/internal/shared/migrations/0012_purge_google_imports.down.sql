-- WAB-188 purged rows that were imported from Google. A data purge cannot be
-- undone by a migration; the rows are soft-deleted and unlinked, so they can
-- still be recovered by hand from deleted_at. Nothing to do here.
SELECT 1;
