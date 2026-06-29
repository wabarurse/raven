package habits

import (
	"context"
	"encoding/json"
	"time"

	"github.com/wabarurse/twozero2/internal/shared"
)

const entryDateLayout = "2006-01-02"

// Habit is the API DTO.
type Habit struct {
	ID            string    `json:"id"`
	Name          string    `json:"name"`
	TargetDays    []int     `json:"targetDays"`
	IsPinned      bool      `json:"isPinned"`
	CurrentStreak int       `json:"currentStreak"`
	CreatedAt     time.Time `json:"createdAt"`
	UpdatedAt     time.Time `json:"updatedAt"`
}

// HabitEntry is the API DTO for a single logged day.
type HabitEntry struct {
	HabitID    string    `json:"habitId"`
	LoggedDate string    `json:"loggedDate"`
	CreatedAt  time.Time `json:"createdAt"`
}

// CreateParams holds validated inputs for creating a habit.
type CreateParams struct {
	Name       string
	TargetDays []int16
	IsPinned   bool
}

// patchAllowList maps permitted JSON keys to their exact column names.
// target_days is handled separately in Update — see the comment there.
var patchAllowList = map[string]string{
	"name":      "name",
	"is_pinned": "is_pinned",
}

// Service defines the business-logic contract for habits and their entries.
type Service interface {
	List(ctx context.Context) ([]Habit, error)
	Create(ctx context.Context, body map[string]json.RawMessage) (Habit, error)
	GetByID(ctx context.Context, id string) (Habit, error)
	Update(ctx context.Context, id string, body map[string]json.RawMessage) (Habit, error)
	Delete(ctx context.Context, id string) (string, error)

	ListEntries(ctx context.Context, habitID string, from, to *time.Time) ([]HabitEntry, error)
	CreateEntry(ctx context.Context, habitID, date string) (HabitEntry, error)
	DeleteEntry(ctx context.Context, habitID, date string) error
}

type service struct {
	repo Repository
}

func NewService(repo Repository) Service {
	return &service{repo: repo}
}

func toInts(days []int16) []int {
	out := make([]int, len(days))
	for i, d := range days {
		out[i] = int(d)
	}
	return out
}

func toInt16s(days []int) []int16 {
	out := make([]int16, len(days))
	for i, d := range days {
		out[i] = int16(d)
	}
	return out
}

func (s *service) toDTO(ctx context.Context, row HabitRow) (Habit, error) {
	streak, err := s.repo.CurrentStreak(ctx, row.ID)
	if err != nil {
		return Habit{}, err
	}
	return Habit{
		ID:            row.ID,
		Name:          row.Name,
		TargetDays:    toInts(row.TargetDays),
		IsPinned:      row.IsPinned,
		CurrentStreak: streak,
		CreatedAt:     row.CreatedAt,
		UpdatedAt:     row.UpdatedAt,
	}, nil
}

func entryToDTO(row HabitEntryRow) HabitEntry {
	return HabitEntry{
		HabitID:    row.HabitID,
		LoggedDate: row.LoggedDate.Format(entryDateLayout),
		CreatedAt:  row.CreatedAt,
	}
}

func (s *service) List(ctx context.Context) ([]Habit, error) {
	rows, err := s.repo.List(ctx)
	if err != nil {
		return nil, err
	}
	dtos := make([]Habit, 0, len(rows))
	for _, row := range rows {
		h, err := s.toDTO(ctx, row)
		if err != nil {
			return nil, err
		}
		dtos = append(dtos, h)
	}
	return dtos, nil
}

func (s *service) Create(ctx context.Context, body map[string]json.RawMessage) (Habit, error) {
	params := CreateParams{}

	if raw, ok := body["name"]; ok {
		var v string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.Name = v
		}
	}
	if params.Name == "" {
		return Habit{}, shared.Validation("name is required")
	}

	if raw, ok := body["target_days"]; ok {
		var v []int
		if err := json.Unmarshal(raw, &v); err != nil {
			return Habit{}, shared.Validation("target_days must be an array of integers")
		}
		params.TargetDays = toInt16s(v)
	}
	if raw, ok := body["is_pinned"]; ok {
		var v bool
		if err := json.Unmarshal(raw, &v); err == nil {
			params.IsPinned = v
		}
	}

	row, err := s.repo.Create(ctx, params)
	if err != nil {
		return Habit{}, err
	}
	return s.toDTO(ctx, row)
}

func (s *service) GetByID(ctx context.Context, id string) (Habit, error) {
	row, err := s.repo.GetByID(ctx, id)
	if err != nil {
		return Habit{}, err
	}
	return s.toDTO(ctx, row)
}

// Update bypasses the generic patchAllowList unmarshal-to-any path for
// target_days: a naive json.Unmarshal(raw, &v any) produces []interface{}
// of float64, which pgx's SMALLINT[] encoder rejects. It's unmarshaled
// directly into []int16 instead.
func (s *service) Update(ctx context.Context, id string, body map[string]json.RawMessage) (Habit, error) {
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

	if raw, ok := body["target_days"]; ok {
		var v []int
		if err := json.Unmarshal(raw, &v); err != nil {
			return Habit{}, shared.Validation("target_days must be an array of integers")
		}
		setClauses = append(setClauses, "target_days")
		args = append(args, toInt16s(v))
	}

	if len(setClauses) == 0 {
		return Habit{}, shared.Validation("no fields to update")
	}

	row, err := s.repo.Update(ctx, id, setClauses, args)
	if err != nil {
		return Habit{}, err
	}
	return s.toDTO(ctx, row)
}

func (s *service) Delete(ctx context.Context, id string) (string, error) {
	return s.repo.Delete(ctx, id)
}

func parseEntryDate(date string) (time.Time, error) {
	t, err := time.Parse(entryDateLayout, date)
	if err != nil {
		return time.Time{}, shared.Validation("date must be in YYYY-MM-DD format")
	}
	return t, nil
}

func (s *service) ListEntries(ctx context.Context, habitID string, from, to *time.Time) ([]HabitEntry, error) {
	if _, err := s.repo.GetByID(ctx, habitID); err != nil {
		return nil, err
	}
	rows, err := s.repo.ListEntries(ctx, habitID, from, to)
	if err != nil {
		return nil, err
	}
	dtos := make([]HabitEntry, 0, len(rows))
	for _, row := range rows {
		dtos = append(dtos, entryToDTO(row))
	}
	return dtos, nil
}

func (s *service) CreateEntry(ctx context.Context, habitID, date string) (HabitEntry, error) {
	if _, err := s.repo.GetByID(ctx, habitID); err != nil {
		return HabitEntry{}, err
	}
	d, err := parseEntryDate(date)
	if err != nil {
		return HabitEntry{}, err
	}
	row, err := s.repo.CreateEntry(ctx, habitID, d)
	if err != nil {
		return HabitEntry{}, err
	}
	return entryToDTO(row), nil
}

func (s *service) DeleteEntry(ctx context.Context, habitID, date string) error {
	if _, err := s.repo.GetByID(ctx, habitID); err != nil {
		return err
	}
	d, err := parseEntryDate(date)
	if err != nil {
		return err
	}
	return s.repo.DeleteEntry(ctx, habitID, d)
}
