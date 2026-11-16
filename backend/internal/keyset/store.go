package keyset

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/shared"
)

// Store reads and compare-and-swaps the single keyset row.
type Store struct {
	pool *pgxpool.Pool
}

func NewStore(pool *pgxpool.Pool) *Store { return &Store{pool: pool} }

// Info reads the current keyset state (no lock). The zero Info means no keyset.
func (s *Store) Info(ctx context.Context) (Info, error) {
	return Load(ctx, s.pool, false)
}

// Get returns the stored document and its revision. ok=false: no keyset yet
// (revision 0).
func (s *Store) Get(ctx context.Context) (body json.RawMessage, revision int64, ok bool, err error) {
	var text string
	err = s.pool.QueryRow(ctx, `SELECT body, revision FROM keyset WHERE id = 1`).Scan(&text, &revision)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, 0, false, nil
	}
	if err != nil {
		return nil, 0, false, shared.DBError(err)
	}
	return json.RawMessage(text), revision, true, nil
}

// KeysetConflict is the 409 of a lost compare-and-swap (plan §4.4: the losing
// device re-reads and retries).
func KeysetConflict(current int64) *shared.AppError {
	return &shared.AppError{
		Code:    "KEYSET_CONFLICT",
		Message: fmt.Sprintf("the keyset changed on the server (revision %d): fetch it and retry", current),
		Status:  http.StatusConflict,
	}
}

// Put replaces the keyset when the stored revision equals ifMatch (0 = there is
// no keyset yet) and stores it with revision ifMatch+1. The server owns the
// counter: whatever `revision` the body carries is overwritten. Every other
// field, known or not, is kept as sent.
func (s *Store) Put(ctx context.Context, ifMatch int64, body []byte) (json.RawMessage, int64, error) {
	if _, err := parse(body); err != nil {
		return nil, 0, shared.Validation("invalid keyset: " + err.Error())
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(body, &fields); err != nil {
		return nil, 0, shared.Validation("invalid keyset: keyset must be a JSON object")
	}
	next := ifMatch + 1
	fields["revision"] = json.RawMessage(fmt.Sprintf("%d", next))
	stored, err := json.Marshal(fields)
	if err != nil {
		return nil, 0, err
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, 0, shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	var current int64
	err = tx.QueryRow(ctx, `SELECT revision FROM keyset WHERE id = 1 FOR UPDATE`).Scan(&current)
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		if ifMatch != 0 {
			return nil, 0, KeysetConflict(0)
		}
		// A concurrent first PUT may insert between our read and this write;
		// DO NOTHING turns that race into the same 409 as any lost swap.
		tag, err := tx.Exec(ctx, `INSERT INTO keyset (id, body, revision) VALUES (1, $1, $2) ON CONFLICT (id) DO NOTHING`, string(stored), next)
		if err != nil {
			return nil, 0, shared.DBError(err)
		}
		if tag.RowsAffected() == 0 {
			return nil, 0, KeysetConflict(next)
		}
	case err != nil:
		return nil, 0, shared.DBError(err)
	default:
		if current != ifMatch {
			return nil, 0, KeysetConflict(current)
		}
		if _, err := tx.Exec(ctx, `UPDATE keyset SET body = $1, revision = $2 WHERE id = 1`, string(stored), next); err != nil {
			return nil, 0, shared.DBError(err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, 0, shared.DBError(err)
	}
	return json.RawMessage(stored), next, nil
}
