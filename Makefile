# twozero2 root dev orchestrator (WAB-6 — local-testing).
#
# `make dev` brings up the local Postgres+MinIO stack and runs all three apps
# with the IS_DEV flag cascaded down, so nothing touches production data.
#
#   make dev            # infra + backend + desktop + mobile (one terminal)
#   make dev-infra      # just the local Postgres + MinIO
#   make dev-backend    # Go API against local DB (IS_DEV=true)
#   make dev-desktop    # Electron against local DB + localhost API
#   make dev-desktop-v2 # v2 desktop (Svelte + Tauri) against the real server (desktop/.env)
#   make dev-desktop-v2-local # v2 against the local stack (IS_DEV, localhost API)
#   make dev-mobile     # Capacitor iOS app (simulator/device) against local DB + LAN-IP API
#   make dev-down       # stop infra (keeps data)   / dev-reset wipes it
#   make link-deps      # worktree: symlink node_modules from the main checkout
#   make link-agents    # repair the AGENTS.md -> CLAUDE.md symlink
#
# LAN_IP is auto-detected (macOS en0) for the mobile app so a physical device
# or simulator can reach the Go backend. Override: `make dev-mobile LAN_IP=1.2.3.4`.

# The dev compose file defaults its host ports to ephemeral (so parallel
# checkouts never collide); every make target pins the classic ports the
# backend's IS_DEV defaults and the mobile/desktop docs expect.
DEV_PORTS := DEV_PG_PORT=5432 DEV_MINIO_PORT=9000 DEV_MINIO_CONSOLE_PORT=9001
COMPOSE := $(DEV_PORTS) docker compose -f docker-compose.dev.yml

# Auto-detect this machine's LAN IP (macOS en0/en1). No localhost fallback — a
# physical device can't reach localhost, so an empty result must fail loudly
# (see require-lan-ip) rather than silently produce an unreachable URL.
# Override on any platform: `make dev-mobile LAN_IP=192.168.1.42`.
LAN_IP ?= $(shell ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null)

# Launch the Go backend with prod datastore vars stripped from the environment,
# so an exported prod DATABASE_URL/S3_* can't override the IS_DEV local defaults
# (config.go yields to explicitly-exported vars — this guarantees isolation).
DEV_BACKEND := env -u DATABASE_URL -u S3_ENDPOINT -u S3_PUBLIC_ENDPOINT -u S3_ACCESS_KEY -u S3_SECRET_KEY -u S3_BUCKET IS_DEV=true

.PHONY: dev dev-infra dev-backend dev-desktop dev-desktop-v2 dev-desktop-v2-local dev-mobile dev-down dev-reset require-lan-ip link-agents link-deps

require-lan-ip:
	@test -n "$(LAN_IP)" || { echo "ERROR: could not auto-detect LAN IP. Re-run with LAN_IP=<your-ip>, e.g. make dev-mobile LAN_IP=192.168.1.42"; exit 1; }

dev-infra:
	$(COMPOSE) up -d --wait --remove-orphans

dev-backend: dev-infra
	cd backend && $(DEV_BACKEND) go run ./cmd/api/main.go

# VITE_API_URL is forced to the local backend so the renderer ignores any prod
# URL in desktop/.env (process env wins over .env files in Vite).
dev-desktop:
	cd desktop && IS_DEV=true VITE_API_URL=http://localhost:8080 npm run dev

# WAB-238: the Svelte + Tauri desktop against the real server. The API URL is
# VITE_API_URL from desktop/.env (a worktree falls back to the main checkout's)
# or the environment; data goes to the normal twozero.db / blobs/.
dev-desktop-v2:
	cd desktop/v2 && { test -e node_modules || npm install; } && npm run tauri:dev

# v2 against the local stack instead, with IS_DEV isolation (twozero-dev.db,
# blobs-dev) — the v2 counterpart of dev-desktop.
dev-desktop-v2-local:
	cd desktop/v2 && { test -e node_modules || npm install; } && IS_DEV=true VITE_API_URL=http://localhost:8080 npm run tauri:dev


# WAB-243: the Capacitor app. The API URL and IS_DEV are baked in by `vite build`
# (VITE_*), then `cap run ios` syncs, builds and launches it (it asks for a target).
dev-mobile: require-lan-ip
	cd mobile/v2 && { test -e node_modules || npm install; } && VITE_IS_DEV=true VITE_API_URL=http://$(LAN_IP):8080 npm run ios

# Run everything in one terminal; Ctrl-C tears down the child processes.
# (Infra stays up so restarts are fast — use `make dev-down` to stop it.)
dev: require-lan-ip dev-infra
	@echo "▶ LAN IP for mobile: http://$(LAN_IP):8080"
	@trap 'kill 0' INT TERM; \
	( cd backend && $(DEV_BACKEND) go run ./cmd/api/main.go ) & \
	( cd desktop && IS_DEV=true VITE_API_URL=http://localhost:8080 npm run dev ) & \
	( cd mobile/v2 && VITE_IS_DEV=true VITE_API_URL=http://$(LAN_IP):8080 npm run ios ) & \
	wait

dev-down:
	$(COMPOSE) down

dev-reset:
	$(COMPOSE) down -v

# ─── Agent checkout hygiene (see CLAUDE.md) ───────────────────────────────────

# AGENTS.md must stay a symlink to CLAUDE.md (never a copy). Idempotent; also
# repairs a materialised copy. Verify: `git ls-files -s AGENTS.md` → mode 120000.
link-agents:
	ln -sf CLAUDE.md AGENTS.md

# A git worktree has no node_modules. Link the main checkout's instead of
# reinstalling (same lockfile + host, and better-sqlite3 is already rebuilt
# for Electron there). Best-effort: skips dirs that already have their own.
# MAIN defaults to the primary worktree; override: `make link-deps MAIN=/path`.
MAIN ?= $(shell git worktree list --porcelain | head -1 | sed 's/^worktree //')
# Implementation lives in scripts/link-deps.mjs so the root npm scripts can run
# it themselves (pre-hooks) in a worktree that was never touched by `make`.
link-deps:
	MAIN="$(MAIN)" node scripts/link-deps.mjs
