// Package blobstage is the staged blob upload + commit the lost-device re-key
// needs (shared/crypto/SPEC.md §5.7.3 steps 4–5, plan §9): the re-keying
// device uploads a blob's new ciphertext WITHOUT overwriting the live object,
// commits it over the live key, reads it back (confirmBlob), and only then
// lets the server delete the old ciphertext.
//
// Every step is idempotent and resumable: the client picks the stage id and
// keeps it in its re-key ledger; each state change is committed to Postgres
// only after the storage operation it records has succeeded, and each
// storage operation is safe to repeat. A crash at any point leaves either the
// old live object (plus copies under staging/) or the new one, never a partial
// object (S3 replaces an object whole), and the old ciphertext survives until
// the explicit finish step.
package blobstage

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"regexp"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/shared"
)

// Storage is the slice of shared.Storage the stages need.
type Storage interface {
	PutObject(ctx context.Context, key string, data []byte, contentType string) error
	CopyObject(ctx context.Context, src, dst string) error
	DeleteObject(ctx context.Context, key string) error
	// ObjectETag: equal ETags mean equal bytes (MD5 for MinIO single-part
	// objects and server-side copies).
	ObjectETag(ctx context.Context, key string) (etag string, exists bool, err error)
}

const (
	StateStaged    = "staged"
	StateBackedUp  = "backed_up"
	StateCommitted = "committed"
	StateFinished  = "finished"
	StateAborted   = "aborted"
)

// Stage is the API view of one staged upload.
type Stage struct {
	ID     string `json:"id"`
	Key    string `json:"key"`
	State  string `json:"state"`
	HasOld bool   `json:"hasOld"`
	// LiveETag is the live object's ETag when the stage was uploaded ("" when
	// there was none). Commit and abort refuse to overwrite anything else.
	LiveETag  string    `json:"liveEtag"`
	SizeBytes int64     `json:"sizeBytes"`
	SHA256    string    `json:"sha256"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

func newKey(id string) string { return "staging/" + id + "/new" }
func oldKey(id string) string { return "staging/" + id + "/old" }

var (
	stageIDRe = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)
	// The live keys the sync routes write (sync.fileStorageKey, hnotes
	// drawingKey/previewKey/backgroundKey/pageImageKey). Nothing else can be
	// a commit target.
	fileKeyRe  = regexp.MustCompile(`^files/[0-9a-fA-F-]{36}/original\.[A-Za-z0-9]{1,16}$`)
	hnoteKeyRe = regexp.MustCompile(`^hnotes/[A-Za-z0-9-]{1,64}/pages/[A-Za-z0-9-]{1,64}/(drawing|preview\.png|background\.png|images/[A-Za-z0-9-]{1,64}\.png)$`)
)

func conflict(code, msg string) *shared.AppError {
	return &shared.AppError{Code: code, Message: msg, Status: http.StatusConflict}
}

// NotAllowed is the 409 outside the encrypted state: the re-key (SPEC §5.7)
// only runs on an encrypted account. Migration (plan §5.2) writes files to a
// new key and overwrites hnote blobs in place, so it never stages.
func NotAllowed(state string) *shared.AppError {
	if state == "" {
		state = keyset.StatePlaintext
	}
	return conflict("STAGING_NOT_ALLOWED", "staged blob uploads are for the lost-device re-key of an encrypted account (state is "+state+")")
}

// Service runs the stages.
type Service struct {
	pool    *pgxpool.Pool
	storage Storage
}

func NewService(pool *pgxpool.Pool, storage Storage) *Service {
	return &Service{pool: pool, storage: storage}
}

func validID(id string) error {
	if !stageIDRe.MatchString(id) {
		return shared.Validation("stage id must be a UUID")
	}
	return nil
}

// requireEncrypted reads the keyset FOR SHARE in tx.
func requireEncrypted(ctx context.Context, tx pgx.Tx) error {
	ks, err := keyset.Load(ctx, tx, true)
	if err != nil {
		return err
	}
	if !ks.Strict() {
		return NotAllowed(ks.State)
	}
	return nil
}

// referenced reports whether a live key is a blob some row points at (a file,
// trash included, or an hnote page's drawing/preview/background/image).
func referenced(ctx context.Context, tx pgx.Tx, key string) (bool, error) {
	var ok bool
	var err error
	switch {
	case fileKeyRe.MatchString(key):
		err = tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM files WHERE storage_key = $1)`, key).Scan(&ok)
	case hnoteKeyRe.MatchString(key):
		err = tx.QueryRow(ctx, `
			SELECT EXISTS (SELECT 1 FROM hnote_pages WHERE drawing_key = $1 OR preview_key = $1 OR background_key = $1)
			    OR EXISTS (SELECT 1 FROM hnote_page_images WHERE storage_key = $1)`, key).Scan(&ok)
	default:
		return false, nil
	}
	if err != nil {
		return false, shared.DBError(err)
	}
	return ok, nil
}

