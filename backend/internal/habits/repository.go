package habits

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// HabitRow is the raw DB row shape.
type HabitRow struct {
	ID         string
	Name       string
	TargetDays []int16
	IsPinned   bool
	CreatedAt  time.Time
	UpdatedAt  time.Time
}

// HabitEntryRow is the raw DB row shape for a single logged day.
type HabitEntryRow struct {
	ID         string
	HabitID    string
	LoggedDate time.Time
	CreatedAt  time.Time
}

// Repository defines the data access contract for habits and their entries.
type Repository interface {
	List(ctx context.Context) ([]HabitRow, error)
	Create(ctx context.Context, params CreateParams) (HabitRow, error)
	GetByID(ctx context.Context, id string) (HabitRow, error)
	Update(ctx context.Context, id string, setClauses []string, args []any) (HabitRow, error)
	Delete(ctx context.Context, id string) (string, error)

	CurrentStreak(ctx context.Context, habitID string) (int, error)
	ListEntries(ctx context.Context, habitID string, from, to *time.Time) ([]HabitEntryRow, error)
	CreateEntry(ctx context.Context, habitID string, date time.Time) (HabitEntryRow, error)
	DeleteEntry(ctx context.Context, habitID string, date time.Time) error
}

type pgRepository struct {
	pool *pgxpool.Pool
}

func NewRepository(pool *pgxpool.Pool) Repository {
	return &pgRepository{pool: pool}
}

const habitColumns = "id, name, target_days, is_pinned, created_at, updated_at"
const habitEntryColumns = "id, habit_id, logged_date, created_at"

func scanHabit(row pgx.Row) (HabitRow, error) {
	var h HabitRow
	err := row.Scan(&h.ID, &h.Name, &h.TargetDays, &h.IsPinned, &h.CreatedAt, &h.UpdatedAt)
	return h, err
}

func scanHabitEntry(row pgx.Row) (HabitEntryRow, error) {
	var e HabitEntryRow
	err := row.Scan(&e.ID, &e.HabitID, &e.LoggedDate, &e.CreatedAt)
	return e, err
}

func (r *pgRepository) List(ctx context.Context) ([]HabitRow, error) {
	query := `SELECT ` + habitColumns + ` FROM habits WHERE deleted_at IS NULL ORDER BY is_pinned DESC, created_at DESC`

	rows, err := r.pool.Query(ctx, query)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var habits []HabitRow
	for rows.Next() {
		h, err := scanHabit(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		habits = append(habits, h)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if habits == nil {
		habits = []HabitRow{}
	}
	return habits, nil
}

func (r *pgRepository) Create(ctx context.Context, params CreateParams) (HabitRow, error) {
	h, err := scanHabit(r.pool.QueryRow(ctx, `
		INSERT INTO habits (name, target_days, is_pinned)
		VALUES ($1, $2, $3)
		RETURNING `+habitColumns,
		params.Name, params.TargetDays, params.IsPinned,
	))
	if err != nil {
		return HabitRow{}, shared.DBError(err)
	}
	return h, nil
}

func (r *pgRepository) GetByID(ctx context.Context, id string) (HabitRow, error) {
	h, err := scanHabit(r.pool.QueryRow(ctx,
		`SELECT `+habitColumns+` FROM habits WHERE id=$1 AND deleted_at IS NULL`, id,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return HabitRow{}, shared.NotFound(fmt.Sprintf("habit %s not found", id))
		}
		return HabitRow{}, shared.DBError(err)
	}
	return h, nil
}

func (r *pgRepository) Update(ctx context.Context, id string, setClauses []string, args []any) (HabitRow, error) {
	if len(setClauses) == 0 {
		return HabitRow{}, shared.Validation("no fields to update")
	}

	query, fullArgs := shared.BuildUpdate("habits", setClauses, args, id, true, habitColumns)

	h, err := scanHabit(r.pool.QueryRow(ctx, query, fullArgs...))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return HabitRow{}, shared.NotFound(fmt.Sprintf("habit %s not found", id))
		}
		return HabitRow{}, shared.DBError(err)
	}
	return h, nil
}

