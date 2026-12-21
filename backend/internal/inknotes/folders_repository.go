package inknotes

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/wabarurse/raven/internal/shared"
)

// The folder tree's rules live here and run on WRITE only: a read never walks the tree (the pull is a flat read of rows by revision).
//
//   - every folder write takes one transaction-wide advisory lock, so two devices moving folders at the same time cannot each pass the cycle
//     check against a tree the other is about to change, and the sibling-name check below cannot race (folder writes are rare and small);
//   - the parent must exist; a parent that was deleted meanwhile is replaced by the nearest folder above it that is not;
//   - a folder cannot be moved into itself or its own subfolders, and the tree is at most 32 levels deep (checked up from the parent and down
//     from the moved folder, both by recursive CTEs capped at that depth);
//   - two live siblings never share a name (case-insensitively): the unique index is the guard, and the pre-check below gives the folder that
//     arrives second a " 2", " 3" … suffix instead of failing the push, so an offline device is never stuck on a name another device took.

const folderColumns = `id, parent_id, name, created_at, edited_at, sync_revision, deleted_at`

func scanFolder(row interface{ Scan(dest ...any) error }) (StoredFolder, error) {
	var (
		f         StoredFolder
		deletedAt *time.Time
	)
	if err := row.Scan(&f.ID, &f.ParentID, &f.Name, &f.CreatedAt, &f.EditedAt, &f.Revision, &deletedAt); err != nil {
		return StoredFolder{}, err
	}
	f.Deleted = deletedAt != nil
	f.Folder.Deleted = f.Deleted
	return f, nil
}