const selectStage = `SELECT id::text, target_key, state, has_old, COALESCE(live_etag, ''), size_bytes, sha256, created_at, updated_at FROM blob_stages WHERE id = $1`

func scanStage(row pgx.Row) (Stage, error) {
	var st Stage
	err := row.Scan(&st.ID, &st.Key, &st.State, &st.HasOld, &st.LiveETag, &st.SizeBytes, &st.SHA256, &st.CreatedAt, &st.UpdatedAt)
	return st, err
}

// LiveChanged is the 409 when the live object is no longer the one the stage
// was made against: another device uploaded meanwhile, and overwriting it
// would lose that upload. The client re-reads the blob, aborts and re-stages.
func LiveChanged(key string) *shared.AppError {
	return conflict("LIVE_CHANGED", "the live blob "+key+" changed after it was staged: abort this stage and stage it again")
}

// liveTag reads the live object's ETag ("" when absent).
func (s *Service) liveTag(ctx context.Context, key string) (string, error) {
	tag, ok, err := s.storage.ObjectETag(ctx, key)
	if err != nil || !ok {
		return "", err
	}
	return tag, nil
}

func nullable(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}

// lockStage reads a stage FOR UPDATE; found=false when there is none.
func lockStage(ctx context.Context, tx pgx.Tx, id string) (Stage, bool, error) {
	st, err := scanStage(tx.QueryRow(ctx, selectStage+` FOR UPDATE`, id))
	if errors.Is(err, pgx.ErrNoRows) {
		return Stage{}, false, nil
	}
	if err != nil {
		return Stage{}, false, shared.DBError(err)
	}
	return st, true, nil
}

// Get returns a stage, for a client resuming its ledger after a crash.
func (s *Service) Get(ctx context.Context, id string) (Stage, error) {
	if err := validID(id); err != nil {
		return Stage{}, err
	}
	st, err := scanStage(s.pool.QueryRow(ctx, selectStage, id))
	if errors.Is(err, pgx.ErrNoRows) {
		return Stage{}, shared.NotFound("no staged upload " + id)
	}
	if err != nil {
		return Stage{}, shared.DBError(err)
	}
	return st, nil
}

// Put stages new ciphertext for the live object `key`. Repeating it while the
// stage is still "staged" replaces the staged bytes (a retried upload). The
// live object is never touched.
func (s *Service) Put(ctx context.Context, id, key string, data []byte) (Stage, error) {
	if err := validID(id); err != nil {
		return Stage{}, err
	}
	if !keyset.IsBlob(data) {
		return Stage{}, keyset.EncryptionRequired("a staged blob must be RVB1 ciphertext")
	}
	// Check before writing anything to storage, then again under the lock.
	if err := s.checkPut(ctx, id, key); err != nil {
		return Stage{}, err
	}
	// Bytes first, row second: a crash in between leaves only an orphan
	// staging object that the retried PUT overwrites.
	if err := s.storage.PutObject(ctx, newKey(id), data, "application/octet-stream"); err != nil {
		return Stage{}, err
	}
	// The live object this stage replaces, as of now. Re-staging refreshes it:
	// the client re-read the live blob before it encrypted the new bytes.
	live, err := s.liveTag(ctx, key)
	if err != nil {
		return Stage{}, err
	}
	sum := sha256.Sum256(data)
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Stage{}, shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	if err := s.checkPutTx(ctx, tx, id, key); err != nil {
		return Stage{}, err
	}
	_, err = tx.Exec(ctx, `
		INSERT INTO blob_stages (id, target_key, state, size_bytes, sha256, live_etag) VALUES ($1, $2, 'staged', $3, $4, $5)
		ON CONFLICT (id) DO UPDATE SET size_bytes = EXCLUDED.size_bytes, sha256 = EXCLUDED.sha256, live_etag = EXCLUDED.live_etag`,
		id, key, len(data), hex.EncodeToString(sum[:]), nullable(live))
	if err != nil {
		var appErr *shared.AppError
		if errors.As(shared.DBError(err), &appErr) && appErr.Code == "CONFLICT" {
			return Stage{}, conflict("STAGE_IN_PROGRESS", "another staged upload for "+key+" is not committed yet")
		}
		return Stage{}, shared.DBError(err)
	}
	st, _, err := lockStage(ctx, tx, id)
	if err != nil {
		return Stage{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return Stage{}, shared.DBError(err)
	}
	return st, nil
}

func (s *Service) checkPut(ctx context.Context, id, key string) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	return s.checkPutTx(ctx, tx, id, key)
}

