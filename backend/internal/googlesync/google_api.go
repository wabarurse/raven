package googlesync

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

const (
	defaultCalendarBaseURL = "https://www.googleapis.com/calendar/v3"
	defaultTasksBaseURL    = "https://tasks.googleapis.com/tasks/v1"
	twoZeroEventKey        = "twozero_id"
	twoZeroTaskPrefix      = "TwoZero task: "
	twoZeroHabitPrefix     = "TwoZero habit completion: "
)

// HTTPAPI implements the GoogleAPI boundary with the public Calendar v3 and
// Tasks v1 REST APIs. Base URLs are fields to make the wire contract testable.
type HTTPAPI struct {
	client           *http.Client
	CalendarBaseURL  string
	TasksBaseURL     string
	calendarTimeZone string
}

func NewHTTPAPI(client *http.Client) *HTTPAPI {
	return &HTTPAPI{
		client:           client,
		CalendarBaseURL:  defaultCalendarBaseURL,
		TasksBaseURL:     defaultTasksBaseURL,
		calendarTimeZone: "UTC",
	}
}

type googleEventDate struct {
	Date     string `json:"date,omitempty"`
	DateTime string `json:"dateTime,omitempty"`
	TimeZone string `json:"timeZone,omitempty"`
}

type googleEventProperties struct {
	Private map[string]string `json:"private,omitempty"`
}

type googleEventWire struct {
	ID                 string                `json:"id,omitempty"`
	Status             string                `json:"status,omitempty"`
	EventType          string                `json:"eventType,omitempty"`
	Summary            string                `json:"summary,omitempty"`
	Updated            string                `json:"updated,omitempty"`
	Start              googleEventDate       `json:"start"`
	End                googleEventDate       `json:"end"`
	Recurrence         []string              `json:"recurrence,omitempty"`
	ExtendedProperties googleEventProperties `json:"extendedProperties,omitempty"`
}

type googleEventsPage struct {
	Items         []googleEventWire `json:"items"`
	NextPageToken string            `json:"nextPageToken"`
	TimeZone      string            `json:"timeZone"`
}

func (a *HTTPAPI) ListEvents(ctx context.Context) ([]CalendarEvent, error) {
	var events []CalendarEvent
	pageToken := ""
	for {
		query := url.Values{
			"showDeleted": {"true"},
			"maxResults":  {"2500"},
		}
		if pageToken != "" {
			query.Set("pageToken", pageToken)
		}
		var page googleEventsPage
		endpoint := strings.TrimRight(a.CalendarBaseURL, "/") + "/calendars/primary/events?" + query.Encode()
		if err := a.doJSON(ctx, http.MethodGet, endpoint, nil, &page); err != nil {
			return nil, err
		}
		if page.TimeZone != "" {
			a.calendarTimeZone = page.TimeZone
		}
		for _, wire := range page.Items {
			// Birthday, focus-time, out-of-office, and working-location
			// resources have semantics TwoZero cannot round-trip as a normal
			// event, and most are not writable through events.patch.
			if wire.EventType != "" && wire.EventType != "default" {
				continue
			}
			event, err := calendarEventFromWire(wire)
			if err != nil {
				return nil, err
			}
			events = append(events, event)
		}
		if page.NextPageToken == "" {
			return events, nil
		}
		pageToken = page.NextPageToken
	}
}

func (a *HTTPAPI) CreateEvent(ctx context.Context, event LocalEvent) (CalendarEvent, error) {
	return a.writeEvent(ctx, http.MethodPost,
		strings.TrimRight(a.CalendarBaseURL, "/")+"/calendars/primary/events", event)
}

func (a *HTTPAPI) UpdateEvent(ctx context.Context, googleID string, event LocalEvent) (CalendarEvent, error) {
	return a.writeEvent(ctx, http.MethodPatch,
		strings.TrimRight(a.CalendarBaseURL, "/")+"/calendars/primary/events/"+url.PathEscape(googleID), event)
}

func (a *HTTPAPI) writeEvent(ctx context.Context, method, endpoint string, event LocalEvent) (CalendarEvent, error) {
	wire := googleEventWire{Summary: event.Name}
	if method == http.MethodPost {
		wire.ExtendedProperties = googleEventProperties{Private: map[string]string{
			twoZeroEventKey: event.ID,
		}}
	}
	if event.IsAllDay {
		wire.Start.Date = event.StartDate.Format("2006-01-02")
		end := event.StartDate.AddDate(0, 0, 1)
		if event.EndDate != nil && event.EndDate.After(event.StartDate) {
			end = *event.EndDate
		}
		wire.End.Date = end.Format("2006-01-02")
	} else {
		location, err := time.LoadLocation(a.calendarTimeZone)
		if err != nil {
			location = time.UTC
		}
		wire.Start.DateTime = event.StartDate.In(location).Format(time.RFC3339)
		end := event.StartDate.Add(time.Hour)
		if event.EndDate != nil && event.EndDate.After(event.StartDate) {
			end = *event.EndDate
		}
		wire.End.DateTime = end.In(location).Format(time.RFC3339)
		if event.RecurrenceRule != nil && *event.RecurrenceRule != "" {
			wire.Start.TimeZone = a.calendarTimeZone
			wire.End.TimeZone = a.calendarTimeZone
		}
	}
	if event.RecurrenceRule != nil && *event.RecurrenceRule != "" {
		wire.Recurrence = []string{*event.RecurrenceRule}
	}

	var response googleEventWire
	if err := a.doJSON(ctx, method, endpoint, wire, &response); err != nil {
		return CalendarEvent{}, err
	}
	return calendarEventFromWire(response)
}

