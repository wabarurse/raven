package files

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"time"

	"github.com/wabarurse/raven/internal/shared"
)

// Storage is the interface the files service needs from MinIO.
// Satisfied by *shared.Storage, keeping the dependency swappable.
type Storage interface {
	PutObject(ctx context.Context, key string, data []byte, contentType string) error
	PresignedURL(ctx context.Context, key string) (string, error)
	GetObject(ctx context.Context, key string) (data []byte, contentType string, err error)
}

// File is the API DTO.
type File struct {
	ID           string    `json:"id"`
	Name         string    `json:"name"`
	MimeType     string    `json:"mimeType"`
	SizeBytes    int       `json:"sizeBytes"`
	URL          string    `json:"url"`
	ThumbnailURL *string   `json:"thumbnailUrl"`
	IsPinned     bool      `json:"isPinned"`
	CreatedAt    time.Time `json:"createdAt"`
	UpdatedAt    time.Time `json:"updatedAt"`
}

// Service defines the business-logic contract for files.
type Service interface {
	List(ctx context.Context) ([]File, error)
	GetByID(ctx context.Context, id string) (File, error)
	Create(ctx context.Context, name string, isPinned bool, data []byte, mimeType string) (File, error)
	Delete(ctx context.Context, id string) (string, error)
	// ContentBytes fetches the raw bytes and content-type of the file's original content.
	ContentBytes(ctx context.Context, id string) (data []byte, contentType string, err error)
	// ThumbnailBytes fetches the raw bytes of the file's thumbnail (PDF only).
	ThumbnailBytes(ctx context.Context, id string) (data []byte, err error)
	// PublicContentBytes and PublicThumbnailBytes are ContentBytes and
	// ThumbnailBytes for the public door: they answer only for a file that a
	// shared (public, not deleted) note references, and the same 404 for a file
	// that is missing, deleted, unreferenced or only used by private notes.
	PublicContentBytes(ctx context.Context, id string) (data []byte, contentType string, err error)
	PublicThumbnailBytes(ctx context.Context, id string) (data []byte, err error)
}

type service struct {
	repo       Repository
	storage    Storage
	apiBaseURL string
}

func NewService(repo Repository, storage Storage, apiBaseURL string) Service {
	return &service{repo: repo, storage: storage, apiBaseURL: apiBaseURL}
}

// toDTO converts a DB row to the API DTO, building stable proxy URLs so that
// file references in note markdown never expire — the Go server redirects to a
// fresh MinIO presigned URL on each request.
func (s *service) toDTO(_ context.Context, row FileRow) (File, error) {
	f := File{
		ID:        row.ID,
		Name:      row.Name,
		MimeType:  row.MimeType,
		SizeBytes: row.SizeBytes,
		URL:       fmt.Sprintf("%s/api/files/%s/content", s.apiBaseURL, row.ID),
		IsPinned:  row.IsPinned,
		CreatedAt: row.CreatedAt,
		UpdatedAt: row.UpdatedAt,
	}
	if row.ThumbnailKey != nil && *row.ThumbnailKey != "" {
		thumbURL := fmt.Sprintf("%s/api/files/%s/thumbnail", s.apiBaseURL, row.ID)
		f.ThumbnailURL = &thumbURL
	}
	return f, nil
}

func (s *service) List(ctx context.Context) ([]File, error) {
	rows, err := s.repo.List(ctx)
	if err != nil {
		return nil, err
	}
	dtos := make([]File, 0, len(rows))
	for _, row := range rows {
		f, err := s.toDTO(ctx, row)
		if err != nil {
			return nil, err
		}
		dtos = append(dtos, f)
	}
	return dtos, nil
}

func (s *service) GetByID(ctx context.Context, id string) (File, error) {
	row, err := s.repo.GetByID(ctx, id)
	if err != nil {
		return File{}, err
	}
	return s.toDTO(ctx, row)
}

