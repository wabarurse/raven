package todos

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// TodoRow is the raw DB row shape. due_date stays a *time.Time here; the
// service layer formats it to/from the "YYYY-MM-DD" string used in the API.
type TodoRow struct {
	ID           string
	Name         string
	DueDate      *time.Time
	IsCompleted  bool
	IsPinned     bool
	GoogleTaskID *string
	CreatedAt    time.Time
	UpdatedAt    time.Time
}

// Repository defines the data access contract for todos.
type Repository interface {
	List(ctx context.Context, isCompleted *bool) ([]TodoRow, error)
	Create(ctx context.Context, params CreateParams) (TodoRow, error)
	GetByID(ctx context.Context, id string) (TodoRow, error)
	Update(ctx context.Context, id string, setClauses []string, args []any) (TodoRow, error)
	Delete(ctx context.Context, id string) (string, error)
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

const todoColumns = "id, name, due_date, is_completed, is_pinned, google_task_id, created_at, updated_at"

func scanTodo(row pgx.Row) (TodoRow, error) {
	var t TodoRow
	err := row.Scan(&t.ID, &t.Name, &t.DueDate, &t.IsCompleted, &t.IsPinned, &t.GoogleTaskID, &t.CreatedAt, &t.UpdatedAt)
	return t, err
}

func (r *pgRepository) List(ctx context.Context, isCompleted *bool) ([]TodoRow, error) {
	query := `SELECT ` + todoColumns + ` FROM todos WHERE deleted_at IS NULL`
	args := []any{}
	if isCompleted != nil {
		query += ` AND is_completed=$1`
		args = append(args, *isCompleted)
	}
	query += ` ORDER BY is_pinned DESC, due_date ASC NULLS LAST, created_at DESC`

	rows, err := r.pool.Query(ctx, query, args...)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var todos []TodoRow
	for rows.Next() {
		t, err := scanTodo(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		todos = append(todos, t)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if todos == nil {
		todos = []TodoRow{}
	}
	return todos, nil
}

func (r *pgRepository) Create(ctx context.Context, params CreateParams) (TodoRow, error) {
	t, err := scanTodo(r.pool.QueryRow(ctx, `
		INSERT INTO todos (name, due_date, is_completed, is_pinned, google_task_id)
		VALUES ($1, $2, $3, $4, $5)
		RETURNING `+todoColumns,
		params.Name, params.DueDate, params.IsCompleted, params.IsPinned, params.GoogleTaskID,
	))
	if err != nil {
		return TodoRow{}, shared.DBError(err)
	}
	return t, nil
}

func (r *pgRepository) GetByID(ctx context.Context, id string) (TodoRow, error) {
	t, err := scanTodo(r.pool.QueryRow(ctx,
		`SELECT `+todoColumns+` FROM todos WHERE id=$1 AND deleted_at IS NULL`, id,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return TodoRow{}, shared.NotFound(fmt.Sprintf("todo %s not found", id))
		}
		return TodoRow{}, shared.DBError(err)
	}
	return t, nil
}

func (r *pgRepository) Update(ctx context.Context, id string, setClauses []string, args []any) (TodoRow, error) {
	if len(setClauses) == 0 {
		return TodoRow{}, shared.Validation("no fields to update")
	}

	query, fullArgs := shared.BuildUpdate("todos", setClauses, args, id, true, todoColumns)

	t, err := scanTodo(r.pool.QueryRow(ctx, query, fullArgs...))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return TodoRow{}, shared.NotFound(fmt.Sprintf("todo %s not found", id))
		}
		return TodoRow{}, shared.DBError(err)
	}
	return t, nil
}

func (r *pgRepository) Delete(ctx context.Context, id string) (string, error) {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		UPDATE todos SET deleted_at=NOW() WHERE id=$1 AND deleted_at IS NULL RETURNING id
	`, id).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", shared.NotFound(fmt.Sprintf("todo %s not found", id))
		}
		return "", shared.DBError(err)
	}
	return deletedID, nil
}
