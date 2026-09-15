package connections

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"time"

	"golang.org/x/oauth2"
	"golang.org/x/oauth2/google"

	"github.com/wabarurse/twozero2/internal/shared"
)

// googleScopes are always requested together — this is a personal app with a
// single Google account, so Calendar + Tasks are granted in one consent screen.
var googleScopes = []string{
	"https://www.googleapis.com/auth/calendar",
	"https://www.googleapis.com/auth/tasks",
	"https://www.googleapis.com/auth/userinfo.email",
}

const stateTTL = 5 * time.Minute

// Connection is the API DTO. Token fields are write-only and never returned.
type Connection struct {
	ID             string     `json:"id"`
	Application    string     `json:"application"`
	Scopes         []string   `json:"scopes"`
	DisplayName    *string    `json:"displayName"`
	TokenExpiresAt *time.Time `json:"tokenExpiresAt"`
	// Workspace is the Linear workspace URL key (WAB-217); nil for other apps.
	Workspace *string   `json:"workspace"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

// Service defines the business-logic contract for connections.
type Service interface {
	List(ctx context.Context) ([]Connection, error)
	Delete(ctx context.Context, id string) (string, error)
	GoogleAuthURL(ctx context.Context) (string, error)
	HandleGoogleCallback(ctx context.Context, code, state string) error
	// WAB-217: Linear accounts (personal API keys, several allowed).
	ConnectLinear(ctx context.Context, apiKey string) (Connection, error)
	LookupLinearIssue(ctx context.Context, identifier, workspace string) (LinearIssue, error)
}

type service struct {
	repo   Repository
	cipher *shared.Cipher
	cfg    *shared.Config
	linear *linearClient
}

func NewService(repo Repository, cipher *shared.Cipher, cfg *shared.Config) Service {
	return &service{repo: repo, cipher: cipher, cfg: cfg, linear: newLinearClient()}
}

func toDTO(row ConnectionRow) Connection {
	return Connection{
		ID:             row.ID,
		Application:    row.Application,
		Scopes:         row.Scopes,
		DisplayName:    row.DisplayName,
		TokenExpiresAt: row.TokenExpiresAt,
		Workspace:      row.Workspace,
		CreatedAt:      row.CreatedAt,
		UpdatedAt:      row.UpdatedAt,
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

func (s *service) oauthConfig() (*oauth2.Config, error) {
	if s.cfg.GoogleClientID == "" || s.cfg.GoogleClientSecret == "" || s.cfg.GoogleOAuthRedirectURL == "" {
		return nil, shared.InternalError("Google OAuth not configured: set GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET, GOOGLE_OAUTH_REDIRECT_URL")
	}
	return &oauth2.Config{
		ClientID:     s.cfg.GoogleClientID,
		ClientSecret: s.cfg.GoogleClientSecret,
		RedirectURL:  s.cfg.GoogleOAuthRedirectURL,
		Endpoint:     google.Endpoint,
		Scopes:       googleScopes,
	}, nil
}

// signState produces a base64url "nonce.expiry.signature" token, HMAC-signed
// with the encryption key so no server-side session storage is needed —
// the callback can verify it statelessly even across restarts.
func (s *service) signState() (string, error) {
	nonce := make([]byte, 16)
	if _, err := io.ReadFull(rand.Reader, nonce); err != nil {
		return "", fmt.Errorf("connections.signState: generate nonce: %w", err)
	}
	expiry := time.Now().Add(stateTTL).Unix()

	payload := make([]byte, 16+8)
	copy(payload, nonce)
	binary.BigEndian.PutUint64(payload[16:], uint64(expiry))

	mac := hmac.New(sha256.New, s.cfg.EncryptionKey)
	mac.Write(payload)
	sig := mac.Sum(nil)

	return base64.RawURLEncoding.EncodeToString(payload) + "." + base64.RawURLEncoding.EncodeToString(sig), nil
}

func (s *service) verifyState(state string) error {
	parts := splitOnce(state, '.')
	if parts == nil {
		return shared.Validation("invalid state parameter")
	}
	payloadStr, sigStr := parts[0], parts[1]

	payload, err := base64.RawURLEncoding.DecodeString(payloadStr)
	if err != nil || len(payload) != 24 {
		return shared.Validation("invalid state parameter")
	}
	sig, err := base64.RawURLEncoding.DecodeString(sigStr)
	if err != nil {
		return shared.Validation("invalid state parameter")
	}

	mac := hmac.New(sha256.New, s.cfg.EncryptionKey)
	mac.Write(payload)
	expectedSig := mac.Sum(nil)
	if !hmac.Equal(sig, expectedSig) {
		return shared.Validation("state signature mismatch")
	}

	expiry := int64(binary.BigEndian.Uint64(payload[16:]))
	if time.Now().Unix() > expiry {
		return shared.Validation("state expired, please try connecting again")
	}
	return nil
}

func splitOnce(s string, sep byte) []string {
	for i := 0; i < len(s); i++ {
		if s[i] == sep {
			return []string{s[:i], s[i+1:]}
		}
	}
	return nil
}

func (s *service) GoogleAuthURL(ctx context.Context) (string, error) {
	cfg, err := s.oauthConfig()
	if err != nil {
		return "", err
	}
	state, err := s.signState()
	if err != nil {
		return "", err
	}
	return cfg.AuthCodeURL(state,
		oauth2.AccessTypeOffline,
		oauth2.SetAuthURLParam("prompt", "consent"),
	), nil
}

type googleUserInfo struct {
	Email string `json:"email"`
}

func (s *service) fetchUserEmail(ctx context.Context, cfg *oauth2.Config, token *oauth2.Token) (*string, error) {
	client := cfg.Client(ctx, token)
	resp, err := client.Get("https://www.googleapis.com/oauth2/v2/userinfo")
	if err != nil {
		return nil, fmt.Errorf("connections.fetchUserEmail: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, nil
	}
	var info googleUserInfo
	if err := json.NewDecoder(resp.Body).Decode(&info); err != nil {
		return nil, nil
	}
	if info.Email == "" {
		return nil, nil
	}
	return &info.Email, nil
}

func (s *service) HandleGoogleCallback(ctx context.Context, code, state string) error {
	if err := s.verifyState(state); err != nil {
		return err
	}

	cfg, err := s.oauthConfig()
	if err != nil {
		return err
	}

	token, err := cfg.Exchange(ctx, code)
	if err != nil {
		return shared.Validation("failed to exchange authorization code with Google")
	}
	if token.RefreshToken == "" {
		return shared.Validation("Google did not return a refresh token — disconnect any prior grant in your Google Account settings and try again")
	}

	displayName, err := s.fetchUserEmail(ctx, cfg, token)
	if err != nil {
		return fmt.Errorf("connections.HandleGoogleCallback: %w", err)
	}

	accessEnc, err := s.encryptToken(token.AccessToken)
	if err != nil {
		return err
	}
	refreshEnc, err := s.encryptToken(token.RefreshToken)
	if err != nil {
		return err
	}

	var expiresAt *time.Time
	if !token.Expiry.IsZero() {
		expiresAt = &token.Expiry
	}

	_, err = s.repo.UpsertGoogle(ctx, UpsertGoogleParams{
		Scopes:          []string{"calendar", "tasks"},
		DisplayName:     displayName,
		AccessTokenEnc:  accessEnc,
		RefreshTokenEnc: refreshEnc,
		TokenExpiresAt:  expiresAt,
	})
	return err
}

func (s *service) encryptToken(plaintext string) (string, error) {
	ciphertext, err := s.cipher.Encrypt([]byte(plaintext))
	if err != nil {
		return "", fmt.Errorf("connections.encryptToken: %w", err)
	}
	return base64.StdEncoding.EncodeToString(ciphertext), nil
}
