package inknotes

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/shared"
)

type pgRepository struct{ pool *pgxpool.Pool }

func NewRepository(pool *pgxpool.Pool) *pgRepository { return &pgRepository{pool: pool} }

const columns = `id, title, bookmarked, page_count, cover_tone, has_cover, manifest_hash, pages, assets,
	created_at, edited_at, sync_revision, deleted_at, folder_id`

type scanner interface{ Scan(dest ...any) error }

func scanRow(row scanner) (Stored, error) {
	var (
		s                 Stored
		pages, assets     []byte
		deletedAt         *time.Time
		createdAt, edited time.Time
	)
	if err := row.Scan(&s.ID, &s.Title, &s.Bookmarked, &s.PageCount, &s.CoverTone, &s.HasCover, &s.ManifestHash,
		&pages, &assets, &createdAt, &edited, &s.Revision, &deletedAt, &s.FolderID.ID); err != nil {
		return Stored{}, err
	}
	s.CreatedAt, s.EditedAt = createdAt, edited
	s.FolderID.Set = true
	s.Deleted = deletedAt != nil
	s.Notebook.Deleted = s.Deleted
	s.Pages = []PageRef{}
	s.Assets = []string{}
	if err := json.Unmarshal(pages, &s.Pages); err != nil {
		return Stored{}, err
	}
	if err := json.Unmarshal(assets, &s.Assets); err != nil {
		return Stored{}, err
	}
	return s, nil
}

