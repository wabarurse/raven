package shared

import (
	"fmt"
	"os"
	"strings"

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
	Port             string

	// PublicAddr is the listen address of the public door: the share pages
	// (/<note id>, /share/graph), /health and the attachments of public notes.
	// Read from PUBLIC_ADDR; defaults to ":"+Port. This is what the Dokploy
	// domain targets, so every /api route answers 404 here.
	PublicAddr string

	// PrivateAddr is the listen address of the private door: the full API. Read
	// from PRIVATE_ADDR. The deployment publishes it on 127.0.0.1 only and
	// `tailscale serve` exposes it to the tailnet. Empty = legacy single
	// listener: the full API on PublicAddr, exactly as before the split.
	PrivateAddr string

	// KeepPublicAPI keeps the full API on the public door too while the apps
	// move to the tailnet URL (KEEP_PUBLIC_API=true; only with PRIVATE_ADDR).
	// It is the bridge of the gap-free deploy order in docs/deployment.md and
	// is switched off again once every app talks to the private door.
	KeepPublicAPI bool

	// APIPublicBaseURL is the externally reachable base URL of this server,
	// used to build stable file proxy URLs returned to clients.
	// Read from API_PUBLIC_BASE_URL; defaults to http://localhost:{Port}.
	APIPublicBaseURL string

	// APIPrivateBaseURL is the base URL embedded in the file / hnote / sync URLs
	// the private API returns (/api/files/.../content), so a client on the
	// tailnet gets links that work there: the public door has no /api. Read from
	// API_PRIVATE_BASE_URL; defaults to APIPublicBaseURL (the single-door setup).
	APIPrivateBaseURL string

	// APIToken is the shared bearer token every /api route (except the public
	// share pages' needs) requires when set. Read from
	// RAVEN_API_TOKEN; empty keeps the API open (with a startup warning).
	APIToken string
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

	// S3_PUBLIC_ENDPOINT is optional; falls back to S3_ENDPOINT when unset.
	// Set it to the public HTTPS domain so presigned URLs resolve outside Docker.
	cfg.S3PublicEndpoint = os.Getenv("S3_PUBLIC_ENDPOINT")
	if cfg.S3PublicEndpoint == "" {
		cfg.S3PublicEndpoint = cfg.S3Endpoint
	}

	if len(missing) > 0 {
		return nil, fmt.Errorf("missing required environment variables: %v", missing)
	}

	cfg.Port = os.Getenv("PORT")
	if cfg.Port == "" {
		cfg.Port = "8080"
	}

	cfg.APIPublicBaseURL = os.Getenv("API_PUBLIC_BASE_URL")
	if cfg.APIPublicBaseURL == "" {
		cfg.APIPublicBaseURL = "http://localhost:" + cfg.Port
	}
	cfg.APIPrivateBaseURL = os.Getenv("API_PRIVATE_BASE_URL")
	if cfg.APIPrivateBaseURL == "" {
		cfg.APIPrivateBaseURL = cfg.APIPublicBaseURL
	}
	cfg.APIToken = strings.TrimSpace(os.Getenv("RAVEN_API_TOKEN"))

	cfg.PublicAddr = os.Getenv("PUBLIC_ADDR")
	if cfg.PublicAddr == "" {
		cfg.PublicAddr = ":" + cfg.Port
	}
	cfg.PrivateAddr = os.Getenv("PRIVATE_ADDR")
	if cfg.PrivateAddr != "" && cfg.PrivateAddr == cfg.PublicAddr {
		return nil, fmt.Errorf("PRIVATE_ADDR and PUBLIC_ADDR are both %q: the two doors need different ports", cfg.PrivateAddr)
	}
	cfg.KeepPublicAPI = strings.EqualFold(strings.TrimSpace(os.Getenv("KEEP_PUBLIC_API")), "true")

	return cfg, nil
}
