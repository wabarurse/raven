package sync

import (
	"context"
	"fmt"
	"net/http"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/shared"
)

// Storage is the subset of shared.Storage the sync package needs for file blobs.
type Storage interface {
	PutObject(ctx context.Context, key string, data []byte, contentType string) error
	// ObjectETag reports whether an object exists (exists=false on 404). The
	// rollback uses it to never point a file row at a missing blob.
	ObjectETag(ctx context.Context, key string) (etag string, exists bool, err error)
}

// Service is the generic delta-sync engine for notes and files.
type Service interface {
	Pull(ctx context.Context, since time.Time, cursor ...int64) (PullResponse, error)
	Push(ctx context.Context, req PushRequest, opts ...PushOptions) (PushResponse, error)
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

// PushOptions carries the request headers that change how a push applies.
type PushOptions struct {
	// Reencrypt is X-Raven-Reencrypt: 1 — replace encrypted fields in place
	// (compare-and-swap on updated_at) instead of a normal LWW upsert.
	Reencrypt bool
	// Rollback is X-Raven-Reencrypt: rollback — the same compare-and-swap in
	// the other direction (plaintext replaces envelopes). Only while the
	// keyset state is "migrating" (plan §9 rollback state machine).
	Rollback bool
}

// Push upserts client rows with Last-Write-Wins. The whole batch runs in one
// transaction with `SET LOCAL twozero.sync_write = 'on'` so the BEFORE UPDATE
// trigger yields and the client-authored updated_at lands verbatim. The
// ON CONFLICT ... WHERE excluded.updated_at > <table>.updated_at guard makes a
// stale incoming row a no-op. Idempotent: a retried push converges.
//
// End-to-end encryption (plan 2026-11-15-e2e-encryption §3.2–§4.4):
//   - the keyset is read FOR SHARE inside the transaction; in state
//     "encrypted" every pushed title/content/name must be an envelope under a
//     listed, non-retired kid, or the whole batch is refused (422);
//   - the server never builds a conflict copy out of ciphertext: a stale-base
//     push that involves an envelope (incoming or stored) is not applied and
//     the canonical row comes back, so the client compares decrypted text and
//     makes the copy itself. All-plaintext rows keep today's server copy;
//   - opts.Reencrypt switches to pushReencrypt.
func (s *service) Push(ctx context.Context, req PushRequest, opts ...PushOptions) (PushResponse, error) {
	var opt PushOptions
	if len(opts) > 0 {
		opt = opts[0]
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return PushResponse{}, shared.DBError(err)
	}
	defer tx.Rollback(ctx)

	if _, err := tx.Exec(ctx, `SET LOCAL twozero.sync_write = 'on'`); err != nil {
		return PushResponse{}, shared.DBError(err)
	}
	ks, err := keyset.Load(ctx, tx, true)
	if err != nil {
		return PushResponse{}, err
	}
	if opt.Rollback {
		// Never a downgrade in the encrypted state: the account must first be
		// moved back to "migrating" by an explicit keyset compare-and-swap.
		if !ks.Exists || ks.State != keyset.StateMigrating {
			return PushResponse{}, keyset.RollbackNotAllowed()
		}
		if err := checkRollback(req); err != nil {
			return PushResponse{}, err
		}
		return s.pushReplace(ctx, tx, req, keyset.RollbackRule, true)
	}
	if err := checkStrict(ks, req, opt.Reencrypt); err != nil {
		return PushResponse{}, err
	}
	if opt.Reencrypt {
		return s.pushReplace(ctx, tx, req, keyset.ForwardRule, false)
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
		exists := err == nil
		staleBase := exists && n.BaseUpdatedAt != nil && !n.BaseUpdatedAt.Equal(oldUpdated)
		incomingTitle := ""
		if n.Title != nil {
			incomingTitle = *n.Title
		}
		if staleBase && keyset.AnyEnvelope(oldTitle, oldContent, n.Content, incomingTitle) {
			// Encrypted conflict (plan §4.4): ciphertext can't be compared or
			// copied (random nonces; the AAD binds the item id), so the edit is
			// not applied. The canonical row below lets the client decrypt the
			// server's version, compare plaintext and make its own copy.
			saved, err := canonicalNote(ctx, tx, n.ID)
			if err != nil {
				return PushResponse{}, err
			}
			canonical = append(canonical, saved)
			continue
		}
		if staleBase && n.UpdatedAt.After(oldUpdated) && oldDeleted == nil && (oldContent != n.Content || (n.Title != nil && oldTitle != *n.Title) || n.IsDeleted) {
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
		saved, err := canonicalNote(ctx, tx, n.ID)
		if err != nil {
			return PushResponse{}, err
		}
		canonical = append(canonical, saved)
	}

	for _, f := range req.Files {
		thumbnailKey := fileThumbnail(f)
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

// checkStrict validates a push before anything is written. In state
// "encrypted" every text field must be an envelope (keyset.Info.CheckField); a
// nil title (an older client keeping the server's) writes no text. A
// re-encrypt push must carry envelopes in every state: it exists only to put
// ciphertext in place.
func checkStrict(ks keyset.Info, req PushRequest, reencrypt bool) error {
	check := func(what, value string) error {
		if err := ks.CheckField(what, value); err != nil {
			return err
		}
		if reencrypt {
			if _, err := keyset.EnvelopeKid(value); err != nil {
				return keyset.EncryptionRequired("re-encrypt: " + what + " is not a valid encrypted envelope")
			}
		}
		return nil
	}
	for _, n := range req.Notes {
		if n.Title != nil {
			if err := check("note "+n.ID+" title", *n.Title); err != nil {
				return err
			}
		} else if reencrypt {
			return shared.Validation("re-encrypt: note " + n.ID + " needs a title")
		}
		if err := check("note "+n.ID+" content", n.Content); err != nil {
			return err
		}
	}
	for _, f := range req.Files {
		if err := check("file "+f.ID+" name", f.Name); err != nil {
			return err
		}
	}
	return nil
}

// checkRollback: a rollback push carries plaintext only, and a note needs its
// title (both fields are replaced together).
func checkRollback(req PushRequest) error {
	for _, n := range req.Notes {
		if n.Title == nil {
			return shared.Validation("rollback: note " + n.ID + " needs a title")
		}
		if keyset.AnyEnvelope(*n.Title, n.Content) {
			return keyset.PlaintextRequired("rollback: note " + n.ID + " still carries an envelope")
		}
	}
	for _, f := range req.Files {
		if keyset.IsEnvelope(f.Name) {
			return keyset.PlaintextRequired("rollback: file " + f.ID + " still carries an envelope")
		}
	}
	return nil
}

// sameInstant compares edit clocks at millisecond precision: Postgres keeps
// microseconds, JavaScript clients only milliseconds (plan §2.4), so a client
// echoing a server timestamp may have dropped the last three digits.
func sameInstant(a, b time.Time) bool {
	return a.Truncate(time.Millisecond).Equal(b.Truncate(time.Millisecond))
}

// pushReplace applies X-Raven-Reencrypt (plan §3.2): the migration and the
// lost-device re-key replace a row's encrypted fields WITHOUT changing
// updated_at, so offline devices keep a matching base and make no spurious
// conflict copies (§5.4). A row is replaced only when its updated_at equals
// the pushed one AND the stored fields are plaintext or under an older kid
// than the pushed envelopes — a compare-and-swap, so a concurrent real edit
// (new updated_at) always wins and a retry is a no-op. Only the encrypted
// fields change: flags, trash state and timestamps stay. sync_revision is
// bumped by its trigger so other devices pull the new ciphertext. Rows the
// server doesn't have are skipped (re-encryption never creates rows).
// `replace` is keyset.ForwardRule for X-Raven-Reencrypt: 1 and
// keyset.RollbackRule for X-Raven-Reencrypt: rollback (plaintext replaces
// envelopes, and a file's storage_key moves back to original.{ext}).
func (s *service) pushReplace(ctx context.Context, tx pgx.Tx, req PushRequest, replace keyset.ReplaceRule, rollback bool) (PushResponse, error) {
	applied := Applied{}
	canonical := []SyncNote{}
	for _, n := range req.Notes {
		var oldTitle, oldContent string
		var oldUpdated time.Time
		err := tx.QueryRow(ctx, `SELECT title, content, updated_at FROM notes WHERE id = $1 FOR UPDATE`, n.ID).Scan(&oldTitle, &oldContent, &oldUpdated)
		if err == pgx.ErrNoRows {
			continue
		}
		if err != nil {
			return PushResponse{}, shared.DBError(err)
		}
		if sameInstant(n.UpdatedAt, oldUpdated) && replace([]string{oldTitle, oldContent}, []string{*n.Title, n.Content}) {
			tag, err := tx.Exec(ctx, `UPDATE notes SET title = $2, content = $3 WHERE id = $1`, n.ID, *n.Title, n.Content)
			if err != nil {
				return PushResponse{}, shared.DBError(err)
			}
			applied.Notes += int(tag.RowsAffected())
		}
		saved, err := canonicalNote(ctx, tx, n.ID)
		if err != nil {
			return PushResponse{}, err
		}
		canonical = append(canonical, saved)
	}
	for _, f := range req.Files {
		var oldName string
		var oldUpdated time.Time
		err := tx.QueryRow(ctx, `SELECT name, updated_at FROM files WHERE id = $1 FOR UPDATE`, f.ID).Scan(&oldName, &oldUpdated)
		if err == pgx.ErrNoRows {
			continue
		}
		if err != nil {
			return PushResponse{}, shared.DBError(err)
		}
		if !sameInstant(f.UpdatedAt, oldUpdated) || !replace([]string{oldName}, []string{f.Name}) {
			continue
		}
		// The encrypted blob was uploaded to the key its new ext names
		// (files/{id}/original.rvb, plan §5.2 step 5); the plaintext object
		// stays where it was until cleanup. No server thumbnail for ciphertext.
		thumbnailKey := fileThumbnail(f)
		if rollback {
			// Never point the row at a blob that isn't there: after the S3
			// cleanup (`api sweep -apply`) the plaintext original is gone, so
			// the rollback must re-upload the plaintext first (PUT
			// /api/sync/files/{id}/blob?ext=…, allowed while migrating).
			if thumbnailKey, err = s.rollbackFileKeys(ctx, f, thumbnailKey); err != nil {
				return PushResponse{}, err
			}
		}
		mime := f.MimeType
		if mime == "" {
			mime = "application/octet-stream"
		}
		tag, err := tx.Exec(ctx, `
			UPDATE files SET name = $2, storage_key = $3, thumbnail_key = $4, mime_type = $5, size_bytes = $6
			WHERE id = $1`,
			f.ID, f.Name, fileStorageKey(f.ID, f.Ext), thumbnailKey, mime, f.SizeBytes)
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

// RollbackBlobMissing is the 409 for a file rollback whose plaintext blob
// isn't on the server (swept, or never re-uploaded).
func RollbackBlobMissing(id, key string) *shared.AppError {
	return &shared.AppError{Code: "ROLLBACK_BLOB_MISSING", Message: "rollback: file " + id + " has no plaintext blob at " + key + ": upload it first (PUT /api/sync/files/" + id + "/blob?ext=…), then push the rollback again", Status: http.StatusConflict}
}

// rollbackFileKeys checks a rolled-back file's target blob exists (409
// ROLLBACK_BLOB_MISSING otherwise, nothing written) and drops the thumbnail
// key when its object is gone, so the row never points at nothing.
func (s *service) rollbackFileKeys(ctx context.Context, f SyncFilePush, thumbnailKey *string) (*string, error) {
	if f.Ext == "rvb" {
		return nil, keyset.PlaintextRequired("rollback: file " + f.ID + " must name its plaintext extension, not rvb")
	}
	if s.storage == nil {
		return nil, shared.InternalError("rollback needs blob storage")
	}
	key := fileStorageKey(f.ID, f.Ext)
	_, ok, err := s.storage.ObjectETag(ctx, key)
	if err != nil {
		return nil, err
	}
	if !ok {
		return nil, RollbackBlobMissing(f.ID, key)
	}
	if thumbnailKey != nil {
		if _, ok, err := s.storage.ObjectETag(ctx, *thumbnailKey); err != nil {
			return nil, err
		} else if !ok {
			return nil, nil
		}
	}
	return thumbnailKey, nil
}

// fileThumbnail is the thumbnail_key a pushed file row gets. An encrypted
// file (its name is an envelope) never points at a thumbnail: the only one the
// server could have is files/{id}/thumbnail.png, rendered from the PLAINTEXT
// original and served by /api/files/{id}/thumbnail without a token, so the
// key is cleared whatever hasThumbnail says (plan D6; the object itself goes
// in the leftovers sweep, `api sweep`).
func fileThumbnail(f SyncFilePush) *string {
	if !f.HasThumbnail || keyset.IsEnvelope(f.Name) {
		return nil
	}
	k := fileThumbnailKey(f.ID)
	return &k
}

func canonicalNote(ctx context.Context, tx pgx.Tx, id string) (SyncNote, error) {
	var saved SyncNote
	var deletedAt *time.Time
	if err := tx.QueryRow(ctx, `SELECT id, title, content, is_pinned, is_public, deleted_at, created_at, updated_at FROM notes WHERE id = $1`, id).Scan(&saved.ID, &saved.Title, &saved.Content, &saved.IsPinned, &saved.IsPublic, &deletedAt, &saved.CreatedAt, &saved.UpdatedAt); err != nil {
		return SyncNote{}, shared.DBError(err)
	}
	saved.IsDeleted = deletedAt != nil
	return saved, nil
}
