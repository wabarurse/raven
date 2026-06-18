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
	ID         string    `json:"id"`
	Title      *string   `json:"title"`
	PreviewURL *string   `json:"previewUrl"`
	IsPinned   bool      `json:"isPinned"`
	CreatedAt  time.Time `json:"createdAt"`
	UpdatedAt  time.Time `json:"updatedAt"`
}

// HnotePage is the API DTO for a single page within an hnote.
type HnotePage struct {
	ID         string    `json:"id"`
	HnoteID    string    `json:"hnoteId"`
	Position   int       `json:"position"`
	DrawingURL *string   `json:"drawingUrl"`
	PreviewURL *string   `json:"previewUrl"`
	CreatedAt  time.Time `json:"createdAt"`
	UpdatedAt  time.Time `json:"updatedAt"`
}

// CreateParams holds validated inputs for creating an hnote.
type CreateParams struct {
	Title    *string
	IsPinned bool
}

// patchAllowList maps permitted JSON keys to their exact column names.
var patchAllowList = map[string]string{
	"title":     "title",
	"is_pinned": "is_pinned",
}

// Service defines the business-logic contract for hnotes.
type Service interface {
	List(ctx context.Context) ([]Hnote, error)
	Create(ctx context.Context, body map[string]json.RawMessage) (Hnote, error)
	GetByID(ctx context.Context, id string) (Hnote, error)
	Update(ctx context.Context, id string, body map[string]json.RawMessage) (Hnote, error)
	Delete(ctx context.Context, id string) (string, error)

	ListPages(ctx context.Context, hnoteID string) ([]HnotePage, error)
	CreatePage(ctx context.Context, hnoteID string) (HnotePage, error)
	DeletePage(ctx context.Context, hnoteID, pageID string) error
	UploadPageDrawing(ctx context.Context, hnoteID, pageID string, drawingData, previewData []byte) (HnotePage, error)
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
		ID:        row.ID,
		Title:     row.Title,
		IsPinned:  row.IsPinned,
		CreatedAt: row.CreatedAt,
		UpdatedAt: row.UpdatedAt,
	}
	if row.PreviewKey != nil && *row.PreviewKey != "" {
		url, err := s.storage.PresignGet(ctx, *row.PreviewKey)
		if err != nil {
			return Hnote{}, fmt.Errorf("hnotes.toDTO presign preview: %w", err)
		}
		h.PreviewURL = &url
	}
	return h, nil
}

// pageToDTO converts a DB page row to the API DTO, generating presigned URLs.
func (s *service) pageToDTO(ctx context.Context, row HnotePageRow) (HnotePage, error) {
	p := HnotePage{
		ID:        row.ID,
		HnoteID:   row.HnoteID,
		Position:  row.Position,
		CreatedAt: row.CreatedAt,
		UpdatedAt: row.UpdatedAt,
	}
	if row.DrawingKey != nil && *row.DrawingKey != "" {
		url, err := s.storage.PresignGet(ctx, *row.DrawingKey)
		if err != nil {
			return HnotePage{}, fmt.Errorf("hnotes.pageToDTO presign drawing: %w", err)
		}
		p.DrawingURL = &url
	}
	if row.PreviewKey != nil && *row.PreviewKey != "" {
		url, err := s.storage.PresignGet(ctx, *row.PreviewKey)
		if err != nil {
			return HnotePage{}, fmt.Errorf("hnotes.pageToDTO presign preview: %w", err)
		}
		p.PreviewURL = &url
	}
	return p, nil
}

func (s *service) List(ctx context.Context) ([]Hnote, error) {
	rows, err := s.repo.List(ctx)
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

func (s *service) ListPages(ctx context.Context, hnoteID string) ([]HnotePage, error) {
	if _, err := s.repo.GetByID(ctx, hnoteID); err != nil {
		return nil, err
	}
	rows, err := s.repo.ListPages(ctx, hnoteID)
	if err != nil {
		return nil, err
	}
	dtos := make([]HnotePage, 0, len(rows))
	for _, row := range rows {
		p, err := s.pageToDTO(ctx, row)
		if err != nil {
			return nil, err
		}
		dtos = append(dtos, p)
	}
	return dtos, nil
}

func (s *service) CreatePage(ctx context.Context, hnoteID string) (HnotePage, error) {
	if _, err := s.repo.GetByID(ctx, hnoteID); err != nil {
		return HnotePage{}, err
	}
	row, err := s.repo.CreatePage(ctx, hnoteID)
	if err != nil {
		return HnotePage{}, err
	}
	return s.pageToDTO(ctx, row)
}

func (s *service) DeletePage(ctx context.Context, hnoteID, pageID string) error {
	if _, err := s.repo.GetByID(ctx, hnoteID); err != nil {
		return err
	}
	return s.repo.DeletePage(ctx, hnoteID, pageID)
}

func (s *service) UploadPageDrawing(ctx context.Context, hnoteID, pageID string, drawingData, previewData []byte) (HnotePage, error) {
	page, err := s.repo.GetPage(ctx, hnoteID, pageID)
	if err != nil {
		return HnotePage{}, err
	}

	drawingKey := fmt.Sprintf("hnotes/%s/pages/%s/drawing", hnoteID, pageID)
	previewKey := fmt.Sprintf("hnotes/%s/pages/%s/preview.png", hnoteID, pageID)

	if err := s.storage.PutObject(ctx, drawingKey, drawingData, "application/octet-stream"); err != nil {
		return HnotePage{}, fmt.Errorf("hnotes.UploadPageDrawing drawing: %w", err)
	}
	if err := s.storage.PutObject(ctx, previewKey, previewData, "image/png"); err != nil {
		return HnotePage{}, fmt.Errorf("hnotes.UploadPageDrawing preview: %w", err)
	}

	row, err := s.repo.SetPageDrawingKeys(ctx, hnoteID, pageID, drawingKey, previewKey)
	if err != nil {
		return HnotePage{}, err
	}

	// Page 0 doubles as the hnote's cover thumbnail.
	if page.Position == 0 {
		if _, err := s.repo.SetCoverPreviewKey(ctx, hnoteID, previewKey); err != nil {
			return HnotePage{}, err
		}
	}

	return s.pageToDTO(ctx, row)
}
