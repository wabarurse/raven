package main

import (
	"context"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/go-chi/cors"

	"github.com/wabarurse/twozero2/internal/connections"
	"github.com/wabarurse/twozero2/internal/events"
	"github.com/wabarurse/twozero2/internal/files"
	"github.com/wabarurse/twozero2/internal/habits"
	"github.com/wabarurse/twozero2/internal/hnotes"
	"github.com/wabarurse/twozero2/internal/links"
	"github.com/wabarurse/twozero2/internal/notes"
	"github.com/wabarurse/twozero2/internal/shared"
	syncpkg "github.com/wabarurse/twozero2/internal/sync"
	"github.com/wabarurse/twozero2/internal/todos"
)

func main() {
	cfg, err := shared.LoadConfig()
	if err != nil {
		slog.Error("config error", "err", err)
		os.Exit(1)
	}

	// Validate ENCRYPTION_KEY by constructing the cipher at startup. Reused below
	// by the connections service to encrypt/decrypt OAuth tokens.
	cipher, err := shared.NewCipher(cfg.EncryptionKey)
	if err != nil {
		slog.Error("encryption key invalid", "err", err)
		os.Exit(1)
	}

	// Run database migrations before accepting traffic.
	slog.Info("running database migrations")
	if err := shared.RunMigrations(cfg.DatabaseURL); err != nil {
		slog.Error("migrations failed", "err", err)
		os.Exit(1)
	}
	slog.Info("migrations applied")

	ctx := context.Background()

	// Create pgx connection pool.
	pool, err := shared.NewPool(ctx, cfg.DatabaseURL)
	if err != nil {
		slog.Error("database pool error", "err", err)
		os.Exit(1)
	}
	defer pool.Close()
	slog.Info("database connected")

	// Create MinIO storage client and ensure bucket exists.
	store := shared.NewStorage(cfg.S3Endpoint, cfg.S3PublicEndpoint, cfg.S3AccessKey, cfg.S3SecretKey, cfg.S3Bucket)
	if err := store.EnsureBucket(ctx); err != nil {
		slog.Error("storage error", "err", err)
		os.Exit(1)
	}
	slog.Info("storage ready", "bucket", cfg.S3Bucket)

	// Router.
	r := chi.NewRouter()
	r.Use(middleware.Logger)
	r.Use(middleware.Recoverer)
	r.Use(cors.Handler(cors.Options{
		AllowedOrigins: []string{"*"},
		AllowedMethods: []string{"GET", "POST", "PATCH", "PUT", "DELETE", "OPTIONS"},
		AllowedHeaders: []string{"Accept", "Content-Type"},
		MaxAge:         300,
	}))

	r.Get("/health", shared.Handler(func(w http.ResponseWriter, req *http.Request) error {
		return shared.WriteData(w, http.StatusOK, map[string]string{"status": "ok"})
	}))

	r.Route("/api", func(api chi.Router) {
		notes.NewHandler(notes.NewService(notes.NewRepository(pool))).RegisterRoutes(api)
		hnoteService := hnotes.NewService(hnotes.NewRepository(pool), store, cfg.APIPublicBaseURL)
		hnotes.NewHandler(hnoteService).RegisterRoutes(api)
		hnotes.NewSyncHandler(hnotes.NewSyncService(pool, hnoteService), store).RegisterRoutes(api)
		links.NewHandler(links.NewService(links.NewRepository(pool))).RegisterRoutes(api)
		todos.NewHandler(todos.NewService(todos.NewRepository(pool))).RegisterRoutes(api)
		events.NewHandler(events.NewService(events.NewRepository(pool))).RegisterRoutes(api)
		habits.NewHandler(habits.NewService(habits.NewRepository(pool))).RegisterRoutes(api)
		files.NewHandler(files.NewService(files.NewRepository(pool), store, cfg.APIPublicBaseURL)).RegisterRoutes(api)
		connections.NewHandler(connections.NewService(connections.NewRepository(pool), cipher, cfg)).RegisterRoutes(api)
		// Generic local-first delta sync (notes + files) — plan 2026-07-10.
		syncpkg.NewHandler(syncpkg.NewService(pool, store, cfg.APIPublicBaseURL), store).RegisterRoutes(api)
	})

	srv := &http.Server{
		Addr:         ":" + cfg.Port,
		Handler:      r,
		ReadTimeout:  15 * time.Second,
		WriteTimeout: 30 * time.Second,
		IdleTimeout:  60 * time.Second,
	}

	// Graceful shutdown.
	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)

	go func() {
		slog.Info("api listening", "port", cfg.Port)
		if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			slog.Error("server error", "err", err)
			os.Exit(1)
		}
	}()

	<-quit
	slog.Info("shutting down")
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutdownCtx); err != nil {
		slog.Error("shutdown error", "err", err)
	}

}
