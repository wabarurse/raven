// Package server builds the two doors of the twozero-api process.
//
// The public door is what the Dokploy domain reaches: the shared note pages
// (/<note id>), /health and the attachments of public notes. It has no /api, so
// every /api path answers 404 there, not 401.
//
// The private door is the full API. The deployment publishes it on 127.0.0.1
// only and `tailscale serve` puts it on the tailnet, so who may reach it is the
// tailnet ACL. RAVEN_API_TOKEN is still enforced on it when set (removed in a
// later change), so the apps that send it keep working.
package server

import (
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/go-chi/cors"

	"github.com/wabarurse/raven/internal/shared"
)

// Mount registers routes onto a router, e.g. a handler's RegisterRoutes method.
type Mount func(r chi.Router)

// PublicRouter is the public door: /health plus the given root mounts (the share
// pages and the public attachment routes). Anything else is chi's plain 404,
// whatever the method: a POST or HEAD on /api (which /{id} matches) is a 404
// too, not a 405, so no method tells this door's routes apart.
func PublicRouter(mounts ...Mount) http.Handler {
	r := chi.NewRouter()
	r.MethodNotAllowed(http.NotFound)
	r.Use(middleware.Logger)
	r.Use(middleware.Recoverer)
	r.Get("/health", health)
	for _, mount := range mounts {
		mount(r)
	}
	return r
}

// PrivateRouter is the full API: /health, the public routes (so a single
// listener, the legacy setup, serves everything) and every /api mount behind the
// shared bearer token (RAVEN_API_TOKEN; empty = open, with a startup warning).
func PrivateRouter(token string, public []Mount, api []Mount) http.Handler {
	r := chi.NewRouter()
	r.Use(middleware.Logger)
	r.Use(middleware.Recoverer)
	r.Use(cors.Handler(cors.Options{
		AllowedOrigins: []string{"*"},
		AllowedMethods: []string{"GET", "POST", "PATCH", "PUT", "DELETE", "OPTIONS"},
		AllowedHeaders: []string{"Accept", "Content-Type", "Authorization"},
		MaxAge:         300,
	}))
	r.Use(shared.RequireAPIToken(token))
	r.Get("/health", health)
	for _, mount := range public {
		mount(r)
	}
	r.Route("/api", func(r chi.Router) {
		for _, mount := range api {
			mount(r)
		}
	})
	return r
}

func health(w http.ResponseWriter, _ *http.Request) {
	_ = shared.WriteData(w, http.StatusOK, map[string]string{"status": "ok"})
}
