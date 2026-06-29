package main

import (
	"context"
	"log/slog"
	"os"
	"os/signal"
	"syscall"

	"github.com/wabarurse/twozero2/internal/shared"
)

func main() {
	cfg, err := shared.LoadConfig()
	if err != nil {
		slog.Error("config error", "err", err)
		os.Exit(1)
	}

	// Validate ENCRYPTION_KEY.
	if _, err := shared.NewCipher(cfg.EncryptionKey); err != nil {
		slog.Error("encryption key invalid", "err", err)
		os.Exit(1)
	}

	ctx := context.Background()

	// Create pgx connection pool (worker does NOT run migrations).
	pool, err := shared.NewPool(ctx, cfg.DatabaseURL)
	if err != nil {
		slog.Error("database pool error", "err", err)
		os.Exit(1)
	}
	defer pool.Close()
	slog.Info("database connected")

	// Create MinIO storage client.
	store := shared.NewStorage(cfg.S3Endpoint, cfg.S3PublicEndpoint, cfg.S3AccessKey, cfg.S3SecretKey, cfg.S3Bucket)
	slog.Info("storage client ready")

	slog.Info("worker started — sync jobs will be added in Phase 5")

	// Phase 5: IMAP IDLE goroutines, Google Tasks poller, Google Calendar poller
	// will be started here.

	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)
	<-quit

	slog.Info("worker shutting down")

	_ = pool
	_ = store
}
