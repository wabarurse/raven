---
name: TwoZero Phase 1 Infra
overview: "Stand up the TwoZero v2 Phase 1 infrastructure: Docker Compose stack (postgres, minio, traefik, api, worker), hand-written SQL migrations run via golang-migrate (embedded + auto-run on api startup), and the Go module scaffold with shared libraries (db, storage, crypto, apierror, handler) plus startup validation in both binaries."
todos:
  - id: module-layout
    content: Init Go module github.com/wabarurse/twozero2 and create cmd/internal/feature directory tree with .gitignore and .env.example
    status: pending
  - id: sql-migrations
    content: Hand-write golang-migrate SQL files (0001 tables+indexes, 0002 updated_at function+triggers) with matching .down.sql under internal/shared/migrations
    status: pending
  - id: migrate-runner
    content: Implement internal/shared/migrate.go (go:embed migrations + golang-migrate iofs/postgres RunMigrations)
    status: pending
  - id: docker
    content: Write docker-compose.yml (postgres, minio, traefik, api, worker) and multi-stage Go Dockerfile with poppler-utils
    status: pending
  - id: shared-libs
    content: "Implement internal/shared: db.go, storage.go, crypto.go, apierror.go, handler.go, config.go"
    status: pending
  - id: entrypoints
    content: Implement cmd/api/main.go (RunMigrations on boot + chi + /health + boot validation) and cmd/worker/main.go (boot validation + signal block); go mod tidy
    status: pending
  - id: verify
    content: Build binaries, bring up Compose, verify migrations auto-applied, /health, and ENCRYPTION_KEY validation
    status: pending
  - id: save-plan
    content: Save approved plan to .claude/plans and create .claude/memory-bank.md
    status: in_progress
isProject: false
---

# TwoZero v2 — Phase 1: Infrastructure

Greenfield repo (`github.com/wabarurse/twozero2`). Phase 1 is infrastructure only: no feature CRUD handlers yet (those are Phase 2+). The two Go binaries compile, connect to Postgres + MinIO on boot, validate `ENCRYPTION_KEY`, and serve a health check; everything runs under Docker Compose; the full schema migrates cleanly.

**Migration decision (deviates from TDD):** The TDD specified Drizzle + drizzle-kit, but Drizzle adds no value here — the Go backend "uses pgx directly and never imports Drizzle," and the frontend API types in TDD Section 6 are hand-written rather than inferred from Drizzle. Dragging a Node/TS toolchain into a "single binary, minimal footprint" Go project conflicts with the TDD's own goal. So we use **`golang-migrate`** with plain hand-written `.up.sql`/`.down.sql` files, embedded into the binary via `go:embed` and **auto-run on `twozero-api` startup**. No Node, no `package.json`, no Drizzle. SQL files are the single source of truth.

Verified against current docs: `golang-migrate` is the mature SQL-first standard, embeds via `iofs` source + `postgres` database driver; aws-sdk-go-v2 + MinIO needs `o.BaseEndpoint` + `o.UsePathStyle = true` + static creds; pgxpool is created once in `main` and injected via constructors.

## 1. Repo layout & Go module
1. Init module and tree
   1. `go mod init github.com/wabarurse/twozero2`
   2. Create dirs: `cmd/api`, `cmd/worker`, `internal/shared`, and empty feature dirs (`internal/{notes,hnotes,todos,events,habits,files,emails,connections,categories,subcategories}`) with a `.gitkeep` each so the agreed structure exists.
