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

The apps move to the tailnet URL in a later release, so the domain keeps its `/api` until they have:

1. In Dokploy set `BACKEND_PRIVATE_PORT` (e.g. `8443`) and `KEEP_PUBLIC_API=true`, leave `API_PRIVATE_BASE_URL` empty, then deploy this backend. The domain still answers everything it did; the private door is now up on `127.0.0.1`.
2. On the host run the `tailscale serve` command above.
3. Check the tailnet side: the `/health` call above answers, and `https://<tailnet url>/api/notes` answers `200` (with your token while `RAVEN_API_TOKEN` is set).
4. Install the apps that point at the tailnet URL and let each one sync once (raven native, ravenink, raven-tui; each moves a saved old-domain address to the tailnet URL by itself, keeping its place in the sync). Turn Tailscale on on each phone first: off the tailnet an app says "can't reach server — on tailscale?" and keeps your notes locally.
5. In Dokploy set `API_PRIVATE_BASE_URL` to the tailnet URL, remove `KEEP_PUBLIC_API`, redeploy.
6. Check the public side: a shared note's link `https://<your-api-domain>/<note id>` opens with its images, `curl -i https://<your-api-domain>/api/notes` answers `404`, and an old `/share/note/<id>` link redirects.

`RAVEN_API_TOKEN` still works on the private door, so apps that send it keep working there. A later change removes it.

Skipping `KEEP_PUBLIC_API` (steps 1 and 5 in one deploy) works too, but then an app still pointed at the domain gets `404` until it is moved.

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
| `KEEP_PUBLIC_API` | `true` keeps the full API on the domain too, only while the apps move (deploy order) | unset afterwards |
| `BACKEND_PRIVATE_PORT` | host port of the private door, bound to `127.0.0.1`; must be fixed to match `tailscale serve` (`0` = ephemeral, for local runs) | pick a free port |
| `RAVEN_API_TOKEN` | the bearer token every `/api/*` call on the private door needs, if set | `openssl rand -hex 32` |
| `DOKPLOY_NETWORK_EXTERNAL` | join Dokploy's existing network | `true` |
| `PGADMIN_DEFAULT_EMAIL`, `PGADMIN_DEFAULT_PASSWORD` | pgAdmin login | pick two |

The apps no longer ask for a token: the tailnet is the access control. A token a device already holds (raven-tui's `api_token`, the Keychain item of ravenink and raven native) is still sent, so setting `RAVEN_API_TOKEN` keeps working for those devices until a later change removes the token. Until it is set the API is open and logs a warning.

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
2. Deploy the backend with migration `0020_ink_notebooks`; `GET /api/inknotes/sync/snapshot` on the tailnet URL must answer `200` (with your token while `RAVEN_API_TOKEN` is set).
3. Install ravenink beside ravenh; its server address is already the tailnet URL (no key to enter).
4. Settings → Import from ravenh → Import notebooks; open a few and compare. Running it again is safe.
5. Keep ravenh and the server's hnotes tables for as long as you like.
6. Once you have confirmed the import, delete ravenh from the iPad; a later change drops the hnotes tables.
