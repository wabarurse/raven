package subcategories

import (
	"context"
	"encoding/json"
	"time"

	"github.com/wabarurse/twozero2/internal/shared"
)

// Subcategory is the API DTO.
type Subcategory struct {
	ID         string    `json:"id"`
	CategoryID string    `json:"categoryId"`
	Name       string    `json:"name"`
	CreatedAt  time.Time `json:"createdAt"`
}

// CreateParams holds validated inputs for creating a subcategory.
type CreateParams struct {
	CategoryID string
	Name       string
}

// patchAllowList maps permitted JSON keys to their exact column names.
var patchAllowList = map[string]string{
	"name": "name",
}

// Service defines the business-logic contract for subcategories.
type Service interface {
	List(ctx context.Context, categoryID string) ([]Subcategory, error)
	Create(ctx context.Context, body map[string]json.RawMessage) (Subcategory, error)
	GetByID(ctx context.Context, id string) (Subcategory, error)
	Update(ctx context.Context, id string, body map[string]json.RawMessage) (Subcategory, error)
	Delete(ctx context.Context, id string) (string, error)
}

type service struct {
	repo Repository
}

func NewService(repo Repository) Service {
	return &service{repo: repo}
}

func (s *service) List(ctx context.Context, categoryID string) ([]Subcategory, error) {
	return s.repo.List(ctx, categoryID)
}

func (s *service) Create(ctx context.Context, body map[string]json.RawMessage) (Subcategory, error) {
	raw, ok := body["name"]
	if !ok {
		return Subcategory{}, shared.Validation("name is required")
	}
	var name string
	if err := json.Unmarshal(raw, &name); err != nil || name == "" {
		return Subcategory{}, shared.Validation("name must be a non-empty string")
	}

	rawCat, ok := body["category_id"]
	if !ok {
		return Subcategory{}, shared.Validation("category_id is required")
	}
	var categoryID string
	if err := json.Unmarshal(rawCat, &categoryID); err != nil || categoryID == "" {
		return Subcategory{}, shared.Validation("category_id must be a non-empty string")
	}

	return s.repo.Create(ctx, CreateParams{CategoryID: categoryID, Name: name})
}

func (s *service) GetByID(ctx context.Context, id string) (Subcategory, error) {
	return s.repo.GetByID(ctx, id)
}

func (s *service) Update(ctx context.Context, id string, body map[string]json.RawMessage) (Subcategory, error) {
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

	return s.repo.Update(ctx, id, setClauses, args)
}

func (s *service) Delete(ctx context.Context, id string) (string, error) {
	return s.repo.Delete(ctx, id)
}
