# Deployment

`backend/docker-compose.yml` runs the `twozero-api` container (Go) with its own Postgres, MinIO and pgAdmin, through Docker Compose (Dokploy). It runs the database migrations on start. Local development needs none of this: see "Local setup" in the `README.md`.

## 🚪 Two doors

The `twozero-api` process listens twice:

| Door | Port in the container | Who reaches it | What it serves |
|------|----------------------|----------------|----------------|
| public | `8080` (`PUBLIC_ADDR`) | anyone, through the Dokploy domain | a shared note at `https://<your-api-domain>/<note id>`, `/health`, the images of shared notes. Every `/api/...` answers `404` |
| private | `8081` (`PRIVATE_ADDR`) | only your tailnet | the full API (sync, notes, files, ...) |

A note id that is private, deleted or unknown gives the same `404`. Old links, `/share/note/<id>`, redirect to `/<id>`.

The private door is published on the host's `127.0.0.1` only, so nothing outside the machine can reach it until you put it on the tailnet. Who can then reach it is your tailnet ACL (just you, or the members you allow), same as orca-sync. There is no Tailscale container, no auth key, and the app does not talk to Tailscale.

### Put the private door on the tailnet

Once, on the Dokploy host, with the port you set as `BACKEND_PRIVATE_PORT` (pick a free one, e.g. `8443`):

```sh
sudo tailscale serve --bg --https 8443 http://127.0.0.1:8443
```

The apps then use `https://<host>.<tailnet>.ts.net:8443`, e.g. `https://0x2e82a.tailc92ff8.ts.net:8443`. From a device on the tailnet:

```sh
curl https://0x2e82a.tailc92ff8.ts.net:8443/health
```

Also set `API_PRIVATE_BASE_URL` to that URL, so the file and notebook links the API hands out work on the tailnet.

### Deploy order (no gap)

The apps move to the tailnet URL first, so the domain keeps its `/api` until they have. Five changes, in this order. They span two releases of the stack: the split release (the backend with two doors and the apps that move to the tailnet URL but still send a token they hold) and the release without the token. Steps 1-3 use the first, steps 4-5 the second.

1. **Deploy the backend with the two doors** (the split release). In Dokploy set `BACKEND_PRIVATE_PORT` (e.g. `8443`) and `KEEP_PUBLIC_API=true`, leave `API_PRIVATE_BASE_URL` empty, then deploy. The domain still answers everything it did, token included; the private door is now up on `127.0.0.1`.
2. **Put the private door on the tailnet:** on the host run the `tailscale serve` command above, then check from a device on the tailnet: the `/health` call above answers and `https://<tailnet url>/api/notes` answers `200` (with your token while `RAVEN_API_TOKEN` is set).
3. **Install the apps of the split release** that point at the tailnet URL (raven native, ravenink, raven-tui) and let each one sync once. Not the builds without the token yet: while `RAVEN_API_TOKEN` is set they get `401` (a sync error; notes stay queued on the device) until step 4, and they delete the Keychain token, so going back to an older build needs a server without the token too. Turn Tailscale on first: off the tailnet an app says "can't reach server — on tailscale?" and keeps your notes locally. Each app moves a saved old-domain address to the tailnet URL by itself, keeping its place in the sync, and still sends a token it already holds until step 4.
4. **Deploy the backend without the token** (the release after the apps). In Dokploy set `API_PRIVATE_BASE_URL` to the tailnet URL, then deploy. `RAVEN_API_TOKEN` and `KEEP_PUBLIC_API` are gone from the code, so delete both from Dokploy's Environment tab (left set, they are ignored). The domain now answers only shared notes, `/health` and the images of shared notes: check that a shared note's link `https://<your-api-domain>/<note id>` opens with its images, `curl -i https://<your-api-domain>/api/notes` answers `404`, and an old `/share/note/<id>` link redirects. The apps of step 3 keep working: the server ignores the token they still send.
5. **Install the apps without the token** (same release as step 4). They delete their old Keychain token when they start (raven native, ravenink); raven-tui ignores `api_token` in its `settings.toml` (delete the line whenever you like).

