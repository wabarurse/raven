package googlesync

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

var ErrNoGoogleConnection = errors.New("no Google connection")

type GoogleConnection struct {
	ID                    string
	AccessTokenEncrypted  string
	RefreshTokenEncrypted string
	TokenExpiresAt        *time.Time
	CreatedAt             time.Time
}

type PGRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) *PGRepository {
	return &PGRepository{pool: pool}
}

func (r *PGRepository) GoogleConnection(ctx context.Context) (GoogleConnection, error) {
	var connection GoogleConnection
	err := r.pool.QueryRow(ctx, `
		SELECT id, COALESCE(access_token, ''), COALESCE(refresh_token, ''), token_expires_at, created_at
		FROM connections
		WHERE application = 'google'
		ORDER BY created_at DESC
		LIMIT 1
	`).Scan(
		&connection.ID,
		&connection.AccessTokenEncrypted,
		&connection.RefreshTokenEncrypted,
		&connection.TokenExpiresAt,
		&connection.CreatedAt,
	)
	if errors.Is(err, pgx.ErrNoRows) {
		return GoogleConnection{}, ErrNoGoogleConnection
	}
	if err != nil {
		return GoogleConnection{}, shared.DBError(err)
	}
	return connection, nil
}

func (r *PGRepository) UpdateGoogleTokens(ctx context.Context, connectionID, accessEncrypted, refreshEncrypted string, expiresAt *time.Time) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE connections
		SET access_token=$2, refresh_token=$3, token_expires_at=$4
		WHERE id=$1 AND application='google'
	`, connectionID, accessEncrypted, refreshEncrypted, expiresAt)
	if err != nil {
		return shared.DBError(err)
	}
	return nil
}

func (r *PGRepository) ListEvents(ctx context.Context) ([]LocalEvent, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT id, name, start_date, end_date, is_all_day, recurrence_rule,
		       NULLIF(google_event_id, ''), google_updated_at, google_synced_at, deleted_at, updated_at
		FROM events
		ORDER BY created_at ASC
	`)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var events []LocalEvent
	for rows.Next() {
		var event LocalEvent
		if err := rows.Scan(
			&event.ID, &event.Name, &event.StartDate, &event.EndDate, &event.IsAllDay,
			&event.RecurrenceRule, &event.GoogleEventID, &event.GoogleUpdatedAt,
			&event.GoogleSyncedAt, &event.DeletedAt, &event.UpdatedAt,
		); err != nil {
			return nil, shared.DBError(err)
		}
		events = append(events, event)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	return events, nil
}

func (r *PGRepository) MarkEventSynced(ctx context.Context, localID, googleID string, googleUpdatedAt time.Time) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE events
		SET google_event_id=$2, google_updated_at=$3, google_synced_at=NOW()
		WHERE id=$1
	`, localID, googleID, nullableGoogleTime(googleUpdatedAt))
	return dbResult(err)
}

func (r *PGRepository) ApplyGoogleEvent(ctx context.Context, localID string, event CalendarEvent) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE events
		SET name=$2, start_date=$3, end_date=$4, is_all_day=$5, recurrence_rule=$6,
		    google_event_id=$7, google_updated_at=$8, google_synced_at=NOW(), deleted_at=NULL
		WHERE id=$1
	`, localID, event.Name, event.StartDate, event.EndDate, event.IsAllDay,
		event.RecurrenceRule, event.ID, nullableGoogleTime(event.UpdatedAt))
	return dbResult(err)
}

func (r *PGRepository) ImportGoogleEvent(ctx context.Context, event CalendarEvent) error {
	_, err := r.pool.Exec(ctx, `
		INSERT INTO events
			(name, start_date, end_date, is_all_day, recurrence_rule, google_event_id,
			 google_updated_at, google_synced_at)
		VALUES ($1, $2, $3, $4, $5, $6, $7, NOW())
		ON CONFLICT DO NOTHING
	`, event.Name, event.StartDate, event.EndDate, event.IsAllDay, event.RecurrenceRule,
		event.ID, nullableGoogleTime(event.UpdatedAt))
	return dbResult(err)
}

