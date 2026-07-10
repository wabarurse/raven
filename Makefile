# twozero2 root dev orchestrator (WAB-6 — local-testing).
#
# `make dev` brings up the local Postgres+MinIO stack and runs all three apps
# with the IS_DEV flag cascaded down, so nothing touches production data.
#
#   make dev            # infra + backend + desktop + mobile (one terminal)
#   make dev-infra      # just the local Postgres + MinIO
#   make dev-backend    # Go API against local DB (IS_DEV=true)
#   make dev-desktop    # Electron against local DB + localhost API
#   make dev-mobile     # Expo against local DB + LAN-IP API
#   make dev-down       # stop infra (keeps data)   / dev-reset wipes it
#
# LAN_IP is auto-detected (macOS en0) for the mobile app so a physical device
# or simulator can reach the Go backend. Override: `make dev-mobile LAN_IP=1.2.3.4`.

COMPOSE := docker compose -f docker-compose.dev.yml

# Auto-detect this machine's LAN IP (macOS en0/en1). No localhost fallback — a
# physical device can't reach localhost, so an empty result must fail loudly
# (see require-lan-ip) rather than silently produce an unreachable URL.
# Override on any platform: `make dev-mobile LAN_IP=192.168.1.42`.
LAN_IP ?= $(shell ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null)

# Launch the Go backend with prod datastore vars stripped from the environment,
# so an exported prod DATABASE_URL/S3_* can't override the IS_DEV local defaults
# (config.go yields to explicitly-exported vars — this guarantees isolation).
DEV_BACKEND := env -u DATABASE_URL -u S3_ENDPOINT -u S3_PUBLIC_ENDPOINT -u S3_ACCESS_KEY -u S3_SECRET_KEY -u S3_BUCKET IS_DEV=true

.PHONY: dev dev-infra dev-backend dev-desktop dev-mobile dev-down dev-reset require-lan-ip

require-lan-ip:
	@test -n "$(LAN_IP)" || { echo "ERROR: could not auto-detect LAN IP. Re-run with LAN_IP=<your-ip>, e.g. make dev-mobile LAN_IP=192.168.1.42"; exit 1; }

dev-infra:
	$(COMPOSE) up -d

dev-backend: dev-infra
	cd backend && $(DEV_BACKEND) go run ./cmd/api/main.go

# VITE_API_URL is forced to the local backend so the renderer ignores any prod
# URL in desktop/.env (process env wins over .env files in Vite).
dev-desktop:
	cd desktop && IS_DEV=true VITE_API_URL=http://localhost:8080 npm run dev

dev-mobile: require-lan-ip
	cd mobile && EXPO_PUBLIC_IS_DEV=true EXPO_PUBLIC_API_URL=http://$(LAN_IP):8080 npm run start

# Run everything in one terminal; Ctrl-C tears down the child processes.
# (Infra stays up so restarts are fast — use `make dev-down` to stop it.)
dev: require-lan-ip dev-infra
	@echo "▶ LAN IP for mobile: http://$(LAN_IP):8080"
	@trap 'kill 0' INT TERM; \
	( cd backend && $(DEV_BACKEND) go run ./cmd/api/main.go ) & \
	( cd desktop && IS_DEV=true VITE_API_URL=http://localhost:8080 npm run dev ) & \
	( cd mobile && EXPO_PUBLIC_IS_DEV=true EXPO_PUBLIC_API_URL=http://$(LAN_IP):8080 npm run start ) & \
	wait

dev-down:
	$(COMPOSE) down

dev-reset:
	$(COMPOSE) down -v