func (s *Service) checkPutTx(ctx context.Context, tx pgx.Tx, id, key string) error {
	if err := requireEncrypted(ctx, tx); err != nil {
		return err
	}
	ok, err := referenced(ctx, tx, key)
	if err != nil {
		return err
	}
	if !ok {
		return shared.Validation("key must be the live blob key of an existing file or handwritten page")
	}
	st, found, err := lockStage(ctx, tx, id)
	if err != nil || !found {
		return err
	}
	if st.Key != key {
		return conflict("STAGE_MISMATCH", "stage "+id+" belongs to "+st.Key)
	}
	if st.State != StateStaged {
		return conflict("STAGE_STATE", "stage "+id+" is "+st.State+" and can't take new bytes")
	}
	return nil
}

// Commit swaps the staged bytes in over the live key, keeping the old object:
//
//  1. staged → backed_up: copy live → staging/{id}/old (when live exists);
//  2. backed_up → committed: copy staging/{id}/new → live (S3 replaces the
//     object whole, so readers see old or new, never a mix);
//  3. delete staging/{id}/new (repeated by every later Commit until it works).
//
// Each state is committed to Postgres only after its storage step succeeded,
// and the live object only changes in step 2, after the backup is recorded. A
// crash anywhere is resumed by calling Commit again; on a committed stage it
// is a no-op. The old ciphertext stays until Finish.
//
// Steps 1 and 2 first compare the live object's ETag with the one recorded at
// staging (step 2 also accepts the staged bytes, i.e. its own swap that
// landed before a crash). Anything else is another device's upload: 409
// LIVE_CHANGED and nothing is overwritten. S3 has no conditional server-side
// copy onto a destination, so a write landing between the HEAD and the copy
// is not caught; the one-writer design of the re-key (SPEC §5.7) is what
// rules that out, the ETag check catches everything slower.
func (s *Service) Commit(ctx context.Context, id string) (Stage, error) {
	if err := validID(id); err != nil {
		return Stage{}, err
	}
	for {
		st, done, err := s.commitStep(ctx, id)
		if err != nil || done {
			return st, err
		}
	}
}

// commitStep advances one state in its own transaction (row locked FOR
// UPDATE, so concurrent Commits of one stage serialize).
func (s *Service) commitStep(ctx context.Context, id string) (Stage, bool, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Stage{}, false, shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	if err := requireEncrypted(ctx, tx); err != nil {
		return Stage{}, false, err
	}
	st, found, err := lockStage(ctx, tx, id)
	if err != nil {
		return Stage{}, false, err
	}
	if !found {
		return Stage{}, false, shared.NotFound("no staged upload " + id)
	}
	switch st.State {
	case StateStaged:
		_, staged, err := s.storage.ObjectETag(ctx, newKey(id))
		if err != nil {
			return Stage{}, false, err
		}
		if !staged {
			return Stage{}, false, conflict("STAGE_LOST", "the staged bytes of "+id+" are missing: upload them again")
		}
		tag, err := s.liveTag(ctx, st.Key)
		if err != nil {
			return Stage{}, false, err
		}
		if tag != st.LiveETag {
			return Stage{}, false, LiveChanged(st.Key)
		}
		live := tag != ""
		if live {
			if err := s.storage.CopyObject(ctx, st.Key, oldKey(id)); err != nil {
				return Stage{}, false, err
			}
		}
		if _, err := tx.Exec(ctx, `UPDATE blob_stages SET state = 'backed_up', has_old = $2 WHERE id = $1`, id, live); err != nil {
			return Stage{}, false, shared.DBError(err)
		}
	case StateBackedUp:
		tag, err := s.liveTag(ctx, st.Key)
		if err != nil {
			return Stage{}, false, err
		}
		stagedTag, _, err := s.storage.ObjectETag(ctx, newKey(id))
		if err != nil {
			return Stage{}, false, err
		}
		switch {
		case tag == st.LiveETag:
			// Still the object we backed up: swap.
			if err := s.storage.CopyObject(ctx, newKey(id), st.Key); err != nil {
				return Stage{}, false, err
			}
		case tag != "" && tag == stagedTag:
			// A crashed commit's swap already landed; just record it.
		default:
			return Stage{}, false, LiveChanged(st.Key)
		}
		if _, err := tx.Exec(ctx, `UPDATE blob_stages SET state = 'committed' WHERE id = $1`, id); err != nil {
			return Stage{}, false, shared.DBError(err)
		}
	case StateCommitted, StateFinished:
		// The staged copy is redundant once committed; deleting a missing
		// object succeeds, so this is safe to repeat.
		if err := s.storage.DeleteObject(ctx, newKey(id)); err != nil {
			return Stage{}, false, err
		}
		return st, true, tx.Commit(ctx)
	default:
		return Stage{}, false, conflict("STAGE_STATE", "stage "+id+" is "+st.State)
	}
	if err := tx.Commit(ctx); err != nil {
		return Stage{}, false, shared.DBError(err)
	}
	return Stage{}, false, nil
}

