.PHONY: tunnel run

## Start SSH tunnel: localhost:15432 → server:5432, localhost:19000 → server:9000
## Connects via Cloudflare Access (browser 2FA) using ~/.ssh/config entry for ssh.wq0x2e82a.com
## -g (GatewayPorts) binds the forwarded ports on all of this Mac's interfaces, not
## just 127.0.0.1 — required so devices on the LAN (e.g. an iPad) can reach MinIO via
## the presigned URLs the API hands back (see S3_ENDPOINT in .env).
tunnel:
	ssh -N -g \
		-L 15432:localhost:5432 \
		-L 19000:localhost:9000 \
		ssh.wq0x2e82a.com

## Run the API locally (requires tunnel to be open in another terminal)
run:
	go run ./cmd/api/main.go
