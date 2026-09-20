package sync

import (
	"context"
	"fmt"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Storage is the subset of shared.Storage the sync package needs for file blobs.
type Storage interface {
	PutObject(ctx context.Context, key string, data []byte, contentType string) error
}

// Service is the generic delta-sync engine for notes and files.
type Service interface {
	Pull(ctx context.Context, since time.Time, cursor ...int64) (PullResponse, error)
	Push(ctx context.Context, req PushRequest) (PushResponse, error)
}

type service struct {
	pool       *pgxpool.Pool
	storage    Storage
	apiBaseURL string
}

func NewService(pool *pgxpool.Pool, storage Storage, apiBaseURL string) Service {
	return &service{pool: pool, storage: storage, apiBaseURL: apiBaseURL}
}

func fileStorageKey(id, ext string) string {
	if ext == "" {
		ext = "bin"
	}
	return fmt.Sprintf("files/%s/original.%s", id, ext)
}

func fileThumbnailKey(id string) string {
	return fmt.Sprintf("files/%s/thumbnail.png", id)
}

// Pull returns every notes/files row changed since `since` (soft-deleted rows
// included, so clients can remove them locally). serverTime is the client's
// next cursor. A zero `since` is a full hydration.
func (s *service) Pull(ctx context.Context, since time.Time, cursor ...int64) (PullResponse, error) {
	out := PullResponse{ServerTime: time.Now().UTC(), Notes: []SyncNote{}, Files: []SyncFilePull{}}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return PullResponse{}, shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	// Wait for writers to commit before observing the watermark, and keep the
	// snapshot stable until both tables have been read. Sequence allocation alone
	// is not commit ordering: without this, an in-flight write could be skipped.
	if _, err = tx.Exec(ctx, `LOCK TABLE notes, files IN SHARE MODE`); err != nil {
		return PullResponse{}, shared.DBError(err)
	}
	var revision int64
	if err = tx.QueryRow(ctx, `SELECT GREATEST(COALESCE((SELECT MAX(sync_revision) FROM notes), 0), COALESCE((SELECT MAX(sync_revision) FROM files), 0))`).Scan(&revision); err != nil {
		return PullResponse{}, shared.DBError(err)
	}
	out.Cursor = strconv.FormatInt(revision, 10)
	filter := "updated_at > $1"
	var after any = since
	if len(cursor) > 0 {
		filter = "sync_revision > $1"
		after = cursor[0]
	}

	noteRows, err := tx.Query(ctx,
		`SELECT id, title, content, is_pinned, is_public, deleted_at, created_at, updated_at
		 FROM notes WHERE `+filter+` ORDER BY sync_revision`, after)
	if err != nil {
		return PullResponse{}, shared.DBError(err)
	}
	defer noteRows.Close()
	for noteRows.Next() {
		var n SyncNote
		var deletedAt *time.Time
		if err := noteRows.Scan(&n.ID, &n.Title, &n.Content, &n.IsPinned, &n.IsPublic, &deletedAt, &n.CreatedAt, &n.UpdatedAt); err != nil {
			return PullResponse{}, shared.DBError(err)
		}
		n.IsDeleted = deletedAt != nil
		out.Notes = append(out.Notes, n)
	}
	if err := noteRows.Err(); err != nil {
		return PullResponse{}, shared.DBError(err)
	}
	noteRows.Close()

	fileRows, err := tx.Query(ctx,
		`SELECT id, name, storage_key, thumbnail_key, mime_type, size_bytes, is_pinned, deleted_at, created_at, updated_at
		 FROM files WHERE `+filter+` ORDER BY sync_revision`, after)
	if err != nil {
		return PullResponse{}, shared.DBError(err)
	}
	defer fileRows.Close()
	for fileRows.Next() {
		var f SyncFilePull
		var storageKey string
		var thumbnailKey *string
		var deletedAt *time.Time
		if err := fileRows.Scan(&f.ID, &f.Name, &storageKey, &thumbnailKey, &f.MimeType,
			&f.SizeBytes, &f.IsPinned, &deletedAt, &f.CreatedAt, &f.UpdatedAt); err != nil {
			return PullResponse{}, shared.DBError(err)
		}
		f.IsDeleted = deletedAt != nil
		f.URL = fmt.Sprintf("%s/api/files/%s/content", s.apiBaseURL, f.ID)
		if thumbnailKey != nil && *thumbnailKey != "" {
			t := fmt.Sprintf("%s/api/files/%s/thumbnail", s.apiBaseURL, f.ID)
			f.ThumbnailURL = &t
		}
		out.Files = append(out.Files, f)
	}
	if err := fileRows.Err(); err != nil {
		return PullResponse{}, shared.DBError(err)
	}
	fileRows.Close()
	if err := tx.Commit(ctx); err != nil {
		return PullResponse{}, shared.DBError(err)
	}

	return out, nil
}

// deletedAtArg maps the client IsDeleted flag onto the deleted_at column. The
// client's UpdatedAt is used as the deletion instant so LWW stays consistent.
func deletedAtArg(isDeleted bool, updatedAt time.Time) *time.Time {
	if isDeleted {
		return &updatedAt
	}
	return nil
}

// Push upserts client rows with Last-Write-Wins. The whole batch runs in one
// transaction with `SET LOCAL twozero.sync_write = 'on'` so the BEFORE UPDATE
// trigger yields and the client-authored updated_at lands verbatim. The
// ON CONFLICT ... WHERE excluded.updated_at > <table>.updated_at guard makes a
// stale incoming row a no-op. Idempotent: a retried push converges.
func (s *service) Push(ctx context.Context, req PushRequest) (PushResponse, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return PushResponse{}, shared.DBError(err)
	}
	defer tx.Rollback(ctx)

	if _, err := tx.Exec(ctx, `SET LOCAL twozero.sync_write = 'on'`); err != nil {
		return PushResponse{}, shared.DBError(err)
	}

	applied := Applied{}
	canonical := []SyncNote{}

	for _, n := range req.Notes {
		// A newer incoming edit can still have been based on an older revision.
		// Preserve the displaced server text before applying that concurrent edit.
		// Lock the row so another push cannot replace it between comparison/write.
		var oldTitle, oldContent string
		var oldUpdated time.Time
		var oldDeleted *time.Time
		err := tx.QueryRow(ctx, `SELECT title, content, updated_at, deleted_at FROM notes WHERE id = $1 FOR UPDATE`, n.ID).Scan(&oldTitle, &oldContent, &oldUpdated, &oldDeleted)
		if err != nil && err != pgx.ErrNoRows {
			return PushResponse{}, shared.DBError(err)
		}
		if err == nil && n.BaseUpdatedAt != nil && !n.BaseUpdatedAt.Equal(oldUpdated) && n.UpdatedAt.After(oldUpdated) && oldDeleted == nil && (oldContent != n.Content || (n.Title != nil && oldTitle != *n.Title) || n.IsDeleted) {
			if _, err := tx.Exec(ctx, `INSERT INTO notes (title, content) VALUES ($1, $2)`, oldTitle+" (conflict copy "+time.Now().UTC().Format("2006-01-02 15-04-05.000")+")", oldContent); err != nil {
				return PushResponse{}, shared.DBError(err)
			}
		}
		tag, err := tx.Exec(ctx, `
			INSERT INTO notes (id, content, is_pinned, is_public, deleted_at, created_at, updated_at, title)
			VALUES ($1, $2, $3, $4, $5, $6, $7, COALESCE($8, (SELECT title FROM notes WHERE id = $1), ''))
			ON CONFLICT (id) DO UPDATE SET
				title      = EXCLUDED.title,
				content    = EXCLUDED.content,
				is_pinned  = EXCLUDED.is_pinned,
				is_public  = EXCLUDED.is_public,
				deleted_at = EXCLUDED.deleted_at,
				updated_at = EXCLUDED.updated_at
			WHERE EXCLUDED.updated_at > notes.updated_at`,
			n.ID, n.Content, n.IsPinned, n.IsPublic, deletedAtArg(n.IsDeleted, n.UpdatedAt), n.CreatedAt, n.UpdatedAt, n.Title,
		)
		if err != nil {
			return PushResponse{}, shared.DBError(err)
		}
		applied.Notes += int(tag.RowsAffected())
		var saved SyncNote
		var deletedAt *time.Time
		if err := tx.QueryRow(ctx, `SELECT id, title, content, is_pinned, is_public, deleted_at, created_at, updated_at FROM notes WHERE id = $1`, n.ID).Scan(&saved.ID, &saved.Title, &saved.Content, &saved.IsPinned, &saved.IsPublic, &deletedAt, &saved.CreatedAt, &saved.UpdatedAt); err != nil {
			return PushResponse{}, shared.DBError(err)
		}
		saved.IsDeleted = deletedAt != nil
		canonical = append(canonical, saved)
	}

	for _, f := range req.Files {
		var thumbnailKey *string
		if f.HasThumbnail {
			k := fileThumbnailKey(f.ID)
			thumbnailKey = &k
		}
		mime := f.MimeType
		if mime == "" {
			mime = "application/octet-stream"
		}
		tag, err := tx.Exec(ctx, `
			INSERT INTO files (id, name, storage_key, thumbnail_key, mime_type, size_bytes, is_pinned, deleted_at, created_at, updated_at)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
			ON CONFLICT (id) DO UPDATE SET
				name          = EXCLUDED.name,
				thumbnail_key = EXCLUDED.thumbnail_key,
				is_pinned     = EXCLUDED.is_pinned,
				deleted_at    = EXCLUDED.deleted_at,
				updated_at    = EXCLUDED.updated_at
			WHERE EXCLUDED.updated_at > files.updated_at`,
			f.ID, f.Name, fileStorageKey(f.ID, f.Ext), thumbnailKey, mime, f.SizeBytes,
			f.IsPinned, deletedAtArg(f.IsDeleted, f.UpdatedAt), f.CreatedAt, f.UpdatedAt,
		)
		if err != nil {
			return PushResponse{}, shared.DBError(err)
		}
		applied.Files += int(tag.RowsAffected())
	}

	if err := tx.Commit(ctx); err != nil {
		return PushResponse{}, shared.DBError(err)
	}

	return PushResponse{ServerTime: time.Now().UTC(), Applied: applied, Notes: canonical}, nil
}