func (s *service) Create(ctx context.Context, name string, isPinned bool, data []byte, mimeType string) (File, error) {
	if len(data) == 0 {
		return File{}, shared.Validation("file is required")
	}
	if name == "" {
		return File{}, shared.Validation("name is required")
	}
	if mimeType == "" {
		mimeType = "application/octet-stream"
	}

	row, err := s.repo.Create(ctx, CreateParams{
		Name:      name,
		Extension: extractExtension(name),
		MimeType:  mimeType,
		SizeBytes: len(data),
		IsPinned:  isPinned,
	})
	if err != nil {
		return File{}, err
	}

	if err := s.storage.PutObject(ctx, row.StorageKey, data, mimeType); err != nil {
		return File{}, fmt.Errorf("files.Create upload original: %w", err)
	}

	if mimeType == "application/pdf" {
		thumb, err := GenerateThumbnail(ctx, data)
		if err != nil {
			slog.Error("pdf thumbnail generation failed", "err", err, "file_id", row.ID)
		} else {
			thumbnailKey := fmt.Sprintf("files/%s/thumbnail.png", row.ID)
			if err := s.storage.PutObject(ctx, thumbnailKey, thumb, "image/png"); err != nil {
				slog.Error("pdf thumbnail upload failed", "err", err, "file_id", row.ID)
			} else {
				updated, err := s.repo.SetThumbnailKey(ctx, row.ID, thumbnailKey)
				if err != nil {
					return File{}, err
				}
				row = updated
			}
		}
	}

	return s.toDTO(ctx, row)
}

func (s *service) Delete(ctx context.Context, id string) (string, error) {
	return s.repo.Delete(ctx, id)
}

func (s *service) ContentBytes(ctx context.Context, id string) ([]byte, string, error) {
	row, err := s.repo.GetByID(ctx, id)
	if err != nil {
		return nil, "", err
	}
	return s.storage.GetObject(ctx, row.StorageKey)
}

func (s *service) PublicContentBytes(ctx context.Context, id string) ([]byte, string, error) {
	if err := s.requirePublic(ctx, id); err != nil {
		return nil, "", err
	}
	return s.ContentBytes(ctx, id)
}

func (s *service) PublicThumbnailBytes(ctx context.Context, id string) ([]byte, error) {
	if err := s.requirePublic(ctx, id); err != nil {
		return nil, err
	}
	return s.ThumbnailBytes(ctx, id)
}

// uuidRe is the id shape the public door accepts. The reference check is a
// substring match, so anything else (an empty or one-letter id) must never reach it.
var uuidRe = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

// errNotPublic is the one answer for every file the public door will not serve.
func errNotPublic() error { return shared.NotFound("file not found") }

func (s *service) requirePublic(ctx context.Context, id string) error {
	if !uuidRe.MatchString(id) {
		return errNotPublic()
	}
	ok, err := s.repo.IsReferencedByPublicNote(ctx, id)
	if err != nil {
		return err
	}
	if !ok {
		return errNotPublic()
	}
	return nil
}

func (s *service) ThumbnailBytes(ctx context.Context, id string) ([]byte, error) {
	row, err := s.repo.GetByID(ctx, id)
	if err != nil {
		return nil, err
	}
	if row.ThumbnailKey == nil || *row.ThumbnailKey == "" {
		return nil, shared.NotFound("thumbnail not available for this file")
	}
	data, _, err := s.storage.GetObject(ctx, *row.ThumbnailKey)
	return data, err
}

// extractExtension returns a sanitized lowercase file extension (no dot) from a
// filename, falling back to "bin" when absent or containing non-alphanumeric chars.
func extractExtension(name string) string {
	idx := strings.LastIndex(name, ".")
	if idx == -1 || idx == len(name)-1 {
		return "bin"
	}
	ext := strings.ToLower(name[idx+1:])
	if len(ext) > 8 {
		ext = ext[:8]
	}
	for _, c := range ext {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9') {
			return "bin"
		}
	}
	if ext == "" {
		return "bin"
	}
	return ext
}

// GenerateThumbnail shells out to pdftoppm (Poppler) to render the first page of a
// PDF as a PNG. pdftoppm requires real files for input/output — no stdin/stdout
// piping — so the PDF bytes are written to a temp file and the result read back.
// Exported so the sync package can build thumbnails for client-uploaded PDFs.
func GenerateThumbnail(ctx context.Context, pdfData []byte) ([]byte, error) {
	tmpIn, err := os.CreateTemp("", "file-thumb-*.pdf")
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

	outPrefix := tmpIn.Name() + "-out"
	defer os.Remove(outPrefix + ".png")

	cmd := exec.CommandContext(ctx, "pdftoppm",
		"-png", "-singlefile",
		"-scale-to-x", "400", "-scale-to-y", "-1",
		tmpIn.Name(), outPrefix,
	)
	if out, err := cmd.CombinedOutput(); err != nil {
		return nil, fmt.Errorf("pdftoppm: %w (%s)", err, out)
	}

	png, err := os.ReadFile(outPrefix + ".png")
	if err != nil {
		return nil, fmt.Errorf("read generated thumbnail: %w", err)
	}
	return png, nil
}
