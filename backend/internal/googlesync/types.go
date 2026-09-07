package googlesync

import (
	"context"
	"time"
)

// LocalEvent is the subset of an event needed by the Google synchronizer.
type LocalEvent struct {
	ID              string
	Name            string
	StartDate       time.Time
	EndDate         *time.Time
	IsAllDay        bool
	RecurrenceRule  *string
	GoogleEventID   *string
	GoogleUpdatedAt *time.Time
	GoogleSyncedAt  *time.Time
	DeletedAt       *time.Time
	UpdatedAt       time.Time
}

// CalendarEvent is the normalized shape used at the Google API boundary.
type CalendarEvent struct {
	ID             string
	TwoZeroID      string
	Name           string
	StartDate      time.Time
	EndDate        *time.Time
	IsAllDay       bool
	RecurrenceRule *string
	UpdatedAt      time.Time
	Deleted        bool
}

// LocalTodo is the subset of a todo needed by the Google synchronizer.
type LocalTodo struct {
	ID              string
	Name            string
	DueDate         *time.Time
	IsCompleted     bool
	GoogleTaskID    *string
	GoogleUpdatedAt *time.Time
	GoogleSyncedAt  *time.Time
	DeletedAt       *time.Time
	UpdatedAt       time.Time
}

// GoogleTask is the normalized shape used at the Google Tasks API boundary.
type GoogleTask struct {
	ID           string
	TwoZeroID    string
	Name         string
	DueDate      *time.Time
	IsCompleted  bool
	CompletedAt  *time.Time
	UpdatedAt    time.Time
	Deleted      bool
	IsHabit      bool
	HabitEntryID string
}

// HabitCompletion identifies a habit entry that has not yet been delivered to
// Google Tasks. EntryID is embedded in the task notes as a recovery marker.
type HabitCompletion struct {
	EntryID    string
	HabitName  string
	LoggedDate time.Time
	CreatedAt  time.Time
}

// Repository owns all persistence used by a synchronization cycle.
type Repository interface {
	ListEvents(ctx context.Context) ([]LocalEvent, error)
	MarkEventSynced(ctx context.Context, localID, googleID string, googleUpdatedAt time.Time) error
	ApplyGoogleEvent(ctx context.Context, localID string, event CalendarEvent) error
	DeleteEventFromGoogle(ctx context.Context, localID string, googleUpdatedAt time.Time) error
	ClearEventGoogleLink(ctx context.Context, localID string) error
	// DiscardImportedEvent drops a row that was pulled in from Google (WAB-188):
	// soft-delete it and clear its Google link so the original is never touched.
	DiscardImportedEvent(ctx context.Context, localID string) error

	ListTodos(ctx context.Context) ([]LocalTodo, error)
	MarkTodoSynced(ctx context.Context, localID, googleID string, googleUpdatedAt time.Time) error
	ApplyGoogleTask(ctx context.Context, localID string, task GoogleTask) error
	DeleteTodoFromGoogle(ctx context.Context, localID string, googleUpdatedAt time.Time) error
	ClearTodoGoogleLink(ctx context.Context, localID string) error
	DiscardImportedTodo(ctx context.Context, localID string) error

	ListHabitCompletions(ctx context.Context, since time.Time) ([]HabitCompletion, error)
	MarkHabitCompletionSynced(ctx context.Context, entryID, googleTaskID string) error
}

// GoogleAPI is deliberately small so merge behavior can be tested without a
// live Google account and the transport can stay a straightforward REST client.
type GoogleAPI interface {
	ListEvents(ctx context.Context) ([]CalendarEvent, error)
	CreateEvent(ctx context.Context, event LocalEvent) (CalendarEvent, error)
	UpdateEvent(ctx context.Context, googleID string, event LocalEvent) (CalendarEvent, error)
	DeleteEvent(ctx context.Context, googleID string) error

	ListTasks(ctx context.Context) ([]GoogleTask, error)
	CreateTask(ctx context.Context, todo LocalTodo) (GoogleTask, error)
	UpdateTask(ctx context.Context, googleID string, todo LocalTodo) (GoogleTask, error)
	DeleteTask(ctx context.Context, googleID string) error
	CreateHabitTask(ctx context.Context, completion HabitCompletion) (GoogleTask, error)
}
