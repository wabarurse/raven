package main

import (
	"context"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/wabarurse/raven/internal/files"
	"github.com/wabarurse/raven/internal/hnotes"
	"github.com/wabarurse/raven/internal/inknotes"
	"github.com/wabarurse/raven/internal/links"
	"github.com/wabarurse/raven/internal/mcp"
	"github.com/wabarurse/raven/internal/notes"
	"github.com/wabarurse/raven/internal/reader"
	"github.com/wabarurse/raven/internal/server"
	sharepkg "github.com/wabarurse/raven/internal/share"
	"github.com/wabarurse/raven/internal/shared"
	syncpkg "github.com/wabarurse/raven/internal/sync"
)

func main() {
	cfg, err := shared.LoadConfig()
	if err != nil {
		slog.Error("config error", "err", err)
		os.Exit(1)
	}
	// Single listener (PRIVATE_ADDR unset): everything on one port. Nothing guards the API but the door's
	// reach, so outside a dev run (IS_DEV=true, a loopback port) this would put it on the internet.
	// Checked before the migrations, so a misconfigured deploy changes nothing before it stops.
	if cfg.PrivateAddr == "" && os.Getenv("IS_DEV") != "true" {
		slog.Error("PRIVATE_ADDR is not set: the API has no token, so it must not share the public listener. " +
			"Set PRIVATE_ADDR (and publish it on 127.0.0.1 only) to give /api its own door (docs/deployment.md).")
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

	notesService := notes.NewService(notes.NewRepository(pool))
	// The base URL in file/hnote/sync URLs is the one a client of the private API
	// can reach (API_PRIVATE_BASE_URL, e.g. the tailnet URL); the share pages use
	// the public one, since their readers are on the public domain.
	privateBase := cfg.APIPrivateBaseURL

	// Public door: read-only web view of a shared note ("copy link"), at
	// /<note id>, and the attachments of public notes. HTML, not the JSON
	// envelope, so it sits outside /api.
	filesHandler := files.NewHandler(files.NewService(files.NewRepository(pool), store, privateBase))
	public := []server.Mount{
		sharepkg.NewHandler(sharepkg.NewService(notesService, cfg.APIPublicBaseURL)).RegisterRoutes,
		filesHandler.RegisterPublicRoutes,
	}

	// Private door: the full API, and the read-only MCP server (no login: the door is the guard).
	pictures := inknotes.NewPreviewStore(store)
	mcpServer := mcp.New(mcp.Info{Name: "raven", Version: "1.0.0", Instructions: reader.Instructions},
		reader.Tools(reader.NewPgLibrary(pool), pictures), cfg.MCPAllowedOrigins)
	hnoteService := hnotes.NewService(hnotes.NewRepository(pool), store, privateBase)
	api := []server.Mount{
		notes.NewHandler(notesService).RegisterRoutes,
		hnotes.NewHandler(hnoteService).RegisterRoutes,
		hnotes.NewSyncHandler(hnotes.NewSyncService(pool, hnoteService), store).RegisterRoutes,
		// ravenink's notebooks (mobile/ink): their own table and object keys, never the hnotes ones ravenh reads.
		inknotes.NewHandler(inknotes.NewService(inknotes.NewRepository(pool)), store).WithPreviews(pictures).RegisterRoutes,
		links.NewHandler(links.NewService(links.NewRepository(pool))).RegisterRoutes,
		filesHandler.RegisterRoutes,
		// Generic local-first delta sync (notes + files) — plan 2026-07-10.
		syncpkg.NewHandler(syncpkg.NewService(pool, store, privateBase), store).RegisterRoutes,
	}
	private := server.PrivateRouter(public, api, server.WithMCP(mcpServer))

	var servers []*http.Server
	if cfg.PrivateAddr == "" {
		// Single listener, a dev run only (checked at the top of main).
		servers = append(servers, newServer(cfg.PublicAddr, private))
	} else {
		publicDoor := server.PublicRouter(public...)
		if cfg.APIPrivateBaseURL == cfg.APIPublicBaseURL {
			slog.Warn("API_PRIVATE_BASE_URL is not set: the file and notebook URLs the private API returns " +
				"point at the public door, which has no /api. Set it to the tailnet URL.")
		}
		servers = append(servers,
			newServer(cfg.PublicAddr, publicDoor),
			newServer(cfg.PrivateAddr, private),
		)
	}

	// Graceful shutdown.
	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)

	for _, srv := range servers {
		go func() {
			slog.Info("api listening", "addr", srv.Addr)
			if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
				slog.Error("server error", "addr", srv.Addr, "err", err)
				os.Exit(1)
			}
		}()
	}

	<-quit
	slog.Info("shutting down")
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	for _, srv := range servers {
		if err := srv.Shutdown(shutdownCtx); err != nil {
			slog.Error("shutdown error", "addr", srv.Addr, "err", err)
		}
	}
}

func newServer(addr string, handler http.Handler) *http.Server {
	return &http.Server{
		Addr:         addr,
		Handler:      handler,
		ReadTimeout:  15 * time.Second,
		WriteTimeout: 30 * time.Second,
		IdleTimeout:  60 * time.Second,
	}
}
