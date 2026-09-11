package googlesync

import (
	"context"
	"errors"
	"fmt"
	"time"
)

// Service publishes TwoZero events, todos, and habit completions to Google.
// Google content never updates or deletes TwoZero content (WAB-181). Reads are
// only used for delivery-marker recovery, detecting removed remote copies, and
// safely discarding legacy imports (WAB-188); unlinked Google items are ignored.
type Service struct {
	repo             Repository
	google           GoogleAPI
	connectedAt      time.Time
	remoteHabitTasks map[string]GoogleTask
	tasksListed      bool
}

func NewService(repo Repository, google GoogleAPI, connectedAt time.Time) *Service {
	return &Service{repo: repo, google: google, connectedAt: connectedAt}
}

// Sync runs Calendar, Tasks, and habit-completion delivery independently so a
// temporary error in one Google product does not starve the other.
func (s *Service) Sync(ctx context.Context) error {
	return errors.Join(
		s.syncEvents(ctx),
		s.syncTodos(ctx),
		s.syncHabitCompletions(ctx),
	)
}

func changedSinceSync(updatedAt time.Time, syncedAt *time.Time) bool {
	return syncedAt == nil || updatedAt.After(*syncedAt)
}

func (s *Service) syncEvents(ctx context.Context) error {
	local, err := s.repo.ListEvents(ctx)
	if err != nil {
		return fmt.Errorf("list TwoZero events: %w", err)
	}
	remote, err := s.google.ListEvents(ctx)
	if err != nil {
		return fmt.Errorf("list Google Calendar events: %w", err)
	}

	remoteByID := make(map[string]CalendarEvent, len(remote))
	remoteByLocalID := make(map[string]CalendarEvent)
	for _, event := range remote {
		remoteByID[event.ID] = event
		if event.TwoZeroID != "" {
			remoteByLocalID[event.TwoZeroID] = event
		}
	}
	var errs []error

	for _, event := range local {
		if event.GoogleEventID == nil && event.DeletedAt == nil {
			// Recover a link from Calendar extended properties before creating a
			// duplicate after a database restore or interrupted mapping write.
			if existing, ok := remoteByLocalID[event.ID]; ok && !existing.Deleted {
				// The receipt may predate a local edit. Publish current local values
				// before recording this version as delivered.
				updated, err := s.google.UpdateEvent(ctx, existing.ID, event)
				if err != nil {
					errs = append(errs, fmt.Errorf("recover Google event for %s: %w", event.ID, err))
					continue
				}
				if err := s.repo.MarkEventSynced(ctx, event.ID, updated.ID, updated.UpdatedAt); err != nil {
					errs = append(errs, fmt.Errorf("recover event %s mapping: %w", event.ID, err))
				}
				continue
			}
			created, err := s.google.CreateEvent(ctx, event)
			if err != nil {
				errs = append(errs, fmt.Errorf("create Google event for %s: %w", event.ID, err))
				continue
			}
			if err := s.repo.MarkEventSynced(ctx, event.ID, created.ID, created.UpdatedAt); err != nil {
				errs = append(errs, fmt.Errorf("store Google event mapping for %s: %w", event.ID, err))
			}
			continue
		}
		if event.GoogleEventID == nil {
			continue
		}

		googleID := *event.GoogleEventID
		googleEvent, exists := remoteByID[googleID]
		if exists && !googleEvent.Deleted && googleEvent.TwoZeroID == "" {
			// Pulled in from Google, not created in TwoZero: drop the local copy
			// and never write to the Google original.
			if err := s.repo.DiscardImportedEvent(ctx, event.ID); err != nil {
				errs = append(errs, fmt.Errorf("discard imported event %s: %w", event.ID, err))
			}
			continue
		}
		if event.DeletedAt != nil {
			if err := s.google.DeleteEvent(ctx, googleID); err != nil {
				errs = append(errs, fmt.Errorf("delete Google event %s: %w", googleID, err))
				continue
			}
			if err := s.repo.ClearEventGoogleLink(ctx, event.ID); err != nil {
				errs = append(errs, fmt.Errorf("clear deleted event %s mapping: %w", event.ID, err))
			}
			continue
		}

		localChanged := changedSinceSync(event.UpdatedAt, event.GoogleSyncedAt)
		if exists && googleEvent.Deleted {
			if localChanged {
				created, createErr := s.google.CreateEvent(ctx, event)
				if createErr != nil {
					errs = append(errs, fmt.Errorf("recreate Google event for %s: %w", event.ID, createErr))
					continue
				}
				if err := s.repo.MarkEventSynced(ctx, event.ID, created.ID, created.UpdatedAt); err != nil {
					errs = append(errs, fmt.Errorf("store recreated event %s mapping: %w", event.ID, err))
				}
			}
			// A remote deletion does not delete the local event.
			continue
		}
		if localChanged {
			updated, updateErr := s.google.UpdateEvent(ctx, googleID, event)
			if updateErr != nil {
				errs = append(errs, fmt.Errorf("update Google event %s: %w", googleID, updateErr))
				continue
			}
			if err := s.repo.MarkEventSynced(ctx, event.ID, updated.ID, updated.UpdatedAt); err != nil {
				errs = append(errs, fmt.Errorf("mark event %s synced: %w", event.ID, err))
			}
			continue
		}
	}
	return errors.Join(errs...)
}

