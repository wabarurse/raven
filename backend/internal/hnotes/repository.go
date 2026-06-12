package hnotes

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Repository defines the data access contract for hnotes.
type Repository interface {
	List(ctx context.Context, categoryID string) ([]HnoteRow, error)
	Create(ctx context.Context, params CreateParams) (HnoteRow, error)
	GetByID(ctx context.Context, id string) (HnoteRow, error)
	Update(ctx context.Context, id string, setClauses []string, args []any) (HnoteRow, error)
	Delete(ctx context.Context, id string) (string, error)
	SetDrawingKeys(ctx context.Context, id, drawingKey, previewKey string) (HnoteRow, error)
}

// HnoteRow is the raw DB row (MinIO keys, not presigned URLs).
// The service layer converts it to the API Hnote DTO with a presigned previewUrl.
type HnoteRow struct {
	ID            string
	CategoryID    *string
	SubcategoryID *string
	Title         *string
	DrawingKey    *string
	PreviewKey    *string
	IsPinned      bool
	CreatedAt     time.Time
	UpdatedAt     time.Time
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

const hnoteColumns = "id, category_id, subcategory_id, title, drawing_key, preview_key, is_pinned, created_at, updated_at"

func scanHnoteRow(row pgx.Row) (HnoteRow, error) {
	var h HnoteRow
	err := row.Scan(
		&h.ID, &h.CategoryID, &h.SubcategoryID, &h.Title,
		&h.DrawingKey, &h.PreviewKey, &h.IsPinned, &h.CreatedAt, &h.UpdatedAt,
	)
	return h, err
}

func (r *pgRepository) List(ctx context.Context, categoryID string) ([]HnoteRow, error) {
	query := `SELECT ` + hnoteColumns + ` FROM hnotes WHERE deleted_at IS NULL`
	var args []any
	if categoryID != "" {
		query += ` AND category_id=$1`
		args = append(args, categoryID)
	}
	query += ` ORDER BY is_pinned DESC, created_at DESC`

	rows, err := r.pool.Query(ctx, query, args...)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var list []HnoteRow
	for rows.Next() {
		h, err := scanHnoteRow(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		list = append(list, h)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if list == nil {
		list = []HnoteRow{}
	}
	return list, nil
}

func (r *pgRepository) Create(ctx context.Context, params CreateParams) (HnoteRow, error) {
	h, err := scanHnoteRow(r.pool.QueryRow(ctx, `
		INSERT INTO hnotes (title, category_id, subcategory_id, is_pinned)
		VALUES ($1, $2, $3, $4)
		RETURNING `+hnoteColumns,
		params.Title, params.CategoryID, params.SubcategoryID, params.IsPinned,
	))
	if err != nil {
		return HnoteRow{}, shared.DBError(err)
	}
	return h, nil
}

func (r *pgRepository) GetByID(ctx context.Context, id string) (HnoteRow, error) {
	h, err := scanHnoteRow(r.pool.QueryRow(ctx,
		`SELECT `+hnoteColumns+` FROM hnotes WHERE id=$1 AND deleted_at IS NULL`, id,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return HnoteRow{}, shared.NotFound(fmt.Sprintf("hnote %s not found", id))
		}
		return HnoteRow{}, shared.DBError(err)
	}
	return h, nil
}

func (r *pgRepository) Update(ctx context.Context, id string, setClauses []string, args []any) (HnoteRow, error) {
	if len(setClauses) == 0 {
		return HnoteRow{}, shared.Validation("no fields to update")
	}

	query, fullArgs := shared.BuildUpdate("hnotes", setClauses, args, id, true, hnoteColumns)

	h, err := scanHnoteRow(r.pool.QueryRow(ctx, query, fullArgs...))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return HnoteRow{}, shared.NotFound(fmt.Sprintf("hnote %s not found", id))
		}
		return HnoteRow{}, shared.DBError(err)
	}
	return h, nil
}

func (r *pgRepository) Delete(ctx context.Context, id string) (string, error) {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		UPDATE hnotes SET deleted_at=NOW() WHERE id=$1 AND deleted_at IS NULL RETURNING id
	`, id).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", shared.NotFound(fmt.Sprintf("hnote %s not found", id))
		}
		return "", shared.DBError(err)
	}
	return deletedID, nil
}

func (r *pgRepository) SetDrawingKeys(ctx context.Context, id, drawingKey, previewKey string) (HnoteRow, error) {
	h, err := scanHnoteRow(r.pool.QueryRow(ctx, `
		UPDATE hnotes SET drawing_key=$1, preview_key=$2
		WHERE id=$3 AND deleted_at IS NULL
		RETURNING `+hnoteColumns,
		drawingKey, previewKey, id,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return HnoteRow{}, shared.NotFound(fmt.Sprintf("hnote %s not found", id))
		}
		return HnoteRow{}, shared.DBError(err)
	}
	return h, nil
}
