// Package keyset is the server side of raven's end-to-end encryption (plan
// .claude/plans/2026-11-15-e2e-encryption.md, phase E3; format in
// shared/crypto/SPEC.md). The server stores the wrapped keyset as an opaque
// document and switches a few behaviours on its `state`:
//
//   - no keyset, or state "plaintext": every route behaves exactly as before E3;
//   - "migrating" / "encrypted": sync and hnote routes need X-Raven-Crypto
//     (426 CLIENT_TOO_OLD otherwise), REST content writes answer 409
//     ENCRYPTED_VAULT, no server PDF rendering;
//   - "encrypted" only: pushed text fields must be envelopes under a listed,
//     non-retired kid and blob uploads must be RVB1 (422 ENCRYPTION_REQUIRED).
package keyset

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/wabarurse/raven/internal/shared"
)

const (
	StatePlaintext = "plaintext"
	StateMigrating = "migrating"
	StateEncrypted = "encrypted"
)

// Info is what the server reads out of the stored keyset. The zero value is
// "no keyset": a plaintext account.
type Info struct {
	Exists    bool
	State     string
	MinClient int
	ActiveKid int
	// Kids maps every listed vault-key id to whether it is retired.
	Kids     map[int]bool
	Revision int64
}

// Encrypting reports whether the account has left plaintext (S1 or S2): the
// 426 gate, the REST write refusals and the no-server-rendering rules apply.
func (i Info) Encrypting() bool {
	return i.Exists && i.State != StatePlaintext
}

// Strict reports whether pushes must carry only envelopes and RVB1 blobs (S2).
func (i Info) Strict() bool {
	return i.Exists && i.State == StateEncrypted
}

// CheckField is strict mode's check of one pushed text field (note title and
// content, file name, hnote title): a syntactically valid envelope under a kid
// the keyset lists and has not retired (SPEC §5.7.2: the server SHOULD refuse
// envelopes under a retired kid). Outside strict mode every value passes.
func (i Info) CheckField(what, value string) error {
	if !i.Strict() {
		return nil
	}
	kid, err := EnvelopeKid(value)
	if err != nil {
		return EncryptionRequired(what + " is not a valid encrypted envelope")
	}
	retired, listed := i.Kids[kid]
	if !listed {
		return EncryptionRequired(fmt.Sprintf("%s is encrypted under unknown key id %d", what, kid))
	}
	if retired {
		return EncryptionRequired(fmt.Sprintf("%s is encrypted under retired key id %d", what, kid))
	}
	return nil
}

// CheckBlob is strict mode's check of an uploaded blob.
func (i Info) CheckBlob(data []byte) error {
	if i.Strict() && !IsBlob(data) {
		return EncryptionRequired("blob is not an RVB1 encrypted blob")
	}
	return nil
}

// ClientTooOld is the 426 an old client gets once the account is encrypted, so
// it never downloads ciphertext as text nor pushes plaintext (plan §3.2).
func ClientTooOld() *shared.AppError {
	return &shared.AppError{Code: "CLIENT_TOO_OLD", Message: "this account is end-to-end encrypted: update raven to keep syncing", Status: http.StatusUpgradeRequired}
}

// EncryptedVault is the 409 for server-side content writes the encrypted
// account no longer allows (plan §3.3).
func EncryptedVault(msg string) *shared.AppError {
	return &shared.AppError{Code: "ENCRYPTED_VAULT", Message: msg, Status: http.StatusConflict}
}

// EncryptionRequired is strict mode's 422 (plan §3.3).
func EncryptionRequired(msg string) *shared.AppError {
	return &shared.AppError{Code: "ENCRYPTION_REQUIRED", Message: msg, Status: http.StatusUnprocessableEntity}
}

// Querier is satisfied by *pgxpool.Pool and pgx.Tx.
type Querier interface {
	QueryRow(ctx context.Context, sql string, args ...any) pgx.Row
}

