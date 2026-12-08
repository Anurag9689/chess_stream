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

## 4. Lichess Open Source (`lichess.org/source`) — Live Now & Coming Next

Because our backend stays tiny (~12 MB RAM on an Always Free VM), all rich board features run **100% client-side** using **[Lichess's official open-source Flutter & Dart libraries](https://lichess.org/source)** — meaning **zero extra server load**!

Here is what is **already live today** and what's next (full technical plan in [LICHESS_UI_PLAN.md](../LICHESS_UI_PLAN.md)):

1. **✅ Live Now — Official Lichess `chessground` + `dartchess` Board:**
   - Smooth `CustomPainter` piece animations, **tap-to-move AND drag-and-drop**, strict `PlayerSide` turn locking, legal move dots, last-move highlights, king-in-check glow, board coordinates (`a–h`, `1–8`), color-matched pawn promotion picker, and right-click/two-finger tactical arrows.
2. **✅ Live Now — Premoves, Captured Pieces, Move History & P2P Rematch:**
   - Queue premoves during blitz time scrambles, track captured pieces & material advantage (`+3`), scrub past moves (`|<` `<` `>` `>|`), copy standard PGN in 1 tap, and play color-swapped instant P2P rematches without creating a new room.
3. **✅ Live Now — 10 Lichess Board Themes & 10 Piece Sets:**
   - Pick from classic Lichess piece sets (`CBurnett`, `Merida`, `Alpha`, `California`, `Staunty`, `Cardinal`, `Maestro`, `Tatiana`, `Caliente`, `Pixel`) and 10 board color schemes right from the Palette (`🎨`) button.
4. **Next — Tactile Lichess Move Sound Packs & Offline ECO Opening Names:**
   - Move/capture/check/castle/low-time sounds from `lichess-org/lila` + live opening detection (`C65 Ruy Lopez: Berlin Defense`) using Lichess's public-domain `chess-openings` dataset.
5. **Next — 100% Local Post-Game Stockfish Analysis:**
   - After a match ends (strictly locked during live games!), run **Stockfish WASM** (Web) or **`multistockfish`** (Android) directly on your device for an animated evaluation bar, best-move green arrows, and blunder/accuracy review — using **0% server CPU**.
6. **Next — Live Video Chess Variants & Offline Practice:**
   - Play **Chess960**, **Three-Check**, **King of the Hill**, or **Atomic** face-to-face using `dartchess`'s native variant engine, plus offline practice vs Stockfish when no friend is online.

---

### Jump In & Play!

- **Play in Browser:** [https://chess.feignbird.live](https://chess.feignbird.live)
- **GitHub Repo & Roadmap:** [github.com/Anurag9689/chess_stream](https://github.com/Anurag9689/chess_stream)

*Thanks for reading — grab a friend, copy a room code, and enjoy lag-free face-to-face chess!*
