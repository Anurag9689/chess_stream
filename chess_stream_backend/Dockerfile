# syntax=docker/dockerfile:1

FROM golang:1.26-alpine AS builder
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/chess-stream-backend .

FROM alpine:3.21
RUN apk add --no-cache ca-certificates wget \
    && adduser -D -H -u 10002 chess
COPY --from=builder /out/chess-stream-backend /usr/local/bin/chess-stream-backend
USER chess
ENV DOMAIN=0.0.0.0 PORT=8080 GOMEMLIMIT=96MiB
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD sh -c 'wget -qO- "http://127.0.0.1:${PORT:-8080}/health" || exit 1'
ENTRYPOINT ["/usr/local/bin/chess-stream-backend"]
