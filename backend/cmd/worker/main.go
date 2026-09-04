package main

import (
	"context"
	"log/slog"
	"os"
	"os/signal"
	"syscall"

	"github.com/wabarurse/twozero2/internal/googlesync"
	"github.com/wabarurse/twozero2/internal/shared"
)

func main() {
	cfg, err := shared.LoadConfig()
	if err != nil {
		slog.Error("config error", "err", err)
		os.Exit(1)
	}

	// Validate ENCRYPTION_KEY.
	cipher, err := shared.NewCipher(cfg.EncryptionKey)
	if err != nil {
		slog.Error("encryption key invalid", "err", err)
		os.Exit(1)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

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

	runner := googlesync.NewRunner(googlesync.NewRepository(pool), cipher, cfg)
	go runner.Run(ctx)
	slog.Info("worker started", "googleSyncInterval", cfg.GoogleSyncInterval)

	<-ctx.Done()

	slog.Info("worker shutting down")

	_ = store
}
