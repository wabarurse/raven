package notes

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Repository defines the data access contract for notes.
type Repository interface {
	List(ctx context.Context, categoryID, subcategoryID string) ([]Note, error)
	Create(ctx context.Context, params CreateParams) (Note, error)
	GetByID(ctx context.Context, id string) (Note, error)
	Update(ctx context.Context, id string, setClauses []string, args []any) (Note, error)
	Delete(ctx context.Context, id string) (string, error)
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

const noteColumns = "id, category_id, subcategory_id, content, is_pinned, created_at, updated_at"

func scanNote(row pgx.Row) (Note, error) {
	var n Note
	err := row.Scan(&n.ID, &n.CategoryID, &n.SubcategoryID, &n.Content, &n.IsPinned, &n.CreatedAt, &n.UpdatedAt)
	return n, err
}

func (r *pgRepository) List(ctx context.Context, categoryID, subcategoryID string) ([]Note, error) {
	query := `SELECT ` + noteColumns + ` FROM notes WHERE deleted_at IS NULL`
	var args []any
	argIdx := 1

	if categoryID != "" {
		query += fmt.Sprintf(" AND category_id=$%d", argIdx)
		args = append(args, categoryID)
		argIdx++
	}
	if subcategoryID != "" {
		query += fmt.Sprintf(" AND subcategory_id=$%d", argIdx)
		args = append(args, subcategoryID)
		argIdx++
	}
	query += ` ORDER BY is_pinned DESC, created_at DESC`

	rows, err := r.pool.Query(ctx, query, args...)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var notes []Note
	for rows.Next() {
		n, err := scanNote(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		notes = append(notes, n)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if notes == nil {
		notes = []Note{}
	}
	return notes, nil
}

func (r *pgRepository) Create(ctx context.Context, params CreateParams) (Note, error) {
	n, err := scanNote(r.pool.QueryRow(ctx, `
		INSERT INTO notes (content, category_id, subcategory_id, is_pinned)
		VALUES ($1, $2, $3, $4)
		RETURNING `+noteColumns,
		params.Content, params.CategoryID, params.SubcategoryID, params.IsPinned,
	))
	if err != nil {
		return Note{}, shared.DBError(err)
	}
	return n, nil
}

func (r *pgRepository) GetByID(ctx context.Context, id string) (Note, error) {
	n, err := scanNote(r.pool.QueryRow(ctx,
		`SELECT `+noteColumns+` FROM notes WHERE id=$1 AND deleted_at IS NULL`, id,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return Note{}, shared.NotFound(fmt.Sprintf("note %s not found", id))
		}
		return Note{}, shared.DBError(err)
	}
	return n, nil
}

func (r *pgRepository) Update(ctx context.Context, id string, setClauses []string, args []any) (Note, error) {
	if len(setClauses) == 0 {
		return Note{}, shared.Validation("no fields to update")
	}

	query, fullArgs := shared.BuildUpdate("notes", setClauses, args, id, true, noteColumns)

	n, err := scanNote(r.pool.QueryRow(ctx, query, fullArgs...))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return Note{}, shared.NotFound(fmt.Sprintf("note %s not found", id))
		}
		return Note{}, shared.DBError(err)
	}
	return n, nil
}

func (r *pgRepository) Delete(ctx context.Context, id string) (string, error) {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		UPDATE notes SET deleted_at=NOW() WHERE id=$1 AND deleted_at IS NULL RETURNING id
	`, id).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", shared.NotFound(fmt.Sprintf("note %s not found", id))
		}
		return "", shared.DBError(err)
	}
	return deletedID, nil
}
