# Chess Stream Arena — Production Deployment & Security Guide ($0/month)

Deploy **Chess Stream Arena** (Flutter Web + Android APK + Hardened Go Coordinator + **Hybrid Direct P2P WebRTC -> LiveKit Cloud Fallback**) for **$0.00/month** with 3-layer defense-in-depth security.

---

## Architecture ($0/month)

```text
Browser (Web) / Android APK
  ├──▶ Static Flutter Web:   https://chess.yourdomain.com     (Cloudflare Pages / Vercel Free)
  ├──▶ Hardened Go API &     https://chess-api.yourdomain.com (Co-hosted on Always Free e2-micro:8081)
  │    Signaling WebSocket:  wss://chess-api.yourdomain.com/ws/signal
  ├──▶ Primary Media/Data:   Direct Peer-to-Peer WebRTC (Free Google/Cloudflare STUN -> $0 quota!)
  └──▶ Automatic Fallback:   wss://<project>.livekit.cloud (LiveKit Cloud Free Build Plan, minted on demand
                             ONLY if a player is behind a strict symmetric NAT/firewall!)
```

> **Why Hybrid Direct P2P First -> LiveKit Cloud Fallback?**
> 1. **Direct P2P WebRTC first (~75–85% of 1v1 matches):** Players exchange SDP/ICE candidates (~3 KB total) over the authenticated `/ws/signal` WebSocket and stream video, audio, chess moves, and chat directly browser-to-browser / phone-to-phone using free STUN servers. That uses **0 LiveKit minutes** and **0 GCP media egress**.
> 2. **Automatic LiveKit Cloud Fallback (~15–25% strict NAT / corporate firewalls):** If direct ICE fails or cannot connect within 8 seconds, both players automatically coordinate over `/ws/signal` (`fallback_livekit`), call `POST /api/session/fallback` to mint a short-lived least-privilege LiveKit JWT, and switch seamlessly to **LiveKit Cloud Free Build Plan** (`$0/mo`, no credit card, ~5,000 participant mins + 50 GB/mo, hard-capped with zero overages). Effectively **5x–10x free capacity** — and P2P works immediately even before LiveKit credentials are configured!

---

## 3-Layer Security Architecture

1. **Edge Layer (Cloudflare Free):**
   - Cloudflare WAF **Rate Limiting Rule** (`>30 req / 10s` per IP blocked at edge).
   - Cloudflare **Bot Fight Mode** enabled.
   - Caddy enforces `16 KB` max request body and reverse-proxies HTTP + WebSocket (`/ws/signal`) solely to loopback `127.0.0.1:8081`.
2. **Application Layer (`chess_stream_backend/main.go` & `signaling.go`):**
   - **Real Anti-Bot Gate -> 24h Signed Session JWT:** All `/api/session/*` endpoints and `/ws/signal` reject unauthenticated requests (`401 Unauthorized`) unless authenticated with an HMAC-SHA256 guest session token earned via **Cloudflare Turnstile** (Web) or a server-signed **single-use SHA-256 Proof-of-Work challenge** (Android APK / Web fallback).
   - **Hardened WebSocket Signaling Relay (`/ws/signal`):** Strictly validates `Origin`, signed session token, and room membership (`host`/`joiner`), enforces max 2 sockets per room, `16 KB` frame cap, allowlisted message types (`offer`, `answer`, `ice`, `fallback_livekit`, `ping`), and `120 msgs/min` per-room cap. Auto-cleans waiting room if host disconnects.
   - **On-Demand Least-Privilege LiveKit Tokens (`/api/session/fallback`):** LiveKit JWTs are **never** minted on room creation — only minted if a verified room participant explicitly falls back from P2P! `crypto/rand` unguessable room IDs (`cs-xxxxxxxxxx`, ~50-bit entropy), short match-scoped JWT TTL (`20–60 min`), single-room publish/subscribe/data grants only (`RoomAdmin: false`).
   - **Per-IP Rate Limits:** Max `5` room creates / `10 min`, `20` joins / `min`, `15` auth attempts / `min` (`CF-Connecting-IP`).
   - **Memory & Matchmaking Safety:** `MAX_ACTIVE_ROOMS=100`, atomic `sync.Mutex` matchmaking (prevents double-matching & room hijacking with `409 Conflict`), `10 min` waiting-room TTL + `45 min` active-room TTL + host `/api/session/leave` cleanup.
   - **Strict CORS & Headers:** `CORS_ALLOWED_ORIGINS` whitelist, `4 KB` max JSON body, `Cache-Control: no-store`, `X-Frame-Options: DENY`.
