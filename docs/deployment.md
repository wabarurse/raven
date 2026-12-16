# Deployment

How the raven API is deployed, plus the project layout of the backend. For local development
(no secrets, no `.env`) see "Local setup" in the root `README.md` and `CLAUDE.md`.

## Stack

| Layer | Technology |
|-------|-----------|
| API server | Go 1.26 + Chi v5 (`backend/`) |
| Database | PostgreSQL 16 |
| Migrations | golang-migrate (SQL files embedded in the binary, run by `twozero-api` on startup) |
| File storage | MinIO (S3-compatible) |
| Reverse proxy | Traefik, through Dokploy |
| iOS apps | SwiftUI (raven native: notes; ravenink: handwritten notes, Swift + Metal) |
| Terminal app | Bun + TypeScript + OpenTUI (raven-tui) |

## Compose files

All in `backend/`:

- `docker-compose.yml`: the API (`twozero-api`) together with its own Postgres, MinIO and pgAdmin.
- `docker-compose.api.yml`: the API alone (`raven-api`), for Postgres and MinIO that already run
  elsewhere (the shared `infra-postgres` / `infra-minio` on the external `dokploy-network`).
  Every required value uses `${VAR:?}`, so a missing one fails the deploy instead of falling back to a dev value.
- `docker-compose.local.yml`: throwaway local credentials for the first file (it `extends` it).
  Not for production.

The steps below describe `docker-compose.yml`; with `docker-compose.api.yml` the Postgres, MinIO and
pgAdmin parts do not apply and `DATABASE_URL`, `S3_ENDPOINT`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`,
`S3_BUCKET`, `ENCRYPTION_KEY`, `API_PUBLIC_BASE_URL` and `RAVEN_API_TOKEN` are all required.

## 1. Configure environment

Set `DATABASE_URL`, `S3_*`, `API_PUBLIC_BASE_URL` (the public API domain, embedded in file and share
URLs) and `ENCRYPTION_KEY` (`openssl rand -hex 32`) in Dokploy's Environment tab. Do not create a
checkout `.env`; local development uses the throwaway `IS_DEV=true` stack described in `CLAUDE.md`.

Set `RAVEN_API_TOKEN` (`openssl rand -hex 32`) to require `Authorization:
Bearer <token>` on every `/api/*` route. `/health`, the public share pages
(`/share/…`, including the attachment bytes they embed at
`GET /api/files/{id}/content|thumbnail`) and the Google OAuth callback stay
open. Unset, the API accepts unauthenticated requests and logs a warning at
startup, so an existing deployment keeps syncing while you roll the token out:
set it in every client first (raven-tui: `api_token` in `~/.raven/settings.toml`;
ravenink and raven native: Settings → api token), then set it in Dokploy and redeploy — clients already carrying the
token never miss a sync, and a wrong or missing token shows as "api token
rejected" in each app's sync status.

With `docker-compose.yml`, set `DOKPLOY_NETWORK_EXTERNAL=true` in Dokploy so the backend attaches to its
existing `dokploy-network`. When unset, Compose creates an isolated project
network so the same file is safe to run locally and in CI. `docker-compose.api.yml` always joins the
external `dokploy-network`.

## 2. Deploy with Docker Compose

```bash
docker compose -f backend/docker-compose.yml up -d
```

The `twozero-api` container runs database migrations automatically on startup, then serves the API on container port 8080; Traefik (Dokploy's Domains tab) routes the public domain to it.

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

## 3. pgAdmin (database GUI)

Only with `docker-compose.yml`. After deploying, add a domain in Dokploy's Domains tab (e.g. `twozero-pgadmin.wq0x2e82a.com`, Port 80, HTTPS + Let's Encrypt) — same flow as the MinIO console domain.

Login with `PGADMIN_DEFAULT_EMAIL` / `PGADMIN_DEFAULT_PASSWORD` from Dokploy's Environment tab. The Postgres connection is pre-registered via `servers.json` — no manual server setup needed on first launch.

## 4. Health check

```bash
curl https://<your-api-domain>/health
# {"data":{"status":"ok"}}
```

Against a local API (`make dev`) use `http://localhost:8080/health`.

## Replacing ravenh with ravenink (deploy order)

ravenink (`mobile/ink`) is the handwritten-notes app; the PencilKit app ravenh was removed from the repo. Nothing below is done by the build: each step is the owner's.
1. In ravenh (still installed) make sure the sync status shows nothing pending, and restore any notebook still in its trash: the importer reads the server, and the server hides trashed notebooks.
2. Deploy the backend with migration `0020_ink_notebooks` (Dokploy). Check: `GET /api/inknotes/sync/snapshot` with the token answers `200` and `{"data":{"notebooks":[],…}}`.
3. Install ravenink on the iPad (it has its own bundle id and installs beside ravenh). Settings → the same server address and api token as ravenh.
4. Settings → Import from ravenh → Import notebooks. Read the summary, open a few notebooks and compare with ravenh. The imported notebooks sync up to `/api/inknotes` (raven-tui then lists them).
   Running the import again is safe: nothing is duplicated, and ravenh's notebooks on the server are only read.
5. Keep ravenh and the server's hnotes tables for as long as you like.
6. Only after you have confirmed the import on the iPad: delete ravenh from the iPad, then a later change removes `backend/internal/hnotes` and its tables.

## Project structure

```
backend/
  cmd/api/        → HTTP API binary (Chi, health check, routes)
  internal/
    shared/       → db, storage, crypto, apierror, handler, config, migrate, auth (RAVEN_API_TOKEN)
    notes/        → notes
    sync/         → delta sync for notes and files (push / pull)
    files/        → attachments (MinIO, PDF thumbnails via pdftoppm)
    links/        → links between entities
    share/        → public note pages and graph pages (outside /api, HTML)
    connections/  → Google OAuth connection, Linear accounts
    hnotes/       → ravenh's server notebooks (read-only source for ravenink's import; removed later)
    inknotes/     → ravenink notebooks and their sync (/api/inknotes)
    emails/       → empty, reserved (no email support yet)
  internal/shared/migrations/   → `.up.sql` / `.down.sql` pairs, 0001 … 0020
    0001_init.up.sql                       → initial tables + indexes
    0002_updated_at_triggers.up.sql        → set_updated_at() function + triggers
    0017_remove_todos_events_habits.up.sql → WAB-234 drops todos/events/habits
    0020_ink_notebooks.up.sql              → ravenink notebooks
mobile/notes/     → raven native (SwiftUI notes app)
mobile/ink/       → ravenink (SwiftUI + Metal handwritten notes, ink engine)
tui/              → raven-tui (Bun + TypeScript + OpenTUI)
```

## Status of the old plan

The old "Phases" checklist is gone. What the API serves today: notes, delta sync, files (with PDF
thumbnails), links, public share pages, the Google OAuth connection (Linear accounts too), hnotes
(until the import is confirmed) and ravenink's notebooks. Not built: an MCP server and email (IMAP deferred).