// Load reads the keyset. Inside a write transaction pass lock=true: the row is
// read FOR SHARE, so a concurrent PUT that changes the state waits for the
// push (and the push sees the state the PUT committed, never a mix).
func Load(ctx context.Context, q Querier, lock bool) (Info, error) {
	query := `SELECT body, revision FROM keyset WHERE id = 1`
	if lock {
		query += ` FOR SHARE`
	}
	var body string
	var revision int64
	if err := q.QueryRow(ctx, query).Scan(&body, &revision); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return Info{}, nil
		}
		return Info{}, shared.DBError(err)
	}
	info, err := parse([]byte(body))
	if err != nil {
		// A stored keyset always passed parse on PUT; failing now means the row
		// was edited by hand. Refuse to guess the state.
		return Info{}, fmt.Errorf("stored keyset is unreadable: %w", err)
	}
	info.Revision = revision
	return info, nil
}

// document is the slice of SPEC §5.1 the server interprets. Everything else
// (accountId, unlock, wrapped keys, unknown fields) is carried verbatim.
type document struct {
	Format    *json.Number `json:"format"`
	State     *string      `json:"state"`
	MinClient *json.Number `json:"minClient"`
	ActiveKid *json.Number `json:"activeKid"`
	VaultKeys *[]struct {
		Kid     *json.Number `json:"kid"`
		Retired *bool        `json:"retired"`
	} `json:"vaultKeys"`
}

func intField(n *json.Number, name string, lo, hi int64) (int64, error) {
	if n == nil {
		return 0, fmt.Errorf("%s is required", name)
	}
	v, err := n.Int64()
	if err != nil || v < lo || v > hi {
		return 0, fmt.Errorf("%s must be an integer in [%d, %d]", name, lo, hi)
	}
	return v, nil
}

// parse validates the fields the server reads. It is deliberately not the
// client's full §5.3 validation: the server cannot check wraps or salts, and
// must not reject a future format addition it doesn't understand.
func parse(body []byte) (Info, error) {
	dec := json.NewDecoder(bytes.NewReader(body))
	dec.UseNumber()
	var doc document
	if err := dec.Decode(&doc); err != nil {
		return Info{}, errors.New("keyset must be a JSON object")
	}
	if dec.More() {
		return Info{}, errors.New("keyset must be a single JSON object")
	}
	format, err := intField(doc.Format, "format", 1, 1)
	if err != nil || format != 1 {
		return Info{}, errors.New("format must be 1")
	}
	if doc.State == nil || (*doc.State != StatePlaintext && *doc.State != StateMigrating && *doc.State != StateEncrypted) {
		return Info{}, errors.New("state must be plaintext, migrating or encrypted")
	}
	minClient, err := intField(doc.MinClient, "minClient", 1, 1<<31-1)
	if err != nil {
		return Info{}, err
	}
	activeKid, err := intField(doc.ActiveKid, "activeKid", 1, 65535)
	if err != nil {
		return Info{}, err
	}
	if doc.VaultKeys == nil || len(*doc.VaultKeys) == 0 {
		return Info{}, errors.New("vaultKeys must be a non-empty array")
	}
	kids := map[int]bool{}
	for _, vk := range *doc.VaultKeys {
		kid, err := intField(vk.Kid, "vaultKeys[].kid", 1, 65535)
		if err != nil {
			return Info{}, err
		}
		if _, dup := kids[int(kid)]; dup {
			return Info{}, fmt.Errorf("vaultKeys lists kid %d twice", kid)
		}
		kids[int(kid)] = vk.Retired != nil && *vk.Retired
	}
	retired, listed := kids[int(activeKid)]
	if !listed || retired {
		return Info{}, errors.New("activeKid must be a listed, non-retired kid")
	}
	return Info{Exists: true, State: *doc.State, MinClient: int(minClient), ActiveKid: int(activeKid), Kids: kids}, nil
}

// crockford is the Secret Key / account id alphabet (SPEC §3.1).
const crockford = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

// canonicalStdBase64 decodes RFC 4648 §4 with padding, canonical only (SPEC §1).
func canonicalStdBase64(s string, size int) bool {
	if len(s)%4 != 0 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '+' || c == '/' || c == '=') {
			return false
		}
	}
	raw, err := base64.StdEncoding.Strict().DecodeString(s)
	return err == nil && len(raw) == size
}