An app still pointed at the domain gets `404` after step 4 (it says it can't reach the server), so do step 3 on every device first.

Without `PRIVATE_ADDR` the process refuses to start outside a dev run (`IS_DEV=true`): with no token the API must never share the public listener.

## 🔧 Environment

Set these in Dokploy's Environment tab. Never create a `.env` in the checkout.

| Name | What it is | How to make it |
|------|-----------|----------------|
| `DATABASE_URL` | Postgres connection string | `postgres://<user>:<password>@postgres:5432/<db>?sslmode=disable` |
| `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` | Postgres login and database; must match `DATABASE_URL` | pick them (default `twozero`) |
| `S3_ACCESS_KEY`, `S3_SECRET_KEY` | MinIO login | pick two |
| `S3_BUCKET` | bucket name | `twozero2` |
| `API_PUBLIC_BASE_URL` | the Dokploy domain, used in share links and the images of shared notes | `https://<your-api-domain>` |
| `API_PRIVATE_BASE_URL` | the tailnet URL, used in the file and notebook links the API returns (empty = `API_PUBLIC_BASE_URL`) | `https://<host>.<tailnet>.ts.net:<port>` |
| `BACKEND_PRIVATE_PORT` | host port of the private door, bound to `127.0.0.1`; must be fixed to match `tailscale serve` (`0` = ephemeral, for local runs) | pick a free port |
| `DOKPLOY_NETWORK_EXTERNAL` | join Dokploy's existing network | `true` |
| `PGADMIN_DEFAULT_EMAIL`, `PGADMIN_DEFAULT_PASSWORD` | pgAdmin login | pick two |

There is no API token: the tailnet is the access control (the ACL of the machine that runs `tailscale serve`).

## 🚀 Deploy

Press Deploy in Dokploy, or run:

```sh
docker compose -f backend/docker-compose.yml up -d
```

Check it:

```sh
curl https://<your-api-domain>/health
```

It answers `{"data":{"status":"ok"}}`.

`backend/docker-compose.api.yml` runs the API alone, against Postgres and MinIO that run elsewhere on `dokploy-network`. It then also needs `S3_ENDPOINT` (e.g. `http://infra-minio:9000`); the `POSTGRES_*`, `DOKPLOY_NETWORK_EXTERNAL` and the pgAdmin pair do not apply, `S3_PUBLIC_ENDPOINT` is optional, and every other value is required.

## 🧩 Extras

**pgAdmin.** In Dokploy's Domains tab add a domain for the `pgadmin` service (port 80, HTTPS). Log in with `PGADMIN_DEFAULT_EMAIL` and `PGADMIN_DEFAULT_PASSWORD`; the Postgres server is already registered (`backend/servers.json`: user `wabarurse`, database `twozero2`).

## 🔀 Replacing ravenh with ravenink

Each step is yours; the build does none of them.

1. In ravenh, check nothing is waiting to sync and restore any trashed notebook you want (the server hides trashed ones).
2. Deploy the backend with migration `0020_ink_notebooks`; `GET /api/inknotes/sync/snapshot` on the tailnet URL must answer `200`.
3. Install ravenink beside ravenh; its server address is already the tailnet URL (no key to enter).
4. Settings → Import from ravenh → Import notebooks; open a few and compare. Running it again is safe.
5. Keep ravenh and the server's hnotes tables for as long as you like.
6. Once you have confirmed the import, delete ravenh from the iPad; a later change drops the hnotes tables.

## 📁 ravenink folders (migration 0023)

Deploy the backend first, then install the new ravenink; nothing else to do. Migration `0023_ink_folders` only adds (a table, a nullable column, indexes), so the previous binary keeps serving during blue/green and an older ravenink keeps syncing (it ignores the folder fields and its pushes leave a notebook's folder alone). It needs PostgreSQL 15 or newer (`NULLS NOT DISTINCT`; the compose files run `postgres:16-alpine`). The sync contract is `docs/ink-folders.md`.
