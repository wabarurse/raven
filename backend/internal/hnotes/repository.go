package hnotes

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/shared"
)

// Repository defines the data access contract for hnotes.
type Repository interface {
	List(ctx context.Context) ([]HnoteRow, error)
	Create(ctx context.Context, params CreateParams) (HnoteRow, error)
	GetByID(ctx context.Context, id string) (HnoteRow, error)
	Update(ctx context.Context, id string, setClauses []string, args []any) (HnoteRow, error)
	Delete(ctx context.Context, id string) (string, error)
	SetCoverPreviewKey(ctx context.Context, id, previewKey string) (HnoteRow, error)

	ListPages(ctx context.Context, hnoteID string) ([]HnotePageRow, error)
	CreatePage(ctx context.Context, hnoteID string) (HnotePageRow, error)
	GetPage(ctx context.Context, hnoteID, pageID string) (HnotePageRow, error)
	DeletePage(ctx context.Context, hnoteID, pageID string) error
	SetPageDrawingKeys(ctx context.Context, hnoteID, pageID, drawingKey, previewKey string) (HnotePageRow, error)
	SetPageBackgroundKey(ctx context.Context, hnoteID, pageID, backgroundKey string) (HnotePageRow, error)

	ListPageImages(ctx context.Context, pageIDs []string) (map[string][]HnotePageImageRow, error)
	CreatePageImage(ctx context.Context, hnoteID, pageID string, x, y, width, height, rotation float64) (HnotePageImageRow, error)
	UpdatePageImage(ctx context.Context, pageID, imageID string, setClauses []string, args []any) (HnotePageImageRow, error)
	DeletePageImage(ctx context.Context, pageID, imageID string) error
}

// HnotePageRow is the raw DB row for a single page within an hnote.
type HnotePageRow struct {
	ID            string
	HnoteID       string
	Position      int
	DrawingKey    *string
	PreviewKey    *string
	BackgroundKey *string
	Template      string
	CreatedAt     time.Time
	UpdatedAt     time.Time
}

// HnotePageImageRow is the raw DB row for a movable image layer on a page.
type HnotePageImageRow struct {
	ID          string
	HnotePageID string
	StorageKey  string
	X           float64
	Y           float64
	Width       float64
	Height      float64
	Rotation    float64
	CreatedAt   time.Time
	UpdatedAt   time.Time
}

