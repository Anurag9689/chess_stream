# Part 1: Introducing Chess Stream Arena — Play Live Video Chess in Seconds

Have you ever wanted to play a quick game of chess with a friend — or meet a random chess player across the world — **while seeing each other's reactions on live video**, without registering an account, remembering a password, or juggling Zoom in one window and a chessboard in another?

That's why I built **Chess Stream Arena** ([chess.feignbird.live](https://chess.feignbird.live)).

It combines a synchronized chessboard, drift-free chess clocks, live video & voice chat, and a built-in lobby chat into a single distraction-free dark interface — available both on **Web** and as an **Android app**.

---

## 1. Opening the App: Zero Signup, Instant Entry

When you open Chess Stream Arena on your phone or browser, you're greeted by the splash screen before the app checks whether you already have an active 24-hour play session saved on your device.

<p align="center">
  <img src="./images/01-splash-screen.png" alt="Chess Stream Arena Splash Screen" width="320" />
</p>

- **Already verified within the last 24 hours?** The app skips straight to the Home Lobby automatically.
- **First visit today?** You'll see a fast, one-step anti-bot check.

---

## 2. The Quick Security Check (No Account Needed!)

Because Chess Stream Arena doesn't ask for your email or password, we still need a way to stop automated bots from flooding rooms or draining video servers.

<p align="center">
  <img src="./images/02-security-verification.png" alt="Quick Security Check screen" width="320" />
</p>

Depending on where you're playing, the app automatically picks the smoothest check:

- **On Web (`chess.feignbird.live`):** You'll see a **Cloudflare Turnstile** widget right inside the card. Most people pass automatically in a second without solving image puzzles.
- **On Android APK (or if an ad-blocker blocks Turnstile on Web):** Tap **"Verify & Enter Arena"**. Your device silently solves a tiny SHA-256 cryptographic puzzle in under a second.

Once verified, the server signs a **24-hour guest session token** stored locally on your device — so you won't be asked again for a full day!

<p align="center">
  <img src="./images/03-verified-human.png" alt="Verified as human confirmation screen" width="320" />
</p>

Tap **`next ->`** to enter the Home Lobby.

---

## 3. Exploring the Home Lobby (Mobile & Desktop)

The Home Lobby keeps things intentionally clean with just **three clear choices**:

<p align="center">
  <img src="./images/04-home-lobby-mobile.png" alt="Home Lobby on Mobile" width="320" />
</p>

On laptops and wide desktop monitors, the exact same interface centers cleanly inside a focused dark canvas:

<p align="center">
  <img src="./images/05-home-lobby-desktop.png" alt="Home Lobby on Desktop" width="760" />
</p>

Here is what each button does:

| Button | What It Does | Best For |
| :--- | :--- | :--- |
| **`find session`** | Searches for an open match waiting for an opponent and drops you straight into the game automatically. | Quick games with random players online right now. |
| **`create session`** | Opens the match setup screen where you choose game minutes, increment per move, and camera/mic/chat privacy defaults. | Hosting a match with your preferred time control or inviting a friend. |
| **`Join with Private Room Code`** | Opens a popup where you paste a friend's room code (like `cs-7k9m2p4q8x`) to join their exact board. | Playing directly with a friend over WhatsApp, Discord, or text. |

---

👉 **Next up:** [Part 2 — Creating Matches, Random Matchmaking & Private Friend Rooms](./02-creating-and-joining-live-matches.md)
