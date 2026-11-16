package keyset

import (
	"bytes"
	"encoding/base64"
	"errors"
	"strings"
)

// The server never decrypts anything. It only needs to recognise ciphertext
// (so no server feature ever treats it as text) and, in strict mode, check that
// a pushed value is syntactically an envelope under a vault key the keyset
// lists. These helpers implement exactly the key-free part of
// shared/crypto/SPEC.md §6.6 (opening steps 1–3) and the RVB1 magic of §7.

// EnvelopePrefix marks a field envelope on the wire (SPEC §6.4: a value is an
// envelope if and only if it starts with this).
const EnvelopePrefix = "rv1:"

// minEnvelopeBytes is version(1) + kid(2) + wrappedIK(60) + nonce(12) + tag(16).
const minEnvelopeBytes = 91

// BlobMagic starts every encrypted blob (SPEC §7).
var BlobMagic = []byte("RVB1")

var (
	ErrNotEnvelope        = errors.New("not an envelope")
	ErrMalformed          = errors.New("malformed envelope")
	ErrUnsupportedVersion = errors.New("unsupported envelope version")
)

// IsEnvelope reports whether a wire value is ciphertext. It is the server's
// ONE classifier: a value counts only when it parses as an envelope
// (EnvelopeKid: "rv1:", canonical base64url, version 1, ≥ 91 bytes, kid ≠ 0).
// Clients detect by prefix alone (SPEC §6.4) because they then try to open
// it; the server can't open anything, so text that merely starts with "rv1:"
// is plaintext here — for the conflict rule, rollback, the envelope count and
// the share pages alike. That also keeps an account with no keyset exactly as
// before E3 for every value a person could type.
func IsEnvelope(value string) bool {
	_, err := EnvelopeKid(value)
	return err == nil
}

// IsBlob reports whether bytes are an RVB1 encrypted blob.
func IsBlob(data []byte) bool {
	return bytes.HasPrefix(data, BlobMagic)
}

// EnvelopeKid checks an envelope's syntax without any key (SPEC §6.6 steps 1–3:
// prefix, canonical unpadded base64url, version byte 0x01, at least 91 bytes,
// kid ≠ 0) and returns its vault-key id. Whether it decrypts is for clients.
func EnvelopeKid(value string) (int, error) {
	if !strings.HasPrefix(value, EnvelopePrefix) {
		return 0, ErrNotEnvelope
	}
	raw, err := decodeCanonicalBase64URL(value[len(EnvelopePrefix):])
	if err != nil || len(raw) == 0 {
		return 0, ErrMalformed
	}
	if raw[0] != 0x01 {
		return 0, ErrUnsupportedVersion
	}
	if len(raw) < minEnvelopeBytes {
		return 0, ErrMalformed
	}
	kid := int(raw[1])<<8 | int(raw[2])
	if kid == 0 {
		return 0, ErrMalformed
	}
	return kid, nil
}

// fieldKid is the kid a stored or pushed value carries for the re-encrypt
// compare-and-swap: 0 for plaintext (plan §5.3 reserves kid 0 for it) and for
// a value that only looks like an envelope (legacy text starting with "rv1:",
// which the E8 migrator reports instead of guessing, SPEC §6.4).
func fieldKid(value string) int {
	kid, err := EnvelopeKid(value)
	if err != nil {
		return 0
	}
	return kid
}

// RowKid is the lowest kid among a row's encrypted fields: a row that is still
// partly plaintext counts as plaintext (0).
func RowKid(values ...string) int {
	lowest := -1
	for _, v := range values {
		k := fieldKid(v)
		if lowest < 0 || k < lowest {
			lowest = k
		}
	}
	if lowest < 0 {
		return 0
	}
	return lowest
}

// AnyEnvelope reports whether any of the values is ciphertext.
func AnyEnvelope(values ...string) bool {
	for _, v := range values {
		if IsEnvelope(v) {
			return true
		}
	}
	return false
}

// decodeCanonicalBase64URL is RFC 4648 §5 without padding, strict: no padding,
// no characters outside the alphabet, no `len % 4 == 1`, and zero dropped bits
// in the last character (Go's Strict mode rejects non-zero dropped bits).
func decodeCanonicalBase64URL(s string) ([]byte, error) {
	if len(s)%4 == 1 {
		return nil, ErrMalformed
	}
	// Go's decoder skips CR/LF even in Strict mode; the spec allows nothing
	// outside the alphabet.
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			return nil, ErrMalformed
		}
	}
	return base64.RawURLEncoding.Strict().DecodeString(s)
}