3. **OS Isolation Layer (systemd on Always Free VM):**
   - Dedicated unprivileged user `chess:chess` (cannot read other services' secrets or data).
   - Hard cgroup caps: `MemoryMax=128M`, `CPUQuota=50%`, `TasksMax=64`, `ProtectSystem=strict`, `NoNewPrivileges=true`.

---

## Deployment Steps

### 1. (Optional for P2P, Recommended for Strict NAT Fallback) Create a Free LiveKit Cloud Project
1. Sign up at [cloud.livekit.io](https://cloud.livekit.io) (**Build** plan, `$0`, no card required).
2. Create a project and copy `LIVEKIT_URL` (`wss://...livekit.cloud`), `LIVEKIT_API_KEY`, and `LIVEKIT_API_SECRET`.
*(Without these, Direct P2P WebRTC still works out of the box; adding them enables automatic LiveKit Cloud fallback for players behind symmetric NATs.)*

### 2. Create a Free Cloudflare Turnstile Widget (for Web)
1. In Cloudflare Dashboard -> **Turnstile -> Add Widget**.
2. Hostnames: `chess.yourdomain.com` (and preview domain if needed), Widget Mode: **Managed**.
3. Copy **Site Key** (`TURNSTILE_SITE_KEY` for Flutter Web build) and **Secret Key** (`TURNSTILE_SECRET_KEY` for backend).

### 3. Configure DNS & Cloudflare WAF Rate Limit
1. In Cloudflare DNS -> add **Proxied (Orange Cloud)** `AAAA` record: `chess-api` -> `<VM_EXTERNAL_IPV6>`.
2. In Cloudflare -> **Security -> WAF -> Rate limiting rules** -> Create rule:
   - When `Hostname equals chess-api.yourdomain.com` exceeds `30 requests per 10 seconds` -> **Block** for `10 seconds`.

### 4. Bootstrap `chess-stream-backend` on Your Always Free VM
```bash
sudo useradd --system --home /opt/chess-stream --shell /usr/sbin/nologin chess
sudo mkdir -p /opt/chess-stream /etc/chess
sudo chown chess:chess /opt/chess-stream
sudo install -m 0644 chess_stream_backend/deploy/chess-stream-backend.service /etc/systemd/system/
sudo install -o root -g chess -m 0640 chess_stream_backend/deploy/backend.env.example /etc/chess/backend.env
# Edit /etc/chess/backend.env with LiveKit keys, Turnstile secret, and `openssl rand -hex 32` SESSION_SECRET
sudo nano /etc/chess/backend.env
# Append chess_stream_backend/deploy/Caddyfile.snippet to /etc/caddy/Caddyfile and set CHESS_API_DOMAIN in caddy override
sudo systemctl daemon-reload
sudo systemctl enable chess-stream-backend
sudo systemctl restart caddy
```
Deploy binary from `chess_stream_backend/`:
```bash
GCP_PROJECT=<your-project-id> ./deploy/deploy-to-gcp.sh
```

### 5. Automatic CI/CD for Flutter Web + Android APK (GitHub Actions)
Every push to `main` (and any `v*` tag) triggers `.github/workflows/build-clients.yml`:
1. **Go Backend Tests:** Runs `go vet` and `go test -race`.
2. **Flutter Web -> Automatic Cloudflare Pages Deploy:** Builds `build/web` with `BACKEND_URL` & `TURNSTILE_SITE_KEY` and deploys straight to your Cloudflare Pages project using `cloudflare/wrangler-action@v3` once you add these GitHub Repo Secrets (**Settings -> Secrets and variables -> Actions**):
   - `CLOUDFLARE_API_TOKEN` (Cloudflare API token with **Account -> Cloudflare Pages -> Edit**)
   - `CLOUDFLARE_ACCOUNT_ID` (from your Cloudflare dashboard URL / Pages overview)
   - Optional Repo Variables (`Variables` tab): `CF_PAGES_PROJECT` (default `chess-stream-arena`), `BACKEND_URL`, `TURNSTILE_SITE_KEY`.
3. **Android Release APK -> Automatic GitHub Release:** Builds on Java 21 + Flutter stable and automatically publishes/updates the downloadable `chess-stream-arena.apk` (+ `.sha256`) under **GitHub Releases (`latest` on `main`, permanent versioned releases on `v*` tags)** using built-in `GITHUB_TOKEN` — zero extra secrets needed.

*(Manual local fallback commands if ever needed:)*
```bash
cd chess_stream_app
flutter build web --release \
  --dart-define=BACKEND_URL=https://chess-api.yourdomain.com \
  --dart-define=TURNSTILE_SITE_KEY=<your-turnstile-site-key>

flutter build apk --release \
  --dart-define=BACKEND_URL=https://chess-api.yourdomain.com
```
