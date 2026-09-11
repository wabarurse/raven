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

Set `DATABASE_URL`, `S3_*`, and `ENCRYPTION_KEY` (`openssl rand -hex 32`) in
Dokploy's Environment tab. Do not create a checkout `.env`; local development
uses the throwaway `IS_DEV=true` stack described in `CLAUDE.md`.

Set `DOKPLOY_NETWORK_EXTERNAL=true` in Dokploy so the backend attaches to its
existing `dokploy-network`. When unset, Compose creates an isolated project
network so the same file is safe to run locally and in CI.

### 2. Deploy with Docker Compose

```bash
docker compose up -d
```

The `twozero-api` container runs database migrations automatically on startup, then serves the API on port 8080 via Traefik on `:80`.

### Google Calendar and Tasks

Create an OAuth 2.0 **Web application** client in Google Cloud (these are OAuth
credentials, not an API key), enable the **Google Calendar API** and
**Google Tasks API**, and add this exact authorized redirect URI:

```text
https://<your-api-domain>/api/connections/google/callback
```

Configure the same client for both the API and worker containers:

```text
GOOGLE_CLIENT_ID=<web-client-id>.apps.googleusercontent.com
GOOGLE_CLIENT_SECRET=<web-client-secret>
GOOGLE_OAUTH_REDIRECT_URL=https://<your-api-domain>/api/connections/google/callback
GOOGLE_SYNC_INTERVAL=1m  # optional; defaults to one minute
```

If the OAuth consent screen is in testing mode, add the Google account as a
test user. Restart the API and worker, then open desktop **Settings → Google →
Connect**. One consent grants Calendar and Tasks together; tokens are encrypted
at rest with `ENCRYPTION_KEY`.

TwoZero is the source of truth: its events and todos are published to the
primary Google Calendar and default Google Tasks list, including local edits,
completions, and deletes. Completing a TwoZero habit publishes a completed
Google Task. Items created directly in Google are never imported, and Google
edits, completions, or deletions never change TwoZero records (WAB-181).

The worker still reads Google delivery markers to recover interrupted writes
without duplicates and protect Google originals from legacy imports. These
reads do not merge Google content into TwoZero. A Google copy deleted remotely
stays deleted until the next local edit recreates it. Rows that an earlier
version imported are removed by migration `0012` and the worker's marker check
(WAB-188), with their Google links cleared before any outbound deletion.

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
  worker/       → Background worker (Google Calendar + Tasks sync)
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
- [~] Phase 5 — Google OAuth + Calendar/Tasks sync complete; IMAP deferred
- [ ] Phase 6 — MCP Server
- [ ] Phase 7 — Email