// HnoteRow is the raw DB row (MinIO keys, not presigned URLs).
// The service layer converts it to the API Hnote DTO with a presigned previewUrl.
type HnoteRow struct {
	ID         string
	Title      *string
	PreviewKey *string
	IsPinned   bool
	// Layout is 'pages' or 'infinite'; written once by Create / the sync INSERT,
	// never by Update (see patchAllowList) or the sync upsert's conflict branch.
	Layout    string
	CreatedAt time.Time
	UpdatedAt time.Time
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

const hnoteColumns = "id, title, preview_key, is_pinned, layout, created_at, updated_at"

func scanHnoteRow(row pgx.Row) (HnoteRow, error) {
	var h HnoteRow
	err := row.Scan(
		&h.ID, &h.Title,
		&h.PreviewKey, &h.IsPinned, &h.Layout, &h.CreatedAt, &h.UpdatedAt,
	)
	return h, err
}

const hnotePageColumns = "id, hnote_id, position, drawing_key, preview_key, background_key, template, created_at, updated_at"

func scanHnotePageRow(row pgx.Row) (HnotePageRow, error) {
	var p HnotePageRow
	err := row.Scan(
		&p.ID, &p.HnoteID, &p.Position,
		&p.DrawingKey, &p.PreviewKey, &p.BackgroundKey, &p.Template, &p.CreatedAt, &p.UpdatedAt,
	)
	return p, err
}

const hnotePageImageColumns = "id, hnote_page_id, storage_key, x, y, width, height, rotation, created_at, updated_at"

func scanHnotePageImageRow(row pgx.Row) (HnotePageImageRow, error) {
	var img HnotePageImageRow
	err := row.Scan(
		&img.ID, &img.HnotePageID, &img.StorageKey,
		&img.X, &img.Y, &img.Width, &img.Height, &img.Rotation,
		&img.CreatedAt, &img.UpdatedAt,
	)
	return img, err
}

func (r *pgRepository) List(ctx context.Context) ([]HnoteRow, error) {
	query := `SELECT ` + hnoteColumns + ` FROM hnotes WHERE deleted_at IS NULL ORDER BY is_pinned DESC, created_at DESC`

	rows, err := r.pool.Query(ctx, query)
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
		INSERT INTO hnotes (title, is_pinned, layout)
		VALUES ($1, $2, $3)
		RETURNING `+hnoteColumns,
		params.Title, params.IsPinned, NormalizeLayout(params.Layout),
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

func (r *pgRepository) SetCoverPreviewKey(ctx context.Context, id, previewKey string) (HnoteRow, error) {
	h, err := scanHnoteRow(r.pool.QueryRow(ctx, `
		UPDATE hnotes SET preview_key=$1
		WHERE id=$2 AND deleted_at IS NULL
		RETURNING `+hnoteColumns,
		previewKey, id,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return HnoteRow{}, shared.NotFound(fmt.Sprintf("hnote %s not found", id))
		}
		return HnoteRow{}, shared.DBError(err)
	}
	return h, nil
}

func (r *pgRepository) ListPages(ctx context.Context, hnoteID string) ([]HnotePageRow, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT `+hnotePageColumns+` FROM hnote_pages WHERE hnote_id=$1 ORDER BY position ASC
	`, hnoteID)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var list []HnotePageRow
	for rows.Next() {
		p, err := scanHnotePageRow(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		list = append(list, p)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if list == nil {
		list = []HnotePageRow{}
	}
	return list, nil
}

func (r *pgRepository) CreatePage(ctx context.Context, hnoteID string) (HnotePageRow, error) {
	p, err := scanHnotePageRow(r.pool.QueryRow(ctx, `
		INSERT INTO hnote_pages (hnote_id, position)
		VALUES ($1, COALESCE((SELECT MAX(position) + 1 FROM hnote_pages WHERE hnote_id=$1), 0))
		RETURNING `+hnotePageColumns,
		hnoteID,
	))
	if err != nil {
		return HnotePageRow{}, shared.DBError(err)
	}
	return p, nil
}

func (r *pgRepository) GetPage(ctx context.Context, hnoteID, pageID string) (HnotePageRow, error) {
	p, err := scanHnotePageRow(r.pool.QueryRow(ctx, `
		SELECT `+hnotePageColumns+` FROM hnote_pages WHERE id=$1 AND hnote_id=$2
	`, pageID, hnoteID))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return HnotePageRow{}, shared.NotFound(fmt.Sprintf("hnote page %s not found", pageID))
		}
		return HnotePageRow{}, shared.DBError(err)
	}
	return p, nil
}

