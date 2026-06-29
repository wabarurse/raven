package events

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// EventRow is the raw DB row shape.
type EventRow struct {
	ID             string
	Name           string
	StartDate      time.Time
	EndDate        *time.Time
	IsAllDay       bool
	GoogleEventID  *string
	RecurrenceRule *string
	IsPinned       bool
	CreatedAt      time.Time
	UpdatedAt      time.Time
}

// Repository defines the data access contract for events.
type Repository interface {
	List(ctx context.Context, from, to *time.Time) ([]EventRow, error)
	Create(ctx context.Context, params CreateParams) (EventRow, error)
	GetByID(ctx context.Context, id string) (EventRow, error)
	Update(ctx context.Context, id string, setClauses []string, args []any) (EventRow, error)
	Delete(ctx context.Context, id string) (string, error)
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

const eventColumns = "id, name, start_date, end_date, is_all_day, google_event_id, recurrence_rule, is_pinned, created_at, updated_at"

func scanEvent(row pgx.Row) (EventRow, error) {
	var e EventRow
	err := row.Scan(&e.ID, &e.Name, &e.StartDate, &e.EndDate, &e.IsAllDay, &e.GoogleEventID, &e.RecurrenceRule, &e.IsPinned, &e.CreatedAt, &e.UpdatedAt)
	return e, err
}

func (r *pgRepository) List(ctx context.Context, from, to *time.Time) ([]EventRow, error) {
	query := `SELECT ` + eventColumns + ` FROM events WHERE deleted_at IS NULL`
	args := []any{}
	if from != nil {
		args = append(args, *from)
		query += fmt.Sprintf(" AND start_date >= $%d", len(args))
	}
	if to != nil {
		args = append(args, *to)
		query += fmt.Sprintf(" AND start_date <= $%d", len(args))
	}
	query += ` ORDER BY start_date ASC`

	rows, err := r.pool.Query(ctx, query, args...)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var events []EventRow
	for rows.Next() {
		e, err := scanEvent(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		events = append(events, e)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if events == nil {
		events = []EventRow{}
	}
	return events, nil
}

func (r *pgRepository) Create(ctx context.Context, params CreateParams) (EventRow, error) {
	e, err := scanEvent(r.pool.QueryRow(ctx, `
		INSERT INTO events (name, start_date, end_date, is_all_day, google_event_id, recurrence_rule, is_pinned)
		VALUES ($1, $2, $3, $4, $5, $6, $7)
		RETURNING `+eventColumns,
		params.Name, params.StartDate, params.EndDate, params.IsAllDay, params.GoogleEventID, params.RecurrenceRule, params.IsPinned,
	))
	if err != nil {
		return EventRow{}, shared.DBError(err)
	}
	return e, nil
}

func (r *pgRepository) GetByID(ctx context.Context, id string) (EventRow, error) {
	e, err := scanEvent(r.pool.QueryRow(ctx,
		`SELECT `+eventColumns+` FROM events WHERE id=$1 AND deleted_at IS NULL`, id,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return EventRow{}, shared.NotFound(fmt.Sprintf("event %s not found", id))
		}
		return EventRow{}, shared.DBError(err)
	}
	return e, nil
}

func (r *pgRepository) Update(ctx context.Context, id string, setClauses []string, args []any) (EventRow, error) {
	if len(setClauses) == 0 {
		return EventRow{}, shared.Validation("no fields to update")
	}

	query, fullArgs := shared.BuildUpdate("events", setClauses, args, id, true, eventColumns)

	e, err := scanEvent(r.pool.QueryRow(ctx, query, fullArgs...))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return EventRow{}, shared.NotFound(fmt.Sprintf("event %s not found", id))
		}
		return EventRow{}, shared.DBError(err)
	}
	return e, nil
}

func (r *pgRepository) Delete(ctx context.Context, id string) (string, error) {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		UPDATE events SET deleted_at=NOW() WHERE id=$1 AND deleted_at IS NULL RETURNING id
	`, id).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", shared.NotFound(fmt.Sprintf("event %s not found", id))
		}
		return "", shared.DBError(err)
	}
	return deletedID, nil
}
