package shared

import (
	"encoding/hex"
	"fmt"
	"os"

	"github.com/joho/godotenv"
)

// Config holds all validated runtime configuration.
type Config struct {
	DatabaseURL      string
	S3Endpoint       string // internal endpoint used by the Go binary (e.g. http://minio:9000)
	S3PublicEndpoint string // public endpoint embedded in presigned URLs returned to clients
	S3AccessKey      string
	S3SecretKey      string
	S3Bucket         string
	EncryptionKey    []byte // 32 raw bytes decoded from ENCRYPTION_KEY hex
	Port             string

	// APIPublicBaseURL is the externally reachable base URL of this server,
	// used to build stable file proxy URLs returned to clients.
	// Read from API_PUBLIC_BASE_URL; defaults to http://localhost:{Port}.
	APIPublicBaseURL string

	// Google OAuth — optional. Not validated at boot so the server still starts
	// without them; the connections service validates lazily when actually used.
	GoogleClientID         string
	GoogleClientSecret     string
	GoogleOAuthRedirectURL string
}

// LoadConfig loads environment variables (from .env if present) and validates them.
// It returns an error for any missing or malformed required value.
func LoadConfig() (*Config, error) {
	// Load .env if it exists — ignore error in production where it's absent.
	_ = godotenv.Load()

	cfg := &Config{}
	var missing []string

	required := func(name string) string {
		v := os.Getenv(name)
		if v == "" {
			missing = append(missing, name)
		}
		return v
	}

	cfg.DatabaseURL = required("DATABASE_URL")
	cfg.S3Endpoint = required("S3_ENDPOINT")
	cfg.S3AccessKey = required("S3_ACCESS_KEY")
	cfg.S3SecretKey = required("S3_SECRET_KEY")
	cfg.S3Bucket = required("S3_BUCKET")

	rawKey := required("ENCRYPTION_KEY")

	// S3_PUBLIC_ENDPOINT is optional; falls back to S3_ENDPOINT when unset.
	// Set it to the public HTTPS domain so presigned URLs resolve outside Docker.
	cfg.S3PublicEndpoint = os.Getenv("S3_PUBLIC_ENDPOINT")
	if cfg.S3PublicEndpoint == "" {
		cfg.S3PublicEndpoint = cfg.S3Endpoint
	}

	if len(missing) > 0 {
		return nil, fmt.Errorf("missing required environment variables: %v", missing)
	}

	keyBytes, err := hex.DecodeString(rawKey)
	if err != nil {
		return nil, fmt.Errorf("ENCRYPTION_KEY must be a valid hex string: %w", err)
	}
	if len(keyBytes) != 32 {
		return nil, fmt.Errorf("ENCRYPTION_KEY must be 64 hex characters (32 bytes), got %d bytes", len(keyBytes))
	}
	cfg.EncryptionKey = keyBytes

	cfg.Port = os.Getenv("PORT")
	if cfg.Port == "" {
		cfg.Port = "8080"
	}

	cfg.GoogleClientID = os.Getenv("GOOGLE_CLIENT_ID")
	cfg.GoogleClientSecret = os.Getenv("GOOGLE_CLIENT_SECRET")
	cfg.GoogleOAuthRedirectURL = os.Getenv("GOOGLE_OAUTH_REDIRECT_URL")

	cfg.APIPublicBaseURL = os.Getenv("API_PUBLIC_BASE_URL")
	if cfg.APIPublicBaseURL == "" {
		cfg.APIPublicBaseURL = "http://localhost:" + cfg.Port
	}

	return cfg, nil
}
