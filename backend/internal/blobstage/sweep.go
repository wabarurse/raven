package blobstage

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/shared"
)

// Lister lists objects under a prefix (shared.Storage.ListObjects).
type Lister interface {
	ListObjects(ctx context.Context, prefix string) ([]shared.ObjectInfo, error)
}

// SweepOptions configures a leftovers sweep.
type SweepOptions struct {
	// OlderThan: only stages and objects untouched for at least this long are
	// considered, so nothing in flight is ever swept. At least an hour.
	OlderThan time.Duration
	// Apply deletes; without it the sweep only reports (a dry run).
	Apply bool
	// Now is the clock (tests); zero = time.Now().
	Now time.Time
}

// SweepReport lists what the sweep did (or, in a dry run, would do).
type SweepReport struct {
	AbortedStages  []string `json:"abortedStages"`
	DeletedStaging []string `json:"deletedStaging"`
	DeletedFiles   []string `json:"deletedFiles"`
	// KeptCommitted are committed stages whose old ciphertext waits for the
	// client's confirm + finish; the sweep never deletes those.
	KeptCommitted []string `json:"keptCommitted"`
	Applied       bool     `json:"applied"`
}

// Sweep removes E2E leftovers (plan §9, D12). It is owner-run (`api sweep`),
// dry-run by default, and safe to repeat: every action is idempotent and only
// touches things older than OlderThan.
//
//  1. Stuck stages ("staged" / "backed_up", e.g. a re-keying device that
//     crashed and never came back) are aborted through Abort, which restores
//     the live object only if it holds the stage's own swapped bytes. This also
//     frees the blob from STAGE_IN_PROGRESS.
//  2. Objects under staging/ whose stage is gone, finished or aborted, and
//     the redundant staging/{id}/new of committed stages, are deleted. The
//     staging/{id}/old of a committed stage is kept: it is the old ciphertext,
//     which only the client's finish may drop (SPEC §5.7.3 step 5).
//  3. Only while the keyset state is "encrypted": for every file row whose
//     name is an envelope, objects under files/{id}/ that no file row
//     references (as storage_key or thumbnail_key) are deleted — the plaintext original.{ext} and the
//     plaintext thumbnail.png the migration left behind. Rows that aren't
//     encrypted yet, and objects no row owns, are never touched. Hnote blobs
//     are re-encrypted in place, so they leave nothing behind.
//
// Not covered: MinIO object versions (if versioning is on) and Postgres dead
// tuples — plan §5.2 step 8 (VACUUM FULL, version purge) stays owner-run.
func (s *Service) Sweep(ctx context.Context, lister Lister, opt SweepOptions) (SweepReport, error) {
	if opt.OlderThan < time.Hour {
		return SweepReport{}, errors.New("sweep: OlderThan must be at least an hour")
	}
	now := opt.Now
	if now.IsZero() {
		now = time.Now()
	}
	cutoff := now.Add(-opt.OlderThan)
	rep := SweepReport{AbortedStages: []string{}, DeletedStaging: []string{}, DeletedFiles: []string{}, KeptCommitted: []string{}, Applied: opt.Apply}

	// 1. Stuck stages.
	rows, err := s.pool.Query(ctx, `SELECT id::text FROM blob_stages WHERE state IN ('staged', 'backed_up') AND updated_at < $1 ORDER BY created_at`, cutoff)
	if err != nil {
		return rep, shared.DBError(err)
	}
	var stuck []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return rep, shared.DBError(err)
		}
		stuck = append(stuck, id)
	}
	rows.Close()
	for _, id := range stuck {
		if opt.Apply {
			if _, err := s.Abort(ctx, id); err != nil {
				return rep, fmt.Errorf("sweep: abort stage %s: %w", id, err)
			}
		}
		rep.AbortedStages = append(rep.AbortedStages, id)
	}

	// 2. Staging objects.
	objects, err := lister.ListObjects(ctx, "staging/")
	if err != nil {
		return rep, err
	}
	for _, o := range objects {
		if o.LastModified.After(cutoff) {
			continue
		}
		parts := strings.Split(o.Key, "/") // staging/{id}/{new|old}
		var state string
		if len(parts) == 3 && stageIDRe.MatchString(parts[1]) {
			err := s.pool.QueryRow(ctx, `SELECT state FROM blob_stages WHERE id = $1`, parts[1]).Scan(&state)
			if err != nil && !errors.Is(err, pgx.ErrNoRows) {
				return rep, shared.DBError(err)
			}
		}
		if state == StateStaged || state == StateBackedUp {
			continue // a live stage (or one step 1 would abort, which removes its objects itself)
		}
		if state == StateCommitted && len(parts) == 3 && parts[2] == "old" {
			rep.KeptCommitted = append(rep.KeptCommitted, parts[1])
			continue
		}
		if opt.Apply {
			if err := s.storage.DeleteObject(ctx, o.Key); err != nil {
				return rep, err
			}
		}
		rep.DeletedStaging = append(rep.DeletedStaging, o.Key)
	}

	// 3. Plaintext originals and thumbnails of encrypted files.
	ks, err := keyset.Load(ctx, s.pool, false)
	if err != nil {
		return rep, err
	}
	if !ks.Strict() {
		return rep, nil
	}
	fileRows, err := s.pool.Query(ctx, `SELECT id::text, name, storage_key FROM files`)
	if err != nil {
		return rep, shared.DBError(err)
	}
	type fileRow struct{ id, key string }
	var encrypted []fileRow
	for fileRows.Next() {
		var id, name, key string
		if err := fileRows.Scan(&id, &name, &key); err != nil {
			fileRows.Close()
			return rep, shared.DBError(err)
		}
		if keyset.IsEnvelope(name) {
			encrypted = append(encrypted, fileRow{id, key})
		}
	}
	fileRows.Close()
	for _, f := range encrypted {
		objs, err := lister.ListObjects(ctx, "files/"+f.id+"/")
		if err != nil {
			return rep, err
		}
		for _, o := range objs {
			if o.Key == f.key || o.LastModified.After(cutoff) {
				continue
			}
			// Only objects no row references: an older row may still point
			// its thumbnail_key (or any key) here.
			var inUse bool
			if err := s.pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM files WHERE storage_key = $1 OR thumbnail_key = $1)`, o.Key).Scan(&inUse); err != nil {
				return rep, shared.DBError(err)
			}
			if inUse {
				continue
			}
			if opt.Apply {
				if err := s.storage.DeleteObject(ctx, o.Key); err != nil {
					return rep, err
				}
			}
			rep.DeletedFiles = append(rep.DeletedFiles, o.Key)
		}
	}
	return rep, nil
}
