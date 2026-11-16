package hnotes

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/shared"
)

// Storage is the interface the hnote service needs from MinIO.
// Satisfied by *shared.Storage, keeping the dependency swappable.
type Storage interface {
	PutObject(ctx context.Context, key string, data []byte, contentType string) error
	PublicURL(key string) string
	GetObject(ctx context.Context, key string) (data []byte, contentType string, err error)
}

// Hnote is the API DTO.
type Hnote struct {
	ID         string  `json:"id"`
	Title      *string `json:"title"`
	PreviewURL *string `json:"previewUrl"`
	IsPinned   bool    `json:"isPinned"`
	// Layout is LayoutPages or LayoutInfinite — fixed at creation.
	Layout    string    `json:"layout"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

// Notebook layouts. 'pages' is a stack of US-Letter pages; 'infinite' is one
// canvas that grows as you write. A notebook's layout is decided when it is
// created and nothing on the server may change it afterwards: it is absent
// from patchAllowList and from the sync upsert's conflict branch.
const (
	LayoutPages    = "pages"
	LayoutInfinite = "infinite"
)

// NormalizeLayout maps any client value onto a valid layout; anything but
// 'infinite' (including the empty value an older client sends) is 'pages'.
func NormalizeLayout(layout string) string {
	if layout == LayoutInfinite {
		return LayoutInfinite
	}
	return LayoutPages
}

// HnotePage is the API DTO for a single page within an hnote.
type HnotePage struct {
	ID            string           `json:"id"`
	HnoteID       string           `json:"hnoteId"`
	Position      int              `json:"position"`
	DrawingURL    *string          `json:"drawingUrl"`
	PreviewURL    *string          `json:"previewUrl"`
	BackgroundURL *string          `json:"backgroundUrl"`
	Template      string           `json:"template"`
	Images        []HnotePageImage `json:"images"`
	CreatedAt     time.Time        `json:"createdAt"`
	UpdatedAt     time.Time        `json:"updatedAt"`
}

// HnotePageImage is the API DTO for a movable, resizable image layer on a page.
// x/y/width/height are normalized 0..1 fractions of the page's rendered size
// (top-left anchored), independent of zoom/aspect-ratio; rotation is radians.
type HnotePageImage struct {
	ID        string    `json:"id"`
	X         float64   `json:"x"`
	Y         float64   `json:"y"`
	Width     float64   `json:"width"`
	Height    float64   `json:"height"`
	Rotation  float64   `json:"rotation"`
	URL       string    `json:"url"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

// CreateParams holds validated inputs for creating an hnote.
type CreateParams struct {
	Title    *string
	IsPinned bool
	Layout   string
}

// patchAllowList maps permitted JSON keys to their exact column names.
// `layout` is deliberately not here: it is creation-only.
var patchAllowList = map[string]string{
	"title":     "title",
	"is_pinned": "is_pinned",
}

// imagePatchAllowList maps permitted JSON keys to hnote_page_images column names.
var imagePatchAllowList = map[string]string{
	"x":        "x",
	"y":        "y",
	"width":    "width",
	"height":   "height",
	"rotation": "rotation",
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

	ImportPDF(ctx context.Context, hnoteID string, pdfData []byte) ([]HnotePage, error)
	AddPageImage(ctx context.Context, hnoteID, pageID string, imageData []byte, x, y, width, height, rotation float64) (HnotePageImage, error)
	UpdatePageImage(ctx context.Context, hnoteID, pageID, imageID string, body map[string]json.RawMessage) (HnotePageImage, error)
	DeletePageImage(ctx context.Context, hnoteID, pageID, imageID string) error

	CoverPreviewBytes(ctx context.Context, hnoteID string) (data []byte, contentType string, err error)
	PageBlobBytes(ctx context.Context, hnoteID, pageID, kind string) (data []byte, contentType string, err error)
	PageImageBytes(ctx context.Context, hnoteID, pageID, imageID string) (data []byte, contentType string, err error)
}

type service struct {
	repo       Repository
	storage    Storage
	apiBaseURL string // public base URL embedded in the API-proxy blob URLs returned to clients
}

func NewService(repo Repository, storage Storage, apiBaseURL string) Service {
	return &service{repo: repo, storage: storage, apiBaseURL: apiBaseURL}
}

// toDTO converts a DB row to the API DTO. previewUrl is a stable API-proxy URL
// (the Go server streams the blob from MinIO) rather than a direct MinIO URL,
// so clients never need the bucket to be public or MinIO to be reachable.
func (s *service) toDTO(ctx context.Context, row HnoteRow) (Hnote, error) {
	h := Hnote{
		ID:        row.ID,
		Title:     row.Title,
		IsPinned:  row.IsPinned,
		Layout:    NormalizeLayout(row.Layout),
		CreatedAt: row.CreatedAt,
		UpdatedAt: row.UpdatedAt,
	}
	if row.PreviewKey != nil && *row.PreviewKey != "" {
		// ?v=<updatedAt> busts the client's image cache when the iPad re-syncs a
		// changed cover — the key (and thus the URL path) is otherwise stable.
		// Mirrors the device's local blobUrl(rel, updated_at) versioning.
		url := fmt.Sprintf("%s/api/hnotes/%s/preview?v=%d", s.apiBaseURL, row.ID, row.UpdatedAt.UnixNano())
		h.PreviewURL = &url
	}
	return h, nil
}

// toPageImageDTO converts a DB image-layer row to the API DTO with a stable
// API-proxy URL for the image blob.
func (s *service) toPageImageDTO(ctx context.Context, hnoteID string, row HnotePageImageRow) (HnotePageImage, error) {
	return HnotePageImage{
		ID:        row.ID,
		X:         row.X,
		Y:         row.Y,
		Width:     row.Width,
		Height:    row.Height,
		Rotation:  row.Rotation,
		URL:       fmt.Sprintf("%s/api/hnotes/%s/pages/%s/blobs/images/%s", s.apiBaseURL, hnoteID, row.HnotePageID, row.ID),
		CreatedAt: row.CreatedAt,
		UpdatedAt: row.UpdatedAt,
	}, nil
}

// pagesToDTOs converts DB page rows to API DTOs in a batch, fetching all
// pages' image layers in a single query rather than one per page.
func (s *service) pagesToDTOs(ctx context.Context, rows []HnotePageRow) ([]HnotePage, error) {
	pageIDs := make([]string, len(rows))
	for i, row := range rows {
		pageIDs[i] = row.ID
	}
	imagesByPage, err := s.repo.ListPageImages(ctx, pageIDs)
	if err != nil {
		return nil, err
	}

	dtos := make([]HnotePage, len(rows))
	for i, row := range rows {
		p := HnotePage{
			ID:        row.ID,
			HnoteID:   row.HnoteID,
			Position:  row.Position,
			Template:  row.Template,
			Images:    []HnotePageImage{},
			CreatedAt: row.CreatedAt,
			UpdatedAt: row.UpdatedAt,
		}
		// ?v=<version> busts the client's image cache when a re-synced blob
		// overwrites the same key. Drawing/preview change with the page, so they
		// version by updated_at; background is written once, so created_at.
		// Mirrors the device's local blobUrl(rel, version) versioning.
		blobURL := func(kind string, version time.Time) *string {
			u := fmt.Sprintf("%s/api/hnotes/%s/pages/%s/blobs/%s?v=%d", s.apiBaseURL, row.HnoteID, row.ID, kind, version.UnixNano())
			return &u
		}
		if row.DrawingKey != nil && *row.DrawingKey != "" {
			p.DrawingURL = blobURL("drawing", row.UpdatedAt)
		}
		if row.PreviewKey != nil && *row.PreviewKey != "" {
			p.PreviewURL = blobURL("preview", row.UpdatedAt)
		}
		if row.BackgroundKey != nil && *row.BackgroundKey != "" {
			p.BackgroundURL = blobURL("background", row.CreatedAt)
		}
		for _, imgRow := range imagesByPage[row.ID] {
			imgDTO, err := s.toPageImageDTO(ctx, row.HnoteID, imgRow)
			if err != nil {
				return nil, err
			}
			p.Images = append(p.Images, imgDTO)
		}
		dtos[i] = p
	}
	return dtos, nil
}

// pageToDTO converts a single DB page row to the API DTO, generating presigned URLs.
func (s *service) pageToDTO(ctx context.Context, row HnotePageRow) (HnotePage, error) {
	dtos, err := s.pagesToDTOs(ctx, []HnotePageRow{row})
	if err != nil {
		return HnotePage{}, err
	}
	return dtos[0], nil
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
	if raw, ok := body["layout"]; ok {
		var v string
		if err := json.Unmarshal(raw, &v); err == nil {
			params.Layout = NormalizeLayout(v)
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
		if jsonKey == "title" {
			var title *string
			if err := json.Unmarshal(raw, &title); err != nil {
				return Hnote{}, shared.Validation("title must be a string or null")
			}
			setClauses = append(setClauses, col)
			args = append(args, title)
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
	return s.pagesToDTOs(ctx, rows)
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

// ImportPDF rasterizes every page of a PDF to a PNG and creates one new
// hnote_pages row per PDF page, each with its background_key set to the
// rendered image — a fixed backdrop the user draws over with PencilKit.
func (s *service) ImportPDF(ctx context.Context, hnoteID string, pdfData []byte) ([]HnotePage, error) {
	if _, err := s.repo.GetByID(ctx, hnoteID); err != nil {
		return nil, err
	}
	if len(pdfData) == 0 {
		return nil, shared.Validation("pdf is required")
	}
	// An encrypted blob is not a PDF the server may render (E2E plan S17).
	if keyset.IsBlob(pdfData) {
		return nil, shared.Validation("an encrypted blob can't be imported on the server")
	}

	pageImages, err := rasterizeAllPages(ctx, pdfData)
	if err != nil {
		return nil, fmt.Errorf("hnotes.ImportPDF rasterize: %w", err)
	}
	if len(pageImages) == 0 {
		return nil, shared.Validation("pdf has no pages")
	}

	rows := make([]HnotePageRow, 0, len(pageImages))
	for _, png := range pageImages {
		row, err := s.repo.CreatePage(ctx, hnoteID)
		if err != nil {
			return nil, err
		}

		backgroundKey := fmt.Sprintf("hnotes/%s/pages/%s/background.png", hnoteID, row.ID)
		if err := s.storage.PutObject(ctx, backgroundKey, png, "image/png"); err != nil {
			return nil, fmt.Errorf("hnotes.ImportPDF upload background: %w", err)
		}

		row, err = s.repo.SetPageBackgroundKey(ctx, hnoteID, row.ID, backgroundKey)
		if err != nil {
			return nil, err
		}
		rows = append(rows, row)
	}

	return s.pagesToDTOs(ctx, rows)
}

// rasterizeAllPages shells out to pdftoppm (Poppler) to render every page of a
// PDF as a PNG, returning the images in page order. pdftoppm requires real
// files for input/output (no stdin/stdout piping), so the PDF is written to a
// temp file and the per-page outputs are read back from disk.
//
// pdftoppm zero-pads the page-number suffix to the width of the total page
// count (e.g. "-1.png".."-9.png" for 9 pages, but "-01.png".."-12.png" for 12),
// so output files must be sorted by parsed integer, not lexically or by an
// assumed digit width.
func rasterizeAllPages(ctx context.Context, pdfData []byte) ([][]byte, error) {
	tmpIn, err := os.CreateTemp("", "hnote-import-*.pdf")
	if err != nil {
		return nil, fmt.Errorf("create temp pdf: %w", err)
	}
	defer os.Remove(tmpIn.Name())
	if _, err := tmpIn.Write(pdfData); err != nil {
		tmpIn.Close()
		return nil, fmt.Errorf("write temp pdf: %w", err)
	}
	if err := tmpIn.Close(); err != nil {
		return nil, fmt.Errorf("close temp pdf: %w", err)
	}

	outPrefix := tmpIn.Name() + "-page"
	defer func() {
		matches, _ := filepath.Glob(outPrefix + "-*.png")
		for _, m := range matches {
			os.Remove(m)
		}
	}()

	cmd := exec.CommandContext(ctx, "pdftoppm", "-png", "-r", "150", tmpIn.Name(), outPrefix)
	if out, err := cmd.CombinedOutput(); err != nil {
		return nil, fmt.Errorf("pdftoppm: %w (%s)", err, out)
	}

	matches, err := filepath.Glob(outPrefix + "-*.png")
	if err != nil {
		return nil, fmt.Errorf("glob rendered pages: %w", err)
	}

	type numberedFile struct {
		n    int
		path string
	}
	numbered := make([]numberedFile, 0, len(matches))
	for _, m := range matches {
		base := strings.TrimSuffix(filepath.Base(m), ".png")
		idx := strings.LastIndex(base, "-")
		if idx == -1 {
			continue
		}
		n, err := strconv.Atoi(base[idx+1:])
		if err != nil {
			continue
		}
		numbered = append(numbered, numberedFile{n: n, path: m})
	}
	sort.Slice(numbered, func(i, j int) bool { return numbered[i].n < numbered[j].n })

	images := make([][]byte, 0, len(numbered))
	for _, nf := range numbered {
		data, err := os.ReadFile(nf.path)
		if err != nil {
			return nil, fmt.Errorf("read rendered page: %w", err)
		}
		images = append(images, data)
	}
	return images, nil
}

// AddPageImage inserts a movable, resizable image layer onto a page (e.g. a
// photo the user drags/pinches into place), distinct from the PencilKit
// drawing strokes.
func (s *service) AddPageImage(ctx context.Context, hnoteID, pageID string, imageData []byte, x, y, width, height, rotation float64) (HnotePageImage, error) {
	if _, err := s.repo.GetPage(ctx, hnoteID, pageID); err != nil {
		return HnotePageImage{}, err
	}
	if len(imageData) == 0 {
		return HnotePageImage{}, shared.Validation("image is required")
	}

	row, err := s.repo.CreatePageImage(ctx, hnoteID, pageID, x, y, width, height, rotation)
	if err != nil {
		return HnotePageImage{}, err
	}

	if err := s.storage.PutObject(ctx, row.StorageKey, imageData, "image/png"); err != nil {
		return HnotePageImage{}, fmt.Errorf("hnotes.AddPageImage upload: %w", err)
	}

	return s.toPageImageDTO(ctx, hnoteID, row)
}

func (s *service) UpdatePageImage(ctx context.Context, hnoteID, pageID, imageID string, body map[string]json.RawMessage) (HnotePageImage, error) {
	if _, err := s.repo.GetPage(ctx, hnoteID, pageID); err != nil {
		return HnotePageImage{}, err
	}

	var setClauses []string
	var args []any
	for jsonKey, col := range imagePatchAllowList {
		raw, ok := body[jsonKey]
		if !ok {
			continue
		}
		var v float64
		if err := json.Unmarshal(raw, &v); err != nil {
			continue
		}
		setClauses = append(setClauses, col)
		args = append(args, v)
	}
	if len(setClauses) == 0 {
		return HnotePageImage{}, shared.Validation("no fields to update")
	}

	row, err := s.repo.UpdatePageImage(ctx, pageID, imageID, setClauses, args)
	if err != nil {
		return HnotePageImage{}, err
	}
	return s.toPageImageDTO(ctx, hnoteID, row)
}

func (s *service) DeletePageImage(ctx context.Context, hnoteID, pageID, imageID string) error {
	if _, err := s.repo.GetPage(ctx, hnoteID, pageID); err != nil {
		return err
	}
	return s.repo.DeletePageImage(ctx, pageID, imageID)
}

// CoverPreviewBytes streams the hnote's cover preview blob (page 0's preview).
// Backs GET /api/hnotes/{id}/preview so the client never touches MinIO directly.
func (s *service) CoverPreviewBytes(ctx context.Context, hnoteID string) ([]byte, string, error) {
	row, err := s.repo.GetByID(ctx, hnoteID)
	if err != nil {
		return nil, "", err
	}
	if row.PreviewKey == nil || *row.PreviewKey == "" {
		return nil, "", shared.NotFound("hnote has no preview")
	}
	return s.storage.GetObject(ctx, *row.PreviewKey)
}

// PageBlobBytes streams a page's drawing/preview/background blob by kind.
// Backs GET /api/hnotes/{id}/pages/{pageId}/blobs/{kind}.
func (s *service) PageBlobBytes(ctx context.Context, hnoteID, pageID, kind string) ([]byte, string, error) {
	var key string
	switch kind {
	case "drawing":
		key = drawingKey(hnoteID, pageID)
	case "preview":
		key = previewKey(hnoteID, pageID)
	case "background":
		key = backgroundKey(hnoteID, pageID)
	default:
		return nil, "", shared.Validation("kind must be drawing, preview, or background")
	}
	return s.storage.GetObject(ctx, key)
}

// PageImageBytes streams an image layer's blob.
// Backs GET /api/hnotes/{id}/pages/{pageId}/blobs/images/{imageId}.
func (s *service) PageImageBytes(ctx context.Context, hnoteID, pageID, imageID string) ([]byte, string, error) {
	return s.storage.GetObject(ctx, pageImageKey(hnoteID, pageID, imageID))
}
