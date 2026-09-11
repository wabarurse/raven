package googlesync

import (
	"context"
	"fmt"
	"net/url"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Like the migration tests, this uses a disposable database, never the database
// named in TEST_DATABASE_URL. Run against the local compose PostgreSQL.
func syncTestRepository(t *testing.T) *PGRepository {
	t.Helper()
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL not set; skipping PostgreSQL sync test")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	name := fmt.Sprintf("twozero_google_test_%d", time.Now().UnixNano())
	if _, err := admin.Exec(ctx, "CREATE DATABASE "+name); err != nil {
		admin.Close()
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := admin.Exec(ctx, "DROP DATABASE "+name+" WITH (FORCE)"); err != nil {
			t.Error(err)
		}
		admin.Close()
	})
	parsed, err := url.Parse(base)
	if err != nil {
		t.Fatal(err)
	}
	parsed.Path = "/" + name
	if err := shared.RunMigrations(parsed.String()); err != nil {
		t.Fatal(err)
	}
	pool, err := pgxpool.New(ctx, parsed.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	return NewRepository(pool)
}

func TestOutboundSyncPreservesLocalData(t *testing.T) {
	repo := syncTestRepository(t)
	ctx := context.Background()
	exec := func(query string) {
		t.Helper()
		if _, err := repo.pool.Exec(ctx, query); err != nil {
			t.Fatal(err)
		}
	}
	snapshot := func() string {
		t.Helper()
		var data string
		err := repo.pool.QueryRow(ctx, `SELECT json_build_object(
   'events', (SELECT json_agg(e ORDER BY id) FROM events e),
   'todos', (SELECT json_agg(t ORDER BY id) FROM todos t))::text`).Scan(&data)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	exec(`INSERT INTO events (name, start_date, end_date, is_all_day, recurrence_rule)
  VALUES ('Local calendar', '2026-09-11T12:00:00Z', '2026-09-11T13:00:00Z', false, 'RRULE:FREQ=DAILY')`)
	exec(`INSERT INTO todos (name, due_date, is_completed) VALUES ('Local task', '2026-09-12', false)`)
	api := &fakeGoogleAPI{}
	sync := func() {
		t.Helper()
		if err := NewService(repo, api, time.Time{}).Sync(ctx); err != nil {
			t.Fatal(err)
		}
	}
	sync()
	if len(api.createdEvents) != 1 || len(api.createdTodos) != 1 {
		t.Fatal("local resources were not published")
	}
	events, err := repo.ListEvents(ctx)
	if err != nil {
		t.Fatal(err)
	}
	todos, err := repo.ListTodos(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if len(events) != 1 || len(todos) != 1 || events[0].GoogleEventID == nil || todos[0].GoogleTaskID == nil {
		t.Fatal("delivery receipts were not persisted")
	}
	eventID, taskID := *events[0].GoogleEventID, *todos[0].GoogleTaskID
	before := snapshot()
	api.events = []CalendarEvent{
		{ID: eventID, TwoZeroID: events[0].ID, Name: "Google edit", StartDate: time.Now(), IsAllDay: true, UpdatedAt: time.Now()},
		{ID: "native-event", Name: "Only in Google", UpdatedAt: time.Now()},
	}
	api.tasks = []GoogleTask{
		{ID: taskID, TwoZeroID: todos[0].ID, Name: "Google edit", IsCompleted: true, UpdatedAt: time.Now()},
		{ID: "native-task", Name: "Only in Google", UpdatedAt: time.Now()},
		{ID: "native-habit", Name: "Google routine", IsHabit: true, HabitEntryID: "unknown", UpdatedAt: time.Now()},
	}
	sync()
	if got := snapshot(); got != before {
		t.Fatalf("Google edits changed the database:\nbefore=%s\nafter=%s", before, got)
	}
	api.events[0].Deleted = true
	api.tasks[0].Deleted = true
	sync()
	if got := snapshot(); got != before {
		t.Fatalf("Google deletions changed the database:\nbefore=%s\nafter=%s", before, got)
	}
	if len(api.updatedEvents)+len(api.updatedTodos) != 0 {
		t.Fatal("an unchanged local record was republished")
	}

	// A local edit is still delivered, and sync metadata updates do not produce
	// another write on the following cycle (updated_at comes from the DB trigger).
	api.events[0].Deleted = false
	api.tasks[0].Deleted = false
	exec(`UPDATE events SET name='Local calendar edited'`)
	exec(`UPDATE todos SET name='Local task edited', is_completed=true`)
	sync()
	sync()
	if len(api.updatedEvents) != 1 || api.updatedEvents[0].Name != "Local calendar edited" {
		t.Fatalf("local calendar edit must be sent once: %v", api.updatedEvents)
	}
	if len(api.updatedTodos) != 1 || api.updatedTodos[0].Name != "Local task edited" || !api.updatedTodos[0].IsCompleted {
		t.Fatalf("local task completion must be sent once: %v", api.updatedTodos)
	}

	exec(`UPDATE events SET deleted_at=NOW()`)
	exec(`UPDATE todos SET deleted_at=NOW()`)
	sync()
	sync()
	if len(api.deletedEvents) != 1 || api.deletedEvents[0] != eventID || len(api.deletedTodos) != 1 || api.deletedTodos[0] != taskID {
		t.Fatalf("local deletes must be sent once: events=%v tasks=%v", api.deletedEvents, api.deletedTodos)
	}
	var eventDeleted, todoDeleted bool
	err = repo.pool.QueryRow(ctx, `SELECT
  (SELECT deleted_at IS NOT NULL AND google_event_id IS NULL FROM events),
  (SELECT deleted_at IS NOT NULL AND google_task_id IS NULL FROM todos)`).Scan(&eventDeleted, &todoDeleted)
	if err != nil {
		t.Fatal(err)
	}
	if !eventDeleted || !todoDeleted {
		t.Fatal("local tombstones must remain unlinked")
	}
}
