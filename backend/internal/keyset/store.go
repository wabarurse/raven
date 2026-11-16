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

// transitions is the keyset state machine (plan §9). "" is "no keyset".
// A new account can't start in "encrypted": migration goes through
// "migrating", and so does every way back to plaintext.
var transitions = map[string]map[string]bool{
	"":             {StatePlaintext: true, StateMigrating: true},
	StatePlaintext: {StatePlaintext: true, StateMigrating: true},
	StateMigrating: {StateMigrating: true, StateEncrypted: true, StatePlaintext: true},
	StateEncrypted: {StateEncrypted: true, StateMigrating: true},
}

func transitionError(code, msg string) *shared.AppError {
	return &shared.AppError{Code: code, Message: msg, Status: http.StatusConflict}
}

// checkTransition refuses keyset writes outside the state machine:
//   - encrypted → plaintext directly: never (the rollback runs in migrating);
//   - encrypted → migrating: only with X-Raven-Rollback: 1, the explicit start
//     of a rollback ("decrypt my notes", plan §5.3), so no ordinary keyset write
//     can switch strict mode off by accident;
//   - migrating → plaintext: only once no valid envelope is left in any
//     encrypted column (notes title/content, files name, hnotes title, trash
//     included), so the account never claims "plaintext" over ciphertext.
func checkTransition(ctx context.Context, tx pgx.Tx, from, to string, confirmRollback bool) error {
	if !transitions[from][to] {
		label := from
		if label == "" {
			label = "no keyset"
		}
		return transitionError("KEYSET_TRANSITION", fmt.Sprintf("the keyset can't go from %s to %s", label, to))
	}
	if from == StateEncrypted && to == StateMigrating && !confirmRollback {
		return transitionError("ROLLBACK_NOT_CONFIRMED", "leaving the encrypted state starts a rollback: send "+RollbackHeader+": 1 to confirm it")
	}
	if from == StateMigrating && to == StatePlaintext {
		left, err := envelopesLeft(ctx, tx)
		if err != nil {
			return err
		}
		if left > 0 {
			return transitionError("ROLLBACK_INCOMPLETE", fmt.Sprintf("%d encrypted field(s) are still on the server: finish the rollback first", left))
		}
	}
	return nil
}

// envelopesLeft counts the valid envelopes still stored. Text that merely
// starts with "rv1:" (legacy plaintext, SPEC §6.4) doesn't count.
func envelopesLeft(ctx context.Context, tx pgx.Tx) (int, error) {
	rows, err := tx.Query(ctx, `
		SELECT title FROM notes WHERE title LIKE 'rv1:%'
		UNION ALL SELECT content FROM notes WHERE content LIKE 'rv1:%'
		UNION ALL SELECT name FROM files WHERE name LIKE 'rv1:%'
		UNION ALL SELECT title FROM hnotes WHERE title LIKE 'rv1:%'`)
	if err != nil {
		return 0, shared.DBError(err)
	}
	defer rows.Close()
	n := 0
	for rows.Next() {
		var v string
		if err := rows.Scan(&v); err != nil {
			return 0, shared.DBError(err)
		}
		if _, err := EnvelopeKid(v); err == nil {
			n++
		}
	}
	if err := rows.Err(); err != nil {
		return 0, shared.DBError(err)
	}
	return n, nil
}

// Put replaces the keyset when the stored revision equals ifMatch (0 = there is
// no keyset yet) and stores it with revision ifMatch+1 (a first keyset after a
// hand-deleted one continues after the newest keyset_history revision). The server owns the
// counter: whatever `revision` the body carries is overwritten. Every other
// field, known or not, is kept as sent.
//
// The state machine (plan §9) is enforced here too; confirmRollback is the
// X-Raven-Rollback: 1 header, required to leave "encrypted".
func (s *Store) Put(ctx context.Context, ifMatch int64, body []byte, confirmRollback bool) (json.RawMessage, int64, error) {
	incoming, err := parse(body)
	if err != nil {
		return nil, 0, shared.Validation("invalid keyset: " + err.Error())
	}
	account, err := checkShape(body)
	if err != nil {
		return nil, 0, shared.Validation("invalid keyset: " + err.Error())
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(body, &fields); err != nil {
		return nil, 0, shared.Validation("invalid keyset: keyset must be a JSON object")
	}
	next := ifMatch + 1
	var stored []byte
	seal := func() error {
		fields["revision"] = json.RawMessage(fmt.Sprintf("%d", next))
		var err error
		stored, err = json.Marshal(fields)
		return err
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, 0, shared.DBError(err)
	}
	defer tx.Rollback(ctx)
	var current int64
	var currentBody string
	err = tx.QueryRow(ctx, `SELECT revision, body FROM keyset WHERE id = 1 FOR UPDATE`).Scan(&current, &currentBody)
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		if ifMatch != 0 {
			return nil, 0, KeysetConflict(0)
		}
		if err := checkTransition(ctx, tx, "", incoming.State, confirmRollback); err != nil {
			return nil, 0, err
		}
		// The keyset row was deleted by hand but its history kept (the
		// documented restore path): continue the counter after the newest
		// history revision instead of colliding with revision 1. The client
		// still sends If-Match: 0 ("no keyset") and reads the new revision
		// from the response.
		var newest int64
		if err := tx.QueryRow(ctx, `SELECT COALESCE(MAX(revision), 0) FROM keyset_history`).Scan(&newest); err != nil {
			return nil, 0, shared.DBError(err)
		}
		next = newest + 1
		if err := seal(); err != nil {
			return nil, 0, err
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
		from, err := parse([]byte(currentBody))
		if err != nil {
			return nil, 0, fmt.Errorf("stored keyset is unreadable: %w", err)
		}
		fromAccount, err := checkShape([]byte(currentBody))
		if err != nil {
			return nil, 0, fmt.Errorf("stored keyset is unreadable: %w", err)
		}
		if err := checkSuccession(fromAccount, account, from, incoming); err != nil {
			return nil, 0, transitionError("KEYSET_SUCCESSION", "this keyset can't replace the stored one: "+err.Error())
		}
		if err := checkTransition(ctx, tx, from.State, incoming.State, confirmRollback); err != nil {
			return nil, 0, err
		}
		if err := seal(); err != nil {
			return nil, 0, err
		}
		if _, err := tx.Exec(ctx, `UPDATE keyset SET body = $1, revision = $2 WHERE id = 1`, string(stored), next); err != nil {
			return nil, 0, shared.DBError(err)
		}
	}
	// Append-only history of every stored revision (keyset_history).
	if _, err := tx.Exec(ctx, `INSERT INTO keyset_history (revision, body) VALUES ($1, $2)`, next, string(stored)); err != nil {
		return nil, 0, shared.DBError(err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, 0, shared.DBError(err)
	}
	return json.RawMessage(stored), next, nil
}
