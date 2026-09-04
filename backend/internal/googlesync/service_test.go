package googlesync

import (
	"context"
	"testing"
	"time"
)

type fakeRepository struct {
	events      []LocalEvent
	todos       []LocalTodo
	completions []HabitCompletion

	markedEvents      map[string]string
	markedTodos       map[string]string
	markedCompletions map[string]string
	appliedEvents     []string
	appliedTodos      []string
	importedEvents    []string
	importedTodos     []string
	clearedEvents     []string
	clearedTodos      []string
}

func newFakeRepository() *fakeRepository {
	return &fakeRepository{
		markedEvents:      map[string]string{},
		markedTodos:       map[string]string{},
		markedCompletions: map[string]string{},
	}
}

func (r *fakeRepository) ListEvents(context.Context) ([]LocalEvent, error) { return r.events, nil }
func (r *fakeRepository) MarkEventSynced(_ context.Context, localID, googleID string, _ time.Time) error {
	r.markedEvents[localID] = googleID
	return nil
}
func (r *fakeRepository) ApplyGoogleEvent(_ context.Context, localID string, _ CalendarEvent) error {
	r.appliedEvents = append(r.appliedEvents, localID)
	return nil
}
func (r *fakeRepository) ImportGoogleEvent(_ context.Context, event CalendarEvent) error {
	r.importedEvents = append(r.importedEvents, event.ID)
	return nil
}
func (r *fakeRepository) DeleteEventFromGoogle(_ context.Context, localID string, _ time.Time) error {
	r.clearedEvents = append(r.clearedEvents, localID)
	return nil
}
func (r *fakeRepository) ClearEventGoogleLink(_ context.Context, localID string) error {
	r.clearedEvents = append(r.clearedEvents, localID)
	return nil
}
func (r *fakeRepository) ListTodos(context.Context) ([]LocalTodo, error) { return r.todos, nil }
func (r *fakeRepository) MarkTodoSynced(_ context.Context, localID, googleID string, _ time.Time) error {
	r.markedTodos[localID] = googleID
	return nil
}
func (r *fakeRepository) ApplyGoogleTask(_ context.Context, localID string, _ GoogleTask) error {
	r.appliedTodos = append(r.appliedTodos, localID)
	return nil
}
func (r *fakeRepository) ImportGoogleTask(_ context.Context, task GoogleTask) error {
	r.importedTodos = append(r.importedTodos, task.ID)
	return nil
}
func (r *fakeRepository) DeleteTodoFromGoogle(_ context.Context, localID string, _ time.Time) error {
	r.clearedTodos = append(r.clearedTodos, localID)
	return nil
}
func (r *fakeRepository) ClearTodoGoogleLink(_ context.Context, localID string) error {
	r.clearedTodos = append(r.clearedTodos, localID)
	return nil
}
func (r *fakeRepository) ListHabitCompletions(context.Context, time.Time) ([]HabitCompletion, error) {
	return r.completions, nil
}
func (r *fakeRepository) MarkHabitCompletionSynced(_ context.Context, entryID, googleTaskID string) error {
	r.markedCompletions[entryID] = googleTaskID
	return nil
}

type fakeGoogleAPI struct {
	events []CalendarEvent
	tasks  []GoogleTask

	createdEvents []LocalEvent
	updatedEvents []LocalEvent
	deletedEvents []string
	createdTodos  []LocalTodo
	updatedTodos  []LocalTodo
	deletedTodos  []string
	createdHabits []HabitCompletion
}

func (a *fakeGoogleAPI) ListEvents(context.Context) ([]CalendarEvent, error) { return a.events, nil }
func (a *fakeGoogleAPI) CreateEvent(_ context.Context, event LocalEvent) (CalendarEvent, error) {
	a.createdEvents = append(a.createdEvents, event)
	return CalendarEvent{ID: "google-event-" + event.ID, UpdatedAt: time.Now()}, nil
}
func (a *fakeGoogleAPI) UpdateEvent(_ context.Context, id string, event LocalEvent) (CalendarEvent, error) {
	a.updatedEvents = append(a.updatedEvents, event)
	return CalendarEvent{ID: id, UpdatedAt: time.Now()}, nil
}
func (a *fakeGoogleAPI) DeleteEvent(_ context.Context, id string) error {
	a.deletedEvents = append(a.deletedEvents, id)
	return nil
}
func (a *fakeGoogleAPI) ListTasks(context.Context) ([]GoogleTask, error) { return a.tasks, nil }
func (a *fakeGoogleAPI) CreateTask(_ context.Context, todo LocalTodo) (GoogleTask, error) {
	a.createdTodos = append(a.createdTodos, todo)
	return GoogleTask{ID: "google-task-" + todo.ID, UpdatedAt: time.Now()}, nil
}
func (a *fakeGoogleAPI) UpdateTask(_ context.Context, id string, todo LocalTodo) (GoogleTask, error) {
	a.updatedTodos = append(a.updatedTodos, todo)
	return GoogleTask{ID: id, UpdatedAt: time.Now()}, nil
}
func (a *fakeGoogleAPI) DeleteTask(_ context.Context, id string) error {
	a.deletedTodos = append(a.deletedTodos, id)
	return nil
}
func (a *fakeGoogleAPI) CreateHabitTask(_ context.Context, completion HabitCompletion) (GoogleTask, error) {
	a.createdHabits = append(a.createdHabits, completion)
	return GoogleTask{ID: "habit-task-" + completion.EntryID, UpdatedAt: time.Now()}, nil
}

