// Package keysettest builds syntactically valid E2E test data for the server's
// tests: envelopes the server accepts (it never decrypts, so random bytes after
// the header are as good as real ciphertext) and keyset documents.
package keysettest

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/shared"
)

// Database creates a throwaway, fully migrated database on TEST_DATABASE_URL
// (skips without it) and drops it when the test ends.
func Database(t *testing.T) *pgxpool.Pool {
	t.Helper()
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL is required for PostgreSQL E2E checks")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	name := fmt.Sprintf("twozero_e2e_test_%d", time.Now().UnixNano())
	if _, err = admin.Exec(ctx, "CREATE DATABASE "+name); err != nil {
		admin.Close()
		t.Fatal(err)
	}
	parsed, err := url.Parse(base)
	if err != nil {
		t.Fatal(err)
	}
	parsed.Path = "/" + name
	t.Cleanup(func() {
		if _, err := admin.Exec(ctx, "DROP DATABASE "+name+" WITH (FORCE)"); err != nil {
			t.Error(err)
		}
		admin.Close()
	})
	if err = shared.RunMigrations(parsed.String()); err != nil {
		t.Fatal(err)
	}
	pool, err := pgxpool.New(ctx, parsed.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	return pool
}

// Envelope returns a fresh "rv1:" value under kid with a body of n random
// bytes (n ≥ 1). Two calls never return the same string, like real sealing.
func Envelope(kid int, n int) string {
	raw := make([]byte, 3+60+12+n+16)
	_, _ = rand.Read(raw)
	raw[0] = 0x01
	raw[1] = byte(kid >> 8)
	raw[2] = byte(kid)
	return "rv1:" + base64.RawURLEncoding.EncodeToString(raw)
}

// Key is one vault-key entry of a test keyset.
type Key struct {
	Kid     int
	Retired bool
}

// Document returns a format-1 keyset (SPEC §5.1) in the given state.
func Document(state string, activeKid int, keys ...Key) []byte {
	if len(keys) == 0 {
		keys = []Key{{Kid: activeKid}}
	}
	vaultKeys := make([]map[string]any, 0, len(keys))
	for _, k := range keys {
		entry := map[string]any{
			"kid":       k.Kid,
			"createdAt": "2026-11-15T00:00:00.000Z",
			"wrapped":   map[string]string{"2skd": base64.StdEncoding.EncodeToString(make([]byte, 60))},
		}
		if k.Retired {
			entry["retired"] = true
		}
		vaultKeys = append(vaultKeys, entry)
	}
	doc := map[string]any{
		"format":    1,
		"accountId": "B4VEN2",
		"unlock": map[string]any{"2skd": map[string]any{"kdf": map[string]any{
			"alg": "pbkdf2-sha256", "iterations": 650000, "salt": base64.StdEncoding.EncodeToString(make([]byte, 16)),
		}}},
		"vaultKeys": vaultKeys,
		"activeKid": activeKid,
		"state":     state,
		"minClient": 1,
		"revision":  0,
	}
	out, _ := json.Marshal(doc)
	return out
}

// Seed writes a keyset row directly (tests only; production goes through PUT).
func Seed(t *testing.T, pool *pgxpool.Pool, doc []byte) {
	t.Helper()
	_, err := pool.Exec(context.Background(), `
		INSERT INTO keyset (id, body, revision) VALUES (1, $1, 1)
		ON CONFLICT (id) DO UPDATE SET body = EXCLUDED.body, revision = keyset.revision + 1`, string(doc))
	if err != nil {
		t.Fatal(err)
	}
}
