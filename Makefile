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
LAN_IP  ?= $(shell ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo localhost)

.PHONY: dev dev-infra dev-backend dev-desktop dev-mobile dev-down dev-reset

dev-infra:
	$(COMPOSE) up -d

dev-backend: dev-infra
	cd backend && IS_DEV=true go run ./cmd/api/main.go

dev-desktop:
	cd desktop && IS_DEV=true npm run dev

dev-mobile:
	cd mobile && EXPO_PUBLIC_IS_DEV=true EXPO_PUBLIC_API_URL=http://$(LAN_IP):8080 npm run start

# Run everything in one terminal; Ctrl-C tears down the child processes.
# (Infra stays up so restarts are fast — use `make dev-down` to stop it.)
dev: dev-infra
	@echo "▶ LAN IP for mobile: http://$(LAN_IP):8080"
	@trap 'kill 0' INT TERM; \
	( cd backend && IS_DEV=true go run ./cmd/api/main.go ) & \
	( cd desktop && IS_DEV=true npm run dev ) & \
	( cd mobile && EXPO_PUBLIC_IS_DEV=true EXPO_PUBLIC_API_URL=http://$(LAN_IP):8080 npm run start ) & \
	wait

dev-down:
	$(COMPOSE) down

dev-reset:
	$(COMPOSE) down -v
