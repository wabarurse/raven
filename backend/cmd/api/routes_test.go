package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"

	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/shared"
)

// Review must-fix 1: walk EVERY mutating /api route of the production table
// in the encrypted state. Each one on notes, files or hnotes must be refused
// (409 ENCRYPTED_VAULT) unless it is on the explicit sync allowlist below;
// routes elsewhere must be on the explicit "not content" list. A new route
// therefore fails this test until someone decides which list it belongs to.
func TestEveryMutatingRouteIsGatedWhenEncrypted(t *testing.T) {
	// Allowed through the gate in the encrypted state: the sync protocol
	// (with its own strict-mode and compare-and-swap checks), the keyset,
	// and the bookmark-only hnote PATCH (checked separately below).
	allowed := map[string]bool{
		"PUT /api/keyset":                                            true,
		"POST /api/sync/push":                                        true,
		"PUT /api/sync/files/{id}/blob":                              true,
		"POST /api/hnotes/sync/push":                                 true,
		"PUT /api/hnotes/{id}/pages/{pageId}/blobs/{kind}":           true,
		"PUT /api/hnotes/{id}/pages/{pageId}/blobs/images/{imageId}": true,
		"PUT /api/sync/staged-blobs/{id}":                            true,
		"POST /api/sync/staged-blobs/{id}/commit":                    true,
		"DELETE /api/sync/staged-blobs/{id}/old":                     true,
		"DELETE /api/sync/staged-blobs/{id}":                         true,
	}
	// Mutating routes that store no note, file or notebook content.
	notContent := map[string]bool{
		"POST /api/links":              true,
		"DELETE /api/links/{id}":       true,
		"DELETE /api/connections/{id}": true,
		"POST /api/connections/linear": true,
	}

	encrypted := keyset.Info{Exists: true, State: keyset.StateEncrypted, MinClient: 1, ActiveKid: 1, Kids: map[int]bool{1: false}}
	api := chi.NewRouter()
	mountAPI(api, nil, nil, &shared.Config{}, nil, func(context.Context) (keyset.Info, error) { return encrypted, nil })
	root := chi.NewRouter()
	// Handlers behind the gate have nil services: a panic means "got through".
	root.Use(func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			defer func() {
				if recover() != nil {
					w.WriteHeader(http.StatusInternalServerError)
				}
			}()
			next.ServeHTTP(w, r)
		})
	})
	root.Mount("/api", api)

	seen := 0
	err := chi.Walk(api, func(method, route string, _ http.Handler, _ ...func(http.Handler) http.Handler) error {
		if method == http.MethodGet || method == http.MethodHead || method == http.MethodOptions {
			return nil
		}
		route = "/api" + strings.TrimSuffix(route, "/")
		name := method + " " + route
		path := strings.NewReplacer("{id}", "0b6c1f9e-2f7e-4c55-9f1f-0a1b2c3d4e5f", "{pageId}", "p1", "{imageId}", "i1", "{kind}", "drawing", "{provider}", "linear").Replace(route)
		body := `{"title":"plain","content":"plain"}`
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		req.Header.Set(keyset.CryptoHeader, "1")
		rec := httptest.NewRecorder()
		root.ServeHTTP(rec, req)
		refused := rec.Code == http.StatusConflict && strings.Contains(rec.Body.String(), "ENCRYPTED_VAULT")
		content := strings.HasPrefix(route, "/api/notes") || strings.HasPrefix(route, "/api/files") || strings.HasPrefix(route, "/api/hnotes")
		switch {
		case allowed[name]:
			if refused {
				t.Errorf("%s: sync route refused", name)
			}
		case content:
			seen++
			if !refused {
				t.Errorf("%s: REST content write NOT refused in the encrypted state (%d %s)", name, rec.Code, rec.Body.String())
			}
		case notContent[name]:
		default:
			t.Errorf("%s: new mutating route — add it to the gate or to one of this test's lists", name)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if seen < 12 {
		t.Fatalf("only %d content routes walked — is the route table wired?", seen)
	}

	// The one REST write clients make: a bookmark-only hnote PATCH passes the
	// gate (the nil service then panics → 500, i.e. it reached the handler).
	req := httptest.NewRequest(http.MethodPatch, "/api/hnotes/h1", strings.NewReader(`{"is_pinned":true}`))
	req.Header.Set(keyset.CryptoHeader, "1")
	rec := httptest.NewRecorder()
	root.ServeHTTP(rec, req)
	if rec.Code == http.StatusConflict {
		t.Fatalf("bookmark PATCH refused: %s", rec.Body.String())
	}
}
