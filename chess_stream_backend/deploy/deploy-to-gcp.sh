#!/usr/bin/env bash
set -euo pipefail

# Cross-compile Chess Stream Arena Go backend locally (static linux/amd64)
# and deploy atomically to GCP VM over free IAP SSH tunneling.
#
# Usage:
#   GCP_PROJECT=<project-id> GCP_ZONE=us-central1-a GCP_VM=quizzer-vm ./deploy/deploy-to-gcp.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

GCP_PROJECT="${GCP_PROJECT:?Set GCP_PROJECT}"
GCP_ZONE="${GCP_ZONE:-us-central1-a}"
GCP_VM="${GCP_VM:-quizzer-vm}"

TMP_BIN="$(mktemp /tmp/chess-stream-backend.XXXXXX)"
cleanup() {
  rm -f "${TMP_BIN}"
}
trap cleanup EXIT

echo "==> Building static linux/amd64 binary..."
(
  cd "${BACKEND_ROOT}"
  CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o "${TMP_BIN}" .
)
echo "    Binary size: $(du -h "${TMP_BIN}" | awk '{print $1}')"

echo "==> Uploading binary via IAP to ${GCP_VM}..."
gcloud compute scp \
  --quiet \
  --project="${GCP_PROJECT}" \
  --zone="${GCP_ZONE}" \
  --tunnel-through-iap \
  "${TMP_BIN}" \
  "${GCP_VM}:/tmp/chess-stream-backend.new"

echo "==> Installing binary and restarting chess-stream-backend..."
gcloud compute ssh "${GCP_VM}" \
  --quiet \
  --project="${GCP_PROJECT}" \
  --zone="${GCP_ZONE}" \
  --tunnel-through-iap \
  --command='set -euo pipefail
sudo install -o chess -g chess -m 0755 /tmp/chess-stream-backend.new /opt/chess-stream/chess-stream-backend
rm -f /tmp/chess-stream-backend.new
sudo systemctl restart chess-stream-backend
sleep 1
sudo systemctl is-active --quiet chess-stream-backend
curl -fsS http://127.0.0.1:8081/health
echo ""'

echo "==> Deploy complete!"
