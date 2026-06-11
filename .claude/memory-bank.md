# TwoZero v2 — Memory Bank

## Project
Personal self-hosted platform consolidating notes, todos, events, habits, files, and email into a single Go API + worker, backed by PostgreSQL + MinIO, deployed via Docker Compose / Dokploy on an Ubuntu server.

## Module
`github.com/wabarurse/twozero2`

## Stack
- **API**: Go 1.23 + Chi v5, port 8080
- **Worker**: Go 1.23, no port (IMAP IDLE + Google sync jobs — Phase 5)
- **DB**: PostgreSQL 16 (pgx/v5 + pgxpool)
- **Migrations**: golang-migrate/v4, SQL files embedded via `go:embed` in `internal/shared/migrations/`, auto-run by `twozero-api` on startup
- **Storage**: MinIO (S3-compatible) — aws-sdk-go-v2, `UsePathStyle=true`
- **Crypto**: AES-256-GCM, `ENCRYPTION_KEY` = 64 hex chars (32 bytes)
- **Reverse proxy**: Traefik v3
- **Frontend**: Electron + React 19 (desktop), Expo bare + React Native (iOS) — future phases

## Decisions
- **No Drizzle**: TDD originally listed Drizzle, but Go backend never imports it and frontend types are hand-written. Replaced with hand-written `.up.sql`/`.down.sql` files + golang-migrate. Pure Go + SQL, no Node toolchain in the backend repo.
- **Migrations auto-run**: `twozero-api` runs migrations before serving. `twozero-worker` does NOT run migrations (avoids race).
- **No auth in v2**: API is network-accessible without token auth.
- **UUID gen**: `gen_random_uuid()` in PG 16 (no extension, no Go UUID package).
- **`updated_at`**: Set via `BEFORE UPDATE` trigger, never by application code.
- **Soft deletes**: All 7 feature tables carry `deleted_at TIMESTAMPTZ`; all list queries append `WHERE deleted_at IS NULL`.

## Environment Variables
| Var | Notes |
|-----|-------|
| `DATABASE_URL` | postgres:// URL |
| `S3_ENDPOINT` | e.g. `http://minio:9000` |
| `S3_ACCESS_KEY` | MinIO access key |
| `S3_SECRET_KEY` | MinIO secret key |
| `S3_BUCKET` | single bucket name |
| `ENCRYPTION_KEY` | 64 hex chars (32 bytes) — validated at boot |
| `PORT` | default `8080` |

## MinIO Key Prefixes
| Prefix | Content |
|--------|---------|
| `hnotes/{id}/drawing` | Raw PKDrawing binary |
| `hnotes/{id}/preview.png` | PNG rendered on-device |
| `files/{id}/original.{ext}` | Uploaded file |
| `files/{id}/thumbnail.png` | PDF thumbnail (pdftoppm) |
| `email-attachments/{id}/{filename}` | Email attachment |

## Phase Status
- [x] Phase 1 — Infrastructure (current)
- [ ] Phase 2 — Notes + HNotes
- [ ] Phase 3 — Todos, Events, Habits
- [ ] Phase 4 — Files
- [ ] Phase 5 — Connections + Sync
- [ ] Phase 6 — MCP Server (future)
- [ ] Phase 7 — Email (future)

## Key File Locations
- Migrations: `internal/shared/migrations/`
- Shared libs: `internal/shared/` (db, storage, crypto, apierror, handler, config, migrate)
- Feature packages: `internal/{notes,hnotes,todos,events,habits,files,emails,connections,categories,subcategories}/`
- API binary: `cmd/api/main.go`
- Worker binary: `cmd/worker/main.go`

## API Response Envelope
```json
{ "data": { ... } }   // success single
{ "data": [ ... ] }   // success list
{ "code": "NOT_FOUND", "message": "..." }  // error
```

## Error Codes
`NOT_FOUND` | `VALIDATION` | `CONFLICT` | `INTERNAL`