func (r *pgRepository) DeletePage(ctx context.Context, hnoteID, pageID string) error {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		DELETE FROM hnote_pages WHERE id=$1 AND hnote_id=$2 RETURNING id
	`, pageID, hnoteID).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return shared.NotFound(fmt.Sprintf("hnote page %s not found", pageID))
		}
		return shared.DBError(err)
	}
	return nil
}

func (r *pgRepository) SetPageDrawingKeys(ctx context.Context, hnoteID, pageID, drawingKey, previewKey string) (HnotePageRow, error) {
	p, err := scanHnotePageRow(r.pool.QueryRow(ctx, `
		UPDATE hnote_pages SET drawing_key=$1, preview_key=$2
		WHERE id=$3 AND hnote_id=$4
		RETURNING `+hnotePageColumns,
		drawingKey, previewKey, pageID, hnoteID,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return HnotePageRow{}, shared.NotFound(fmt.Sprintf("hnote page %s not found", pageID))
		}
		return HnotePageRow{}, shared.DBError(err)
	}
	return p, nil
}

func (r *pgRepository) SetPageBackgroundKey(ctx context.Context, hnoteID, pageID, backgroundKey string) (HnotePageRow, error) {
	p, err := scanHnotePageRow(r.pool.QueryRow(ctx, `
		UPDATE hnote_pages SET background_key=$1
		WHERE id=$2 AND hnote_id=$3
		RETURNING `+hnotePageColumns,
		backgroundKey, pageID, hnoteID,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return HnotePageRow{}, shared.NotFound(fmt.Sprintf("hnote page %s not found", pageID))
		}
		return HnotePageRow{}, shared.DBError(err)
	}
	return p, nil
}

func (r *pgRepository) ListPageImages(ctx context.Context, pageIDs []string) (map[string][]HnotePageImageRow, error) {
	result := make(map[string][]HnotePageImageRow, len(pageIDs))
	if len(pageIDs) == 0 {
		return result, nil
	}

	rows, err := r.pool.Query(ctx, `
		SELECT `+hnotePageImageColumns+` FROM hnote_page_images
		WHERE hnote_page_id = ANY($1)
		ORDER BY created_at ASC
	`, pageIDs)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	for rows.Next() {
		img, err := scanHnotePageImageRow(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		result[img.HnotePageID] = append(result[img.HnotePageID], img)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	return result, nil
}

// CreatePageImage derives the storage key from a freshly generated id (the
// same CTE trick `files.Create` uses), so the caller can upload the image
// bytes to that deterministic key right after this returns — no read-modify-write needed.
func (r *pgRepository) CreatePageImage(ctx context.Context, hnoteID, pageID string, x, y, width, height, rotation float64) (HnotePageImageRow, error) {
	img, err := scanHnotePageImageRow(r.pool.QueryRow(ctx, `
		WITH gen AS (SELECT gen_random_uuid() AS id)
		INSERT INTO hnote_page_images (id, hnote_page_id, storage_key, x, y, width, height, rotation)
		SELECT gen.id, $1::uuid, 'hnotes/' || $2::text || '/pages/' || $1::text || '/images/' || gen.id || '.png', $3, $4, $5, $6, $7
		FROM gen
		RETURNING `+hnotePageImageColumns,
		pageID, hnoteID, x, y, width, height, rotation,
	))
	if err != nil {
		return HnotePageImageRow{}, shared.DBError(err)
	}
	return img, nil
}

func (r *pgRepository) UpdatePageImage(ctx context.Context, pageID, imageID string, setClauses []string, args []any) (HnotePageImageRow, error) {
	if len(setClauses) == 0 {
		return HnotePageImageRow{}, shared.Validation("no fields to update")
	}

	query, fullArgs := shared.BuildUpdate("hnote_page_images", setClauses, args, imageID, false, hnotePageImageColumns)

	img, err := scanHnotePageImageRow(r.pool.QueryRow(ctx, query, fullArgs...))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return HnotePageImageRow{}, shared.NotFound(fmt.Sprintf("hnote page image %s not found", imageID))
		}
		return HnotePageImageRow{}, shared.DBError(err)
	}
	if img.HnotePageID != pageID {
		return HnotePageImageRow{}, shared.NotFound(fmt.Sprintf("hnote page image %s not found", imageID))
	}
	return img, nil
}

func (r *pgRepository) DeletePageImage(ctx context.Context, pageID, imageID string) error {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		DELETE FROM hnote_page_images WHERE id=$1 AND hnote_page_id=$2 RETURNING id
	`, imageID, pageID).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return shared.NotFound(fmt.Sprintf("hnote page image %s not found", imageID))
		}
		return shared.DBError(err)
	}
	return nil
}