func (r *pgRepository) Delete(ctx context.Context, id string) (string, error) {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		UPDATE habits SET deleted_at=NOW() WHERE id=$1 AND deleted_at IS NULL RETURNING id
	`, id).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", shared.NotFound(fmt.Sprintf("habit %s not found", id))
		}
		return "", shared.DBError(err)
	}
	return deletedID, nil
}

// CurrentStreak computes the habit's current run of consecutive logged days
// using a gaps-and-islands grouping, returning 0 if there is no entry for
// today or yesterday (i.e. the streak has already lapsed).
func (r *pgRepository) CurrentStreak(ctx context.Context, habitID string) (int, error) {
	const query = `
		WITH entries AS (
			SELECT logged_date,
			       logged_date - (ROW_NUMBER() OVER (ORDER BY logged_date) * INTERVAL '1 day')::interval AS grp
			FROM habit_entries WHERE habit_id = $1
		),
		grouped AS (
			SELECT MIN(logged_date) AS streak_start, MAX(logged_date) AS streak_end, COUNT(*) AS len
			FROM entries GROUP BY grp
		)
		SELECT COALESCE(
			(SELECT len FROM grouped WHERE streak_end >= CURRENT_DATE - INTERVAL '1 day' ORDER BY streak_end DESC LIMIT 1),
			0
		) AS current_streak
	`
	var streak int
	if err := r.pool.QueryRow(ctx, query, habitID).Scan(&streak); err != nil {
		return 0, shared.DBError(err)
	}
	return streak, nil
}

func (r *pgRepository) ListEntries(ctx context.Context, habitID string, from, to *time.Time) ([]HabitEntryRow, error) {
	query := `SELECT ` + habitEntryColumns + ` FROM habit_entries WHERE habit_id=$1`
	args := []any{habitID}
	if from != nil {
		args = append(args, *from)
		query += fmt.Sprintf(" AND logged_date >= $%d", len(args))
	}
	if to != nil {
		args = append(args, *to)
		query += fmt.Sprintf(" AND logged_date <= $%d", len(args))
	}
	query += ` ORDER BY logged_date ASC`

	rows, err := r.pool.Query(ctx, query, args...)
	if err != nil {
		return nil, shared.DBError(err)
	}
	defer rows.Close()

	var entries []HabitEntryRow
	for rows.Next() {
		e, err := scanHabitEntry(rows)
		if err != nil {
			return nil, shared.DBError(err)
		}
		entries = append(entries, e)
	}
	if err := rows.Err(); err != nil {
		return nil, shared.DBError(err)
	}
	if entries == nil {
		entries = []HabitEntryRow{}
	}
	return entries, nil
}

// CreateEntry is idempotent: re-logging an already-logged day is a normal
// no-op for a habit tracker, not an error, so it returns the existing row
// instead of a conflict when ON CONFLICT DO NOTHING inserts nothing.
func (r *pgRepository) CreateEntry(ctx context.Context, habitID string, date time.Time) (HabitEntryRow, error) {
	row, err := scanHabitEntry(r.pool.QueryRow(ctx, `
		INSERT INTO habit_entries (habit_id, logged_date)
		VALUES ($1, $2)
		ON CONFLICT (habit_id, logged_date) DO NOTHING
		RETURNING `+habitEntryColumns,
		habitID, date,
	))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return scanHabitEntry(r.pool.QueryRow(ctx,
				`SELECT `+habitEntryColumns+` FROM habit_entries WHERE habit_id=$1 AND logged_date=$2`,
				habitID, date,
			))
		}
		return HabitEntryRow{}, shared.DBError(err)
	}
	return row, nil
}

func (r *pgRepository) DeleteEntry(ctx context.Context, habitID string, date time.Time) error {
	var deletedID string
	err := r.pool.QueryRow(ctx, `
		DELETE FROM habit_entries WHERE habit_id=$1 AND logged_date=$2 RETURNING id
	`, habitID, date).Scan(&deletedID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return shared.NotFound(fmt.Sprintf("habit entry for %s not found", date.Format("2006-01-02")))
		}
		return shared.DBError(err)
	}
	return nil
}