func TestServiceCreatesGoogleResourcesAndHabitReceipt(t *testing.T) {
	repo := newFakeRepository()
	repo.events = []LocalEvent{{ID: "event-1", Name: "Dinner", StartDate: time.Now(), UpdatedAt: time.Now()}}
	repo.todos = []LocalTodo{{ID: "todo-1", Name: "Buy milk", UpdatedAt: time.Now()}}
	repo.completions = []HabitCompletion{{EntryID: "entry-1", HabitName: "Read", CreatedAt: time.Now()}}
	api := &fakeGoogleAPI{}

	if err := NewService(repo, api, time.Time{}).Sync(context.Background()); err != nil {
		t.Fatalf("Sync() error = %v", err)
	}
	if len(api.createdEvents) != 1 || repo.markedEvents["event-1"] != "google-event-event-1" {
		t.Fatalf("event was not created and mapped: created=%d mappings=%v", len(api.createdEvents), repo.markedEvents)
	}
	if len(api.createdTodos) != 1 || repo.markedTodos["todo-1"] != "google-task-todo-1" {
		t.Fatalf("todo was not created and mapped: created=%d mappings=%v", len(api.createdTodos), repo.markedTodos)
	}
	if len(api.createdHabits) != 1 || repo.markedCompletions["entry-1"] != "habit-task-entry-1" {
		t.Fatalf("habit completion was not delivered exactly once: created=%d mappings=%v", len(api.createdHabits), repo.markedCompletions)
	}
}

func TestServiceAppliesAndImportsRemoteChanges(t *testing.T) {
	lastSync := time.Now().Add(-time.Minute)
	lastGoogle := lastSync.Add(-time.Minute)
	eventID, taskID := "google-event", "google-task"
	repo := newFakeRepository()
	repo.events = []LocalEvent{{
		ID: "event-1", GoogleEventID: &eventID, UpdatedAt: lastSync,
		GoogleSyncedAt: &lastSync, GoogleUpdatedAt: &lastGoogle,
	}}
	repo.todos = []LocalTodo{{
		ID: "todo-1", GoogleTaskID: &taskID, UpdatedAt: lastSync,
		GoogleSyncedAt: &lastSync, GoogleUpdatedAt: &lastGoogle,
	}}
	repo.completions = []HabitCompletion{{EntryID: "entry-1", HabitName: "Walk"}}
	api := &fakeGoogleAPI{
		events: []CalendarEvent{
			{ID: eventID, Name: "Changed remotely", UpdatedAt: time.Now()},
			{ID: "remote-event", Name: "Imported", UpdatedAt: time.Now()},
		},
		tasks: []GoogleTask{
			{ID: taskID, Name: "Changed remotely", UpdatedAt: time.Now()},
			{ID: "remote-task", Name: "Imported", UpdatedAt: time.Now()},
			{ID: "habit-existing", Name: "Walk", IsHabit: true, HabitEntryID: "entry-1", UpdatedAt: time.Now()},
		},
	}

	if err := NewService(repo, api, time.Time{}).Sync(context.Background()); err != nil {
		t.Fatalf("Sync() error = %v", err)
	}
	if len(repo.appliedEvents) != 1 || repo.appliedEvents[0] != "event-1" || len(repo.importedEvents) != 1 {
		t.Fatalf("unexpected event merge: applied=%v imported=%v", repo.appliedEvents, repo.importedEvents)
	}
	if len(repo.appliedTodos) != 1 || repo.appliedTodos[0] != "todo-1" || len(repo.importedTodos) != 1 {
		t.Fatalf("unexpected task merge: applied=%v imported=%v", repo.appliedTodos, repo.importedTodos)
	}
	if len(api.createdHabits) != 0 || repo.markedCompletions["entry-1"] != "habit-existing" {
		t.Fatalf("existing habit receipt was not recovered: created=%d mappings=%v", len(api.createdHabits), repo.markedCompletions)
	}
}

func TestServicePropagatesLocalDeletes(t *testing.T) {
	deletedAt := time.Now()
	eventID, taskID := "google-event", "google-task"
	repo := newFakeRepository()
	repo.events = []LocalEvent{{ID: "event-1", GoogleEventID: &eventID, DeletedAt: &deletedAt}}
	repo.todos = []LocalTodo{{ID: "todo-1", GoogleTaskID: &taskID, DeletedAt: &deletedAt}}
	api := &fakeGoogleAPI{}

	if err := NewService(repo, api, time.Time{}).Sync(context.Background()); err != nil {
		t.Fatalf("Sync() error = %v", err)
	}
	if len(api.deletedEvents) != 1 || api.deletedEvents[0] != eventID || len(repo.clearedEvents) != 1 {
		t.Fatalf("event delete not propagated: remote=%v local=%v", api.deletedEvents, repo.clearedEvents)
	}
	if len(api.deletedTodos) != 1 || api.deletedTodos[0] != taskID || len(repo.clearedTodos) != 1 {
		t.Fatalf("todo delete not propagated: remote=%v local=%v", api.deletedTodos, repo.clearedTodos)
	}
}