func (r *PGRepository) DeleteEventFromGoogle(ctx context.Context, localID string, googleUpdatedAt time.Time) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE events
		SET deleted_at=NOW(), google_event_id=NULL, google_updated_at=$2, google_synced_at=NOW()
		WHERE id=$1
	`, localID, nullableGoogleTime(googleUpdatedAt))
	return dbResult(err)
}

func (r *PGRepository) ClearEventGoogleLink(ctx context.Context, localID string) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE events
		SET google_event_id=NULL, google_updated_at=NULL, google_synced_at=NOW()
		WHERE id=$1
	`, localID)
	return dbResult(err)
}

func (r *PGRepository) ListTodos(ctx context.Context) ([]LocalTodo, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT id, name, due_date, is_completed, NULLIF(google_task_id, ''),
		       google_updated_at, google_synced_at, deleted_at, updated_at
		FROM todos
		ORDER BY created_at ASC
	`)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var todos []LocalTodo
	for rows.Next() {
		var todo LocalTodo
		if err := rows.Scan(
			&todo.ID, &todo.Name, &todo.DueDate, &todo.IsCompleted, &todo.GoogleTaskID,
			&todo.GoogleUpdatedAt, &todo.GoogleSyncedAt, &todo.DeletedAt, &todo.UpdatedAt,
		); err != nil {
			return nil, shared.DBError(err)
		}
		todos = append(todos, todo)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	return todos, nil
}

func (r *PGRepository) MarkTodoSynced(ctx context.Context, localID, googleID string, googleUpdatedAt time.Time) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE todos
		SET google_task_id=$2, google_updated_at=$3, google_synced_at=NOW()
		WHERE id=$1
	`, localID, googleID, nullableGoogleTime(googleUpdatedAt))
	return dbResult(err)
}

func (r *PGRepository) ApplyGoogleTask(ctx context.Context, localID string, task GoogleTask) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE todos
		SET name=$2, due_date=$3, is_completed=$4, google_task_id=$5,
		    google_updated_at=$6, google_synced_at=NOW(), deleted_at=NULL
		WHERE id=$1
	`, localID, task.Name, task.DueDate, task.IsCompleted, task.ID,
		nullableGoogleTime(task.UpdatedAt))
	return dbResult(err)
}

func (r *PGRepository) ImportGoogleTask(ctx context.Context, task GoogleTask) error {
	_, err := r.pool.Exec(ctx, `
		INSERT INTO todos
			(name, due_date, is_completed, google_task_id, google_updated_at, google_synced_at)
		VALUES ($1, $2, $3, $4, $5, NOW())
		ON CONFLICT DO NOTHING
	`, task.Name, task.DueDate, task.IsCompleted, task.ID, nullableGoogleTime(task.UpdatedAt))
	return dbResult(err)
}

func (r *PGRepository) DeleteTodoFromGoogle(ctx context.Context, localID string, googleUpdatedAt time.Time) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE todos
		SET deleted_at=NOW(), google_task_id=NULL, google_updated_at=$2, google_synced_at=NOW()
		WHERE id=$1
	`, localID, nullableGoogleTime(googleUpdatedAt))
	return dbResult(err)
}

func (r *PGRepository) ClearTodoGoogleLink(ctx context.Context, localID string) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE todos
		SET google_task_id=NULL, google_updated_at=NULL, google_synced_at=NOW()
		WHERE id=$1
	`, localID)
	return dbResult(err)
}

func (r *PGRepository) ListHabitCompletions(ctx context.Context, since time.Time) ([]HabitCompletion, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT entry.id, habit.name, entry.logged_date, entry.created_at
		FROM habit_entries entry
		JOIN habits habit ON habit.id=entry.habit_id
		WHERE entry.google_task_id IS NULL
		  AND entry.created_at >= $1
		  AND habit.deleted_at IS NULL
		ORDER BY entry.created_at ASC
	`, since)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var completions []HabitCompletion
	for rows.Next() {
		var completion HabitCompletion
		if err := rows.Scan(&completion.EntryID, &completion.HabitName, &completion.LoggedDate, &completion.CreatedAt); err != nil {
			return nil, shared.DBError(err)
		}
		completions = append(completions, completion)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	return completions, nil
}

func (r *PGRepository) MarkHabitCompletionSynced(ctx context.Context, entryID, googleTaskID string) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE habit_entries
		SET google_task_id=$2
		WHERE id=$1 AND google_task_id IS NULL
	`, entryID, googleTaskID)
	return dbResult(err)
}

func nullableGoogleTime(value time.Time) any {
	if value.IsZero() {
		return nil
	}
	return value
}

func dbResult(err error) error {
	if err != nil {
		return shared.DBError(err)
	}
	return nil
}
