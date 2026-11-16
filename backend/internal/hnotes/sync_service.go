package hnotes

import (
	"context"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/shared"
)

// Sync protocol (single-writer, push-only — the clients are mobile/raven/src/hnotes/sync.ts and ravenh's SyncClient.swift):
// the device uploads dirty blobs first via the PUT blob endpoints (raw bytes,
// no DB writes), then commits one manifest here. Blobs-first means an
// interrupted sync leaves only orphaned MinIO objects at deterministic keys —
// harmless, overwritten on the retry.

// SyncHnote is a device-authored hnote row. Has* flags declare which blobs
// exist at the canonical keys (uploaded before the manifest).
type SyncHnote struct {
	ID       string  `json:"id"`
	Title    *string `json:"title"`
	IsPinned bool    `json:"isPinned"`
	// Layout only matters for a row the server has never seen: the upsert
	// inserts it and never updates it, so a notebook can't change kind later.
	// Omitted by older clients → 'pages'.
	Layout     string    `json:"layout,omitempty"`
	HasPreview bool      `json:"hasPreview"`
	CreatedAt  time.Time `json:"createdAt"`
	UpdatedAt  time.Time `json:"updatedAt"`
}

type SyncPage struct {
	ID            string    `json:"id"`
	HnoteID       string    `json:"hnoteId"`
	Position      int       `json:"position"`
	HasDrawing    bool      `json:"hasDrawing"`
	HasPreview    bool      `json:"hasPreview"`
	HasBackground bool      `json:"hasBackground"`
	Template      string    `json:"template"`
	CreatedAt     time.Time `json:"createdAt"`
	UpdatedAt     time.Time `json:"updatedAt"`
}

