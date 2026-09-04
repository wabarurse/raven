package googlesync

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestHTTPAPICreatesAllDayEventWithMarkerAndExclusiveEnd(t *testing.T) {
	var received googleEventWire
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/calendars/primary/events" {
			t.Fatalf("request = %s %s", r.Method, r.URL.Path)
		}
		if err := json.NewDecoder(r.Body).Decode(&received); err != nil {
			t.Fatal(err)
		}
		received.ID = "google-event"
		received.Updated = "2026-09-04T12:00:00Z"
		_ = json.NewEncoder(w).Encode(received)
	}))
	defer server.Close()

	api := NewHTTPAPI(server.Client())
	api.CalendarBaseURL = server.URL
	start := time.Date(2026, 9, 4, 0, 0, 0, 0, time.UTC)
	event, err := api.CreateEvent(context.Background(), LocalEvent{ID: "local-event", Name: "Holiday", StartDate: start, IsAllDay: true})
	if err != nil {
		t.Fatalf("CreateEvent() error = %v", err)
	}
	if event.ID != "google-event" || received.Start.Date != "2026-09-04" || received.End.Date != "2026-09-05" {
		t.Fatalf("unexpected event payload/response: payload=%+v response=%+v", received, event)
	}
	if received.ExtendedProperties.Private[twoZeroEventKey] != "local-event" {
		t.Fatalf("missing recovery marker: %+v", received.ExtendedProperties)
	}
}

func TestHTTPAPICreatesCompletedHabitTask(t *testing.T) {
	var payload map[string]any
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/lists/@default/tasks" {
			t.Fatalf("request = %s %s", r.Method, r.URL.Path)
		}
		if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
			t.Fatal(err)
		}
		response := map[string]any{
			"id": "google-habit-task", "title": payload["title"], "notes": payload["notes"],
			"status": payload["status"], "due": payload["due"], "completed": payload["completed"],
			"updated": "2026-09-04T12:00:00Z",
		}
		_ = json.NewEncoder(w).Encode(response)
	}))
	defer server.Close()

	api := NewHTTPAPI(server.Client())
	api.TasksBaseURL = server.URL
	logged := time.Date(2026, 9, 4, 0, 0, 0, 0, time.UTC)
	task, err := api.CreateHabitTask(context.Background(), HabitCompletion{
		EntryID: "entry-1", HabitName: "Meditate", LoggedDate: logged, CreatedAt: logged.Add(8 * time.Hour),
	})
	if err != nil {
		t.Fatalf("CreateHabitTask() error = %v", err)
	}
	if payload["title"] != "Meditate" || payload["status"] != "completed" || payload["due"] != "2026-09-04T00:00:00.000Z" {
		t.Fatalf("unexpected habit payload: %#v", payload)
	}
	if !strings.HasPrefix(payload["notes"].(string), twoZeroHabitPrefix) || !task.IsHabit || task.HabitEntryID != "entry-1" {
		t.Fatalf("habit recovery marker missing: payload=%#v task=%+v", payload, task)
	}
}

func TestHTTPAPIListsAllPagesAndParsesTaskMarkers(t *testing.T) {
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		if r.URL.Query().Get("showCompleted") != "true" || r.URL.Query().Get("showDeleted") != "true" {
			t.Fatalf("missing complete sync query: %s", r.URL.RawQuery)
		}
		if r.URL.Query().Get("pageToken") == "" {
			_, _ = w.Write([]byte(`{"items":[{"id":"one","title":"One","notes":"TwoZero task: local-1","updated":"2026-09-04T12:00:00Z"}],"nextPageToken":"next"}`))
			return
		}
		_, _ = w.Write([]byte(`{"items":[{"id":"two","title":"Two","deleted":true,"updated":"2026-09-04T12:01:00Z"}]}`))
	}))
	defer server.Close()

	api := NewHTTPAPI(server.Client())
	api.TasksBaseURL = server.URL
	tasks, err := api.ListTasks(context.Background())
	if err != nil {
		t.Fatalf("ListTasks() error = %v", err)
	}
	if requests != 2 || len(tasks) != 2 || tasks[0].TwoZeroID != "local-1" || !tasks[1].Deleted {
		t.Fatalf("unexpected paginated tasks: requests=%d tasks=%+v", requests, tasks)
	}
}
