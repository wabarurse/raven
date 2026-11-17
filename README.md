# raven

Self-hosted personal platform — notes, handwritten notes, files, and email — consolidated into a single Go API, backed by PostgreSQL and MinIO.

## Stack

| Layer | Technology |
|-------|-----------|
| API server | Go 1.23 + Chi v5 |
| Database | PostgreSQL 16 |
| Migrations | golang-migrate (SQL files embedded in binary) |
| File storage | MinIO (S3-compatible) |
| Reverse proxy | Traefik v3 |
| Desktop | Svelte 5 + Tauri 2 (Rust) |
| Mobile | Svelte 5 + Capacitor (iOS) |

## Repository layout

| Path | What |
|------|------|
| `backend/` | Go API, migrations, compose files |
| `desktop/` | Svelte + Tauri desktop app (`src/` shell, `src-tauri/` Rust, `e2e/` Playwright) |
| `mobile/raven/` | Svelte + Capacitor iOS notes app "raven" (`src/`, `ios/`, `e2e/`) |
| `mobile/hnotes/` | Native SwiftUI iOS handwritten-notes app "ravenh" (`ravenh.xcodeproj`) |
| `shared/ui/` | The Svelte UI both apps render: screens, components, data layer, editor, attachments, styles |
| `shared/notesEngine/` | Framework-free notes engine: local-first sync, knowledge index, CodeMirror extensions |
| `shared/graph/` | Framework-free graph model, degrees, cohesion, symbols |
| `tests/` | Fixtures and behaviour matrices shared by the desktop and mobile e2e suites |
| `scripts/` | Root helpers (`link-deps.mjs`, `verify-notes-sync.mjs`) |

`CLAUDE.md` is the working brief (checks, invariants, how to run everything).

## Deployment

### 1. Configure environment

Set `DATABASE_URL`, `S3_*`, and `ENCRYPTION_KEY` (`openssl rand -hex 32`) in
Dokploy's Environment tab. Do not create a checkout `.env`; local development
uses the throwaway `IS_DEV=true` stack described in `CLAUDE.md`.

Set `RAVEN_API_TOKEN` (`openssl rand -hex 32`) to require `Authorization:
Bearer <token>` on every `/api/*` route. `/health`, the public share pages
(`/share/…`, including the attachment bytes they embed at
`GET /api/files/{id}/content|thumbnail`) and the Google OAuth callback stay
open. Unset, the API accepts unauthenticated requests and logs a warning at
startup, so an existing deployment keeps syncing while you roll the token out:
enter it under Settings → api token in the desktop app, the mobile notes app and
ravenh first, then set it in Dokploy and redeploy — clients already carrying the
token never miss a sync, and a wrong or missing token shows as "api token
rejected" in each app's sync status.

Set `DOKPLOY_NETWORK_EXTERNAL=true` in Dokploy so the backend attaches to its
existing `dokploy-network`. When unset, Compose creates an isolated project
network so the same file is safe to run locally and in CI.

### 2. Deploy with Docker Compose

```bash
docker compose up -d
```

The `twozero-api` container runs database migrations automatically on startup, then serves the API on port 8080 via Traefik on `:80`.

### Google account connection

WAB-234 removed todos, events and habits, and with them the Google Calendar /
Tasks delivery worker. What remains is the account connection itself: Settings
→ Google → Connect stores an OAuth grant (encrypted with `ENCRYPTION_KEY`) that
future integrations can use. Nothing is written to or read from Google today.

Create an OAuth 2.0 **Web application** client in Google Cloud (these are OAuth
credentials, not an API key) and add this exact authorized redirect URI:

```text
https://<your-api-domain>/api/connections/google/callback
```

```text
GOOGLE_CLIENT_ID=<web-client-id>.apps.googleusercontent.com
GOOGLE_CLIENT_SECRET=<web-client-secret>
GOOGLE_OAUTH_REDIRECT_URL=https://<your-api-domain>/api/connections/google/callback
```

If the OAuth consent screen is in testing mode, add the Google account as a
test user.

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
```

## Project structure

```
cmd/
  api/          → HTTP API binary (Chi, health check, feature routes)
internal/
  shared/       → db, storage, crypto, apierror, handler, config, migrate
  notes/        → (Phase 2)
  hnotes/
  links/
  sync/
  files/        → (Phase 4)
  connections/  → (Phase 5)
  emails/       → (Phase 7)
internal/shared/migrations/
  0001_init.up.sql                  → Initial tables + indexes
  0002_updated_at_triggers.up.sql   → set_updated_at() function + triggers
  0017_remove_todos_events_habits.up.sql → WAB-234 drops todos/events/habits
```

## Phases

- [x] Phase 1 — Infrastructure (Docker Compose, migrations, shared libs)
- [ ] Phase 2 — Notes + HNotes
- [ ] Phase 4 — Files (PDF thumbnails via pdftoppm)
- [~] Phase 5 — Google OAuth connection only (Calendar/Tasks sync removed in WAB-234); IMAP deferred
- [ ] Phase 6 — MCP Server
- [ ] Phase 7 — Email