func (a *HTTPAPI) DeleteEvent(ctx context.Context, googleID string) error {
	endpoint := strings.TrimRight(a.CalendarBaseURL, "/") + "/calendars/primary/events/" + url.PathEscape(googleID)
	return a.doDelete(ctx, endpoint)
}

func calendarEventFromWire(wire googleEventWire) (CalendarEvent, error) {
	updatedAt, err := parseOptionalRFC3339(wire.Updated)
	if err != nil {
		return CalendarEvent{}, fmt.Errorf("parse Google event %s updated time: %w", wire.ID, err)
	}
	event := CalendarEvent{
		ID:        wire.ID,
		Name:      wire.Summary,
		UpdatedAt: updatedAt,
		Deleted:   wire.Status == "cancelled",
	}
	if wire.ExtendedProperties.Private != nil {
		event.TwoZeroID = wire.ExtendedProperties.Private[twoZeroEventKey]
	}
	if event.Deleted {
		return event, nil
	}
	if event.Name == "" {
		event.Name = "(Untitled)"
	}
	if wire.Start.Date != "" {
		event.IsAllDay = true
		event.StartDate, err = time.Parse("2006-01-02", wire.Start.Date)
		event.StartDate = event.StartDate.Add(12 * time.Hour)
	} else {
		event.StartDate, err = time.Parse(time.RFC3339, wire.Start.DateTime)
	}
	if err != nil {
		return CalendarEvent{}, fmt.Errorf("parse Google event %s start: %w", wire.ID, err)
	}
	if wire.End.Date != "" {
		end, parseErr := time.Parse("2006-01-02", wire.End.Date)
		if parseErr != nil {
			return CalendarEvent{}, fmt.Errorf("parse Google event %s end: %w", wire.ID, parseErr)
		}
		end = end.Add(12 * time.Hour)
		event.EndDate = &end
	} else if wire.End.DateTime != "" {
		end, parseErr := time.Parse(time.RFC3339, wire.End.DateTime)
		if parseErr != nil {
			return CalendarEvent{}, fmt.Errorf("parse Google event %s end: %w", wire.ID, parseErr)
		}
		event.EndDate = &end
	}
	if len(wire.Recurrence) > 0 && wire.Recurrence[0] != "" {
		event.RecurrenceRule = &wire.Recurrence[0]
	}
	return event, nil
}

type googleTaskWire struct {
	ID        string `json:"id,omitempty"`
	Title     string `json:"title,omitempty"`
	Notes     string `json:"notes,omitempty"`
	Status    string `json:"status,omitempty"`
	Due       string `json:"due,omitempty"`
	Completed string `json:"completed,omitempty"`
	Updated   string `json:"updated,omitempty"`
	Deleted   bool   `json:"deleted,omitempty"`
}

type googleTasksPage struct {
	Items         []googleTaskWire `json:"items"`
	NextPageToken string           `json:"nextPageToken"`
}

func (a *HTTPAPI) ListTasks(ctx context.Context) ([]GoogleTask, error) {
	var tasks []GoogleTask
	pageToken := ""
	for {
		query := url.Values{
			"showCompleted": {"true"},
			"showDeleted":   {"true"},
			"showHidden":    {"true"},
			"maxResults":    {"100"},
		}
		if pageToken != "" {
			query.Set("pageToken", pageToken)
		}
		var page googleTasksPage
		endpoint := strings.TrimRight(a.TasksBaseURL, "/") + "/lists/@default/tasks?" + query.Encode()
		if err := a.doJSON(ctx, http.MethodGet, endpoint, nil, &page); err != nil {
			return nil, err
		}
		for _, wire := range page.Items {
			task, err := googleTaskFromWire(wire)
			if err != nil {
				return nil, err
			}
			tasks = append(tasks, task)
		}
		if page.NextPageToken == "" {
			return tasks, nil
		}
		pageToken = page.NextPageToken
	}
}

func (a *HTTPAPI) CreateTask(ctx context.Context, todo LocalTodo) (GoogleTask, error) {
	payload := taskPayload(todo.Name, todo.DueDate, todo.IsCompleted, time.Now().UTC())
	payload["notes"] = twoZeroTaskPrefix + todo.ID
	return a.writeTask(ctx, http.MethodPost,
		strings.TrimRight(a.TasksBaseURL, "/")+"/lists/@default/tasks", payload)
}