func readFolders(ctx context.Context, tx pgx.Tx, since, highest int64) ([]Folder, error) {
	rows, err := tx.Query(ctx, `SELECT `+folderColumns+` FROM ink_folders WHERE deleted_at IS NULL AND sync_revision > $1 AND sync_revision <= $2 ORDER BY sync_revision`, since, highest)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()
	var out []Folder
	for rows.Next() {
		f, err := scanFolder(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		out = append(out, f.Folder)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	return out, nil
}

// chainUp reads the folders from `from` up to the top, at most maxFolderDepth of them (a recursive CTE: write path only). The first is `from`
// itself; an empty chain means there is no such folder.
func chainUp(ctx context.Context, tx pgx.Tx, from string) ([]Link, error) {
	rows, err := tx.Query(ctx, `
		WITH RECURSIVE up AS (
			SELECT id, parent_id, deleted_at, 1 AS depth FROM ink_folders WHERE id = $1
			UNION ALL
			SELECT f.id, f.parent_id, f.deleted_at, up.depth + 1 FROM ink_folders f JOIN up ON f.id = up.parent_id WHERE up.depth < $2
		)
		SELECT id, deleted_at IS NULL, parent_id FROM up ORDER BY depth`, from, maxFolderDepth)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()
	var chain []Link
	for rows.Next() {
		var l Link
		if err := rows.Scan(&l.ID, &l.Live, &l.Above); err != nil {
			return nil, shared.DBError(err)
		}
		chain = append(chain, l)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	return chain, nil
}

// placeUnder resolves a requested parent: nil is the top; an id must exist and becomes the nearest folder at or above it that is not deleted.
func placeUnder(ctx context.Context, tx pgx.Tx, parent *string, self string) (Placement, error) {
	if parent == nil {
		return Placement{}, nil
	}
	chain, err := chainUp(ctx, tx, *parent)
	if err != nil {
		return Placement{}, err
	}
	if len(chain) == 0 {
		return Placement{}, shared.Validation("the folder does not exist")
	}
	return Place(chain, self)
}

// resolveNotebookFolder is the folder a pushed notebook is stored in: nil when the push leaves it alone or puts it at the top, else the nearest
// live folder at or above the requested one. The requested folder's row is share-locked (see Apply) so a delete of it cannot slip past.
func resolveNotebookFolder(ctx context.Context, tx pgx.Tx, in Notebook) (*string, error) {
	if !in.FolderID.Set || in.FolderID.ID == nil || in.Deleted {
		return nil, nil
	}
	var found string
	if err := tx.QueryRow(ctx, `SELECT id FROM ink_folders WHERE id = $1 FOR SHARE`, *in.FolderID.ID).Scan(&found); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, shared.Validation("the folder does not exist")
		}
		return nil, shared.DBError(err)
	}
	p, err := placeUnder(ctx, tx, in.FolderID.ID, "")
	if err != nil {
		return nil, err
	}
	return p.Parent, nil
}

// subtreeHeight is the number of levels of live folders below `id` (0: none), capped at the maximum depth.
func subtreeHeight(ctx context.Context, tx pgx.Tx, id string) (int, error) {
	var height int
	err := tx.QueryRow(ctx, `
		WITH RECURSIVE down AS (
			SELECT id, 1 AS depth FROM ink_folders WHERE parent_id = $1 AND deleted_at IS NULL
			UNION ALL
			SELECT f.id, down.depth + 1 FROM ink_folders f JOIN down ON f.parent_id = down.id WHERE f.deleted_at IS NULL AND down.depth < $2
		)
		SELECT COALESCE(MAX(depth), 0) FROM down`, id, maxFolderDepth).Scan(&height)
	if err != nil {
		return 0, shared.DBError(err)
	}
	return height, nil
}

// freeName is `name`, or `name 2`, `name 3` … : the first one no live sibling under `parent` has (whatever the case). `except` is the folder
// being named (its own row does not count against it).
func freeName(ctx context.Context, tx pgx.Tx, parent *string, name, except string) (string, error) {
	candidate := name
	for n := 2; n < 10000; n++ {
		var taken bool
		// `parent_id = $1` and `parent_id IS NULL` are the two shapes the sibling index serves (IS NOT DISTINCT FROM would scan the table).
		query := `SELECT EXISTS (SELECT 1 FROM ink_folders WHERE parent_id = $1::uuid AND lower(name) = lower($2) AND deleted_at IS NULL AND id <> $3::uuid)`
		if parent == nil {
			query = `SELECT EXISTS (SELECT 1 FROM ink_folders WHERE parent_id IS NULL AND $1::uuid IS NULL AND lower(name) = lower($2) AND deleted_at IS NULL AND id <> $3::uuid)`
		}
		if err := tx.QueryRow(ctx, query, parent, candidate, except).Scan(&taken); err != nil {
			return "", shared.DBError(err)
		}
		if !taken {
			return candidate, nil
		}
		candidate = suffixedName(name, n)
	}
	return "", shared.Validation("too many folders with this name")
}

func (r *pgRepository) ApplyFolder(ctx context.Context, in Folder, decide func(existing *StoredFolder) Decision) (FolderResult, error) {
	tx, err := r.pool.Begin(ctx)
	if err != nil {
		return FolderResult{}, shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext('ink_folders'))`); err != nil {
		return FolderResult{}, shared.DBError(err)
	}

	var existing *StoredFolder
	row, err := scanFolder(tx.QueryRow(ctx, `SELECT `+folderColumns+` FROM ink_folders WHERE id = $1 FOR UPDATE`, in.ID))
	switch {
	case err == nil:
		existing = &row
	case errors.Is(err, pgx.ErrNoRows):
	default:
		return FolderResult{}, shared.DBError(err)
	}

	d := decide(existing)
	if existing != nil && !existing.Deleted && !in.Deleted && existing.Name == in.Name && sameParent(existing.ParentID, in.ParentID) {
		// The very folder the server has (a client that makes its tree again, a retry after a lost answer): nothing to write, so no revision is
		// spent and no device pulls a change.
		d = Decision{Action: ActionNone}
	}
	res := FolderResult{ID: in.ID, Status: StatusApplied, Conflict: d.Conflict}
	switch d.Action {
	case ActionNone:
		if existing != nil {
			res.Revision = existing.Revision
		}
	case ActionReject:
		res.Status, res.Revision = StatusRejected, existing.Revision
		server := existing.Folder
		server.Deleted = existing.Deleted
		res.Server = &server
	case ActionWrite:
		if in.Deleted {
			res.Revision, err = deleteFolder(ctx, tx, in, existing)
		} else {
			res.Revision, res.Server, err = writeFolder(ctx, tx, in, existing)
		}
		if err != nil {
			return FolderResult{}, err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return FolderResult{}, shared.DBError(err)
	}
	return res, nil
}

// writeFolder creates a folder, or renames / moves it (a push of a live folder revives a deleted one). It returns the revision and, when the
// stored folder differs from the pushed one, the stored one.
func writeFolder(ctx context.Context, tx pgx.Tx, in Folder, existing *StoredFolder) (int64, *Folder, error) {
	height := 0
	if existing != nil {
		var err error
		if height, err = subtreeHeight(ctx, tx, in.ID); err != nil {
			return 0, nil, err
		}
	}
	place, err := placeWithin(ctx, tx, in.ParentID, in.ID, height)
	if existing != nil && (errors.Is(err, errFolderCycle) || errors.Is(err, errFolderTooDeep)) {
		// Two devices moved folders under each other (or made the tree too deep) while offline, and the other one's move arrived first. The
		// device cannot know, and a refused push would be re-sent on every sync and stop it for good: the move loses instead, the folder stays
		// where the server has it (the rest of the edit, a rename, still applies) and the answer's `server` row tells the device.
		place, err = placeWithin(ctx, tx, existing.ParentID, in.ID, height)
	}
	if err != nil {
		return 0, nil, err
	}
	name, err := freeName(ctx, tx, place.Parent, in.Name, in.ID)
	if err != nil {
		return 0, nil, err
	}
	var stored Folder
	if existing == nil {
		stored = Folder{ID: in.ID, ParentID: place.Parent, Name: name, CreatedAt: in.CreatedAt, EditedAt: in.EditedAt}
		err = tx.QueryRow(ctx, `INSERT INTO ink_folders (id, parent_id, name, created_at, edited_at) VALUES ($1, $2, $3, $4, $5) RETURNING sync_revision`,
			in.ID, place.Parent, name, in.CreatedAt, in.EditedAt).Scan(&stored.Revision)
	} else {
		stored = Folder{ID: in.ID, ParentID: place.Parent, Name: name, CreatedAt: existing.CreatedAt, EditedAt: in.EditedAt}
		err = tx.QueryRow(ctx, `UPDATE ink_folders SET parent_id = $2, name = $3, edited_at = $4, deleted_at = NULL WHERE id = $1 RETURNING sync_revision`,
			in.ID, place.Parent, name, in.EditedAt).Scan(&stored.Revision)
	}
	if err != nil {
		return 0, nil, shared.DBError(err)
	}
	if name == in.Name && sameParent(place.Parent, in.ParentID) {
		return stored.Revision, nil, nil
	}
	return stored.Revision, &stored, nil
}

// placeWithin is placeUnder plus the depth cap for a folder with `height` levels of folders below it.
func placeWithin(ctx context.Context, tx pgx.Tx, parent *string, self string, height int) (Placement, error) {
	place, err := placeUnder(ctx, tx, parent, self)
	if err != nil {
		return Placement{}, err
	}
	if place.Depth+1+height > maxFolderDepth {
		return Placement{}, errFolderTooDeep
	}
	return place, nil
}

func sameParent(a, b *string) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return *a == *b
}

// deleteFolder tombstones a folder. Its notebooks and subfolders go up to its parent in the same transaction (each change gets a revision of
// its own, so every device pulls the move together with the tombstone), or, with DeleteContents, are tombstoned with it, at any depth.
func deleteFolder(ctx context.Context, tx pgx.Tx, in Folder, existing *StoredFolder) (int64, error) {
	if in.DeleteContents {
		return deleteFolderWithContents(ctx, tx, in)
	}
	place, err := placeUnder(ctx, tx, existing.ParentID, "")
	if err != nil {
		return 0, err
	}
	rows, err := tx.Query(ctx, `SELECT id, name FROM ink_folders WHERE parent_id = $1 AND deleted_at IS NULL ORDER BY lower(name), id FOR UPDATE`, in.ID)
	if err != nil {
		return 0, shared.DBError(err)
	}
	type child struct{ id, name string }
	var children []child
	for rows.Next() {
		var c child
		if err := rows.Scan(&c.id, &c.name); err != nil {
			rows.Close()
			return 0, shared.DBError(err)
		}
		children = append(children, c)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return 0, shared.DBError(err)
	}
	// The folder's own name is freed first, so a subfolder may take it (a folder "a" holding a folder "a" is "a" at the level above).
	var revision int64
	if err := tx.QueryRow(ctx, `UPDATE ink_folders SET deleted_at = NOW(), edited_at = $2 WHERE id = $1 RETURNING sync_revision`, in.ID, in.EditedAt).Scan(&revision); err != nil {
		return 0, shared.DBError(err)
	}
	for _, c := range children {
		name, err := freeName(ctx, tx, place.Parent, c.name, c.id)
		if err != nil {
			return 0, err
		}
		if _, err := tx.Exec(ctx, `UPDATE ink_folders SET parent_id = $2, name = $3 WHERE id = $1`, c.id, place.Parent, name); err != nil {
			return 0, shared.DBError(err)
		}
	}
	if _, err := tx.Exec(ctx, `UPDATE ink_notebooks SET folder_id = $2 WHERE folder_id = $1 AND deleted_at IS NULL`, in.ID, place.Parent); err != nil {
		return 0, shared.DBError(err)
	}
	return revision, nil
}

func deleteFolderWithContents(ctx context.Context, tx pgx.Tx, in Folder) (int64, error) {
	rows, err := tx.Query(ctx, `
		WITH RECURSIVE down AS (
			SELECT id, 1 AS depth FROM ink_folders WHERE id = $1
			UNION ALL
			SELECT f.id, down.depth + 1 FROM ink_folders f JOIN down ON f.parent_id = down.id WHERE f.deleted_at IS NULL AND down.depth <= $2
		)
		SELECT id FROM down`, in.ID, maxFolderDepth)
	if err != nil {
		return 0, shared.DBError(err)
	}
	var ids []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return 0, shared.DBError(err)
		}
		ids = append(ids, id)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return 0, shared.DBError(err)
	}
	if _, err := tx.Exec(ctx, `UPDATE ink_folders SET deleted_at = NOW(), edited_at = $2 WHERE id = ANY($1::uuid[]) AND id <> $3 AND deleted_at IS NULL`, ids, in.EditedAt, in.ID); err != nil {
		return 0, shared.DBError(err)
	}
	if _, err := tx.Exec(ctx, `UPDATE ink_notebooks SET deleted_at = NOW(), edited_at = $2 WHERE folder_id = ANY($1::uuid[]) AND deleted_at IS NULL`, ids, in.EditedAt); err != nil {
		return 0, shared.DBError(err)
	}
	var revision int64
	if err := tx.QueryRow(ctx, `UPDATE ink_folders SET deleted_at = NOW(), edited_at = $2 WHERE id = $1 RETURNING sync_revision`, in.ID, in.EditedAt).Scan(&revision); err != nil {
		return 0, shared.DBError(err)
	}
	return revision, nil
}
