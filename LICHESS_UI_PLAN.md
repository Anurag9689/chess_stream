# Chess Stream Arena — Future Client-Side UI & Feature Roadmap (Powered by Lichess Open Source)

> **Core Constraint:** Keep the co-hosted GCP Always Free `e2-micro` backend (`chess-stream-backend`, `MemoryMax=128M`, ~12 MB live RAM) completely lightweight and untouched. **Every single upgrade in this plan runs 100% client-side** in Flutter (Web + Android) and syncs peer-to-peer over the existing WebRTC / LiveKit data channel — **zero extra server CPU, zero database load, and `$0.00/month` additional hosting cost.**

---

## 1. Why Lichess Open Source (`https://lichess.org/source`)?

Lichess maintains the highest-quality, battle-tested open-source chess stack in the Flutter/Dart ecosystem — the exact packages powering the official **Lichess Mobile App**:

| Lichess Open-Source Project | Package / Repo | What It Replaces or Adds | Runs Where? |
| :--- | :--- | :--- | :--- |
| **Flutter Chessground** | [`chessground`](https://pub.dev/packages/chessground) (`lichess-org/flutter-chessground`) | Replaces `flutter_chess_board` (`1.0.1`) with a `CustomPainter`-accelerated board: tap-to-move + drag-and-drop, smooth piece animations, premoves, legal move dots, check glow, tactical arrows/circles, themes, and crisp SVG piece sets. | 100% Client (Flutter Web + Android) |
| **Dartchess** | [`dartchess`](https://pub.dev/packages/dartchess) (`lichess-org/dartchess`) | Replaces legacy `chess` (`0.7.0`) with strict, immutable chess + variant rules (Standard, Chess960, Atomic, Three-check, King of the Hill, Horde, Antichess), SAN/UCI/PGN/FEN, fast legal move maps (`ValidMoves`), and material scoring. | 100% Client (Pure Dart) |
| **Lila Piece Sets & Sounds** | [`lichess-org/lila`](https://github.com/lichess-org/lila) (`public/piece`, `public/sound`) | Classic SVG piece sets (`cburnett`, `merida`, `alpha`, `staunty`, `california`, `pixel`) + tactile move/capture/check/castle/low-time sound effects. | 100% Client (Static Flutter assets) |
| **Chess Openings (ECO)** | [`lichess-org/chess-openings`](https://github.com/lichess-org/chess-openings) | ~3,500 ECO chess openings (TSV, ~180 KB gzipped) for live opening name detection during games (`B90 Sicilian Defense: Najdorf`). | 100% Client (Bundled asset) |
| **Stockfish (WASM / FFI)** | [`lichess-org/stockfish.wasm`](https://github.com/lichess-org/stockfish.wasm) (Web) & [`multistockfish`](https://pub.dev/packages/multistockfish) (Android) | Post-game local engine evaluation bar, blunder/mistake/inaccuracy detection, and best-move arrows — zero server CPU! | 100% Client (Web Worker / On-Device FFI) |

> [!IMPORTANT]
> **Open-Source License Alignment (Read Before Phase 1):**
> `chessground`, `dartchess`, `lila` assets, and Stockfish are licensed under **GNU GPL-3.0** (copyleft), while `chess-openings` is **CC0 (Public Domain)**.
> Because `chess_stream` is currently MIT-licensed, adopting GPL-3.0 packages means updating the repository's `LICENSE` file to **GPL-3.0** and keeping the full client source open on GitHub — a great fit since `chess_stream` is already public open-source!

---

## 2. Architecture: Zero Backend Impact

```mermaid
flowchart LR
    subgraph ClientA["Player A (Flutter Web / Android)"]
        UI_A["chessground UI + Sounds + Themes"]
        Logic_A["dartchess Rules + ECO Openings + Premoves"]
        SF_A["Post-Game Stockfish (WASM / FFI)"]
    end

    subgraph ClientB["Player B (Flutter Web / Android)"]
        UI_B["chessground UI + Sounds + Themes"]
        Logic_B["dartchess Rules + ECO Openings + Premoves"]
        SF_B["Post-Game Stockfish (WASM / FFI)"]
    end

    subgraph VM["GCP Always Free e2-micro (UNCHANGED ~12 MB RAM)"]
        GoAPI["chess-stream-backend (Auth, Matchmaking, /ws/signal)"]
    end

    ClientA <-->|"1. Auth & 3 KB SDP/ICE Signalling Only"| GoAPI
    ClientB <-->|"1. Auth & 3 KB SDP/ICE Signalling Only"| GoAPI
    ClientA <-->|"2. Moves, Clocks, Variants, Rematch, Chat (P2P / LiveKit)"| ClientB
```

- **Backend changes required across Phases 1–5:** **ZERO** (0 lines of Go changed!).
- **Backend change required for Phase 6 (Variants):** Optional 1-field pass-through (`"variant": "standard" | "chess960" | "threecheck" | ...`) in `SessionConfig` — negligible memory (<20 bytes/room).

---

## 3. Phased Implementation Plan

### Phase 1 — Drop-in Replacement: `chessground` + `dartchess` (Highest Impact)
**Goal:** Upgrade the core chessboard feel from basic drag-only to Lichess-grade responsiveness.

1. **Dependencies (`pubspec.yaml`):**
   - Remove `flutter_chess_board: ^1.0.1` and `chess: ^0.7.0`.
   - Add `chessground`, `dartchess`, and `fast_immutable_collections` (required by `chessground`'s immutable `ValidMoves` / `IMap`).
   - Update `LICENSE` to GPL-3.0 with attribution to Lichess.
2. **State Refactor (`lib/services/chess_game_engine.dart`):**
   - Extract all chess rules, move history (`List<MoveRecord>` with SAN, UCI, FEN, timestamps), and sync serialization out of `session_screen.dart` into a clean, pure-Dart `ChessGameEngine` backed by `dartchess.Chess`.
   - Feed `chessground.Chessboard` immutable snapshots:
     - `orientation`: `_boardOrientation` (`Side.white` / `Side.black`)
     - `fen`: `engine.position.fen`
     - `lastMove`: `engine.lastNormalMove` (automatic warm last-move square highlight!)
     - `game`: `GameData(playerSide: _canMoveSide, sideToMove: engine.turn, validMoves: makeLegalMoves(engine.position), isCheck: engine.position.isCheck, promotionMove: ...)`
3. **Immediate UX Upgrades Unlocked:**
   - **Tap-to-move AND drag-and-drop** (huge improvement on mobile touchscreens!).
   - **Legal destination dots & capture corner rings** when selecting a piece.
   - **Red radial king-in-check glow** + smooth piece slide animations (`200ms`).
   - **Color-accurate promotion selector** (White pieces for White, Black pieces for Black, anchored right over the promotion file!).
   - **Board coordinates (`a–h`, `1–8`)** and **right-click / two-finger tactical arrows & square highlights** (great for streaming and teaching!).
   - **Native side locking:** `PlayerSide.white` / `PlayerSide.black` / `PlayerSide.none` enforces turn ownership natively inside `chessground`.

---

### Phase 2 — Premoves, Captured Piece Trays & Interactive Move List
**Goal:** Bring blitz/bullet playability and game awareness to tournament level.

1. **Premoves (Built into `chessground`):**
   - Enable `premovable: true` in `ChessboardSettings` with `onPremoveSet` / `onPremoveClear`.
   - When the opponent's `move` arrives over WebRTC and updates `dartchess.Position`, immediately check if the queued premove is legal in the new position; if legal, execute and broadcast it within `<5ms`, otherwise clear it cleanly!
2. **Captured Pieces & Material Advantage Pill:**
   - Compute material diff directly from `dartchess` piece counts (`Q=9, R=5, B=3, N=3, P=1`).
   - Display compact SVG captured piece icons + `+3` advantage next to each player's profile bar.
3. **Horizontal SAN Move History Strip & Replay Scrubbing:**
   - Add a slim horizontal scrollable bar (`1. e4 e5 2. Nf3 Nc6 3. Bb5 a6`) between the board and opponent bar with `<` / `>` / `>|` buttons.
   - Players can inspect any previous ply locally while a live game is running; receiving a new opponent move or tapping `>|` snaps back to the live ply seamlessly (board stays read-only while viewing past plies!).

---

### Phase 3 — Lichess Board Themes, Piece Sets & Tactile Sound Packs
**Goal:** Let players personalize their Arena completely offline with zero backend storage.

1. **Customization Sheet (Gear Icon in Session & Home):**
   - **Board Color Schemes:** Expose `chessground`'s built-in `ChessboardColorScheme` presets (`brown`, `blue`, `green`, `purple`, `ic`, `wood`, plus a custom **Arena Dark Cyan** theme matching `#0F172A` / `#06B6D4`!).
   - **Piece Sets:** Selector for Lichess SVG piece sets (`cburnett`, `merida`, `alpha`, `california`, `staunty`, `pixel`, `cardinal`).
   - **Board Preferences:** Toggle coordinates, piece animation speed, blindfold mode, confirm-move mode, and low-time warning sound.
   - Persist all choices locally in `SharedPreferences`.
2. **Tactile Sound Effects (`audioplayers` / `just_audio`):**
   - Bundle 7 tiny OGG/MP3 clips (~60 KB total) from `lichess-org/lila/public/sound/standard/`:
     - `Move.mp3`, `Capture.mp3`, `Check.mp3`, `Castle.mp3`, `LowTime.mp3` (triggered once when your clock drops below `10.0s`), `Victory.mp3`, `Defeat.mp3`.
   - Add a dedicated **Board Sound Mute** toggle in the `...` popover menu (independent of opponent voice audio!).

---

### Phase 4 — Live Opening Explorer, PGN Export & Instant Rematch
**Goal:** Enrich the full match lifecycle (opening -> endgame -> post-game -> rematch) with zero extra API calls.

1. **Offline ECO Opening Name Detection (`lichess-org/chess-openings`):**
   - Pre-compile the 5 CC0 TSV files (`a.tsv`–`e.tsv`, ~3,500 openings) into a compact JSON prefix map keyed by normalized EPD/FEN (~180 KB asset).
   - After every move (plies 1–20), look up the current position in `O(1)` time and display a sleek subtle pill: e.g., **`C65 Ruy Lopez: Berlin Defense`**.
2. **Instant P2P Rematch (Zero Backend Round-Trip!):**
   - Add a **Game Over Overlay Card** showing the result (`Checkmate! White wins`), final clocks, and 3 buttons:
     - **Rematch:** Sends `{"type": "action", "action": "rematch_offer"}` over the existing WebRTC/LiveKit channel! On `rematch_accept`, both clients automatically **swap colors** (White <-> Black), reset boards & clocks to `widget.gameMinutes`, and start Game 2 immediately without touching `quizzer-vm`!
     - **Copy / Download PGN:** Exports standard PGN with `[Event "Chess Stream Arena"]`, `[White "..."]`, `[Black "..."]`, `[TimeControl "..."]`, `[Result "..."]`, and full SAN moves.
     - **Analyze on Lichess:** Copies PGN and opens `https://lichess.org/paste` (or runs local Phase 5 Stockfish analysis right in the app!).

---

### Phase 5 — 100% Client-Side Post-Game Stockfish Analysis & Eval Bar
**Goal:** Give players real computer analysis right after the match ends — **using the user's browser/phone CPU, 0% server load!**

1. **Fair-Play Guard (Strict):**
   - The Stockfish engine is **hard-locked behind `_isGameOver == true`** — it is never initialized or callable during a live game.
2. **Cross-Platform Local Engine Adapter (`lib/services/local_engine.dart`):**
   - **Flutter Web:** Load single-threaded Stockfish WASM (`stockfish-nnue-16-single.js` / `stockfish.wasm` lite, ~6 MB lazy-loaded ONLY when user taps "Analyze Game" so initial app load stays fast, and single-threaded so we don't need `Cross-Origin-Embedder-Policy` headers that could interfere with Cloudflare Turnstile!).
   - **Android APK:** Integrate `multistockfish` (Lichess's official Dart FFI binding for Stockfish) running in a background Dart `Isolate`.
3. **Post-Game Analysis UI:**
   - **Animated Vertical Eval Bar** alongside the board (`+1.8`, `-0.4`, `M3`).
   - **Best-Move Green Arrow** drawn directly on `chessground`'s `shapes` layer (`Arrow(orig, dest, color: Colors.green)`).
   - **Quick Game Review:** Walk through each ply at `depth 12` (~10 seconds total for a 40-move game) and highlight **Blunders (`??`)**, **Mistakes (`?`)**, and **Inaccuracies (`?!`)** with an accuracy percentage for both players!

---

### Phase 6 — Chess Variants & Solo Practice Mode (Optional)
**Goal:** Multiply replay value using `dartchess`'s built-in variant rules.

1. **Live Video Variants (`dartchess` native support):**
   - Add a Variant selector pill on `CreateSessionScreen`: **Standard**, **Chess960 (Fischer Random)**, **Three-Check**, **King of the Hill**, **Atomic**.
   - Host generates the starting FEN locally (e.g., random Chess960 position) and passes `"variant"` + `"initial_fen"` in `sync_state` (and optional `variant` metadata in `/api/session/create`).
2. **Solo / Practice vs Local Stockfish:**
   - Add a **"Play vs Bot (Offline)"** button on `HomeScreen` that runs directly against local Stockfish (levels 1–8) when no friend is online — requires **zero backend traffic** and works even offline on Android!

---

## 4. Data Channel Protocol Extensions (Backwards-Compatible)

All new messages travel strictly over the existing P2P DataChannel / LiveKit DataChannel (`MatchTransport.sendData`) — keeping Go backend payload limits untouched:

| Packet `type` | Fields | Purpose |
| :--- | :--- | :--- |
| `move` (extended) | `ply`, `uci` (`e2e4` / `e7e8q`), `san`, `fen`, `white_ms`, `black_ms` | Replaces fragile `from`/`to` string hacks with standard UCI + verified FEN + millisecond clocks. |
| `sync_state` (extended) | `ply`, `variant`, `initial_fen`, `pgn`, `fen`, `white_ms`, `black_ms`, `game_over`, `status` | Seamless recovery after tab backgrounding or P2P -> LiveKit switch. |
| `action` (extended) | `rematch_offer`, `rematch_accept`, `rematch_decline`, `takeback_offer`, `takeback_accept`, `takeback_decline`, `add_time_15s` | Friendly casual chess features over P2P! |
| `draw_arrow` (optional) | `orig`, `dest`, `color` | Optional post-game shared coaching arrows on `chessground`! |

---

## 5. Client Performance & Bundle Budget

| Phase | Added Client Asset / JS Size | Added VM RAM / CPU | Estimated Effort |
| :--- | :--- | :--- | :--- |
| **Phase 1** (`chessground` + `dartchess`) | ~1.2 MB (replaces `flutter_chess_board`) | **0 MB / 0%** | 1–2 days |
| **Phase 2** (Premoves, captures, move strip) | ~50 KB Dart code | **0 MB / 0%** | 1 day |
| **Phase 3** (Themes, SVG sets, sounds) | ~350 KB assets | **0 MB / 0%** | 1 day |
| **Phase 4** (ECO openings, PGN, rematch) | ~180 KB compressed TSV/JSON | **0 MB / 0%** | 1 day |
| **Phase 5** (Post-game Stockfish WASM/FFI) | ~6 MB lazy-loaded on demand (Web) | **0 MB / 0%** | 2 days |
| **Phase 6** (Variants + Offline Bot) | ~80 KB Dart code | **<20 B/room** (optional) | 1–2 days |

> **Recommended Execution Order:** Ship **Phases 1 + 2 + 3** together as **v2.0 ("Lichess Board Upgrade")** for an immediate night-and-day leap in feel, then ship **Phase 4** (Openings + Rematch + PGN) and **Phase 5** (Post-game Stockfish) as **v2.1**.
