package connections

import (
	"context"
	"encoding/base64"
	"fmt"
	"time"

	"github.com/wabarurse/raven/internal/shared"
)

// Connection is the API DTO. Token fields are write-only and never returned.
type Connection struct {
	ID          string   `json:"id"`
	Application string   `json:"application"`
	Scopes      []string `json:"scopes"`
	DisplayName *string  `json:"displayName"`
	// Workspace is the Linear workspace URL key (WAB-217); nil for other apps.
	Workspace *string   `json:"workspace"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

// Service defines the business-logic contract for connections.
type Service interface {
	List(ctx context.Context) ([]Connection, error)
	Delete(ctx context.Context, id string) (string, error)
	// WAB-217: Linear accounts (personal API keys, several allowed).
	ConnectLinear(ctx context.Context, apiKey string) (Connection, error)
	LookupLinearIssue(ctx context.Context, identifier, workspace string) (LinearIssue, error)
}

type service struct {
	repo   Repository
	cipher *shared.Cipher
	linear *linearClient
}

func NewService(repo Repository, cipher *shared.Cipher) Service {
	return &service{repo: repo, cipher: cipher, linear: newLinearClient()}
}

func toDTO(row ConnectionRow) Connection {
	return Connection{
		ID:          row.ID,
		Application: row.Application,
		Scopes:      row.Scopes,
		DisplayName: row.DisplayName,
		Workspace:   row.Workspace,
		CreatedAt:   row.CreatedAt,
		UpdatedAt:   row.UpdatedAt,
	}
}

func (s *service) List(ctx context.Context) ([]Connection, error) {
	rows, err := s.repo.List(ctx)
	if err != nil {
		return nil, err
	}
	dtos := make([]Connection, 0, len(rows))
	for _, row := range rows {
		dtos = append(dtos, toDTO(row))
	}
	return dtos, nil
}

func (s *service) Delete(ctx context.Context, id string) (string, error) {
	return s.repo.Delete(ctx, id)
}

func (s *service) encryptToken(plaintext string) (string, error) {
	ciphertext, err := s.cipher.Encrypt([]byte(plaintext))
	if err != nil {
		return "", fmt.Errorf("connections.encryptToken: %w", err)
	}
	return base64.StdEncoding.EncodeToString(ciphertext), nil
}