// Apply: one transaction per notebook, serialised per id by an advisory lock (two devices pushing the
// same notebook at once, or the first push of an id racing itself, cannot both read "no row").
func (r *pgRepository) Apply(ctx context.Context, in Notebook, decide func(existing *Stored) Decision) (PushResult, error) {
	tx, err := r.pool.Begin(ctx)
	if err != nil {
		return PushResult{}, shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, "ink_notebooks:"+in.ID); err != nil {
		return PushResult{}, shared.DBError(err)
	}

	// The folder is resolved (and its row share-locked, so a delete of it waits for this push) BEFORE the notebook's row is locked: the folder
	// delete locks the folder, then the notebooks in it, and the same order here keeps the two from waiting on each other.
	folder, err := resolveNotebookFolder(ctx, tx, in)
	if err != nil {
		return PushResult{}, err
	}

	var existing *Stored
	row, err := scanRow(tx.QueryRow(ctx, `SELECT `+columns+` FROM ink_notebooks WHERE id = $1 FOR UPDATE`, in.ID))
	switch {
	case err == nil:
		existing = &row
	case errors.Is(err, pgx.ErrNoRows):
	default:
		return PushResult{}, shared.DBError(err)
	}

	d := decide(existing)
	res := PushResult{ID: in.ID, Status: StatusApplied, Conflict: d.Conflict}
	if existing != nil {
		res.FolderID = existing.FolderID.ID
	}
	switch d.Action {
	case ActionNone:
		if existing != nil {
			res.Revision = existing.Revision
		}
	case ActionReject:
		res.Status = StatusRejected
		res.Revision = existing.Revision
		res.Server = &existing.Notebook
		res.Server.Deleted = existing.Deleted
	case ActionWrite:
		if d.Conflict && existing != nil && !existing.Deleted {
			// The push replaces a version the device never saw: it gets that version back (its blobs stay, named by content) and keeps it
			// as a copy, so the other device's edit is not lost.
			replaced := existing.Notebook
			res.Server = &replaced
		}
		pages, _ := json.Marshal(in.Pages)
		assets, _ := json.Marshal(in.Assets)
		if in.Pages == nil {
			pages = []byte("[]")
		}
		if in.Assets == nil {
			assets = []byte("[]")
		}
		if existing == nil {
			err = tx.QueryRow(ctx, `
				INSERT INTO ink_notebooks (id, title, bookmarked, page_count, cover_tone, has_cover, manifest_hash, pages, assets, created_at, edited_at, deleted_at, folder_id)
				VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, CASE WHEN $12 THEN NOW() END, $13)
				RETURNING sync_revision, folder_id`,
				in.ID, in.Title, in.Bookmarked, in.PageCount, in.CoverTone, in.HasCover, in.ManifestHash, pages, assets,
				in.CreatedAt, in.EditedAt, in.Deleted, folder).Scan(&res.Revision, &res.FolderID)
		} else if in.Deleted {
			// A delete changes nothing but the tombstone and the edit clock: the content stays recoverable.
			err = tx.QueryRow(ctx, `UPDATE ink_notebooks SET deleted_at = NOW(), edited_at = $2 WHERE id = $1 RETURNING sync_revision, folder_id`,
				in.ID, in.EditedAt).Scan(&res.Revision, &res.FolderID)
		} else {
			// A push of a live notebook revives a deleted one (a device that edited it after the deletion won).
			err = tx.QueryRow(ctx, `
				UPDATE ink_notebooks SET title = $2, bookmarked = $3, page_count = $4, cover_tone = $5, has_cover = $6,
					manifest_hash = $7, pages = $8, assets = $9, edited_at = $10, deleted_at = NULL,
					folder_id = CASE WHEN $11 THEN $12::uuid ELSE (SELECT f.id FROM ink_folders f WHERE f.id = ink_notebooks.folder_id AND f.deleted_at IS NULL) END
				WHERE id = $1 RETURNING sync_revision, folder_id`,
				in.ID, in.Title, in.Bookmarked, in.PageCount, in.CoverTone, in.HasCover, in.ManifestHash, pages, assets,
				in.EditedAt, in.FolderID.Set, folder).Scan(&res.Revision, &res.FolderID)
		}
		if err != nil {
			return PushResult{}, shared.DBError(err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return PushResult{}, shared.DBError(err)
	}
	return res, nil
}

// LivePages and RecentlyDeleted are what the page pictures need to know (PageSource, previews.go).
func (r *pgRepository) LivePages(ctx context.Context, id string) ([]PageRef, bool, error) {
	var pages []PageRef
	err := r.pool.QueryRow(ctx, `SELECT pages FROM ink_notebooks WHERE id = $1 AND deleted_at IS NULL`, id).Scan(&pages)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, shared.DBError(err)
	}
	return pages, true, nil
}

func (r *pgRepository) RecentlyDeleted(ctx context.Context) ([]string, error) {
	rows, err := r.pool.Query(ctx, `SELECT id::text FROM ink_notebooks WHERE deleted_at > NOW() - INTERVAL '1 hour'`)
	if err != nil {
		return nil, shared.DBError(err)
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// Changes. Every list query filters deleted_at IS NULL; the tombstone queries below are the one deliberate exception: they read ONLY the id,
// revision and edit clock of deleted rows, so a device that was offline learns the notebook (or folder) is gone (ravenh's pull has no such need: it
// never deletes locally).
//
// The cursor must never pass a change the device has not been given. sync_revision comes from a sequence, and a sequence is not commit order:
// a push that took revision 10 can commit after one that took 11. So, as the notes sync does (internal/sync), the pull waits for the writers
// in flight (SHARE lock: pushes queue behind it for the length of a few reads), reads the highest revision, and reads only up to it, all in
// one transaction. Folders and notebooks share one sequence and are locked together, folders first: every writer that touches both (a folder
// delete moves its notebooks) takes them in that order, so none waits on the pull and the pull on it.
func (r *pgRepository) Changes(ctx context.Context, since int64) (ChangeSet, error) {
	tx, err := r.pool.Begin(ctx)
	if err != nil {
		return ChangeSet{}, shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `LOCK TABLE ink_folders, ink_notebooks IN SHARE MODE`); err != nil {
		return ChangeSet{}, shared.DBError(err)
	}
	var out ChangeSet
	if err := tx.QueryRow(ctx, `SELECT GREATEST((SELECT COALESCE(MAX(sync_revision), 0) FROM ink_notebooks), (SELECT COALESCE(MAX(sync_revision), 0) FROM ink_folders))`).Scan(&out.Highest); err != nil {
		return ChangeSet{}, shared.DBError(err)
	}
	rows, err := tx.Query(ctx, `SELECT `+columns+` FROM ink_notebooks WHERE deleted_at IS NULL AND sync_revision > $1 AND sync_revision <= $2 ORDER BY sync_revision`, since, out.Highest)
	if err != nil {
		return ChangeSet{}, shared.DBError(err)
	}
	for rows.Next() {
		s, err := scanRow(rows)
		if err != nil {
			rows.Close()
			return ChangeSet{}, shared.DBError(err)
		}
		out.Notebooks = append(out.Notebooks, s.Notebook)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return ChangeSet{}, shared.DBError(err)
	}
	if out.Deleted, err = readTombstones(ctx, tx, `ink_notebooks`, since, out.Highest); err != nil {
		return ChangeSet{}, err
	}
	if out.Folders, err = readFolders(ctx, tx, since, out.Highest); err != nil {
		return ChangeSet{}, err
	}
	if out.DeletedFolders, err = readTombstones(ctx, tx, `ink_folders`, since, out.Highest); err != nil {
		return ChangeSet{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return ChangeSet{}, shared.DBError(err)
	}
	return out, nil
}

func readTombstones(ctx context.Context, tx pgx.Tx, table string, since, highest int64) ([]Tombstone, error) {
	rows, err := tx.Query(ctx, `SELECT id, sync_revision, edited_at FROM `+table+` WHERE deleted_at IS NOT NULL AND sync_revision > $1 AND sync_revision <= $2 ORDER BY sync_revision`, since, highest)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()
	var out []Tombstone
	for rows.Next() {
		var t Tombstone
		if err := rows.Scan(&t.ID, &t.Revision, &t.EditedAt); err != nil {
			return nil, shared.DBError(err)
		}
		out = append(out, t)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	return out, nil
}
