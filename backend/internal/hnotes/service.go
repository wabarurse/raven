package hnotes

import (
	"context"
	"encoding/json"
	"fmt"
	"time"

	"github.com/wabarurse/twozero2/internal/shared"
)

// Storage is the interface the hnote service needs from MinIO.
// Satisfied by *shared.Storage, keeping the dependency swappable.
type Storage interface {
	PutObject(ctx context.Context, key string, data []byte, contentType string) error
	PresignGet(ctx context.Context, key string) (string, error)
}

// Hnote is the API DTO.
type Hnote struct {
	ID            string    `json:"id"`
	CategoryID    *string   `json:"categoryId"`
	SubcategoryID *string   `json:"subcategoryId"`
	Title         *string   `json:"title"`
	PreviewURL    *string   `json:"previewUrl"`
	IsPinned      bool      `json:"isPinned"`
	CreatedAt     time.Time `json:"createdAt"`
	UpdatedAt     time.Time `json:"updatedAt"`
}

// CreateParams holds validated inputs for creating an hnote.
type CreateParams struct {
	Title         *string
	CategoryID    *string
	SubcategoryID *string
	IsPinned      bool
}

// patchAllowList maps permitted JSON keys to their exact column names.
var patchAllowList = map[string]string{
	"title":          "title",
	"category_id":    "category_id",
	"subcategory_id": "subcategory_id",
	"is_pinned":      "is_pinned",
}

// Service defines the business-logic contract for hnotes.
type Service interface {
	List(ctx context.Context, categoryID string) ([]Hnote, error)
	Create(ctx context.Context, body map[string]json.RawMessage) (Hnote, error)
	GetByID(ctx context.Context, id string) (Hnote, error)
	Update(ctx context.Context, id string, body map[string]json.RawMessage) (Hnote, error)
	Delete(ctx context.Context, id string) (string, error)
	UploadDrawing(ctx context.Context, id string, drawingData, previewData []byte) (Hnote, error)
}

type service struct {
	repo    Repository
	storage Storage
}

func NewService(repo Repository, storage Storage) Service {
	return &service{repo: repo, storage: storage}
}

// toDTO converts a DB row to the API DTO, generating a presigned URL if preview_key is set.
func (s *service) toDTO(ctx context.Context, row HnoteRow) (Hnote, error) {
	h := Hnote{
		ID:            row.ID,
		CategoryID:    row.CategoryID,
		SubcategoryID: row.SubcategoryID,
		Title:         row.Title,
		IsPinned:      row.IsPinned,
		CreatedAt:     row.CreatedAt,
		UpdatedAt:     row.UpdatedAt,
	}
	if row.PreviewKey != nil && *row.PreviewKey != "" {
		url, err := s.storage.PresignGet(ctx, *row.PreviewKey)
		if err != nil {
			return Hnote{}, fmt.Errorf("hnotes.toDTO presign: %w", err)
		}
		h.PreviewURL = &url
	}
	return h, nil
}

func (s *service) List(ctx context.Context, categoryID string) ([]Hnote, error) {
	rows, err := s.repo.List(ctx, categoryID)
	if err != nil {
		return nil, err
	}
	dtos := make([]Hnote, 0, len(rows))
	for _, row := range rows {
		h, err := s.toDTO(ctx, row)
		if err != nil {
			return nil, err
		}
		dtos = append(dtos, h)
	}
	return dtos, nil
}

func (s *service) Create(ctx context.Context, body map[string]json.RawMessage) (Hnote, error) {
	params := CreateParams{}

	if raw, ok := body["title"]; ok {
		var v *string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.Title = v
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

	row, err := s.repo.Create(ctx, params)
	if err != nil {
		return Hnote{}, err
	}
	return s.toDTO(ctx, row)
}

func (s *service) GetByID(ctx context.Context, id string) (Hnote, error) {
	row, err := s.repo.GetByID(ctx, id)
	if err != nil {
		return Hnote{}, err
	}
	return s.toDTO(ctx, row)
}

func (s *service) Update(ctx context.Context, id string, body map[string]json.RawMessage) (Hnote, error) {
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
		return Hnote{}, shared.Validation("no fields to update")
	}

	row, err := s.repo.Update(ctx, id, setClauses, args)
	if err != nil {
		return Hnote{}, err
	}
	return s.toDTO(ctx, row)
}

func (s *service) Delete(ctx context.Context, id string) (string, error) {
	return s.repo.Delete(ctx, id)
}

func (s *service) UploadDrawing(ctx context.Context, id string, drawingData, previewData []byte) (Hnote, error) {
	// Verify the hnote exists before uploading.
	if _, err := s.repo.GetByID(ctx, id); err != nil {
		return Hnote{}, err
	}

	drawingKey := fmt.Sprintf("hnotes/%s/drawing", id)
	previewKey := fmt.Sprintf("hnotes/%s/preview.png", id)

	if err := s.storage.PutObject(ctx, drawingKey, drawingData, "application/octet-stream"); err != nil {
		return Hnote{}, fmt.Errorf("hnotes.UploadDrawing drawing: %w", err)
	}
	if err := s.storage.PutObject(ctx, previewKey, previewData, "image/png"); err != nil {
		return Hnote{}, fmt.Errorf("hnotes.UploadDrawing preview: %w", err)
	}

	row, err := s.repo.SetDrawingKeys(ctx, id, drawingKey, previewKey)
	if err != nil {
		return Hnote{}, err
	}
	return s.toDTO(ctx, row)
}
