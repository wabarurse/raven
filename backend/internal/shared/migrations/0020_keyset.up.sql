-- E2E encryption (plan 2026-11-15-e2e-encryption §3.2, spec shared/crypto/SPEC.md §5):
-- the wrapped keyset is the only key material the server stores. It is one row,
-- an opaque JSON document to the server, read through GET /api/keyset and
-- replaced through PUT /api/keyset with a compare-and-swap on `revision`.
-- The server reads only `state`, `minClient`, `activeKid` and the vault-key ids
-- out of it. No row = the account is not encrypted: every route behaves exactly
-- as it did before this migration.
CREATE TABLE keyset (
    id         SMALLINT    PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    body       TEXT        NOT NULL,
    revision   BIGINT      NOT NULL CHECK (revision >= 1),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TRIGGER keyset_updated_at BEFORE UPDATE ON keyset
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
