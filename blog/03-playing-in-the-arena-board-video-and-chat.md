# Part 3: Inside the Match Arena — Every Button, Slider, Chat & Sync Feature

Once both players connect, **Chess Stream Arena** comes alive: live video on top and bottom, a locked-in synchronized chessboard in the middle, millisecond chess clocks, and real-time chat — all resizable with your thumb or mouse.

---

## 1. Anatomy of a Live Match (Mobile Portrait)

<p align="center">
  <img src="./images/09-arena-live-p2p-match.png" alt="Live Direct P2P Chess Match on Mobile" width="320" />
</p>

Let's walk through the screen from top to bottom:

1. **Opponent Video Box (Top):**
   - Shows your opponent's live camera feed (or a clean silhouette when their camera is off).
   - The live connection badge in the bottom-left corner tells you how you're connected:
     - **`Opponent · Direct P2P`** (green): Your devices are streaming **directly peer-to-peer** with minimal latency and zero relay server overhead.
     - **`Opponent · LiveKit Relay`** (cyan): One player is behind a strict firewall/NAT, so the app seamlessly routed the match through LiveKit Cloud automatically.
2. **Opponent Profile Row & Room Code:**
   - Displays **`Opponent (BLACK)`** (or `WHITE`), the copyable room code pill, and your opponent's live clock (`09:15`).
3. **Turn & Status Indicator:**
   - Clearly shows **`Your turn (White)`** or **`Opponent's turn (Black)`** (and appends `· Check!` whenever a king is in check).
4. **The Synchronized Chessboard:**
   - **Strict Turn Enforcement:** You can only drag and move **your own color on your own turn**. When it's your opponent's turn, the board locks automatically so accidental touches can never corrupt the game.
   - **Drift-Free Millisecond Clocks:** Every move syncs the exact remaining milliseconds, move number (`ply`), promotion choice, and FEN position to both players — even if a browser tab was briefly in the background. When a clock drops below `10` seconds, it switches to tenths (`00:09.4`) for intense blitz finishes!
5. **Action Bubble Buttons (Below the Board):**
   - **Red Flag (`Resign`):** Opens a confirmation popup to resign the match cleanly.
   - **Amber Handshake (`Draw`):** Sends a mutual draw offer to your opponent.
   - **Blue Flip (`Flip`):** Rotates the board visually 180° — **without** changing your side, turn ownership, or clocks!
6. **Your Profile Row & Collapse Arrow (`v`):**
   - Displays **`You (WHITE)`**, your glowing active clock (`▶ 08:42`), and the **`v` / `^` Hide/Show toggle button**.
7. **Local Feed & Lobby Chat (Bottom Row):**
   - **Local Feed (left):** Mirrors your own webcam so you can check your framing.
   - **Lobby Chat (right):** Shows incoming messages live right beside your video, with an expand button (`⤢`) in the top-right corner.

---

## 2. Drag-to-Resize Sliders & Expanded Chessboard Mode

Notice the thin gray pill bars between the Opponent Video, the Chessboard Card, and the Bottom Row (plus the vertical pill between Local Feed and Lobby Chat)?

**Every single divider is a live drag slider!** Drag them up, down, left, or right to give more room to the video feed or the chessboard.

Want an even bigger chessboard in one tap? Tap the **`v`** button next to your clock to smoothly tuck away the `Resign`, `Draw`, and `Flip` buttons — the board automatically expands to fill the extra space:

<p align="center">
  <img src="./images/14-arena-board-expanded.png" alt="Expanded Chessboard Mode with controls collapsed" width="320" />
</p>

Tap the **`^`** button anytime to slide the controls back out.

---

## 3. Session Control Bar & Custom `...` More Menu

At the very bottom sits the 4-button media toolbar:

| Icon | Function |
| :---: | :--- |
| **🎤 Microphone** | Toggles your own microphone on/off (turns red when muted). |
| **📹 Camera** | Toggles your own webcam on/off. |
| **📞 Red Hang Up** | Ends the call and returns you cleanly to the Home Lobby. |
| **`...` More Menu** | Opens the custom speech-bubble popover shown below. |

<p align="center">
  <img src="./images/10-arena-livekit-popover.png" alt="LiveKit Relay badge and More Menu popover" width="320" />
</p>

Inside the **`...`** popover, you can customize your view without disconnecting:
- **Opponent Video:** Show or completely hide your opponent's video pane.
- **Mute Opponent:** Mute your opponent's voice audio while still keeping their video visible!
- **Local Video:** Hide your self-view preview to give Lobby Chat the full bottom width.
- **Lobby Chat:** Hide the chat box to give your video feeds extra breathing room.

---

## 4. Expanded Lobby Conversation & Mutual Draw Dialog

Tap the **`⤢`** icon on the mini chat box to open the full **Lobby Conversation** sheet with a comfortable message input box and send button:

<p align="center">
  <img src="./images/11-arena-expanded-chat.png" alt="Expanded Lobby Conversation modal" width="320" />
</p>

All chat messages travel directly over the same reliable WebRTC Data Channel as your chess moves — **nothing is stored on our backend server**.

Need to call a truce in a dead-drawn endgame? Tap the amber **`Draw`** button to confirm sending a draw offer:

<p align="center">
  <img src="./images/12-arena-draw-dialog.png" alt="Declare Draw confirmation dialog" width="320" />
</p>

Your opponent immediately receives an interactive **Accept / Decline** prompt, and accepting freezes both clocks and marks the game as `Game Drawn (Agreement)`.

---

## 5. Playing on Desktop & Landscape Mode

Open [chess.feignbird.live](https://chess.feignbird.live) on a laptop, tablet, or rotate your phone horizontally, and the Arena automatically switches into **Landscape Layout**: the `Resign`, `Draw`, and `Flip` buttons shift cleanly to the right side of the chessboard so the board stays tall and spacious.

<p align="center">
  <img src="./images/13-arena-desktop-landscape.png" alt="Chess Stream Arena Desktop Landscape Layout" width="760" />
</p>

---

👉 **Next up:** [Part 4 — Under the Hood & Future Roadmap: Direct P2P WebRTC, $0 Hosting & Lichess Open Source](./04-under-the-hood-p2p-webrtc-security-and-lichess-roadmap.md)
