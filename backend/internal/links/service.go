package links

import (
	"context"
	"encoding/json"
	"time"

	"github.com/wabarurse/twozero2/internal/shared"
)

// LinkDTO is the API DTO.
type LinkDTO struct {
	ID          string    `json:"id"`
	EntityAType string    `json:"entityAType"`
	EntityAID   string    `json:"entityAId"`
	EntityBType string    `json:"entityBType"`
	EntityBID   string    `json:"entityBId"`
	CreatedAt   time.Time `json:"createdAt"`
}

// CreateParams holds validated inputs for creating a link.
type CreateParams struct {
	EntityAType string
	EntityAID   string
	EntityBType string
	EntityBID   string
}

// validEntityTypes mirrors the links_entity_a_type_check / links_entity_b_type_check
// CHECK constraints, kept in sync so a bad type returns a clean 400 instead of
// falling through shared.DBError's unmapped CHECK-violation path.
var validEntityTypes = map[string]bool{
	"note":  true,
	"hnote": true,
	"todo":  true,
	"event": true,
	"habit": true,
	"file":  true,
	"email": true,
}

func toDTO(l Link) LinkDTO {
	return LinkDTO{
		ID:          l.ID,
		EntityAType: l.EntityAType,
		EntityAID:   l.EntityAID,
		EntityBType: l.EntityBType,
		EntityBID:   l.EntityBID,
		CreatedAt:   l.CreatedAt,
	}
}

// Service defines the business-logic contract for links.
type Service interface {
	ListAll(ctx context.Context) ([]LinkDTO, error)
	ListForEntity(ctx context.Context, entityType, entityID string) ([]LinkDTO, error)
	Create(ctx context.Context, body map[string]json.RawMessage) (LinkDTO, error)
	Delete(ctx context.Context, id string) (string, error)
}

type service struct {
	repo Repository
}

func NewService(repo Repository) Service {
	return &service{repo: repo}
}

func (s *service) ListAll(ctx context.Context) ([]LinkDTO, error) {
	rows, err := s.repo.ListAll(ctx)
	if err != nil {
		return nil, err
	}
	dtos := make([]LinkDTO, 0, len(rows))
	for _, row := range rows {
		dtos = append(dtos, toDTO(row))
	}
	return dtos, nil
}

func (s *service) ListForEntity(ctx context.Context, entityType, entityID string) ([]LinkDTO, error) {
	if !validEntityTypes[entityType] {
		return nil, shared.Validation("invalid entity_type")
	}
	rows, err := s.repo.ListForEntity(ctx, entityType, entityID)
	if err != nil {
		return nil, err
	}
	dtos := make([]LinkDTO, 0, len(rows))
	for _, row := range rows {
		dtos = append(dtos, toDTO(row))
	}
	return dtos, nil
}

func (s *service) Create(ctx context.Context, body map[string]json.RawMessage) (LinkDTO, error) {
	var params CreateParams

	if raw, ok := body["entity_a_type"]; ok {
		if err := json.Unmarshal(raw, &params.EntityAType); err != nil {
			return LinkDTO{}, shared.Validation("invalid entity_a_type")
		}
	}
	if raw, ok := body["entity_a_id"]; ok {
		if err := json.Unmarshal(raw, &params.EntityAID); err != nil {
			return LinkDTO{}, shared.Validation("invalid entity_a_id")
		}
	}
	if raw, ok := body["entity_b_type"]; ok {
		if err := json.Unmarshal(raw, &params.EntityBType); err != nil {
			return LinkDTO{}, shared.Validation("invalid entity_b_type")
		}
	}
	if raw, ok := body["entity_b_id"]; ok {
		if err := json.Unmarshal(raw, &params.EntityBID); err != nil {
			return LinkDTO{}, shared.Validation("invalid entity_b_id")
		}
	}

	if !validEntityTypes[params.EntityAType] || !validEntityTypes[params.EntityBType] {
		return LinkDTO{}, shared.Validation("invalid entity type")
	}
	if params.EntityAID == "" || params.EntityBID == "" {
		return LinkDTO{}, shared.Validation("entity_a_id and entity_b_id are required")
	}
	if params.EntityAType == params.EntityBType && params.EntityAID == params.EntityBID {
		return LinkDTO{}, shared.Validation("cannot link an entity to itself")
	}

	l, err := s.repo.Create(ctx, params)
	if err != nil {
		return LinkDTO{}, err
	}
	return toDTO(l), nil
}

func (s *service) Delete(ctx context.Context, id string) (string, error) {
	return s.repo.Delete(ctx, id)
}
