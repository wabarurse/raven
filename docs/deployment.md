# Deployment

`backend/docker-compose.yml` runs the `twozero-api` container (Go) with its own Postgres, MinIO and pgAdmin, through Docker Compose (Dokploy). It runs the database migrations on start. Local development needs none of this: see "Local setup" in the `README.md`.

## 🔧 Environment

Set these in Dokploy's Environment tab. Never create a `.env` in the checkout.

| Name | What it is | How to make it |
|------|-----------|----------------|
| `DATABASE_URL` | Postgres connection string | `postgres://<user>:<password>@postgres:5432/<db>?sslmode=disable` |
| `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` | Postgres login and database; must match `DATABASE_URL` | pick them (default `twozero`) |
| `S3_ACCESS_KEY`, `S3_SECRET_KEY` | MinIO login | pick two |
| `S3_BUCKET` | bucket name | `twozero2` |
| `ENCRYPTION_KEY` | encrypts stored Google and Linear tokens (64 hex chars) | `openssl rand -hex 32` |
| `API_PUBLIC_BASE_URL` | the public API address, used in file and share links | `https://<your-api-domain>` |
| `RAVEN_API_TOKEN` | the bearer token every `/api/*` call needs | `openssl rand -hex 32` |
| `DOKPLOY_NETWORK_EXTERNAL` | join Dokploy's existing network | `true` |
| `PGADMIN_DEFAULT_EMAIL`, `PGADMIN_DEFAULT_PASSWORD` | pgAdmin login | pick two |
| `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `GOOGLE_OAUTH_REDIRECT_URL` | optional: Google account connection | see below |

Rolling out the token: set it in each app first (raven-tui: `api_token` in `~/.raven/settings.toml`; ravenink and raven native: Settings → api token), then in Dokploy. Until it is set the API is open and logs a warning.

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

`backend/docker-compose.api.yml` runs the API alone, against Postgres and MinIO that run elsewhere on `dokploy-network`. It then also needs `S3_ENDPOINT` (e.g. `http://infra-minio:9000`); the `POSTGRES_*`, `DOKPLOY_NETWORK_EXTERNAL` and the pgAdmin pair do not apply, the `GOOGLE_*` and `S3_PUBLIC_ENDPOINT` are optional, and every other value is required.

## 🧩 Extras

**Google account connection.** In Google Cloud create an OAuth 2.0 **Web application** client and add this redirect URI, then set the three `GOOGLE_*` variables (`GOOGLE_OAUTH_REDIRECT_URL` is the same address):

```text
https://<your-api-domain>/api/connections/google/callback
```

While the consent screen is in testing mode, add your account as a test user.

**pgAdmin.** In Dokploy's Domains tab add a domain for the `pgadmin` service (port 80, HTTPS). Log in with `PGADMIN_DEFAULT_EMAIL` and `PGADMIN_DEFAULT_PASSWORD`; the Postgres server is already registered (`backend/servers.json`: user `wabarurse`, database `twozero2`).

## 🔀 Replacing ravenh with ravenink

Each step is yours; the build does none of them.

1. In ravenh, check nothing is waiting to sync and restore any trashed notebook you want (the server hides trashed ones).
2. Deploy the backend with migration `0020_ink_notebooks`; `GET /api/inknotes/sync/snapshot` with the token must answer `200`.
3. Install ravenink beside ravenh and set the same server address and api token in Settings.
4. Settings → Import from ravenh → Import notebooks; open a few and compare. Running it again is safe.
5. Keep ravenh and the server's hnotes tables for as long as you like.
6. Once you have confirmed the import, delete ravenh from the iPad; a later change drops the hnotes tables.
