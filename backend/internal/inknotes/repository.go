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

func NewRepository(pool *pgxpool.Pool) Repository { return &pgRepository{pool: pool} }

const columns = `id, title, bookmarked, page_count, cover_tone, has_cover, manifest_hash, pages, assets,
	created_at, edited_at, sync_revision, deleted_at`

type scanner interface{ Scan(dest ...any) error }

func scanRow(row scanner) (Stored, error) {
	var (
		s                 Stored
		pages, assets     []byte
		deletedAt         *time.Time
		createdAt, edited time.Time
	)
	if err := row.Scan(&s.ID, &s.Title, &s.Bookmarked, &s.PageCount, &s.CoverTone, &s.HasCover, &s.ManifestHash,
		&pages, &assets, &createdAt, &edited, &s.Revision, &deletedAt); err != nil {
		return Stored{}, err
	}
	s.CreatedAt, s.EditedAt = createdAt, edited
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
				INSERT INTO ink_notebooks (id, title, bookmarked, page_count, cover_tone, has_cover, manifest_hash, pages, assets, created_at, edited_at, deleted_at)
				VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, CASE WHEN $12 THEN NOW() END)
				RETURNING sync_revision`,
				in.ID, in.Title, in.Bookmarked, in.PageCount, in.CoverTone, in.HasCover, in.ManifestHash, pages, assets,
				in.CreatedAt, in.EditedAt, in.Deleted).Scan(&res.Revision)
		} else if in.Deleted {
			// A delete changes nothing but the tombstone and the edit clock: the content stays recoverable.
			err = tx.QueryRow(ctx, `UPDATE ink_notebooks SET deleted_at = NOW(), edited_at = $2 WHERE id = $1 RETURNING sync_revision`,
				in.ID, in.EditedAt).Scan(&res.Revision)
		} else {
			// A push of a live notebook revives a deleted one (a device that edited it after the deletion won).
			err = tx.QueryRow(ctx, `
				UPDATE ink_notebooks SET title = $2, bookmarked = $3, page_count = $4, cover_tone = $5, has_cover = $6,
					manifest_hash = $7, pages = $8, assets = $9, edited_at = $10, deleted_at = NULL
				WHERE id = $1 RETURNING sync_revision`,
				in.ID, in.Title, in.Bookmarked, in.PageCount, in.CoverTone, in.HasCover, in.ManifestHash, pages, assets,
				in.EditedAt).Scan(&res.Revision)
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

// Changes. Every list query filters deleted_at IS NULL; the tombstone query below is the one deliberate
// exception: it reads ONLY the id and revision of deleted rows, so a device that was offline learns the
// notebook is gone (ravenh's pull has no such need: it never deletes locally).
func (r *pgRepository) Changes(ctx context.Context, since int64) ([]Notebook, []Tombstone, int64, error) {
	rows, err := r.pool.Query(ctx, `SELECT `+columns+` FROM ink_notebooks WHERE deleted_at IS NULL AND sync_revision > $1 ORDER BY sync_revision`, since)
	if err != nil {
		return nil, nil, 0, shared.DBError(err)
	}
	defer rows.Close()
	var live []Notebook
	for rows.Next() {
		s, err := scanRow(rows)
		if err != nil {
			return nil, nil, 0, shared.DBError(err)
		}
		live = append(live, s.Notebook)
	}
	if err := rows.Err(); err != nil {
		return nil, nil, 0, shared.DBError(err)
	}
	drows, err := r.pool.Query(ctx, `SELECT id, sync_revision, edited_at FROM ink_notebooks WHERE deleted_at IS NOT NULL AND sync_revision > $1 ORDER BY sync_revision`, since)
	if err != nil {
		return nil, nil, 0, shared.DBError(err)
	}
	defer drows.Close()
	var deleted []Tombstone
	for drows.Next() {
		var t Tombstone
		if err := drows.Scan(&t.ID, &t.Revision, &t.EditedAt); err != nil {
			return nil, nil, 0, shared.DBError(err)
		}
		deleted = append(deleted, t)
	}
	if err := drows.Err(); err != nil {
		return nil, nil, 0, shared.DBError(err)
	}
	var highest int64
	if err := r.pool.QueryRow(ctx, `SELECT COALESCE(MAX(sync_revision), 0) FROM ink_notebooks`).Scan(&highest); err != nil {
		return nil, nil, 0, shared.DBError(err)
	}
	return live, deleted, highest, nil
}
