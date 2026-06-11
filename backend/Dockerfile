# ─── Build stage ──────────────────────────────────────────────────────────────
FROM golang:1.26-alpine AS builder

ARG CMD=api

WORKDIR /src

COPY go.mod go.sum ./
RUN go mod download

COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /bin/app ./cmd/${CMD}

# ─── Runtime stage ────────────────────────────────────────────────────────────
FROM alpine:3.20

# poppler-utils provides pdftoppm for PDF thumbnail generation (Phase 4)
RUN apk add --no-cache poppler-utils ca-certificates

COPY --from=builder /bin/app /bin/app

ENTRYPOINT ["/bin/app"]
