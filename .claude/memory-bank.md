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

## Local Dev Architecture

- **Postgres + MinIO** live permanently on home server at `10.0.0.171` — never run locally on this dev machine
- **Backend** (`cmd/api/main.go`) can run either:
  - **Locally** (`go run ./cmd/api/main.go` from `backend/`) — reads `backend/.env`, connects via SSH tunnel to DB + S3, serves on `localhost:8080`
  - **Deployed** (Dokploy auto-deploys on `main` push) — serves at `https://twozero-api.wq0x2e82a.com`, connects directly to `10.0.0.171` via docker network
- **Desktop frontend** (`VITE_API_URL`) switches targets via `.env` files:
  - `desktop/.env` → production API (`https://twozero-api.wq0x2e82a.com`) — used when running against deployed backend
  - `desktop/.env.example` → local API (`http://localhost:8080`) — copy to `.env` when testing local backend
- **Rule**: DB and S3 always point to `10.0.0.171` regardless of where the backend runs. Never spin up local Postgres or MinIO.

## Local Dev Session (SSH Tunnel)

Postgres and MinIO are bound to `127.0.0.1` on the server (`docker-compose.yml` ports: `127.0.0.1:5432:5432` and `127.0.0.1:9000:9000`). Access locally via SSH tunnel through Cloudflare Access using project-specific local ports to avoid conflicts with other projects.

| Service | Server port | Local tunnel port |
|---------|-------------|-------------------|
| Postgres | 5432 | **15432** |
| MinIO | 9000 | **19000** |

**SSH config** (`~/.ssh/config`) — already configured:
```
Host ssh.wq0x2e82a.com
    HostName ssh.wq0x2e82a.com
    User wabarurse
    IdentityFile ~/.ssh/wq0x2e82a
    ProxyCommand /opt/homebrew/bin/cloudflared access ssh --hostname %h
```

**Start a local dev session (`backend/Makefile`):**
```bash
# Terminal 1 — keep open (browser opens for Cloudflare 2FA on first connect)
make tunnel

# Terminal 2
make run
```

`backend/.env` uses `localhost:15432` and `localhost:19000`. Deployed Dokploy env vars use `10.0.0.171` directly (set in Dokploy Environment tab, not this file).

## Phase Status
- [x] Phase 1 — Infrastructure ✅ COMPLETE (deployed Jun 11 2026)
- [ ] Phase 2 — Notes + HNotes
- [ ] Phase 3 — Todos, Events, Habits
- [ ] Phase 4 — Files
- [ ] Phase 5 — Connections + Sync
- [ ] Phase 6 — MCP Server (future)
- [ ] Phase 7 — Email (future)

## Deployment (Dokploy)
- Platform: Dokploy on Ubuntu server
- Compose path: `./backend/docker-compose.yml`
- Repo: `wabarurse/twozero2`, branch `main`
- API URL: `https://twozero-api.wq0x2e82a.com`
- MinIO console: `https://twozero-s3.wq0x2e82a.com` (port 9001)
- Postgres: internal only — access via `make tunnel` (SSH through Cloudflare Access, forwards to localhost:15432)
- MinIO: internal only — access via `make tunnel` (forwards to localhost:19000)
- Worker: internal only — no HTTP, no domain
- All env vars set in Dokploy Environment tab (not committed to repo)
- Traefik: Dokploy's built-in `dokploy-traefik` handles routing — no Traefik service in our compose
- `twozero-api` auto-runs migrations on startup before serving traffic
- `twozero-worker` does NOT run migrations (avoids race)

## Deployment Lessons
- Go version in Dockerfile must match `go` directive in `go.mod` (was 1.23 vs 1.26.4 — caused `go mod download` failure)
- `DATABASE_URL` db name must exactly match `POSTGRES_DB` env var
- Do not add manual Traefik labels to compose services — Dokploy Domains tab manages routing via file provider
- Do not expose postgres via a domain — SSH tunnel only
- Worker has no HTTP port and needs no domain entry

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
