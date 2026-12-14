// Command inkbackfill is the one-time backfill of converted Goodnotes notebooks into the server (ink_notebooks and object storage), through the inknotes
// service. A dry run unless --apply. See internal/inkbackfill and the plan .claude/plans/2026-12-14-ink-goodnotes-import.md.
//
//	inkbackfill --from <dir of converted packages>            # dry run: prints what it would insert
//	inkbackfill --from <dir> --apply                          # writes
//
// Configuration is the API's environment: DATABASE_URL, S3_ENDPOINT, S3_ACCESS_KEY, S3_SECRET_KEY, S3_BUCKET. No .env file is read.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/wabarurse/raven/internal/inkbackfill"
	"github.com/wabarurse/raven/internal/inknotes"
	"github.com/wabarurse/raven/internal/shared"
)

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr, os.Getenv))
}

func run(args []string, stdout, stderr io.Writer, getenv func(string) string) int {
	fs := flag.NewFlagSet("inkbackfill", flag.ContinueOnError)
	fs.SetOutput(stderr)
	from := fs.String("from", "", "directory of converted packages (each <name>.inkbook with its <name>.backfill.json beside it)")
	apply := fs.Bool("apply", false, "write to the database and storage (default: a dry run that writes nothing)")
	update := fs.Bool("update", false, "replace a notebook that is already on the server with different content (default: leave it)")
	overwriteEdits := fs.Bool("overwrite-device-edits", false, "with --update, also replace a notebook edited on a device after the Goodnotes file (those edits are lost)")
	allowRemote := fs.Bool("allow-remote", false, "allow a database that is not on this machine (production): only when the owner has said so")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if *from == "" {
		fmt.Fprintln(stderr, "--from <dir> is required")
		fs.Usage()
		return 2
	}
	cfg, err := loadEnv(getenv)
	if err != nil {
		fmt.Fprintln(stderr, err)
		return 2
	}
	pkgs, err := inkbackfill.LoadDir(*from)
	if err != nil {
		fmt.Fprintln(stderr, err)
		return 1
	}
	if !inkbackfill.IsLocal(cfg.DatabaseURL) && !*allowRemote {
		fmt.Fprintf(stderr, "refusing: the database %s is not on this machine. Pass --allow-remote only when the owner has said to run against it.\n", inkbackfill.Redact(cfg.DatabaseURL))
		return 2
	}
	// The objects go where S3_ENDPOINT says: a local database with a remote store would put files on a server the row never names.
	if !inkbackfill.IsLocalEndpoint(cfg.S3Endpoint) && !*allowRemote {
		fmt.Fprintf(stderr, "refusing: the storage %s is not on this machine. Pass --allow-remote only when the owner has said to run against it.\n", cfg.S3Endpoint)
		return 2
	}
	if *overwriteEdits && !*update {
		fmt.Fprintln(stderr, "--overwrite-device-edits only goes with --update")
		return 2
	}

	ctx := context.Background()
	pool, err := shared.NewPool(ctx, cfg.DatabaseURL)
	if err != nil {
		fmt.Fprintln(stderr, err)
		return 1
	}
	defer pool.Close()
	if err := inkbackfill.CheckSchema(ctx, pool); err != nil {
		fmt.Fprintln(stderr, "refusing:", err)
		return 1
	}

	mode := "DRY RUN"
	var store inkbackfill.Store = refuseStore{}
	if *apply {
		mode = "APPLY"
		s := shared.NewStorage(cfg.S3Endpoint, cfg.S3Endpoint, cfg.S3AccessKey, cfg.S3SecretKey, cfg.S3Bucket)
		if err := s.EnsureBucket(ctx); err != nil {
			fmt.Fprintln(stderr, "storage:", err)
			return 1
		}
		store = s
	}
	fmt.Fprintf(stdout, "%s  database %s  storage %s/%s  %d notebook(s) from %s\n", mode, inkbackfill.Redact(cfg.DatabaseURL), cfg.S3Endpoint, cfg.S3Bucket, len(pkgs), *from)

	b := &inkbackfill.Backfiller{Svc: inknotes.NewService(inknotes.NewRepository(pool)), Store: store, Update: *update, OverwriteDeviceEdits: *overwriteEdits}
	plans, err := b.Plan(ctx, pkgs)
	if err != nil {
		fmt.Fprintln(stderr, err)
		return 1
	}
	inkbackfill.WritePlan(stdout, plans, *apply)
	var results []inkbackfill.Result
	if *apply {
		results = b.Apply(ctx, plans)
	}
	if failed := inkbackfill.WriteSummary(stdout, plans, results, *apply); failed > 0 {
		return 1
	}
	return 0
}

type env struct{ DatabaseURL, S3Endpoint, S3AccessKey, S3SecretKey, S3Bucket string }

// loadEnv reads the API's own variable names. It does not read a .env file and does not apply IS_DEV defaults: the target is always named explicitly.
func loadEnv(getenv func(string) string) (env, error) {
	e := env{getenv("DATABASE_URL"), getenv("S3_ENDPOINT"), getenv("S3_ACCESS_KEY"), getenv("S3_SECRET_KEY"), getenv("S3_BUCKET")}
	var missing []string
	for name, v := range map[string]string{"DATABASE_URL": e.DatabaseURL, "S3_ENDPOINT": e.S3Endpoint, "S3_ACCESS_KEY": e.S3AccessKey, "S3_SECRET_KEY": e.S3SecretKey, "S3_BUCKET": e.S3Bucket} {
		if v == "" {
			missing = append(missing, name)
		}
	}
	if len(missing) > 0 {
		return e, fmt.Errorf("missing environment variables: %s (the same ones the API reads)", strings.Join(missing, ", "))
	}
	return e, nil
}

// refuseStore is the store of a dry run: any write is a bug.
type refuseStore struct{}

func (refuseStore) PutObject(context.Context, string, []byte, string) error {
	return errors.New("a dry run must not write to storage")
}
