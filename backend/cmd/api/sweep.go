package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"log/slog"
	"time"

	"github.com/wabarurse/raven/internal/blobstage"
	"github.com/wabarurse/raven/internal/shared"
)

// runSweep is `api sweep`: dry run unless -apply, prints the report as JSON.
// In a container: docker compose exec twozero-api /bin/app sweep -older-than 720h [-apply]
func runSweep(cfg *shared.Config, args []string) int {
	fs := flag.NewFlagSet("sweep", flag.ContinueOnError)
	olderThan := fs.Duration("older-than", 30*24*time.Hour, "only sweep stages and objects untouched for this long (≥ 1h)")
	apply := fs.Bool("apply", false, "delete; without it the sweep only reports")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	ctx := context.Background()
	pool, err := shared.NewPool(ctx, cfg.DatabaseURL)
	if err != nil {
		slog.Error("database pool error", "err", err)
		return 1
	}
	defer pool.Close()
	store := shared.NewStorage(cfg.S3Endpoint, cfg.S3PublicEndpoint, cfg.S3AccessKey, cfg.S3SecretKey, cfg.S3Bucket)
	rep, err := blobstage.NewService(pool, store).Sweep(ctx, store, blobstage.SweepOptions{OlderThan: *olderThan, Apply: *apply})
	out, _ := json.MarshalIndent(rep, "", "  ")
	fmt.Println(string(out))
	if err != nil {
		slog.Error("sweep failed", "err", err)
		return 1
	}
	return 0
}