// Finish deletes the old ciphertext after the client read the committed blob
// back and it opened under the new key (SPEC §5.7.3 step 5, oldBlobDeletable).
// Only a committed stage can finish; finishing twice is a no-op.
func (s *Service) Finish(ctx context.Context, id string) (Stage, error) {
	if err := validID(id); err != nil {
		return Stage{}, err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Stage{}, shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	if err := requireEncrypted(ctx, tx); err != nil {
		return Stage{}, err
	}
	st, found, err := lockStage(ctx, tx, id)
	if err != nil {
		return Stage{}, err
	}
	if !found {
		return Stage{}, shared.NotFound("no staged upload " + id)
	}
	switch st.State {
	case StateFinished:
		return st, nil
	case StateCommitted:
	default:
		return Stage{}, conflict("STAGE_STATE", "only a committed stage can drop its old blob (stage "+id+" is "+st.State+")")
	}
	for _, k := range []string{oldKey(id), newKey(id)} {
		if err := s.storage.DeleteObject(ctx, k); err != nil {
			return Stage{}, err
		}
	}
	if _, err := tx.Exec(ctx, `UPDATE blob_stages SET state = 'finished' WHERE id = $1`, id); err != nil {
		return Stage{}, shared.DBError(err)
	}
	st, _, err = lockStage(ctx, tx, id)
	if err != nil {
		return Stage{}, err
	}
	return st, tx.Commit(ctx)
}

// Abort drops a stage that hasn't been committed. In "backed_up" a crashed
// Commit may already have copied the new bytes over the live key without
// recording it, so when the live object holds exactly the staged bytes it is
// first restored from the backup (or removed again when there was no live
// object before). Only then do the
// staging copies go. Aborting twice is a no-op; a committed stage can't be
// aborted (Finish it, or re-key the blob again).
func (s *Service) Abort(ctx context.Context, id string) (Stage, error) {
	if err := validID(id); err != nil {
		return Stage{}, err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Stage{}, shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	st, found, err := lockStage(ctx, tx, id)
	if err != nil {
		return Stage{}, err
	}
	if !found {
		return Stage{}, shared.NotFound("no staged upload " + id)
	}
	switch st.State {
	case StateAborted:
		return st, nil
	case StateStaged:
	case StateBackedUp:
		// Undo only our own swap: the live object is restored when it holds
		// exactly the staged bytes. If it is still the original, or someone
		// else uploaded meanwhile, it is left alone.
		tag, err := s.liveTag(ctx, st.Key)
		if err != nil {
			return Stage{}, err
		}
		stagedTag, _, err := s.storage.ObjectETag(ctx, newKey(id))
		if err != nil {
			return Stage{}, err
		}
		if tag != "" && tag == stagedTag && tag != st.LiveETag {
			if st.HasOld {
				if err := s.storage.CopyObject(ctx, oldKey(id), st.Key); err != nil {
					return Stage{}, err
				}
			} else if err := s.storage.DeleteObject(ctx, st.Key); err != nil {
				return Stage{}, err
			}
		}
	default:
		return Stage{}, conflict("STAGE_STATE", fmt.Sprintf("stage %s is %s and can't be aborted", id, st.State))
	}
	for _, k := range []string{newKey(id), oldKey(id)} {
		if err := s.storage.DeleteObject(ctx, k); err != nil {
			return Stage{}, err
		}
	}
	if _, err := tx.Exec(ctx, `UPDATE blob_stages SET state = 'aborted' WHERE id = $1`, id); err != nil {
		return Stage{}, shared.DBError(err)
	}
	st, _, err = lockStage(ctx, tx, id)
	if err != nil {
		return Stage{}, err
	}
	return st, tx.Commit(ctx)
}
