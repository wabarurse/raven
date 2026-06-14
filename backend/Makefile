SERVER_HOST ?= 10.0.0.171
SERVER_USER ?= ubuntu

.PHONY: tunnel run

## Start SSH tunnel: localhost:15432 → server:5432, localhost:19000 → server:9000
tunnel:
	ssh -N \
		-L 15432:localhost:5432 \
		-L 19000:localhost:9000 \
		$(SERVER_USER)@$(SERVER_HOST)

## Run the API locally (requires tunnel to be open in another terminal)
run:
	go run ./cmd/api/main.go
