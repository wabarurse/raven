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
| iOS apps | SwiftUI (raven native — notes; ravenh — handwritten notes) |
| Terminal app | Bun + TypeScript + OpenTUI (raven-tui) |

## Repository layout

Three apps (owner decision 2026-11-28), one API and the engines they share:

| Path | What |
|------|------|
| `backend/` | Go API, migrations, compose files |
| `mobile/notes/` | Native SwiftUI iOS notes app "raven native" (`ravenNotes.xcodeproj`; arrives with https://github.com/wabarurse/raven/pull/146) |
| `mobile/hnotes/` | Native SwiftUI iOS handwritten-notes app "ravenh" (`ravenh.xcodeproj`) |
| `mobile/icon.icon` | The app icon both iOS apps use (Icon Composer) |
| `tui/` | Terminal app "raven-tui" (Bun + TypeScript + OpenTUI); quick start in `tui/README.md` |
| `shared/notesEngine/` | Framework-free TypeScript notes engine: local-first sync, knowledge index, editor helpers — raven-tui imports it, and the Swift notes app is golden-tested against it |
| `shared/graph/` | Framework-free graph model, degrees, cohesion, symbols |
| `scripts/` | Root helpers: golden generators (`tui-golden/`), the sync acceptance check (`verify-notes-sync.mjs`), the terminal app's second sync client (`tui-sync/`) |

The Svelte + Tauri desktop app, the Svelte + Capacitor iOS app and their shared Svelte UI were
deleted on 2026-11-28 (`git show 0776b08:<path>` still has them).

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
set it in every client first (raven-tui: `api_token` in `~/.raven/settings.toml`;
ravenh and raven native: Settings → api token), then set it in Dokploy and redeploy — clients already carrying the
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