func (a *HTTPAPI) UpdateTask(ctx context.Context, googleID string, todo LocalTodo) (GoogleTask, error) {
	payload := taskPayload(todo.Name, todo.DueDate, todo.IsCompleted, time.Now().UTC())
	return a.writeTask(ctx, http.MethodPatch,
		strings.TrimRight(a.TasksBaseURL, "/")+"/lists/@default/tasks/"+url.PathEscape(googleID), payload)
}

func (a *HTTPAPI) CreateHabitTask(ctx context.Context, completion HabitCompletion) (GoogleTask, error) {
	due := completion.LoggedDate
	completedAt := completion.CreatedAt.UTC()
	payload := taskPayload(completion.HabitName, &due, true, completedAt)
	payload["notes"] = twoZeroHabitPrefix + completion.EntryID
	return a.writeTask(ctx, http.MethodPost,
		strings.TrimRight(a.TasksBaseURL, "/")+"/lists/@default/tasks", payload)
}

func taskPayload(name string, dueDate *time.Time, completed bool, completedAt time.Time) map[string]any {
	payload := map[string]any{
		"title":  name,
		"status": "needsAction",
	}
	if dueDate != nil {
		payload["due"] = dueDate.UTC().Format("2006-01-02T00:00:00.000Z")
	} else {
		payload["due"] = nil
	}
	if completed {
		payload["status"] = "completed"
		payload["completed"] = completedAt.Format(time.RFC3339Nano)
	} else {
		// PATCH must explicitly clear Google's completion timestamp when a
		// completed TwoZero task is reopened.
		payload["completed"] = nil
	}
	return payload
}

func (a *HTTPAPI) writeTask(ctx context.Context, method, endpoint string, payload map[string]any) (GoogleTask, error) {
	var response googleTaskWire
	if err := a.doJSON(ctx, method, endpoint, payload, &response); err != nil {
		return GoogleTask{}, err
	}
	return googleTaskFromWire(response)
}

func (a *HTTPAPI) DeleteTask(ctx context.Context, googleID string) error {
	endpoint := strings.TrimRight(a.TasksBaseURL, "/") + "/lists/@default/tasks/" + url.PathEscape(googleID)
	return a.doDelete(ctx, endpoint)
}

func googleTaskFromWire(wire googleTaskWire) (GoogleTask, error) {
	updatedAt, err := parseOptionalRFC3339(wire.Updated)
	if err != nil {
		return GoogleTask{}, fmt.Errorf("parse Google task %s updated time: %w", wire.ID, err)
	}
	task := GoogleTask{
		ID:          wire.ID,
		Name:        wire.Title,
		IsCompleted: wire.Status == "completed",
		UpdatedAt:   updatedAt,
		Deleted:     wire.Deleted,
	}
	if task.Name == "" {
		task.Name = "(Untitled)"
	}
	if strings.HasPrefix(wire.Notes, twoZeroTaskPrefix) {
		task.TwoZeroID = strings.TrimSpace(strings.TrimPrefix(wire.Notes, twoZeroTaskPrefix))
	}
	if strings.HasPrefix(wire.Notes, twoZeroHabitPrefix) {
		task.IsHabit = true
		task.HabitEntryID = strings.TrimSpace(strings.TrimPrefix(wire.Notes, twoZeroHabitPrefix))
	}
	if wire.Due != "" {
		due, parseErr := time.Parse(time.RFC3339, wire.Due)
		if parseErr != nil {
			return GoogleTask{}, fmt.Errorf("parse Google task %s due date: %w", wire.ID, parseErr)
		}
		task.DueDate = &due
	}
	if wire.Completed != "" {
		completed, parseErr := time.Parse(time.RFC3339, wire.Completed)
		if parseErr != nil {
			return GoogleTask{}, fmt.Errorf("parse Google task %s completed time: %w", wire.ID, parseErr)
		}
		task.CompletedAt = &completed
	}
	return task, nil
}

func parseOptionalRFC3339(value string) (time.Time, error) {
	if value == "" {
		return time.Time{}, nil
	}
	return time.Parse(time.RFC3339, value)
}

func (a *HTTPAPI) doDelete(ctx context.Context, endpoint string) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodDelete, endpoint, nil)
	if err != nil {
		return err
	}
	resp, err := a.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound || resp.StatusCode == http.StatusGone || resp.StatusCode == http.StatusNoContent {
		return nil
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return googleResponseError(resp)
	}
	return nil
}

func (a *HTTPAPI) doJSON(ctx context.Context, method, endpoint string, body, target any) error {
	var requestBody io.Reader
	if body != nil {
		encoded, err := json.Marshal(body)
		if err != nil {
			return err
		}
		requestBody = bytes.NewReader(encoded)
	}
	req, err := http.NewRequestWithContext(ctx, method, endpoint, requestBody)
	if err != nil {
		return err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := a.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return googleResponseError(resp)
	}
	if target == nil || resp.StatusCode == http.StatusNoContent {
		return nil
	}
	if err := json.NewDecoder(resp.Body).Decode(target); err != nil {
		return fmt.Errorf("decode Google response: %w", err)
	}
	return nil
}

func googleResponseError(resp *http.Response) error {
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	return fmt.Errorf("Google API %s: %s", resp.Status, strings.TrimSpace(string(body)))
}
