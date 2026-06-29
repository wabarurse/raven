package files

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// FileRow is the raw DB row (storage keys, not presigned URLs).
// The service layer converts it to the API File DTO with presigned url/thumbnailUrl.
type FileRow struct {
	ID           string
	Name         string
	StorageKey   string
	ThumbnailKey *string
	MimeType     string
	SizeBytes    int
	IsPinned     bool
	CreatedAt    time.Time
	UpdatedAt    time.Time
}

// CreateParams holds validated inputs for creating a file.
type CreateParams struct {
	Name      string
	Extension string
	MimeType  string
	SizeBytes int
	IsPinned  bool
}

// Repository defines the data access contract for files.
type Repository interface {
	List(ctx context.Context) ([]FileRow, error)
	GetByID(ctx context.Context, id string) (FileRow, error)
	Create(ctx context.Context, params CreateParams) (FileRow, error)
	Delete(ctx context.Context, id string) (string, error)
	SetThumbnailKey(ctx context.Context, id, thumbnailKey string) (FileRow, error)
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

const fileColumns = "id, name, storage_key, thumbnail_key, mime_type, size_bytes, is_pinned, created_at, updated_at"

func scanFileRow(row pgx.Row) (FileRow, error) {
	var f FileRow
	err := row.Scan(
		&f.ID, &f.Name, &f.StorageKey, &f.ThumbnailKey, &f.MimeType, &f.SizeBytes,
		&f.IsPinned, &f.CreatedAt, &f.UpdatedAt,
	)
	return f, err
}

func (r *pgRepository) List(ctx context.Context) ([]FileRow, error) {
	query := `SELECT ` + fileColumns + ` FROM files WHERE deleted_at IS NULL ORDER BY is_pinned DESC, created_at DESC`

	rows, err := r.pool.Query(ctx, query)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var list []FileRow
	for rows.Next() {
		f, err := scanFileRow(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		list = append(list, f)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if list == nil {
		list = []FileRow{}
	}
	return list, nil
}

func (r *pgRepository) GetByID(ctx context.Context, id string) (FileRow, error) {
	f, err := scanFileRow(r.pool.QueryRow(ctx,
		`SELECT `+fileColumns+` FROM files WHERE id=$1 AND deleted_at IS NULL`, id,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return FileRow{}, shared.NotFound(fmt.Sprintf("file %s not found", id))
		}
		return FileRow{}, shared.DBError(err)
	}
	return f, nil
}

func (r *pgRepository) Create(ctx context.Context, params CreateParams) (FileRow, error) {
	f, err := scanFileRow(r.pool.QueryRow(ctx, `
		WITH gen AS (SELECT gen_random_uuid() AS id)
		INSERT INTO files (id, name, storage_key, mime_type, size_bytes, is_pinned)
		SELECT gen.id, $1, 'files/' || gen.id || '/original.' || $2, $3, $4, $5
		FROM gen
		RETURNING `+fileColumns,
		params.Name, params.Extension, params.MimeType, params.SizeBytes, params.IsPinned,
	))
	if err != nil {
		return FileRow{}, shared.DBError(err)
	}
	return f, nil
}

func (r *pgRepository) Delete(ctx context.Context, id string) (string, error) {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		UPDATE files SET deleted_at=NOW() WHERE id=$1 AND deleted_at IS NULL RETURNING id
	`, id).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", shared.NotFound(fmt.Sprintf("file %s not found", id))
		}
		return "", shared.DBError(err)
	}
	return deletedID, nil
}

func (r *pgRepository) SetThumbnailKey(ctx context.Context, id, thumbnailKey string) (FileRow, error) {
	f, err := scanFileRow(r.pool.QueryRow(ctx, `
		UPDATE files SET thumbnail_key=$1
		WHERE id=$2 AND deleted_at IS NULL
		RETURNING `+fileColumns,
		thumbnailKey, id,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return FileRow{}, shared.NotFound(fmt.Sprintf("file %s not found", id))
		}
		return FileRow{}, shared.DBError(err)
	}
	return f, nil
}
