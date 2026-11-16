package keyset

import (
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/wabarurse/raven/internal/keyset/keysettest"
)

// The server's syntax check must agree with the shared vectors
// (shared/crypto/vectors, SPEC §6.6) on everything that can be decided
// without a key: every sealed envelope passes, every "malformed" or
// "unsupported_version" one fails, and "detect" agrees with IsEnvelope.

func readVectors(t *testing.T, name string, into any) {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join("..", "..", "..", "shared", "crypto", "vectors", name))
	if err != nil {
		t.Fatalf("read %s: %v", name, err)
	}
	if err := json.Unmarshal(raw, into); err != nil {
		t.Fatalf("parse %s: %v", name, err)
	}
}

type envelopeVectors struct {
	Vault struct {
		VaultKeys map[string]string `json:"vault_keys"`
	} `json:"vault"`
	Seal []struct {
		Name     string `json:"name"`
		Kid      int    `json:"kid"`
		Envelope string `json:"envelope"`
	} `json:"seal"`
	OpenErrors []struct {
		Name     string `json:"name"`
		Envelope string `json:"envelope"`
		Error    string `json:"error"`
	} `json:"open_errors"`
	Detect []struct {
		Input      string `json:"input"`
		IsEnvelope bool   `json:"is_envelope"`
	} `json:"detect"`
}

func TestEnvelopeSyntaxMatchesSharedVectors(t *testing.T) {
	var v envelopeVectors
	readVectors(t, "envelope.json", &v)
	if len(v.Seal) == 0 || len(v.OpenErrors) == 0 || len(v.Detect) == 0 {
		t.Fatal("vectors missing")
	}
	for _, c := range v.Seal {
		kid, err := EnvelopeKid(c.Envelope)
		if err != nil || kid != c.Kid {
			t.Errorf("seal %q: kid=%d err=%v, want kid %d", c.Name, kid, err, c.Kid)
		}
	}
	checked := 0
	for _, c := range v.OpenErrors {
		_, err := EnvelopeKid(c.Envelope)
		switch c.Error {
		case "malformed":
			if strings.Contains(c.Name, "UTF-8") {
				continue // found only after decryption: a client-side check
			}
			checked++
			if !errors.Is(err, ErrMalformed) && !errors.Is(err, ErrNotEnvelope) {
				t.Errorf("open_errors %q: err=%v, want malformed", c.Name, err)
			}
		case "unsupported_version":
			checked++
			if !errors.Is(err, ErrUnsupportedVersion) {
				t.Errorf("open_errors %q: err=%v, want unsupported_version", c.Name, err)
			}
		case "unknown_kid":
			// Syntax is fine; strict mode refuses it against the keyset's kids.
			kid, err := EnvelopeKid(c.Envelope)
			if err != nil {
				t.Errorf("open_errors %q: %v", c.Name, err)
			}
			if _, ok := v.Vault.VaultKeys[itoa(kid)]; ok {
				t.Errorf("open_errors %q: kid %d is in the vault", c.Name, kid)
			}
		}
	}
	if checked < 5 {
		t.Fatalf("only %d syntax vectors checked", checked)
	}
	// Clients detect by prefix (SPEC §6.4); the server's classifier is the
	// stricter "parses as an envelope", so it may only ever be a subset.
	for _, c := range v.Detect {
		if strings.HasPrefix(c.Input, EnvelopePrefix) != c.IsEnvelope {
			t.Errorf("detect %q: prefix rule disagrees", c.Input)
		}
		if IsEnvelope(c.Input) && !c.IsEnvelope {
			t.Errorf("detect %q: server calls a non-envelope an envelope", c.Input)
		}
	}
	for _, c := range v.Seal {
		if !IsEnvelope(c.Envelope) {
			t.Errorf("seal %q: not classified as an envelope", c.Name)
		}
	}
}

func itoa(n int) string {
	b, _ := json.Marshal(n)
	return string(b)
}

func TestBlobMagicMatchesSharedVectors(t *testing.T) {
	var v struct {
		Vectors []struct {
			Blob string `json:"ciphertext_hex"`
		} `json:"vectors"`
	}
	readVectors(t, "blob.json", &v)
	seen := 0
	for _, c := range v.Vectors {
		if c.Blob == "" {
			continue
		}
		raw, err := hex.DecodeString(c.Blob)
		if err != nil {
			t.Fatal(err)
		}
		seen++
		if !IsBlob(raw) {
			t.Errorf("vector blob not recognised as RVB1")
		}
	}
	if seen == 0 {
		t.Fatal("blob.json vectors carry no ciphertext_hex")
	}
	if !IsBlob([]byte("RVB1\x00rest")) || IsBlob([]byte("%PDF-1.7")) || IsBlob(nil) {
		t.Fatal("IsBlob")
	}
}

func TestEnvelopeKidRejectsNonCanonicalBase64(t *testing.T) {
	good := keysettest.Envelope(3, 10)
	if kid, err := EnvelopeKid(good); err != nil || kid != 3 {
		t.Fatalf("good envelope: %d %v", kid, err)
	}
	for name, bad := range map[string]string{
		"padding":    good + "=",
		"newline":    good[:20] + "\n" + good[20:],
		"std alpha":  strings.Replace(good, good[10:11], "+", 1),
		"len%4==1":   good + strings.Repeat("A", (5-len(good)%4)%4),
		"empty":      "rv1:",
		"short":      "rv1:" + strings.Repeat("A", 40),
		"kid zero":   keysettest.Envelope(0, 10),
		"plain text": "meeting notes",
	} {
		if _, err := EnvelopeKid(bad); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

func TestRowKidTreatsPlaintextAsZero(t *testing.T) {
	e1, e2 := keysettest.Envelope(1, 5), keysettest.Envelope(2, 5)
	cases := []struct {
		values []string
		want   int
	}{
		{[]string{"title", "body"}, 0},
		{[]string{e1, "body"}, 0},
		{[]string{e1, e1}, 1},
		{[]string{e2, e2}, 2},
		{[]string{e1, e2}, 1},
		{[]string{"rv1:not-really"}, 0},
		{nil, 0},
	}
	for i, c := range cases {
		if got := RowKid(c.values...); got != c.want {
			t.Errorf("case %d: RowKid = %d, want %d", i, got, c.want)
		}
	}
}
