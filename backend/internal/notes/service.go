package notes

import (
	"context"
	"encoding/json"
	"time"

	"github.com/wabarurse/twozero2/internal/shared"
)

// Note is the API DTO.
type Note struct {
	ID            string    `json:"id"`
	CategoryID    *string   `json:"categoryId"`
	SubcategoryID *string   `json:"subcategoryId"`
	Content       string    `json:"content"`
	IsPinned      bool      `json:"isPinned"`
	CreatedAt     time.Time `json:"createdAt"`
	UpdatedAt     time.Time `json:"updatedAt"`
}

// CreateParams holds validated inputs for creating a note.
type CreateParams struct {
	Content       string
	CategoryID    *string
	SubcategoryID *string
	IsPinned      bool
}

// patchAllowList maps permitted JSON keys to their exact column names.
var patchAllowList = map[string]string{
	"content":        "content",
	"category_id":    "category_id",
	"subcategory_id": "subcategory_id",
	"is_pinned":      "is_pinned",
}

// Service defines the business-logic contract for notes.
type Service interface {
	List(ctx context.Context, categoryID, subcategoryID string) ([]Note, error)
	Create(ctx context.Context, body map[string]json.RawMessage) (Note, error)
	GetByID(ctx context.Context, id string) (Note, error)
	Update(ctx context.Context, id string, body map[string]json.RawMessage) (Note, error)
	Delete(ctx context.Context, id string) (string, error)
}

type service struct {
	repo Repository
}

func NewService(repo Repository) Service {
	return &service{repo: repo}
}

func (s *service) List(ctx context.Context, categoryID, subcategoryID string) ([]Note, error) {
	return s.repo.List(ctx, categoryID, subcategoryID)
}

func (s *service) Create(ctx context.Context, body map[string]json.RawMessage) (Note, error) {
	params := CreateParams{Content: ""}

	if raw, ok := body["content"]; ok {
		var v string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.Content = v
		}
	}
	if raw, ok := body["category_id"]; ok {
		var v *string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.CategoryID = v
		}
	}
	if raw, ok := body["subcategory_id"]; ok {
		var v *string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.SubcategoryID = v
		}
	}
	if raw, ok := body["is_pinned"]; ok {
		var v bool
		if err := json.Unmarshal(raw, &v); err == nil {
			params.IsPinned = v
		}
	}

	return s.repo.Create(ctx, params)
}

func (s *service) GetByID(ctx context.Context, id string) (Note, error) {
	return s.repo.GetByID(ctx, id)
}

func (s *service) Update(ctx context.Context, id string, body map[string]json.RawMessage) (Note, error) {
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

	if len(setClauses) == 0 {
		return Note{}, shared.Validation("no fields to update")
	}

	return s.repo.Update(ctx, id, setClauses, args)
}

func (s *service) Delete(ctx context.Context, id string) (string, error) {
	return s.repo.Delete(ctx, id)
}
