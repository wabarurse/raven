# raven root dev orchestrator (WAB-6 — local-testing).
#
# `make dev` brings up the local Postgres+MinIO stack and runs the Go API on it
# with IS_DEV=true, so nothing touches production data. The apps point at it:
# raven-tui with `make tui`; ravenink and raven native (Xcode, simulator) default
# to http://localhost:8080 in Debug builds.
#
#   make dev            # infra + backend (one terminal)
#   make dev-infra      # just the local Postgres + MinIO
#   make dev-backend    # Go API against local DB (IS_DEV=true)
#   make dev-down       # stop infra (keeps data)   / dev-reset wipes it
#   make link-agents    # repair the AGENTS.md -> CLAUDE.md symlink
#   make tui            # the terminal app (tui/) on the dev stack
#   make install-tui    # release build of the terminal app -> ~/.local/bin/raven-tui (BINDIR=... elsewhere)

# The dev compose file defaults its host ports to ephemeral (so parallel
# checkouts never collide); every make target pins the classic ports the
# backend's IS_DEV defaults expect.
DEV_PORTS := DEV_PG_PORT=5432 DEV_MINIO_PORT=9000 DEV_MINIO_CONSOLE_PORT=9001
COMPOSE := $(DEV_PORTS) docker compose -f docker-compose.dev.yml

# Launch the Go backend with prod datastore vars stripped from the environment,
# so an exported prod DATABASE_URL/S3_* can't override the IS_DEV local defaults
# (config.go yields to explicitly-exported vars — this guarantees isolation).
DEV_BACKEND := env -u DATABASE_URL -u S3_ENDPOINT -u S3_PUBLIC_ENDPOINT -u S3_ACCESS_KEY -u S3_SECRET_KEY -u S3_BUCKET IS_DEV=true

.PHONY: dev dev-infra dev-backend dev-down dev-reset link-agents tui install-tui

dev-infra:
	$(COMPOSE) up -d --wait --remove-orphans

dev-backend: dev-infra
	cd backend && $(DEV_BACKEND) go run ./cmd/api/main.go

# The Go API on the local stack (alias of dev-backend, kept for muscle memory).
dev: dev-backend

# The terminal app (tui/, plan 2026-11-13-raven-tui). IS_DEV=true keeps it on its dev database
# and on the local API address, never production by accident. Pass flags with ARGS="…".
tui:
	cd tui && IS_DEV=true bun src/main.ts $(ARGS)

# Compiled build of the terminal app (bun build --compile), installed as one binary: ~/.local/bin/raven-tui by default,
# BINDIR=… for another directory you can write (no root needed). Touches no data dir or setting.
install-tui:
	@BINDIR="$(BINDIR)" sh tui/scripts/install.sh

dev-down:
	$(COMPOSE) down

dev-reset:
	$(COMPOSE) down -v

# ─── Agent checkout hygiene (see CLAUDE.md) ───────────────────────────────────

# AGENTS.md must stay a symlink to CLAUDE.md (never a copy). Idempotent; also
# repairs a materialised copy. Verify: `git ls-files -s AGENTS.md` → mode 120000.
link-agents:
	ln -sf CLAUDE.md AGENTS.md
