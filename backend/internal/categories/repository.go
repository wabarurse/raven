package categories

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Repository defines the data access contract for categories.
type Repository interface {
	List(ctx context.Context) ([]Category, error)
	Create(ctx context.Context, params CreateParams) (Category, error)
	GetByID(ctx context.Context, id string) (Category, error)
	Update(ctx context.Context, id string, setClauses []string, args []any) (Category, error)
	Delete(ctx context.Context, id string) (string, error)
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

func (r *pgRepository) List(ctx context.Context) ([]Category, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT id, name, icon, color, created_at
		FROM categories
		ORDER BY created_at DESC
	`)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var cats []Category
	for rows.Next() {
		var c Category
		if err := rows.Scan(&c.ID, &c.Name, &c.Icon, &c.Color, &c.CreatedAt); err != nil {
			return nil, shared.DBError(err)
		}
		cats = append(cats, c)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if cats == nil {
		cats = []Category{}
	}
	return cats, nil
}

func (r *pgRepository) Create(ctx context.Context, params CreateParams) (Category, error) {
	var c Category
	err := r.pool.QueryRow(ctx, `
		INSERT INTO categories (name, icon, color)
		VALUES ($1, $2, $3)
		RETURNING id, name, icon, color, created_at
	`, params.Name, params.Icon, params.Color).Scan(&c.ID, &c.Name, &c.Icon, &c.Color, &c.CreatedAt)
	if err != nil {
		return Category{}, shared.DBError(err)
	}
	return c, nil
}

func (r *pgRepository) GetByID(ctx context.Context, id string) (Category, error) {
	var c Category
	err := r.pool.QueryRow(ctx, `
		SELECT id, name, icon, color, created_at
		FROM categories WHERE id=$1
	`, id).Scan(&c.ID, &c.Name, &c.Icon, &c.Color, &c.CreatedAt)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return Category{}, shared.NotFound(fmt.Sprintf("category %s not found", id))
		}
		return Category{}, shared.DBError(err)
	}
	return c, nil
}

// Update builds a SET clause from caller-supplied column literals and args.
// setClauses must contain only trusted column-name literals — never user input.
func (r *pgRepository) Update(ctx context.Context, id string, setClauses []string, args []any) (Category, error) {
	if len(setClauses) == 0 {
		return Category{}, shared.Validation("no fields to update")
	}

	query, fullArgs := shared.BuildUpdate("categories", setClauses, args, id, false,
		"id, name, icon, color, created_at")

	var c Category
	err := r.pool.QueryRow(ctx, query, fullArgs...).Scan(&c.ID, &c.Name, &c.Icon, &c.Color, &c.CreatedAt)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return Category{}, shared.NotFound(fmt.Sprintf("category %s not found", id))
		}
		return Category{}, shared.DBError(err)
	}
	return c, nil
}

func (r *pgRepository) Delete(ctx context.Context, id string) (string, error) {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		DELETE FROM categories WHERE id=$1 RETURNING id
	`, id).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", shared.NotFound(fmt.Sprintf("category %s not found", id))
		}
		return "", shared.DBError(err)
	}
	return deletedID, nil
}
