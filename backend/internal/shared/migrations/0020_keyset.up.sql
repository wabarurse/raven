-- E2E encryption (plan 2026-11-15-e2e-encryption §3.2, spec shared/crypto/SPEC.md §5):
-- the wrapped keyset is the only key material the server stores. It is one row,
-- an opaque JSON document to the server, read through GET /api/keyset and
-- replaced through PUT /api/keyset with a compare-and-swap on `revision`.
-- The server reads only `state`, `minClient`, `activeKid` and the vault-key ids
-- out of it, and checks its shape. No row = the account is not encrypted: every
-- route behaves exactly as it did before this migration.
CREATE TABLE keyset (
    id         SMALLINT    PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    body       TEXT        NOT NULL,
    revision   BIGINT      NOT NULL CHECK (revision >= 1),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TRIGGER keyset_updated_at BEFORE UPDATE ON keyset
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Every revision ever stored, append-only, so a bad write (a buggy client, a
-- token holder) can be undone by hand: copy an older body back with a fresh
-- revision. Written in the same transaction as the keyset row.
CREATE TABLE keyset_history (
    revision   BIGINT      PRIMARY KEY CHECK (revision >= 1),
    body       TEXT        NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE FUNCTION keyset_history_append_only() RETURNS trigger AS $$
BEGIN
    RAISE EXCEPTION 'keyset_history is append-only';
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER keyset_history_no_rewrite BEFORE UPDATE OR DELETE ON keyset_history
    FOR EACH ROW EXECUTE FUNCTION keyset_history_append_only();