type SyncImage struct {
	ID        string    `json:"id"`
	HnoteID   string    `json:"hnoteId"`
	PageID    string    `json:"pageId"`
	X         float64   `json:"x"`
	Y         float64   `json:"y"`
	Width     float64   `json:"width"`
	Height    float64   `json:"height"`
	Rotation  float64   `json:"rotation"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

type SyncPageDelete struct {
	ID      string `json:"id"`
	HnoteID string `json:"hnoteId"`
}

type SyncImageDelete struct {
	ID      string `json:"id"`
	HnoteID string `json:"hnoteId"`
	PageID  string `json:"pageId"`
}

type SyncDeletes struct {
	Hnotes []string          `json:"hnotes"`
	Pages  []SyncPageDelete  `json:"pages"`
	Images []SyncImageDelete `json:"images"`
}

type SyncPushRequest struct {
	ClientTime time.Time   `json:"clientTime"`
	Hnotes     []SyncHnote `json:"hnotes"`
	Pages      []SyncPage  `json:"pages"`
	Images     []SyncImage `json:"images"`
	Deletes    SyncDeletes `json:"deletes"`
}

type SyncApplied struct {
	Hnotes  int `json:"hnotes"`
	Pages   int `json:"pages"`
	Images  int `json:"images"`
	Deletes int `json:"deletes"`
}

type SyncPushResponse struct {
	Applied    SyncApplied `json:"applied"`
	ServerTime time.Time   `json:"serverTime"`
}

// SnapshotHnote is one hnote with its full page/image tree, for hydration.
type SnapshotHnote struct {
	Hnote
	Pages []HnotePage `json:"pages"`
}

type SnapshotResponse struct {
	ServerTime time.Time       `json:"serverTime"`
	Hnotes     []SnapshotHnote `json:"hnotes"`
}

// Canonical MinIO keys — must match what the blob PUT endpoints write and
// what the device's blob store mirrors on disk.
func drawingKey(hnoteID, pageID string) string {
	return fmt.Sprintf("hnotes/%s/pages/%s/drawing", hnoteID, pageID)
}
func previewKey(hnoteID, pageID string) string {
	return fmt.Sprintf("hnotes/%s/pages/%s/preview.png", hnoteID, pageID)
}
func backgroundKey(hnoteID, pageID string) string {
	return fmt.Sprintf("hnotes/%s/pages/%s/background.png", hnoteID, pageID)
}
func pageImageKey(hnoteID, pageID, imageID string) string {
	return fmt.Sprintf("hnotes/%s/pages/%s/images/%s.png", hnoteID, pageID, imageID)
}

// hnoteCoverKey mirrors the device's rule: the hnote cover preview is page
// 0's preview blob (the device does not upload a separate cover object).
func hnoteCoverKey(h SyncHnote, pages []SyncPage) *string {
	if !h.HasPreview {
		return nil
	}
	for _, p := range pages {
		if p.HnoteID == h.ID && p.Position == 0 && p.HasPreview {
			key := previewKey(h.ID, p.ID)
			return &key
		}
	}
	return nil
}

// SyncService applies device sync manifests and serves hydration snapshots.
type SyncService interface {
	Push(ctx context.Context, req SyncPushRequest, opts ...SyncPushOptions) (SyncPushResponse, error)
	Snapshot(ctx context.Context) (SnapshotResponse, error)
	// PullDelta returns live hnotes whose updated_at is newer than `since`,
	// same shape as Snapshot. A zero `since` is equivalent to Snapshot.
	PullDelta(ctx context.Context, since time.Time) (SnapshotResponse, error)
}

type syncService struct {
	pool *pgxpool.Pool
	svc  Service
}

func NewSyncService(pool *pgxpool.Pool, svc Service) SyncService {
	return &syncService{pool: pool, svc: svc}
}

// Push applies the whole manifest in one transaction. The hnote_pages
// position uniqueness constraint is DEFERRABLE INITIALLY DEFERRED (migration
// 0008), so mid-transaction reorder/move states are legal. Idempotent: rows
// are upserted by client-generated id, deletes of missing rows are no-ops —
// a retried push after a lost response converges to the same state.
//
// Timestamps: client createdAt/updatedAt land on INSERT; on UPDATE the
// BEFORE UPDATE triggers stamp NOW() (a deliberate global invariant —
// updated_at is never application-controlled).
//
// E2E (plan §3.2–§3.3): the keyset is read FOR SHARE in the transaction. In
// state "encrypted" every pushed hnote title must be an envelope under a
// listed, non-retired kid (422 otherwise; a nil title keeps the server's).
// opts.Reencrypt (X-Raven-Reencrypt: 1) switches to pushReencrypt.
func (s *syncService) Push(ctx context.Context, req SyncPushRequest, opts ...SyncPushOptions) (SyncPushResponse, error) {
	var opt SyncPushOptions
	if len(opts) > 0 {
		opt = opts[0]
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return SyncPushResponse{}, shared.DBError(err)
	}
	defer tx.Rollback(ctx)

	ks, err := keyset.Load(ctx, tx, true)
	if err != nil {
		return SyncPushResponse{}, err
	}
	if opt.Rollback {
		// Plaintext comes back only while the account is "migrating" (plan §9).
		if !ks.Exists || ks.State != keyset.StateMigrating {
			return SyncPushResponse{}, keyset.RollbackNotAllowed()
		}
		for _, h := range req.Hnotes {
			if h.Title == nil {
				return SyncPushResponse{}, shared.Validation("rollback: hnote " + h.ID + " needs a title")
			}
			if keyset.IsEnvelope(*h.Title) {
				return SyncPushResponse{}, keyset.PlaintextRequired("rollback: hnote " + h.ID + " title still carries an envelope")
			}
		}
		return s.pushReplace(ctx, tx, req, keyset.RollbackRule)
	}
	for _, h := range req.Hnotes {
		if h.Title == nil {
			if opt.Reencrypt {
				return SyncPushResponse{}, shared.Validation("re-encrypt: hnote " + h.ID + " needs a title")
			}
			continue
		}
		if err := ks.CheckField("hnote "+h.ID+" title", *h.Title); err != nil {
			return SyncPushResponse{}, err
		}
		if opt.Reencrypt {
			if _, err := keyset.EnvelopeKid(*h.Title); err != nil {
				return SyncPushResponse{}, keyset.EncryptionRequired("re-encrypt: hnote " + h.ID + " title is not a valid encrypted envelope")
			}
		}
	}
	if opt.Reencrypt {
		return s.pushReplace(ctx, tx, req, keyset.ForwardRule)
	}

	applied := SyncApplied{}

	// Parents before children: hnotes → pages → images.
	// Existing bookmarks are changed only by explicit PATCH metadata writes;
	// a stale full-state ink manifest must never undo a desktop bookmark.
	for _, h := range req.Hnotes {
		// Re-pushing revives a server-side soft-deleted hnote — correct for a
		// single-writer device that still has it.
		_, err := tx.Exec(ctx, `
			INSERT INTO hnotes (id, title, is_pinned, layout, preview_key, created_at, updated_at)
			VALUES ($1, COALESCE($2, (SELECT title FROM hnotes WHERE id = $1), ''), $3, $4, $5, $6, $7)
			ON CONFLICT (id) DO UPDATE SET
				title = EXCLUDED.title,
				preview_key = EXCLUDED.preview_key,
				deleted_at = NULL`,
			h.ID, h.Title, h.IsPinned, NormalizeLayout(h.Layout), hnoteCoverKey(h, req.Pages), h.CreatedAt, h.UpdatedAt,
		)
		if err != nil {
			return SyncPushResponse{}, shared.DBError(err)
		}
		applied.Hnotes++
	}

	for _, p := range req.Pages {
		var drawing, preview, background *string
		if p.HasDrawing {
			k := drawingKey(p.HnoteID, p.ID)
			drawing = &k
		}
		if p.HasPreview {
			k := previewKey(p.HnoteID, p.ID)
			preview = &k
		}
		if p.HasBackground {
			k := backgroundKey(p.HnoteID, p.ID)
			background = &k
		}
		template := p.Template
		if template == "" {
			template = "blank"
		}
		// hnote_id in the update covers pages moved between documents.
		_, err := tx.Exec(ctx, `
			INSERT INTO hnote_pages (id, hnote_id, position, drawing_key, preview_key, background_key, template, created_at, updated_at)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
			ON CONFLICT (id) DO UPDATE SET
				hnote_id = EXCLUDED.hnote_id,
				position = EXCLUDED.position,
				drawing_key = EXCLUDED.drawing_key,
				preview_key = EXCLUDED.preview_key,
				background_key = EXCLUDED.background_key,
				template = EXCLUDED.template`,
			p.ID, p.HnoteID, p.Position, drawing, preview, background, template, p.CreatedAt, p.UpdatedAt,
		)
		if err != nil {
			return SyncPushResponse{}, shared.DBError(err)
		}
		applied.Pages++
	}

	for _, img := range req.Images {
		_, err := tx.Exec(ctx, `
			INSERT INTO hnote_page_images (id, hnote_page_id, storage_key, x, y, width, height, rotation, created_at, updated_at)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
			ON CONFLICT (id) DO UPDATE SET
				hnote_page_id = EXCLUDED.hnote_page_id,
				storage_key = EXCLUDED.storage_key,
				x = EXCLUDED.x, y = EXCLUDED.y,
				width = EXCLUDED.width, height = EXCLUDED.height,
				rotation = EXCLUDED.rotation`,
			img.ID, img.PageID, pageImageKey(img.HnoteID, img.PageID, img.ID),
			img.X, img.Y, img.Width, img.Height, img.Rotation, img.CreatedAt, img.UpdatedAt,
		)
		if err != nil {
			return SyncPushResponse{}, shared.DBError(err)
		}
		applied.Images++
	}

	// Children before parents; all idempotent (missing rows are no-ops).
	// MinIO objects of deleted entities are left behind on purpose — Storage
	// has no delete API and the orphans are unreachable and content-addressed.
	for _, d := range req.Deletes.Images {
		if _, err := tx.Exec(ctx, `DELETE FROM hnote_page_images WHERE id = $1`, d.ID); err != nil {
			return SyncPushResponse{}, shared.DBError(err)
		}
		applied.Deletes++
	}
	for _, d := range req.Deletes.Pages {
		if _, err := tx.Exec(ctx, `DELETE FROM hnote_pages WHERE id = $1`, d.ID); err != nil {
			return SyncPushResponse{}, shared.DBError(err)
		}
		applied.Deletes++
	}
	for _, id := range req.Deletes.Hnotes {
		if _, err := tx.Exec(ctx,
			`UPDATE hnotes SET deleted_at = NOW() WHERE id = $1 AND deleted_at IS NULL`, id,
		); err != nil {
			return SyncPushResponse{}, shared.DBError(err)
		}
		applied.Deletes++
	}

	if err := tx.Commit(ctx); err != nil {
		return SyncPushResponse{}, shared.DBError(err)
	}
	return SyncPushResponse{Applied: applied, ServerTime: time.Now().UTC()}, nil
}

// SyncPushOptions carries the request headers that change how a push applies.
type SyncPushOptions struct {
	// Reencrypt is X-Raven-Reencrypt: 1.
	Reencrypt bool
	// Rollback is X-Raven-Reencrypt: rollback (only in state migrating).
	Rollback bool
}

// pushReplace replaces hnote titles in place for the migration / re-key
// (plan §3.2, keyset.ForwardRule: the stored title is plaintext or under an
// older kid than the pushed envelope) or the rollback (keyset.RollbackRule:
// a plaintext title replaces an envelope), only when the stored updated_at
// equals the pushed one.
// updated_at is kept (the trigger yields to twozero.sync_write), so the
// notebook doesn't look edited. A re-encrypt manifest carries hnote rows only:
// page/image layout is plaintext by design (D7) and blobs are re-uploaded
// through the blob PUTs, so pages, images and deletes are refused here.
func (s *syncService) pushReplace(ctx context.Context, tx pgx.Tx, req SyncPushRequest, replace keyset.ReplaceRule) (SyncPushResponse, error) {
	if len(req.Pages) > 0 || len(req.Images) > 0 || len(req.Deletes.Hnotes) > 0 || len(req.Deletes.Pages) > 0 || len(req.Deletes.Images) > 0 {
		return SyncPushResponse{}, shared.Validation("re-encrypt: a manifest may carry hnote rows only")
	}
	if _, err := tx.Exec(ctx, `SET LOCAL twozero.sync_write = 'on'`); err != nil {
		return SyncPushResponse{}, shared.DBError(err)
	}
	applied := SyncApplied{}
	for _, h := range req.Hnotes {
		var oldTitle string
		var oldUpdated time.Time
		err := tx.QueryRow(ctx, `SELECT title, updated_at FROM hnotes WHERE id = $1 FOR UPDATE`, h.ID).Scan(&oldTitle, &oldUpdated)
		if err == pgx.ErrNoRows {
			continue
		}
		if err != nil {
			return SyncPushResponse{}, shared.DBError(err)
		}
		if !h.UpdatedAt.Truncate(time.Millisecond).Equal(oldUpdated.Truncate(time.Millisecond)) || !replace([]string{oldTitle}, []string{*h.Title}) {
			continue
		}
		tag, err := tx.Exec(ctx, `UPDATE hnotes SET title = $2 WHERE id = $1`, h.ID, *h.Title)
		if err != nil {
			return SyncPushResponse{}, shared.DBError(err)
		}
		applied.Hnotes += int(tag.RowsAffected())
	}
	if err := tx.Commit(ctx); err != nil {
		return SyncPushResponse{}, shared.DBError(err)
	}
	return SyncPushResponse{Applied: applied, ServerTime: time.Now().UTC()}, nil
}

// Snapshot returns every live hnote with its full page/image tree and blob
// URLs — the device's one-time hydration source. No pagination: this is a
// personal dataset, and hydration happens once per install.
func (s *syncService) Snapshot(ctx context.Context) (SnapshotResponse, error) {
	return s.collect(ctx, time.Time{})
}

// PullDelta returns only hnotes whose updated_at is newer than `since` (an
// hnote's updated_at bumps on any of its own metadata changes; page/image
// edits also touch the parent via the client sync, so a changed tree surfaces
// here). Personal-scale dataset, so filtering in Go over List is fine.
func (s *syncService) PullDelta(ctx context.Context, since time.Time) (SnapshotResponse, error) {
	return s.collect(ctx, since)
}

func (s *syncService) collect(ctx context.Context, since time.Time) (SnapshotResponse, error) {
	hnotes, err := s.svc.List(ctx)
	if err != nil {
		return SnapshotResponse{}, err
	}
	out := make([]SnapshotHnote, 0, len(hnotes))
	for _, h := range hnotes {
		if !since.IsZero() && !h.UpdatedAt.After(since) {
			continue
		}
		pages, err := s.svc.ListPages(ctx, h.ID)
		if err != nil {
			return SnapshotResponse{}, err
		}
		out = append(out, SnapshotHnote{Hnote: h, Pages: pages})
	}
	return SnapshotResponse{ServerTime: time.Now().UTC(), Hnotes: out}, nil
}
