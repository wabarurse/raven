package googlesync

import (
	"context"
	"fmt"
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
	// Nothing appends to importedEvents/importedTodos any more: the Repository
	// has no import methods since WAB-188. Kept so a test can state the intent.
	importedEvents  []string
	importedTodos   []string
	clearedEvents   []string
	clearedTodos    []string
	discardedEvents []string
	discardedTodos  []string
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
func (r *fakeRepository) DeleteEventFromGoogle(_ context.Context, localID string, _ time.Time) error {
	r.clearedEvents = append(r.clearedEvents, localID)
	return nil
}
func (r *fakeRepository) ClearEventGoogleLink(_ context.Context, localID string) error {
	r.clearedEvents = append(r.clearedEvents, localID)
	return nil
}
func (r *fakeRepository) DiscardImportedEvent(_ context.Context, localID string) error {
	r.discardedEvents = append(r.discardedEvents, localID)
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
func (r *fakeRepository) DeleteTodoFromGoogle(_ context.Context, localID string, _ time.Time) error {
	r.clearedTodos = append(r.clearedTodos, localID)
	return nil
}
func (r *fakeRepository) ClearTodoGoogleLink(_ context.Context, localID string) error {
	r.clearedTodos = append(r.clearedTodos, localID)
	return nil
}
func (r *fakeRepository) DiscardImportedTodo(_ context.Context, localID string) error {
	r.discardedTodos = append(r.discardedTodos, localID)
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

func TestServiceIgnoresRemoteChangesAndNativeItems(t *testing.T) {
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
			{ID: eventID, TwoZeroID: "event-1", Name: "Changed remotely", UpdatedAt: time.Now()},
			{ID: "remote-event", Name: "Google-native", UpdatedAt: time.Now()},
		},
		tasks: []GoogleTask{
			{ID: taskID, TwoZeroID: "todo-1", Name: "Changed remotely", IsCompleted: true, UpdatedAt: time.Now()},
			{ID: "remote-task", Name: "Google-native", UpdatedAt: time.Now()},
			{ID: "habit-existing", Name: "Walk", IsHabit: true, HabitEntryID: "entry-1", UpdatedAt: time.Now()},
		},
	}

	if err := NewService(repo, api, time.Time{}).Sync(context.Background()); err != nil {
		t.Fatalf("Sync() error = %v", err)
	}
	if len(repo.appliedEvents) != 0 {
		t.Fatalf("Google edits must not change TwoZero events: applied=%v", repo.appliedEvents)
	}
	if len(repo.appliedTodos) != 0 {
		t.Fatalf("Google edits/completions must not change TwoZero todos: applied=%v", repo.appliedTodos)
	}
	if len(api.updatedEvents)+len(api.updatedTodos)+len(repo.markedEvents)+len(repo.markedTodos) != 0 {
		t.Fatal("remote edits must not trigger local sync metadata writes or outbound echoes")
	}
	if len(repo.importedEvents) != 0 || len(repo.importedTodos) != 0 {
		t.Fatalf("Google-native items must not be imported (WAB-188): events=%v todos=%v", repo.importedEvents, repo.importedTodos)
	}
	if len(repo.discardedEvents) != 0 || len(repo.discardedTodos) != 0 {
		t.Fatalf("TwoZero-created items must not be discarded: events=%v todos=%v", repo.discardedEvents, repo.discardedTodos)
	}
	if len(api.createdHabits) != 0 || repo.markedCompletions["entry-1"] != "habit-existing" {
		t.Fatalf("existing habit receipt was not recovered: created=%d mappings=%v", len(api.createdHabits), repo.markedCompletions)
	}
}

// A local row linked to a Google item that carries no TwoZero marker was pulled
// in from Google (WAB-188): it is dropped locally and Google is never written.
func TestServiceDiscardsRowsPulledFromGoogle(t *testing.T) {
	lastSync := time.Now().Add(-time.Minute)
	lastGoogle := lastSync.Add(-time.Minute)
	eventID, taskID := "google-event", "google-task"
	deletedAt := time.Now()
	deletedEventID, deletedTaskID := "google-event-deleted", "google-task-deleted"
	repo := newFakeRepository()
	repo.events = []LocalEvent{
		// Edited in TwoZero since import: the old merge would PATCH Google.
		{ID: "event-1", GoogleEventID: &eventID, UpdatedAt: time.Now(),
			GoogleSyncedAt: &lastSync, GoogleUpdatedAt: &lastGoogle},
		// Already deleted in TwoZero: the old merge would DELETE it from Google.
		{ID: "event-2", GoogleEventID: &deletedEventID, DeletedAt: &deletedAt,
			GoogleSyncedAt: &lastSync, GoogleUpdatedAt: &lastGoogle},
	}
	repo.todos = []LocalTodo{
		{ID: "todo-1", GoogleTaskID: &taskID, UpdatedAt: time.Now(),
			GoogleSyncedAt: &lastSync, GoogleUpdatedAt: &lastGoogle},
		{ID: "todo-2", GoogleTaskID: &deletedTaskID, DeletedAt: &deletedAt,
			GoogleSyncedAt: &lastSync, GoogleUpdatedAt: &lastGoogle},
	}
	api := &fakeGoogleAPI{
		events: []CalendarEvent{
			{ID: eventID, Name: "Google-native", UpdatedAt: time.Now()},
			{ID: deletedEventID, Name: "Google-native", UpdatedAt: time.Now()},
		},
		tasks: []GoogleTask{
			{ID: taskID, Name: "Google-native", UpdatedAt: time.Now()},
			{ID: deletedTaskID, Name: "Google-native", UpdatedAt: time.Now()},
		},
	}

	if err := NewService(repo, api, time.Time{}).Sync(context.Background()); err != nil {
		t.Fatalf("Sync() error = %v", err)
	}
	if got := repo.discardedEvents; len(got) != 2 || got[0] != "event-1" || got[1] != "event-2" {
		t.Fatalf("imported events were not discarded: %v", got)
	}
	if got := repo.discardedTodos; len(got) != 2 || got[0] != "todo-1" || got[1] != "todo-2" {
		t.Fatalf("imported todos were not discarded: %v", got)
	}
	if len(api.updatedEvents)+len(api.deletedEvents)+len(api.createdEvents) != 0 {
		t.Fatalf("Google Calendar must not be written for imported rows: updated=%v deleted=%v created=%v",
			api.updatedEvents, api.deletedEvents, api.createdEvents)
	}
	if len(api.updatedTodos)+len(api.deletedTodos)+len(api.createdTodos) != 0 {
		t.Fatalf("Google Tasks must not be written for imported rows: updated=%v deleted=%v created=%v",
			api.updatedTodos, api.deletedTodos, api.createdTodos)
	}
	if len(repo.appliedEvents)+len(repo.appliedTodos)+len(repo.clearedEvents)+len(repo.clearedTodos) != 0 {
		t.Fatalf("imported rows must only be discarded: applied=%v/%v cleared=%v/%v",
			repo.appliedEvents, repo.appliedTodos, repo.clearedEvents, repo.clearedTodos)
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

// A Google deletion must never delete a TwoZero item. A subsequent local edit
// still recreates its Google copy, using the local values.
func TestServiceIgnoresRemoteDeletes(t *testing.T) {
	for _, edited := range []bool{false, true} {
		t.Run(fmt.Sprintf("localEdited=%t", edited), func(t *testing.T) {
			lastSync := time.Now().Add(-time.Minute)
			updatedAt := lastSync
			if edited {
				updatedAt = lastSync.Add(time.Second)
			}
			eventID, taskID := "google-event", "google-task"
			repo := newFakeRepository()
			repo.events = []LocalEvent{{ID: "event-1", Name: "Local event", GoogleEventID: &eventID, UpdatedAt: updatedAt, GoogleSyncedAt: &lastSync}}
			repo.todos = []LocalTodo{{ID: "todo-1", Name: "Local todo", GoogleTaskID: &taskID, UpdatedAt: updatedAt, GoogleSyncedAt: &lastSync}}
			api := &fakeGoogleAPI{
				events: []CalendarEvent{{ID: eventID, Deleted: true, UpdatedAt: time.Now()}},
				tasks:  []GoogleTask{{ID: taskID, Deleted: true, UpdatedAt: time.Now()}},
			}
			if err := NewService(repo, api, time.Time{}).Sync(context.Background()); err != nil {
				t.Fatal(err)
			}
			if len(repo.clearedEvents)+len(repo.clearedTodos)+len(repo.appliedEvents)+len(repo.appliedTodos) != 0 {
				t.Fatalf("Google deletions modified TwoZero: %+v", repo)
			}
			wantCreates := 0
			if edited {
				wantCreates = 1
			}
			if len(api.createdEvents) != wantCreates || len(api.createdTodos) != wantCreates {
				t.Fatalf("only a new local edit should recreate the remote copy: events=%v todos=%v", api.createdEvents, api.createdTodos)
			}
			if edited && (api.createdEvents[0].Name != "Local event" || api.createdTodos[0].Name != "Local todo") {
				t.Fatal("recreated copies must use TwoZero values")
			}
		})
	}
}

// Recovery markers identify delivery receipts, not an authoritative remote
// snapshot. An edit made after an interrupted create must still be pushed.
func TestServicePushesLocalValuesWhenRecoveringMappings(t *testing.T) {
	repo := newFakeRepository()
	repo.events = []LocalEvent{{ID: "event-1", Name: "Local event", UpdatedAt: time.Now()}}
	repo.todos = []LocalTodo{{ID: "todo-1", Name: "Local todo", UpdatedAt: time.Now()}}
	api := &fakeGoogleAPI{
		events: []CalendarEvent{{ID: "existing-event", TwoZeroID: "event-1", Name: "Old event"}},
		tasks:  []GoogleTask{{ID: "existing-task", TwoZeroID: "todo-1", Name: "Old todo", IsCompleted: true}},
	}
	if err := NewService(repo, api, time.Time{}).Sync(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(api.createdEvents)+len(api.createdTodos) != 0 {
		t.Fatal("recovery duplicated resources")
	}
	if len(api.updatedEvents) != 1 || api.updatedEvents[0].Name != "Local event" || repo.markedEvents["event-1"] != "existing-event" {
		t.Fatalf("recovery swallowed local event changes: updates=%v mappings=%v", api.updatedEvents, repo.markedEvents)
	}
	if len(api.updatedTodos) != 1 || api.updatedTodos[0].Name != "Local todo" || api.updatedTodos[0].IsCompleted || repo.markedTodos["todo-1"] != "existing-task" {
		t.Fatalf("recovery swallowed local todo changes: updates=%v mappings=%v", api.updatedTodos, repo.markedTodos)
	}
}
