package events

import (
	"context"
	"encoding/json"
	"time"

	"github.com/wabarurse/twozero2/internal/shared"
)

// Event is the API DTO.
type Event struct {
	ID             string     `json:"id"`
	Name           string     `json:"name"`
	StartDate      time.Time  `json:"startDate"`
	EndDate        *time.Time `json:"endDate"`
	IsAllDay       bool       `json:"isAllDay"`
	GoogleEventID  *string    `json:"googleEventId"`
	RecurrenceRule *string    `json:"recurrenceRule"`
	IsPinned       bool       `json:"isPinned"`
	CreatedAt      time.Time  `json:"createdAt"`
	UpdatedAt      time.Time  `json:"updatedAt"`
}

// CreateParams holds validated inputs for creating an event.
type CreateParams struct {
	Name           string
	StartDate      time.Time
	EndDate        *time.Time
	IsAllDay       bool
	GoogleEventID  *string
	RecurrenceRule *string
	IsPinned       bool
}

// patchAllowList maps permitted JSON keys to their exact column names.
// start_date/end_date are handled separately in Update since they need
// time parsing rather than a generic json.Unmarshal-to-any.
var patchAllowList = map[string]string{
	"name":            "name",
	"is_all_day":      "is_all_day",
	"google_event_id": "google_event_id",
	"recurrence_rule": "recurrence_rule",
	"is_pinned":       "is_pinned",
}

// Service defines the business-logic contract for events.
type Service interface {
	List(ctx context.Context, from, to *time.Time) ([]Event, error)
	Create(ctx context.Context, body map[string]json.RawMessage) (Event, error)
	GetByID(ctx context.Context, id string) (Event, error)
	Update(ctx context.Context, id string, body map[string]json.RawMessage) (Event, error)
	Delete(ctx context.Context, id string) (string, error)
}

type service struct {
	repo Repository
}

func NewService(repo Repository) Service {
	return &service{repo: repo}
}

func toDTO(row EventRow) Event {
	return Event{
		ID:             row.ID,
		Name:           row.Name,
		StartDate:      row.StartDate,
		EndDate:        row.EndDate,
		IsAllDay:       row.IsAllDay,
		GoogleEventID:  row.GoogleEventID,
		RecurrenceRule: row.RecurrenceRule,
		IsPinned:       row.IsPinned,
		CreatedAt:      row.CreatedAt,
		UpdatedAt:      row.UpdatedAt,
	}
}

func parseTime(raw json.RawMessage) (*time.Time, error) {
	var s *string
	if err := json.Unmarshal(raw, &s); err != nil {
		return nil, shared.Validation("invalid date format")
	}
	if s == nil {
		return nil, nil
	}
	t, err := time.Parse(time.RFC3339, *s)
	if err != nil {
		return nil, shared.Validation("date must be RFC3339 formatted")
	}
	return &t, nil
}

func (s *service) List(ctx context.Context, from, to *time.Time) ([]Event, error) {
	rows, err := s.repo.List(ctx, from, to)
	if err != nil {
		return nil, err
	}
	dtos := make([]Event, 0, len(rows))
	for _, row := range rows {
		dtos = append(dtos, toDTO(row))
	}
	return dtos, nil
}

func (s *service) Create(ctx context.Context, body map[string]json.RawMessage) (Event, error) {
	params := CreateParams{}

	if raw, ok := body["name"]; ok {
		var v string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.Name = v
		}
	}
	if params.Name == "" {
		return Event{}, shared.Validation("name is required")
	}

	raw, ok := body["start_date"]
	if !ok {
		return Event{}, shared.Validation("start_date is required")
	}
	startDate, err := parseTime(raw)
	if err != nil {
		return Event{}, err
	}
	if startDate == nil {
		return Event{}, shared.Validation("start_date is required")
	}
	params.StartDate = *startDate

	if raw, ok := body["end_date"]; ok {
		endDate, err := parseTime(raw)
		if err != nil {
			return Event{}, err
		}
		params.EndDate = endDate
	}
	if raw, ok := body["is_all_day"]; ok {
		var v bool
		if err := json.Unmarshal(raw, &v); err == nil {
			params.IsAllDay = v
		}
	}
	if raw, ok := body["google_event_id"]; ok {
		var v *string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.GoogleEventID = v
		}
	}
	if raw, ok := body["recurrence_rule"]; ok {
		var v *string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.RecurrenceRule = v
		}
	}
	if raw, ok := body["is_pinned"]; ok {
		var v bool
		if err := json.Unmarshal(raw, &v); err == nil {
			params.IsPinned = v
		}
	}

	row, err := s.repo.Create(ctx, params)
	if err != nil {
		return Event{}, err
	}
	return toDTO(row), nil
}

func (s *service) GetByID(ctx context.Context, id string) (Event, error) {
	row, err := s.repo.GetByID(ctx, id)
	if err != nil {
		return Event{}, err
	}
	return toDTO(row), nil
}

func (s *service) Update(ctx context.Context, id string, body map[string]json.RawMessage) (Event, error) {
	var setClauses []string
	var args []any

	for jsonKey, col := range patchAllowList {
		raw, ok := body[jsonKey]
		if !ok {
			continue
		}
		var v any
		if err := json.Unmarshal(raw, &v); err != nil {
			continue
		}
		setClauses = append(setClauses, col)
		args = append(args, v)
	}

	if raw, ok := body["start_date"]; ok {
		t, err := parseTime(raw)
		if err != nil {
			return Event{}, err
		}
		if t == nil {
			return Event{}, shared.Validation("start_date cannot be null")
		}
		setClauses = append(setClauses, "start_date")
		args = append(args, *t)
	}
	if raw, ok := body["end_date"]; ok {
		t, err := parseTime(raw)
		if err != nil {
			return Event{}, err
		}
		setClauses = append(setClauses, "end_date")
		args = append(args, t)
	}

	if len(setClauses) == 0 {
		return Event{}, shared.Validation("no fields to update")
	}

	row, err := s.repo.Update(ctx, id, setClauses, args)
	if err != nil {
		return Event{}, err
	}
	return toDTO(row), nil
}

func (s *service) Delete(ctx context.Context, id string) (string, error) {
	return s.repo.Delete(ctx, id)
}
