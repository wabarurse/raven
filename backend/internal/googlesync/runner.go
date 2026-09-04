package googlesync

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"sync"
	"time"

	"github.com/wabarurse/twozero2/internal/shared"
	"golang.org/x/oauth2"
	"golang.org/x/oauth2/google"
)

var ErrGoogleNotConfigured = errors.New("Google OAuth is not configured")

// Runner owns the long-lived polling loop and creates a fresh authorized API
// for every cycle so connecting/disconnecting does not require a restart.
type Runner struct {
	repo   *PGRepository
	cipher *shared.Cipher
	cfg    *shared.Config
}

func NewRunner(repo *PGRepository, cipher *shared.Cipher, cfg *shared.Config) *Runner {
	if cfg.GoogleSyncInterval <= 0 {
		cfg.GoogleSyncInterval = time.Minute
	}
	return &Runner{repo: repo, cipher: cipher, cfg: cfg}
}

func (r *Runner) Run(ctx context.Context) {
	if r.cfg.GoogleClientID == "" || r.cfg.GoogleClientSecret == "" {
		slog.Info("Google sync disabled — set GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET")
	} else {
		r.runAndLog(ctx)
	}

	ticker := time.NewTicker(r.cfg.GoogleSyncInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			r.runAndLog(ctx)
		}
	}
}

func (r *Runner) runAndLog(ctx context.Context) {
	cycleCtx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	err := r.SyncOnce(cycleCtx)
	if err == nil || errors.Is(err, ErrNoGoogleConnection) || errors.Is(err, ErrGoogleNotConfigured) {
		return
	}
	slog.Error("Google sync cycle failed", "err", err)
}

func (r *Runner) SyncOnce(ctx context.Context) error {
	if r.cfg.GoogleClientID == "" || r.cfg.GoogleClientSecret == "" {
		return ErrGoogleNotConfigured
	}
	connection, err := r.repo.GoogleConnection(ctx)
	if err != nil {
		return err
	}
	api, err := r.authorizedAPI(ctx, connection)
	if err != nil {
		return err
	}
	return NewService(r.repo, api, connection.CreatedAt).Sync(ctx)
}

func (r *Runner) authorizedAPI(ctx context.Context, connection GoogleConnection) (*HTTPAPI, error) {
	accessToken, err := r.decrypt(connection.AccessTokenEncrypted)
	if err != nil {
		return nil, fmt.Errorf("decrypt Google access token: %w", err)
	}
	refreshToken, err := r.decrypt(connection.RefreshTokenEncrypted)
	if err != nil {
		return nil, fmt.Errorf("decrypt Google refresh token: %w", err)
	}

	token := &oauth2.Token{AccessToken: accessToken, RefreshToken: refreshToken}
	if connection.TokenExpiresAt != nil {
		token.Expiry = *connection.TokenExpiresAt
	}
	oauthConfig := &oauth2.Config{
		ClientID:     r.cfg.GoogleClientID,
		ClientSecret: r.cfg.GoogleClientSecret,
		Endpoint:     google.Endpoint,
		Scopes: []string{
			"https://www.googleapis.com/auth/calendar",
			"https://www.googleapis.com/auth/tasks",
		},
	}
	source := &persistingTokenSource{
		ctx:          ctx,
		source:       oauthConfig.TokenSource(ctx, token),
		repo:         r.repo,
		cipher:       r.cipher,
		connectionID: connection.ID,
		last:         token,
	}
	client := &http.Client{Transport: &oauth2.Transport{Source: source}, Timeout: 30 * time.Second}
	return NewHTTPAPI(client), nil
}

func (r *Runner) decrypt(encoded string) (string, error) {
	if encoded == "" {
		return "", errors.New("token is empty; reconnect Google from Settings")
	}
	ciphertext, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return "", err
	}
	plaintext, err := r.cipher.Decrypt(ciphertext)
	if err != nil {
		return "", err
	}
	return string(plaintext), nil
}

type persistingTokenSource struct {
	ctx          context.Context
	source       oauth2.TokenSource
	repo         *PGRepository
	cipher       *shared.Cipher
	connectionID string

	mu   sync.Mutex
	last *oauth2.Token
}

func (s *persistingTokenSource) Token() (*oauth2.Token, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	token, err := s.source.Token()
	if err != nil {
		return nil, err
	}
	if s.last != nil && token.AccessToken == s.last.AccessToken && token.RefreshToken == s.last.RefreshToken && token.Expiry.Equal(s.last.Expiry) {
		return token, nil
	}
	refreshToken := token.RefreshToken
	if refreshToken == "" && s.last != nil {
		refreshToken = s.last.RefreshToken
	}
	accessEncrypted, err := encryptToken(s.cipher, token.AccessToken)
	if err != nil {
		return nil, err
	}
	refreshEncrypted, err := encryptToken(s.cipher, refreshToken)
	if err != nil {
		return nil, err
	}
	var expiresAt *time.Time
	if !token.Expiry.IsZero() {
		expiry := token.Expiry
		expiresAt = &expiry
	}
	if err := s.repo.UpdateGoogleTokens(s.ctx, s.connectionID, accessEncrypted, refreshEncrypted, expiresAt); err != nil {
		return nil, fmt.Errorf("persist refreshed Google token: %w", err)
	}
	copy := *token
	copy.RefreshToken = refreshToken
	s.last = &copy
	return token, nil
}

func encryptToken(cipher *shared.Cipher, token string) (string, error) {
	encrypted, err := cipher.Encrypt([]byte(token))
	if err != nil {
		return "", err
	}
	return base64.StdEncoding.EncodeToString(encrypted), nil
}
