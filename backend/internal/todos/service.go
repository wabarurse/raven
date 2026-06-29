package todos

import (
	"context"
	"encoding/json"
	"time"

	"github.com/wabarurse/twozero2/internal/shared"
)

const dueDateLayout = "2006-01-02"

// Todo is the API DTO.
type Todo struct {
	ID           string    `json:"id"`
	Name         string    `json:"name"`
	DueDate      *string   `json:"dueDate"`
	IsCompleted  bool      `json:"isCompleted"`
	IsPinned     bool      `json:"isPinned"`
	GoogleTaskID *string   `json:"googleTaskId"`
	CreatedAt    time.Time `json:"createdAt"`
	UpdatedAt    time.Time `json:"updatedAt"`
}

// CreateParams holds validated inputs for creating a todo.
type CreateParams struct {
	Name         string
	DueDate      *time.Time
	IsCompleted  bool
	IsPinned     bool
	GoogleTaskID *string
}

// patchAllowList maps permitted JSON keys to their exact column names.
// due_date is handled separately in Update since it needs date parsing.
var patchAllowList = map[string]string{
	"name":           "name",
	"is_completed":   "is_completed",
	"is_pinned":      "is_pinned",
	"google_task_id": "google_task_id",
}

// Service defines the business-logic contract for todos.
type Service interface {
	List(ctx context.Context, isCompleted *bool) ([]Todo, error)
	Create(ctx context.Context, body map[string]json.RawMessage) (Todo, error)
	GetByID(ctx context.Context, id string) (Todo, error)
	Update(ctx context.Context, id string, body map[string]json.RawMessage) (Todo, error)
	Delete(ctx context.Context, id string) (string, error)
}

type service struct {
	repo Repository
}

func NewService(repo Repository) Service {
	return &service{repo: repo}
}

func toDTO(row TodoRow) Todo {
	t := Todo{
		ID:           row.ID,
		Name:         row.Name,
		IsCompleted:  row.IsCompleted,
		IsPinned:     row.IsPinned,
		GoogleTaskID: row.GoogleTaskID,
		CreatedAt:    row.CreatedAt,
		UpdatedAt:    row.UpdatedAt,
	}
	if row.DueDate != nil {
		s := row.DueDate.Format(dueDateLayout)
		t.DueDate = &s
	}
	return t
}

func parseDueDate(raw json.RawMessage) (*time.Time, error) {
	var s *string
	if err := json.Unmarshal(raw, &s); err != nil {
		return nil, shared.Validation("invalid due_date format")
	}
	if s == nil {
		return nil, nil
	}
	d, err := time.Parse(dueDateLayout, *s)
	if err != nil {
		return nil, shared.Validation("due_date must be in YYYY-MM-DD format")
	}
	return &d, nil
}

func (s *service) List(ctx context.Context, isCompleted *bool) ([]Todo, error) {
	rows, err := s.repo.List(ctx, isCompleted)
	if err != nil {
		return nil, err
	}
	dtos := make([]Todo, 0, len(rows))
	for _, row := range rows {
		dtos = append(dtos, toDTO(row))
	}
	return dtos, nil
}

func (s *service) Create(ctx context.Context, body map[string]json.RawMessage) (Todo, error) {
	params := CreateParams{}

	if raw, ok := body["name"]; ok {
		var v string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.Name = v
		}
	}
	if params.Name == "" {
		return Todo{}, shared.Validation("name is required")
	}

	if raw, ok := body["due_date"]; ok {
		d, err := parseDueDate(raw)
		if err != nil {
			return Todo{}, err
		}
		params.DueDate = d
	}
	if raw, ok := body["is_completed"]; ok {
		var v bool
		if err := json.Unmarshal(raw, &v); err == nil {
			params.IsCompleted = v
		}
	}
	if raw, ok := body["is_pinned"]; ok {
		var v bool
		if err := json.Unmarshal(raw, &v); err == nil {
			params.IsPinned = v
		}
	}
	if raw, ok := body["google_task_id"]; ok {
		var v *string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.GoogleTaskID = v
		}
	}

	row, err := s.repo.Create(ctx, params)
	if err != nil {
		return Todo{}, err
	}
	return toDTO(row), nil
}

func (s *service) GetByID(ctx context.Context, id string) (Todo, error) {
	row, err := s.repo.GetByID(ctx, id)
	if err != nil {
		return Todo{}, err
	}
	return toDTO(row), nil
}

func (s *service) Update(ctx context.Context, id string, body map[string]json.RawMessage) (Todo, error) {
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

	if raw, ok := body["due_date"]; ok {
		d, err := parseDueDate(raw)
		if err != nil {
			return Todo{}, err
		}
		setClauses = append(setClauses, "due_date")
		args = append(args, d)
	}

	if len(setClauses) == 0 {
		return Todo{}, shared.Validation("no fields to update")
	}

	row, err := s.repo.Update(ctx, id, setClauses, args)
	if err != nil {
		return Todo{}, err
	}
	return toDTO(row), nil
}

func (s *service) Delete(ctx context.Context, id string) (string, error) {
	return s.repo.Delete(ctx, id)
}
