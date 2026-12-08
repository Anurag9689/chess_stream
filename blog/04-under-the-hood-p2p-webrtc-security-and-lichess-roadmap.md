# Part 4: Under the Hood & Future Roadmap — Direct P2P WebRTC, $0 Hosting & Lichess Open Source

Building a real-time video + chess app is fun — running it **reliably in production for `$0.00/month`** without getting abused by bots or running out of video server quota is the real engineering challenge.

Here is how **Chess Stream Arena** pulls it off, plus our roadmap for bringing **Lichess's open-source chess engine and board UI** directly to your browser and phone.

---

## 1. Hybrid Transport: Direct P2P WebRTC First -> Automatic LiveKit Cloud Fallback

Most video apps send every single video call through an expensive central media server. That burns gigabytes of egress bandwidth fast.

Instead, **Chess Stream Arena uses a smart two-stage hybrid engine**:

```mermaid
flowchart LR
    Host["Player A (Web / Android)"]
    Joiner["Player B (Web / Android)"]
    Go["Hardened Go Coordinator (~12 MB RAM)"]
    P2P["Stage 1: Direct P2P WebRTC (Free STUN)"]
    LK["Stage 2: Auto Fallback — LiveKit Cloud SFU/TURN"]

    Host <-->|"1. Auth + ~3 KB SDP/ICE"| Go
    Joiner <-->|"1. Auth + ~3 KB SDP/ICE"| Go
    Host <-->|"2a. ~80% of matches: Direct video, moves & chat"| P2P
    P2P <--> Joiner
    Host -.->|"2b. Strict NAT/Firewall? Auto switch in 8s!"| LK
    LK -.-> Joiner
```

1. **Stage 1 — Direct Peer-to-Peer WebRTC (`Direct P2P`):**
   - The Go backend relays just ~3 KB of WebRTC SDP/ICE signaling over an authenticated WebSocket (`/ws/signal`).
   - Using free STUN servers, both browsers/phones connect **directly to each other**.
   - **Result:** Ultra-low latency, **0 LiveKit minutes used**, and **0 bytes of video egress** on our VM!
2. **Stage 2 — Seamless LiveKit Cloud Fallback (`LiveKit Relay`):**
   - Around 15–25% of players sit behind strict symmetric NATs or corporate/college firewalls that block direct P2P.
   - If direct ICE fails or doesn't connect within **8 seconds**, both players automatically coordinate over `/ws/signal`, request a short-lived room-scoped token from `POST /api/session/fallback`, and switch seamlessly to **LiveKit Cloud** (Free Build tier, hard-capped with zero overage risk).
   - Any chess move made during a handover is queued and reconciled via a `sync_state` handshake so the game never loses a move!

---

## 2. Three-Layer Security (So Nobody Can Abuse the Server)

To keep the backend fast and safe without forcing users to create accounts, every layer defends the next:

| Layer | Protection |
| :--- | :--- |
| **1. Edge (Cloudflare + Caddy)** | Cloudflare WAF Rate Limiting (`30 req / 10s`), Bot Fight Mode, Full (Strict) TLS with 15-year wildcard origin cert, `16 KB` body limit. |
| **2. Application (Hardened Go)** | **Cloudflare Turnstile** (Web) + single-use **SHA-256 Proof-of-Work** (Android/fallback) -> 24h signed HMAC guest JWT; strict `hostname` & `action` validation; per-IP rate limits; `MAX_ACTIVE_ROOMS=100`; waiting (`10m`) & active (`45m`) room TTL eviction; on-demand LiveKit tokens minted only for verified room members; `409 Conflict` room-hijack protection. |
| **3. OS Isolation (systemd)** | Runs co-hosted on an Always Free GCP `e2-micro` (`$0/mo`) under a dedicated unprivileged `chess` user with `MemoryMax=128M`, `CPUQuota=50%`, `ProtectSystem=strict` — completely isolated from co-hosted apps. |

---

## 3. Automatic CI/CD for Both Web & Android APK

Every time code is pushed to `main` on GitHub:
- **Go Backend:** Runs `go vet` and `go test -race` automatically.
- **Flutter Web:** Automatically compiles the release bundle and deploys it directly to **Cloudflare Pages (`chess.feignbird.live`)**.
- **Android APK:** Automatically builds the release APK on GitHub Actions and publishes a downloadable release under **GitHub Releases** (plus permanent versioned releases on `v*` tags).

---

## 4. What's Coming Next: Upgrading the UI with Lichess Open Source (`lichess.org/source`)

Because our backend stays tiny (~12 MB RAM on an Always Free VM), our next wave of upgrades focuses **100% on client-side features** using **[Lichess's official open-source Flutter & Dart libraries](https://lichess.org/source)** — meaning **zero extra server load**!

Here is our 6-phase client-side roadmap (full technical plan in [LICHESS_UI_PLAN.md](../LICHESS_UI_PLAN.md)):

1. **Phase 1 — Official Lichess `chessground` + `dartchess` Board:**
   - Smooth `CustomPainter` piece animations, **tap-to-move AND drag-and-drop**, legal move dots, last-move highlights, king-in-check glow, board coordinates (`a–h`, `1–8`), color-matched pawn promotion picker, and right-click/two-finger tactical arrows.
2. **Phase 2 — Premoves, Captured Pieces & Move Strip:**
   - Queue premoves during blitz time scrambles, track material advantage (`+3`), and scroll back through past moves without disrupting live play.
3. **Phase 3 — Lichess Board Themes, SVG Piece Sets & Move Sounds:**
   - Pick from classic Lichess piece sets (`cburnett`, `merida`, `alpha`, `staunty`), board color themes, and crisp tactile sound effects for moves, captures, checks, castles, and low-time warnings.
4. **Phase 4 — Live Opening Names, PGN Export & Instant P2P Rematch:**
   - Offline opening detection (`C65 Ruy Lopez: Berlin Defense`) using Lichess's public-domain `chess-openings` dataset, one-click PGN export, and instant color-swapped rematches over the existing P2P channel.
5. **Phase 5 — 100% Local Post-Game Stockfish Analysis:**
   - After a match ends (strictly locked during live games!), run **Stockfish WASM** (Web) or **`multistockfish`** (Android) directly on your device for an animated evaluation bar, best-move green arrows, and blunder/accuracy review — using **0% server CPU**.
6. **Phase 6 — Live Video Chess Variants & Offline Practice:**
   - Play **Chess960**, **Three-Check**, **King of the Hill**, or **Atomic** face-to-face using `dartchess`'s native variant engine, plus offline practice vs Stockfish when no friend is online.

---

### Jump In & Play!

- **Play in Browser:** [https://chess.feignbird.live](https://chess.feignbird.live)
- **GitHub Repo & Roadmap:** [github.com/Anurag9689/chess_stream](https://github.com/Anurag9689/chess_stream)

*Thanks for reading — grab a friend, copy a room code, and enjoy lag-free face-to-face chess!*
