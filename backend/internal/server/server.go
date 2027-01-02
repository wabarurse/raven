// Package server builds the two doors of the twozero-api process.
//
// The public door is what the Dokploy domain reaches: the shared note pages
// (/<note id>), /health and the attachments of public notes. It has no /api, so
// every /api path answers 404 there, not 401.
//
// The private door is the full API. The deployment publishes it on 127.0.0.1
// only and `tailscale serve` puts it on the tailnet, so who may reach it is the
// tailnet ACL: there is no key and no token, and a request that reaches it is
// trusted. (A client that still sends an Authorization header is ignored.)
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

// MCPPath is where the read-only MCP server (internal/mcp) sits on the private door.
const MCPPath = "/mcp"

// PrivateRouter is the full API: /health, the public routes (so a single
// listener, the dev setup, serves everything) and every /api mount. Nothing
// guards it but the door's reach (the tailnet ACL).
//
// mcp is the read-only MCP server, at /mcp on this door and nowhere else. It answers before the CORS middleware: a web page must not be able to
// call it, whatever Origin it comes from.
func PrivateRouter(public []Mount, api []Mount, mcp http.Handler) http.Handler {
	r := chi.NewRouter()
	r.Use(middleware.Logger)
	r.Use(middleware.Recoverer)
	r.Use(func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path == MCPPath {
				mcp.ServeHTTP(w, r)
				return
			}
			next.ServeHTTP(w, r)
		})
	})
	r.Use(cors.Handler(cors.Options{
		AllowedOrigins: []string{"*"},
		AllowedMethods: []string{"GET", "POST", "PATCH", "PUT", "DELETE", "OPTIONS"},
		AllowedHeaders: []string{"Accept", "Content-Type", "Authorization"},
		MaxAge:         300,
	}))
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
