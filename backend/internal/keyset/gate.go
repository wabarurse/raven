package keyset

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"strings"

	"github.com/wabarurse/raven/internal/shared"
)

// CryptoHeader is sent by E2E-capable clients on every sync and hnote request
// (plan §3.2). Its value is the client's crypto protocol version, compared with
// the keyset's minClient.
const CryptoHeader = "X-Raven-Crypto"

// ReencryptHeader marks a sync push as the migrator's/re-keyer's
// compare-and-swap replacement of encrypted fields (plan §3.2).
const ReencryptHeader = "X-Raven-Reencrypt"

type ctxKey struct{}

// WithInfo stores the keyset state the gate loaded for this request.
func WithInfo(ctx context.Context, info Info) context.Context {
	return context.WithValue(ctx, ctxKey{}, info)
}

// FromContext returns the keyset state the gate loaded, or the zero Info
// (plaintext) when the request didn't pass through the gate.
func FromContext(ctx context.Context) Info {
	info, _ := ctx.Value(ctxKey{}).(Info)
	return info
}

// IsReencrypt reports whether a request carries X-Raven-Reencrypt: 1.
func IsReencrypt(r *http.Request) bool {
	return strings.TrimSpace(r.Header.Get(ReencryptHeader)) == "1"
}

// cryptoVersion parses X-Raven-Crypto; 0 means absent or unusable.
func cryptoVersion(r *http.Request) int {
	n, err := strconv.Atoi(strings.TrimSpace(r.Header.Get(CryptoHeader)))
	if err != nil || n < 1 {
		return 0
	}
	return n
}

// InfoLoader reads the current keyset state (Store.Info in production).
type InfoLoader func(ctx context.Context) (Info, error)

var (
	// Sync blob uploads are part of the sync protocol, not REST writes.
	hnoteSyncBlobRe = regexp.MustCompile(`^/api/hnotes/[^/]+/pages/[^/]+/blobs/(drawing|preview|background|images/[^/]+)$`)
	hnoteItemRe     = regexp.MustCompile(`^/api/hnotes/[^/]+$`)
)

func cryptoGated(path string) bool {
	return strings.HasPrefix(path, "/api/sync/") || path == "/api/hnotes" || strings.HasPrefix(path, "/api/hnotes/")
}

func readOnly(method string) bool {
	return method == http.MethodGet || method == http.MethodHead || method == http.MethodOptions
}

// restContentWrite reports the REST writes an encrypted account refuses with
// 409 ENCRYPTED_VAULT (plan §3.3, inventory S13/S16/S17): note and file create
// (they would store server-visible content), PDF import (server rendering),
// and every hnote REST write except a bookmark-only PATCH. The sync routes are
// never refused here. The hnote PATCH is decided on its body by the caller.
func restContentWrite(method, path string) bool {
	switch {
	case method == http.MethodPost && (path == "/api/notes" || path == "/api/files"):
		return true
	case readOnly(method):
		return false
	case path == "/api/hnotes/sync/push":
		return false
	case method == http.MethodPut && hnoteSyncBlobRe.MatchString(path):
		return false
	case path == "/api/hnotes" || strings.HasPrefix(path, "/api/hnotes/"):
		return true
	}
	return false
}

// bookmarkOnlyPatch reports whether a PATCH /api/hnotes/{id} body changes only
// is_pinned (the one hnote REST write clients still make). The body is restored
// for the handler either way.
func bookmarkOnlyPatch(r *http.Request) bool {
	raw, err := io.ReadAll(io.LimitReader(r.Body, 1<<20))
	r.Body.Close()
	r.Body = io.NopCloser(bytes.NewReader(raw))
	if err != nil {
		return false
	}
	var body map[string]json.RawMessage
	if err := json.Unmarshal(raw, &body); err != nil {
		return false
	}
	for key := range body {
		if key != "is_pinned" {
			return false
		}
	}
	return true
}

// Gate enforces the encrypted account's rules on /api. Mount it inside the
// /api router, after the bearer-token check. While there is no keyset (or its
// state is plaintext) it changes nothing: old clients keep working unchanged.
//
//   - /api/sync/* and /api/hnotes*: a request without X-Raven-Crypto (or with a
//     version below minClient) gets 426 CLIENT_TOO_OLD;
//   - REST content writes (restContentWrite) get 409 ENCRYPTED_VAULT;
//   - the loaded state rides in the request context (FromContext) for the
//     handlers' blob checks.
//
// The keyset is read only for routes it can affect; /api/keyset itself is
// never gated, since a client must read it to learn it needs to update.
func Gate(load InfoLoader) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			path := r.URL.Path
			if r.Method == http.MethodOptions || !(cryptoGated(path) || restContentWrite(r.Method, path)) {
				next.ServeHTTP(w, r)
				return
			}
			info, err := load(r.Context())
			if err != nil {
				shared.Handler(func(http.ResponseWriter, *http.Request) error { return err })(w, r)
				return
			}
			if info.Encrypting() {
				var refuse *shared.AppError
				switch {
				case cryptoGated(path) && cryptoVersion(r) < max(1, info.MinClient):
					refuse = ClientTooOld()
				case r.Method == http.MethodPatch && hnoteItemRe.MatchString(path) && path != "/api/hnotes/sync":
					if !bookmarkOnlyPatch(r) {
						refuse = EncryptedVault("this account is end-to-end encrypted: only the bookmark of a notebook can be changed here")
					}
				case restContentWrite(r.Method, path):
					refuse = EncryptedVault("this account is end-to-end encrypted: the server can't create or render content; sync it from a raven app instead")
				}
				if refuse != nil {
					shared.Handler(func(http.ResponseWriter, *http.Request) error { return refuse })(w, r)
					return
				}
			}
			next.ServeHTTP(w, r.WithContext(WithInfo(r.Context(), info)))
		})
	}
}
