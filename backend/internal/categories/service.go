package categories

import (
	"context"
	"encoding/json"
	"time"

	"github.com/wabarurse/twozero2/internal/shared"
)

// Category is the API DTO.
type Category struct {
	ID        string     `json:"id"`
	Name      string     `json:"name"`
	Icon      *string    `json:"icon"`
	Color     *string    `json:"color"`
	CreatedAt time.Time  `json:"createdAt"`
}

// CreateParams holds validated inputs for creating a category.
type CreateParams struct {
	Name  string
	Icon  *string
	Color *string
}

// patchAllowList maps permitted JSON keys to their exact column names.
// Only these column literals are ever placed into SQL — never user-supplied keys.
var patchAllowList = map[string]string{
	"name":  "name",
	"icon":  "icon",
	"color": "color",
}

// Service defines the business-logic contract for categories.
type Service interface {
	List(ctx context.Context) ([]Category, error)
	Create(ctx context.Context, body map[string]json.RawMessage) (Category, error)
	GetByID(ctx context.Context, id string) (Category, error)
	Update(ctx context.Context, id string, body map[string]json.RawMessage) (Category, error)
	Delete(ctx context.Context, id string) (string, error)
}

type service struct {
	repo Repository
}

func NewService(repo Repository) Service {
	return &service{repo: repo}
}

func (s *service) List(ctx context.Context) ([]Category, error) {
	return s.repo.List(ctx)
}

func (s *service) Create(ctx context.Context, body map[string]json.RawMessage) (Category, error) {
	raw, ok := body["name"]
	if !ok {
		return Category{}, shared.Validation("name is required")
	}
	var name string
	if err := json.Unmarshal(raw, &name); err != nil || name == "" {
		return Category{}, shared.Validation("name must be a non-empty string")
	}

	params := CreateParams{Name: name}

	if raw, ok := body["icon"]; ok {
		var v *string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.Icon = v
		}
	}
	if raw, ok := body["color"]; ok {
		var v *string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.Color = v
		}
	}

	return s.repo.Create(ctx, params)
}

func (s *service) GetByID(ctx context.Context, id string) (Category, error) {
	return s.repo.GetByID(ctx, id)
}

func (s *service) Update(ctx context.Context, id string, body map[string]json.RawMessage) (Category, error) {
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