func (s *Service) syncTodos(ctx context.Context) error {
	local, err := s.repo.ListTodos(ctx)
	if err != nil {
		return fmt.Errorf("list TwoZero tasks: %w", err)
	}
	remote, err := s.google.ListTasks(ctx)
	if err != nil {
		return fmt.Errorf("list Google Tasks: %w", err)
	}
	s.tasksListed = true

	remoteByID := make(map[string]GoogleTask, len(remote))
	remoteByLocalID := make(map[string]GoogleTask)
	s.remoteHabitTasks = make(map[string]GoogleTask)
	for _, task := range remote {
		remoteByID[task.ID] = task
		if task.TwoZeroID != "" {
			remoteByLocalID[task.TwoZeroID] = task
		}
		if task.HabitEntryID != "" && !task.Deleted {
			s.remoteHabitTasks[task.HabitEntryID] = task
		}
	}
	var errs []error

	for _, todo := range local {
		if todo.GoogleTaskID == nil && todo.DeletedAt == nil {
			if existing, ok := remoteByLocalID[todo.ID]; ok && !existing.Deleted {
				updated, err := s.google.UpdateTask(ctx, existing.ID, todo)
				if err != nil {
					errs = append(errs, fmt.Errorf("recover Google task for %s: %w", todo.ID, err))
					continue
				}
				if err := s.repo.MarkTodoSynced(ctx, todo.ID, updated.ID, updated.UpdatedAt); err != nil {
					errs = append(errs, fmt.Errorf("recover todo %s mapping: %w", todo.ID, err))
				}
				continue
			}
			created, err := s.google.CreateTask(ctx, todo)
			if err != nil {
				errs = append(errs, fmt.Errorf("create Google task for %s: %w", todo.ID, err))
				continue
			}
			if err := s.repo.MarkTodoSynced(ctx, todo.ID, created.ID, created.UpdatedAt); err != nil {
				errs = append(errs, fmt.Errorf("store Google task mapping for %s: %w", todo.ID, err))
			}
			continue
		}
		if todo.GoogleTaskID == nil {
			continue
		}

		googleID := *todo.GoogleTaskID
		googleTask, exists := remoteByID[googleID]
		if exists && !googleTask.Deleted && googleTask.TwoZeroID == "" {
			if err := s.repo.DiscardImportedTodo(ctx, todo.ID); err != nil {
				errs = append(errs, fmt.Errorf("discard imported todo %s: %w", todo.ID, err))
			}
			continue
		}
		if todo.DeletedAt != nil {
			if err := s.google.DeleteTask(ctx, googleID); err != nil {
				errs = append(errs, fmt.Errorf("delete Google task %s: %w", googleID, err))
				continue
			}
			if err := s.repo.ClearTodoGoogleLink(ctx, todo.ID); err != nil {
				errs = append(errs, fmt.Errorf("clear deleted todo %s mapping: %w", todo.ID, err))
			}
			continue
		}

		localChanged := changedSinceSync(todo.UpdatedAt, todo.GoogleSyncedAt)
		if exists && googleTask.Deleted {
			if localChanged {
				created, createErr := s.google.CreateTask(ctx, todo)
				if createErr != nil {
					errs = append(errs, fmt.Errorf("recreate Google task for %s: %w", todo.ID, createErr))
					continue
				}
				if err := s.repo.MarkTodoSynced(ctx, todo.ID, created.ID, created.UpdatedAt); err != nil {
					errs = append(errs, fmt.Errorf("store recreated todo %s mapping: %w", todo.ID, err))
				}
			}
			// A remote deletion does not delete the local todo.
			continue
		}
		if localChanged {
			updated, updateErr := s.google.UpdateTask(ctx, googleID, todo)
			if updateErr != nil {
				errs = append(errs, fmt.Errorf("update Google task %s: %w", googleID, updateErr))
				continue
			}
			if err := s.repo.MarkTodoSynced(ctx, todo.ID, updated.ID, updated.UpdatedAt); err != nil {
				errs = append(errs, fmt.Errorf("mark todo %s synced: %w", todo.ID, err))
			}
			continue
		}
	}
	return errors.Join(errs...)
}

func (s *Service) syncHabitCompletions(ctx context.Context) error {
	// Listing first is what makes a Google create followed by a failed local
	// receipt write recoverable without creating a duplicate on the next cycle.
	if !s.tasksListed {
		return errors.New("skip habit completion delivery: Google Tasks could not be reconciled")
	}
	completions, err := s.repo.ListHabitCompletions(ctx, s.connectedAt)
	if err != nil {
		return fmt.Errorf("list habit completions: %w", err)
	}
	var errs []error
	for _, completion := range completions {
		if existing, ok := s.remoteHabitTasks[completion.EntryID]; ok {
			if err := s.repo.MarkHabitCompletionSynced(ctx, completion.EntryID, existing.ID); err != nil {
				errs = append(errs, fmt.Errorf("recover habit completion %s mapping: %w", completion.EntryID, err))
			}
			continue
		}
		task, err := s.google.CreateHabitTask(ctx, completion)
		if err != nil {
			errs = append(errs, fmt.Errorf("create task for habit completion %s: %w", completion.EntryID, err))
			continue
		}
		if err := s.repo.MarkHabitCompletionSynced(ctx, completion.EntryID, task.ID); err != nil {
			errs = append(errs, fmt.Errorf("mark habit completion %s synced: %w", completion.EntryID, err))
		}
	}
	return errors.Join(errs...)
}
