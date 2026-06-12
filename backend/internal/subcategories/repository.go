package subcategories

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Repository defines the data access contract for subcategories.
type Repository interface {
	List(ctx context.Context, categoryID string) ([]Subcategory, error)
	Create(ctx context.Context, params CreateParams) (Subcategory, error)
	GetByID(ctx context.Context, id string) (Subcategory, error)
	Update(ctx context.Context, id string, setClauses []string, args []any) (Subcategory, error)
	Delete(ctx context.Context, id string) (string, error)
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

func (r *pgRepository) List(ctx context.Context, categoryID string) ([]Subcategory, error) {
	query := `SELECT id, category_id, name, created_at FROM subcategories`
	var args []any
	if categoryID != "" {
		query += ` WHERE category_id=$1`
		args = append(args, categoryID)
	}
	query += ` ORDER BY created_at DESC`

	rows, err := r.pool.Query(ctx, query, args...)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var subs []Subcategory
	for rows.Next() {
		var s Subcategory
		if err := rows.Scan(&s.ID, &s.CategoryID, &s.Name, &s.CreatedAt); err != nil {
			return nil, shared.DBError(err)
		}
		subs = append(subs, s)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if subs == nil {
		subs = []Subcategory{}
	}
	return subs, nil
}

func (r *pgRepository) Create(ctx context.Context, params CreateParams) (Subcategory, error) {
	var s Subcategory
	err := r.pool.QueryRow(ctx, `
		INSERT INTO subcategories (category_id, name)
		VALUES ($1, $2)
		RETURNING id, category_id, name, created_at
	`, params.CategoryID, params.Name).Scan(&s.ID, &s.CategoryID, &s.Name, &s.CreatedAt)
	if err != nil {
		return Subcategory{}, shared.DBError(err)
	}
	return s, nil
}

func (r *pgRepository) GetByID(ctx context.Context, id string) (Subcategory, error) {
	var s Subcategory
	err := r.pool.QueryRow(ctx, `
		SELECT id, category_id, name, created_at
		FROM subcategories WHERE id=$1
	`, id).Scan(&s.ID, &s.CategoryID, &s.Name, &s.CreatedAt)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return Subcategory{}, shared.NotFound(fmt.Sprintf("subcategory %s not found", id))
		}
		return Subcategory{}, shared.DBError(err)
	}
	return s, nil
}

func (r *pgRepository) Update(ctx context.Context, id string, setClauses []string, args []any) (Subcategory, error) {
	if len(setClauses) == 0 {
		return Subcategory{}, shared.Validation("no fields to update")
	}

	query, fullArgs := shared.BuildUpdate("subcategories", setClauses, args, id, false,
		"id, category_id, name, created_at")

	var s Subcategory
	err := r.pool.QueryRow(ctx, query, fullArgs...).Scan(&s.ID, &s.CategoryID, &s.Name, &s.CreatedAt)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return Subcategory{}, shared.NotFound(fmt.Sprintf("subcategory %s not found", id))
		}
		return Subcategory{}, shared.DBError(err)
	}
	return s, nil
}

func (r *pgRepository) Delete(ctx context.Context, id string) (string, error) {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		DELETE FROM subcategories WHERE id=$1 RETURNING id
	`, id).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", shared.NotFound(fmt.Sprintf("subcategory %s not found", id))
		}
		return "", shared.DBError(err)
	}
	return deletedID, nil
}
