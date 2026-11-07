package shared

import (
	"crypto/sha256"
	"crypto/subtle"
	"log/slog"
	"net/http"
	"regexp"
	"strings"
)

// Unauthorized is the 401 every protected route answers with when the bearer
// token is missing or wrong. Clients match on the status and this code to show
// "api token rejected" instead of a generic sync failure.
func Unauthorized(msg string) *AppError {
	return &AppError{"UNAUTHORIZED", msg, http.StatusUnauthorized}
}

// publicAPIPaths are the /api routes that stay open with RAVEN_API_TOKEN set.
//
//   - the Google OAuth callback: Google redirects the browser here with no way
//     to attach our header (state is verified inside the handler);
//   - file content / thumbnails, GET only: the public share pages
//     (/share/note/{id}, is_public notes) embed attachments as plain <img src>
//     and have no header to send either. Both are keyed by an unguessable
//     UUID, never listed, and read-only; the list/create/metadata file routes
//     stay protected.
var publicAPIPaths = []struct {
	method string
	re     *regexp.Regexp
}{
	{http.MethodGet, regexp.MustCompile(`^/api/connections/google/callback$`)},
	{http.MethodGet, regexp.MustCompile(`^/api/files/[0-9a-fA-F-]{36}/(content|thumbnail)$`)},
}

// IsPublicAPIPath reports whether a request to an /api route is served without
// a token. Everything outside /api (/health, the share pages) is public anyway.
func IsPublicAPIPath(method, path string) bool {
	for _, p := range publicAPIPaths {
		if method == p.method && p.re.MatchString(path) {
			return true
		}
	}
	return false
}

// RequireAPIToken guards /api/* with a shared bearer token. With token == ""
// it logs a loud warning and leaves today's open behaviour untouched, so an
// existing deployment keeps working the moment it updates; the operator flips
// auth on by setting RAVEN_API_TOKEN once every client carries the token.
//
// Only paths under /api are checked (the share pages and /health mount at the
// root). CORS preflights never carry credentials and pass through — the CORS
// middleware answers them before any handler would.
func RequireAPIToken(token string) func(http.Handler) http.Handler {
	if token == "" {
		slog.Warn("RAVEN_API_TOKEN is not set: every /api route accepts unauthenticated requests. " +
			"Set RAVEN_API_TOKEN and enter the same token in each client's settings to require a bearer token.")
		return func(next http.Handler) http.Handler { return next }
	}
	// Compare digests so the comparison is constant-time regardless of length.
	want := sha256.Sum256([]byte(token))
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			path := r.URL.Path
			if !strings.HasPrefix(path, "/api/") || r.Method == http.MethodOptions || IsPublicAPIPath(r.Method, path) {
				next.ServeHTTP(w, r)
				return
			}
			if !bearerMatches(r.Header.Get("Authorization"), want) {
				w.Header().Set("WWW-Authenticate", `Bearer realm="raven"`)
				_ = writeJSON(w, http.StatusUnauthorized, Unauthorized("api token missing or rejected"))
				return
			}
			next.ServeHTTP(w, r)
		})
	}
}

func bearerMatches(header string, want [sha256.Size]byte) bool {
	const prefix = "bearer "
	if len(header) < len(prefix) || !strings.EqualFold(header[:len(prefix)], prefix) {
		return false
	}
	got := sha256.Sum256([]byte(strings.TrimSpace(header[len(prefix):])))
	return subtle.ConstantTimeCompare(got[:], want[:]) == 1
}
