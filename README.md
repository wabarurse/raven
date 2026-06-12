# twozero2

Self-hosted personal platform — notes, handwritten notes, todos, events, habits, files, and email — consolidated into a single Go API + worker, backed by PostgreSQL and MinIO.

## Stack

| Layer | Technology |
|-------|-----------|
| API server | Go 1.23 + Chi v5 |
| Database | PostgreSQL 16 |
| Migrations | golang-migrate (SQL files embedded in binary) |
| File storage | MinIO (S3-compatible) |
| Reverse proxy | Traefik v3 |
| Desktop | Electron + React 19 *(future)* |
| Mobile | Expo (bare) + React Native *(future)* |

## Deployment

### 1. Configure environment

```bash
cp .env.example .env
# Edit .env — set DATABASE_URL, S3_*, ENCRYPTION_KEY (openssl rand -hex 32)
```

### 2. Deploy with Docker Compose

```bash
docker compose up -d
```

The `twozero-api` container runs database migrations automatically on startup, then serves the API on port 8080 via Traefik on `:80`.

### 3. pgAdmin (database GUI)

After deploying, add a domain in Dokploy's Domains tab (e.g. `twozero-pgadmin.wq0x2e82a.com`, Port 80, HTTPS + Let's Encrypt) — same flow as the MinIO console domain.

Login with `PGADMIN_DEFAULT_EMAIL` / `PGADMIN_DEFAULT_PASSWORD` from `.env`. The Postgres connection is pre-registered via `servers.json` — no manual server setup needed on first launch.

### 4. Health check

```bash
curl http://localhost/health
# {"data":{"status":"ok"}}
```

## Development

```bash
# Run only infra dependencies
docker compose up -d postgres minio

# Run the API locally
go run ./cmd/api

# Run the worker locally
go run ./cmd/worker
```

## Project structure

```
cmd/
  api/          → HTTP API binary (Chi, health check, future feature routes)
  worker/       → Background worker (IMAP IDLE, Google sync — Phase 5)
internal/
  shared/       → db, storage, crypto, apierror, handler, config, migrate
  categories/   → (Phase 2)
  subcategories/
  notes/
  hnotes/
  todos/        → (Phase 3)
  events/
  habits/
  files/        → (Phase 4)
  connections/  → (Phase 5)
  emails/       → (Phase 7)
internal/shared/migrations/
  0001_init.up.sql                  → All 12 tables + indexes
  0002_updated_at_triggers.up.sql   → set_updated_at() function + 8 triggers
```

## Phases

- [x] Phase 1 — Infrastructure (Docker Compose, migrations, shared libs)
- [ ] Phase 2 — Notes + HNotes
- [ ] Phase 3 — Todos, Events, Habits
- [ ] Phase 4 — Files (PDF thumbnails via pdftoppm)
- [ ] Phase 5 — Connections + Google/IMAP sync
- [ ] Phase 6 — MCP Server
- [ ] Phase 7 — Email