2. Repo hygiene
   1. `.gitignore` (Go build artifacts, `.env`, local `bin/`).
   2. `.env.example` with all keys from the TDD: `DATABASE_URL`, `S3_ENDPOINT`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`, `S3_BUCKET`, `ENCRYPTION_KEY`, plus `PORT=8080`.

## 2. SQL migrations (golang-migrate, hand-written)
1. Location: `internal/shared/migrations/*.sql` (co-located so `go:embed` can pick them up). Sequential numbering with paired up/down files.
2. `0001_init.up.sql` — full schema from TDD Section 5, translated to plain SQL:
   1. All 12 tables (`categories`, `subcategories`, `notes`, `hnotes`, `todos`, `events`, `habits`, `habit_entries`, `files`, `connections`, `emails`, `email_attachments`) with `id uuid PRIMARY KEY DEFAULT gen_random_uuid()` (native in PG 16, no extension needed).
   2. FK cascade rules per TDD: `category_id`/`subcategory_id` → `ON DELETE SET NULL`; `subcategories.category_id`, `habit_entries.habit_id`, `emails.connection_id`, `email_attachments.email_id` → `ON DELETE CASCADE`.
   3. All indexes from TDD Section 5 verbatim, including the partial `WHERE deleted_at IS NULL` indexes and `emails_message_id_idx` unique on `(connection_id, message_id)`; plus `habit_entries` unique `(habit_id, logged_date)`.
   4. `0001_init.down.sql` — `DROP TABLE ... CASCADE` in reverse dependency order.
3. `0002_updated_at_triggers.up.sql` — `CREATE OR REPLACE FUNCTION set_updated_at()` (TDD Section 5) + a `BEFORE UPDATE` trigger on each table carrying `updated_at`: `notes, hnotes, todos, events, habits, files, emails, connections`.
   1. `0002_updated_at_triggers.down.sql` — drop the 8 triggers + the function.

## 3. Migration runner (`internal/shared/migrate.go`)
1. `//go:embed migrations/*.sql` into an `embed.FS`.
2. `RunMigrations(databaseURL string) error` using `iofs` source + golang-migrate:

```go
//go:embed migrations/*.sql
var migrationsFS embed.FS

func RunMigrations(databaseURL string) error {
    src, err := iofs.New(migrationsFS, "migrations")
    if err != nil { return err }
    m, err := migrate.NewWithSourceInstance("iofs", src, databaseURL)
    if err != nil { return err }
    if err := m.Up(); err != nil && !errors.Is(err, migrate.ErrNoChange) {
        return err
    }
    return nil
}
```
3. Note: golang-migrate's `postgres://` URL works directly with `DATABASE_URL`; only `twozero-api` runs migrations (the worker does not, avoiding a startup race).

## 4. Docker Compose + Dockerfiles
1. `docker-compose.yml` with 5 services from TDD Section 4
   1. `postgres` (`postgres:16-alpine`, `5432:5432`, volume, healthcheck `pg_isready`).
   2. `minio` (`quay.io/minio/minio`, command `server /data --console-address ":9001"`, `9001:9001`, `9000` internal, volume, healthcheck).
   3. `traefik` (`traefik:v3`, ports `80`/`443`, docker provider, router to `twozero-api:8080`).
   4. `twozero-api` (built from Go Dockerfile, internal `8080`, Traefik labels, env from `.env`, `depends_on` postgres+minio healthy).
   5. `twozero-worker` (same image/target, `restart: on-failure`, no ports).
2. `Dockerfile` (multi-stage, shared by both binaries via `--build-arg CMD=api|worker` or two targets)
   1. Builder `golang:1.23-alpine` → `go build ./cmd/<cmd>`.
   2. Runtime `alpine:3.20` + `RUN apk add --no-cache poppler-utils` (needed Phase 4, included now per TDD).
3. Note: Traefik TLS/cert config kept minimal for local (HTTP entrypoint); production cert resolver is a later concern.

## 5. Go shared libraries (`internal/shared`)
1. `db.go` — `NewPool(ctx, url)` via `pgxpool.New` + `pool.Ping`; returns `*pgxpool.Pool`.
2. `storage.go` — MinIO client via `s3.NewFromConfig` with `o.BaseEndpoint = aws.String(S3_ENDPOINT)`, `o.UsePathStyle = true`, static creds; `EnsureBucket(ctx, bucket)` (HeadBucket → CreateBucket if missing); presign helper stub (`PresignGet`, 24h) for later phases.
3. `crypto.go` — AES-256-GCM `Encrypt/Decrypt`; `NewCipher(hexKey)` decodes 64-hex → 32 bytes and returns error (don't let `aes.NewCipher` panic) so boot validation is explicit.
4. `apierror.go` — `AppError` type + `NotFound/Validation/Conflict/InternalError` constructors (TDD Section 7).
5. `handler.go` — `HandlerFunc`/`Handler` adapter + `writeJSON`; envelope helpers `WriteData`/`WriteList`.
6. `config.go` (small) — load + validate env (godotenv in dev), fail fast with clear messages, especially `ENCRYPTION_KEY` length.

## 6. Binary entrypoints with boot validation
1. `cmd/api/main.go`
   1. Load+validate config; build cipher (validates key); **`shared.RunMigrations(cfg.DatabaseURL)`** before serving (fail fast if migrations error); create pgx pool (ping); create MinIO client + `EnsureBucket`.
   2. Chi router with `GET /health` returning `{ "data": { "status": "ok" } }`; graceful shutdown; listen on `:8080`.
2. `cmd/worker/main.go`
   1. Same boot validation (config, cipher, pool, MinIO) but **does not run migrations**. Phase 1: log "worker started", block on signal; the three sync jobs are Phase 5.
3. `go mod tidy` to pin: chi v5, pgx/v5 (+pgxpool), aws-sdk-go-v2 (config, credentials, service/s3), golang-migrate/migrate/v4 (+ `database/postgres`, `source/iofs`), godotenv. (IMAP/oauth2/gomail added in Phase 5.)

## 7. Verification (acceptance for Phase 1)
1. `docker compose up -d postgres minio` → both healthy.
2. `go build ./...` succeeds; `docker compose up --build` brings up api + worker.
3. On api startup, migrations auto-apply; spot-check in TablePlus/psql that all 12 tables, indexes, the `schema_migrations` table, trigger function + 8 triggers exist; api logs successful DB ping + bucket ensure.
4. `curl http://localhost:8080/health` (and via Traefik) returns the ok envelope.
5. Boot with a wrong-length `ENCRYPTION_KEY` exits with a clear validation error (no panic).

## Notes / out of scope
- No feature endpoints, no presigned-URL usage, no IMAP/Google sync in Phase 1 — only scaffolding + connectivity.
- No Node/TypeScript/Drizzle anywhere — pure Go + SQL.
- Per your workflow, once approved I'll save this plan to `.claude/plans/2026-06-11-twozero-phase1-infrastructure.md` before implementing, and create `.claude/memory-bank.md` to track project state.