// shapeDoc is the part of SPEC §5.1 checked on PUT beyond what parse reads.
type shapeDoc struct {
	AccountID *string `json:"accountId"`
	Unlock    *struct {
		TwoSKD *struct {
			KDF *struct {
				Alg        *string      `json:"alg"`
				Iterations *json.Number `json:"iterations"`
				Salt       *string      `json:"salt"`
			} `json:"kdf"`
		} `json:"2skd"`
	} `json:"unlock"`
	VaultKeys []struct {
		Kid       json.Number `json:"kid"`
		CreatedAt *string     `json:"createdAt"`
		Wrapped   *struct {
			TwoSKD *string `json:"2skd"`
		} `json:"wrapped"`
	} `json:"vaultKeys"`
}

// checkShape is the server's basic §5.3 check on a PUT body, so a buggy client
// or a token holder can't store something no device could ever unlock: an
// account id of 6 alphabet characters, a 2skd unlock with a kdf (for
// pbkdf2-sha256: iterations in [650000, 10000000] and a 16-byte salt), and a
// 60-byte 2skd wrap plus a createdAt string on every vault key. Unknown fields,
// unlock methods and a future kdf name are left to clients.
func checkShape(body []byte) (accountID string, err error) {
	dec := json.NewDecoder(bytes.NewReader(body))
	dec.UseNumber()
	var doc shapeDoc
	if err := dec.Decode(&doc); err != nil {
		return "", errors.New("keyset must be a JSON object")
	}
	if doc.AccountID == nil || len(*doc.AccountID) != 6 || strings.Trim(*doc.AccountID, crockford) != "" {
		return "", errors.New("accountId must be 6 characters of 0-9A-Z without I, L, O, U")
	}
	if doc.Unlock == nil || doc.Unlock.TwoSKD == nil || doc.Unlock.TwoSKD.KDF == nil || doc.Unlock.TwoSKD.KDF.Alg == nil {
		return "", errors.New("unlock.2skd.kdf.alg is required")
	}
	kdf := doc.Unlock.TwoSKD.KDF
	if *kdf.Alg == "pbkdf2-sha256" {
		if _, err := intField(kdf.Iterations, "unlock.2skd.kdf.iterations", 650000, 10000000); err != nil {
			return "", err
		}
		if kdf.Salt == nil || !canonicalStdBase64(*kdf.Salt, 16) {
			return "", errors.New("unlock.2skd.kdf.salt must be canonical base64 of 16 bytes")
		}
	}
	for _, vk := range doc.VaultKeys {
		if vk.CreatedAt == nil {
			return "", fmt.Errorf("vaultKeys[kid %s].createdAt must be a string", vk.Kid)
		}
		if vk.Wrapped == nil || vk.Wrapped.TwoSKD == nil || !canonicalStdBase64(*vk.Wrapped.TwoSKD, 60) {
			return "", fmt.Errorf("vaultKeys[kid %s].wrapped.2skd must be canonical base64 of 60 bytes", vk.Kid)
		}
	}
	return *doc.AccountID, nil
}

// checkSuccession compares a new keyset with the stored one, the way every
// SPEC operation evolves it (§5.5 rotate/change secrets, §5.7 re-key, drop
// retired): the account id never changes, activeKid never goes down, a kid
// that isn't retired never disappears, and a retired kid never comes back
// un-retired. Anything else is not a keyset any client would write.
func checkSuccession(fromAccount, toAccount string, from, to Info) error {
	if fromAccount != toAccount {
		return errors.New("accountId can't change")
	}
	if to.ActiveKid < from.ActiveKid {
		return fmt.Errorf("activeKid can't go down (%d → %d)", from.ActiveKid, to.ActiveKid)
	}
	for kid, retired := range from.Kids {
		nowRetired, listed := to.Kids[kid]
		if !listed && !retired {
			return fmt.Errorf("vault key %d isn't retired and can't be dropped", kid)
		}
		if listed && retired && !nowRetired {
			return fmt.Errorf("vault key %d is retired and stays retired", kid)
		}
	}
	return nil
}
