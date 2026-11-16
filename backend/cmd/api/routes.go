package main

import (
	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/wabarurse/raven/internal/blobstage"
	"github.com/wabarurse/raven/internal/connections"
	"github.com/wabarurse/raven/internal/files"
	"github.com/wabarurse/raven/internal/hnotes"
	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/links"
	"github.com/wabarurse/raven/internal/notes"
	"github.com/wabarurse/raven/internal/shared"
	syncpkg "github.com/wabarurse/raven/internal/sync"
)

// mountAPI registers every /api route. It is its own function so the route
// walk in routes_test.go checks exactly the production route table.
func mountAPI(api chi.Router, pool *pgxpool.Pool, store *shared.Storage, cfg *shared.Config, cipher *shared.Cipher, keysetInfo keyset.InfoLoader) {
	// E2E: the 426 gate for old clients and the 409 refusals of REST content
	// writes once the account has left plaintext. With no keyset it changes
	// nothing (keyset.Gate).
	api.Use(keyset.Gate(keysetInfo))
	keyset.NewHandler(keyset.NewStore(pool)).RegisterRoutes(api)
	notes.NewHandler(notes.NewService(notes.NewRepository(pool))).RegisterRoutes(api)
	hnoteService := hnotes.NewService(hnotes.NewRepository(pool), store, cfg.APIPublicBaseURL)
	hnotes.NewHandler(hnoteService).RegisterRoutes(api)
	hnotes.NewSyncHandler(hnotes.NewSyncService(pool, hnoteService), store).RegisterRoutes(api)
	links.NewHandler(links.NewService(links.NewRepository(pool))).RegisterRoutes(api)
	files.NewHandler(files.NewService(files.NewRepository(pool), store, cfg.APIPublicBaseURL)).RegisterRoutes(api)
	connections.NewHandler(connections.NewService(connections.NewRepository(pool), cipher, cfg)).RegisterRoutes(api)
	// Generic local-first delta sync (notes + files) — plan 2026-07-10.
	syncpkg.NewHandler(syncpkg.NewService(pool, store, cfg.APIPublicBaseURL), store).RegisterRoutes(api)
	// E2E lost-device re-key: staged blob upload + commit (SPEC §5.7.3).
	blobstage.NewHandler(blobstage.NewService(pool, store)).RegisterRoutes(api)
}
