package shared

import (
	"encoding/hex"
	"fmt"
	"os"
	"time"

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
	GoogleSyncInterval     time.Duration
}

// devDefault forces env var name to the local-dev value, overriding anything
// loaded from backend/.env (e.g. the prod SSH-tunnel DSN). It skips vars the
// developer set explicitly in the real environment (explicit[name]) so those
// still take precedence.
func devDefault(explicit map[string]bool, name, value string) {
	if explicit[name] {
		return
	}
	_ = os.Setenv(name, value)
}

// LoadConfig loads environment variables (from .env if present) and validates them.
// It returns an error for any missing or malformed required value.
func LoadConfig() (*Config, error) {
	// IS_DEV=true switches every datastore to the local docker-compose.dev.yml
	// stack (Postgres + MinIO on localhost) so dev work never touches prod data.
	// Snapshot which datastore vars were explicitly present in the real process
	// environment BEFORE loading .env: in dev the local defaults override values
	// from backend/.env (which holds the prod SSH-tunnel DSN) yet still yield to a
	// var the developer exported into the environment. IS_DEV itself is read AFTER
	// the load so it may be set in .env too. Prod (IS_DEV unset) is untouched.
	explicit := map[string]bool{}
	for _, k := range []string{"DATABASE_URL", "S3_ENDPOINT", "S3_PUBLIC_ENDPOINT", "S3_ACCESS_KEY", "S3_SECRET_KEY", "S3_BUCKET"} {
		_, explicit[k] = os.LookupEnv(k)
	}

	// Load .env if it exists — ignore error in production where it's absent.
	_ = godotenv.Load()

	if os.Getenv("IS_DEV") == "true" {
		devDefault(explicit, "DATABASE_URL", "postgres://twozero:twozero@localhost:5432/twozero?sslmode=disable")
		devDefault(explicit, "S3_ENDPOINT", "http://localhost:9000")
		devDefault(explicit, "S3_PUBLIC_ENDPOINT", "http://localhost:9000")
		devDefault(explicit, "S3_ACCESS_KEY", "twozero")
		devDefault(explicit, "S3_SECRET_KEY", "twozero123")
		devDefault(explicit, "S3_BUCKET", "twozero2")

		// ENCRYPTION_KEY has no real-environment snapshot like the datastore vars,
		// so fill it only when absent — a key from backend/.env or an exported var
		// still wins. This lets the backend run from a fresh git worktree (which
		// carries no untracked .env) against the shared local infra with nothing
		// but IS_DEV=true. Throwaway local-only key; never used in prod.
		if os.Getenv("ENCRYPTION_KEY") == "" {
			_ = os.Setenv("ENCRYPTION_KEY", "deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef")
		}
	}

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
	cfg.GoogleSyncInterval = time.Minute
	if rawInterval := os.Getenv("GOOGLE_SYNC_INTERVAL"); rawInterval != "" {
		interval, err := time.ParseDuration(rawInterval)
		if err != nil || interval <= 0 {
			return nil, fmt.Errorf("GOOGLE_SYNC_INTERVAL must be a positive duration (for example 1m)")
		}
		cfg.GoogleSyncInterval = interval
	}

	cfg.APIPublicBaseURL = os.Getenv("API_PUBLIC_BASE_URL")
	if cfg.APIPublicBaseURL == "" {
		cfg.APIPublicBaseURL = "http://localhost:" + cfg.Port
	}

	return cfg, nil
}
