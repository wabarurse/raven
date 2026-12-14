package inkbackfill

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/url"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// RequiredMigration is the migration that creates ink_notebooks (0020_ink_notebooks).
const RequiredMigration = 20

// CheckSchema refuses a database that does not have the ink notebooks migration applied. This tool never migrates: the API does that at its own start-up.
func CheckSchema(ctx context.Context, pool *pgxpool.Pool) error {
	var version int64
	var dirty bool
	err := pool.QueryRow(ctx, `SELECT version, dirty FROM schema_migrations LIMIT 1`).Scan(&version, &dirty)
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		return errors.New("the database has no applied migrations (schema_migrations is empty): is this the right database?")
	case err != nil:
		return fmt.Errorf("cannot read schema_migrations (is this the API's database?): %w", err)
	}
	if dirty {
		return fmt.Errorf("migration %d is marked dirty: fix the database first", version)
	}
	var table *string
	if err := pool.QueryRow(ctx, `SELECT to_regclass('public.ink_notebooks')::text`).Scan(&table); err != nil {
		return err
	}
	if version < RequiredMigration || table == nil {
		return fmt.Errorf("migration %04d (ink_notebooks) is not applied: the database is at migration %d. Deploy the API with that migration first (it migrates at start-up); this tool never migrates", RequiredMigration, version)
	}
	return nil
}

// IsLocal reports whether a database URL points at this machine (loopback), so a run against anything else needs an explicit flag.
func IsLocal(databaseURL string) bool {
	u, err := url.Parse(databaseURL)
	if err != nil {
		return false
	}
	switch strings.ToLower(u.Hostname()) {
	case "localhost", "127.0.0.1", "::1":
		return true
	}
	return false
}

// IsLocalEndpoint reports whether an S3 endpoint (host:port, or a URL) is on this machine.
func IsLocalEndpoint(endpoint string) bool {
	host := endpoint
	if strings.Contains(endpoint, "://") {
		u, err := url.Parse(endpoint)
		if err != nil {
			return false
		}
		host = u.Host
	}
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	switch strings.ToLower(strings.Trim(host, "[]")) {
	case "localhost", "127.0.0.1", "::1":
		return true
	}
	return false
}

// Redact is the database URL without its password, for printing.
func Redact(databaseURL string) string {
	u, err := url.Parse(databaseURL)
	if err != nil {
		return "(unparsable url)"
	}
	if u.User != nil {
		if _, has := u.User.Password(); has {
			u.User = url.UserPassword(u.User.Username(), "xxxxx")
		}
	}
	return u.String()
}
