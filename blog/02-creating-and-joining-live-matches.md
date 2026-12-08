# Part 2: Creating Matches, Random Matchmaking & Private Friend Rooms

Whether you want to play a lightning-fast 3-minute blitz game with your camera off or a relaxed 10+5 rapid game face-to-face with a friend, setting up a match in **Chess Stream Arena** takes less than five seconds.

---

## 1. Configuring Your Match (`create session`)

Tap **`create session`** from the Home Lobby to open the **Match Timing & Privacy** screen:

<p align="center">
  <img src="./images/07-create-session-settings.png" alt="Create Session Match Timing and Privacy Settings" width="320" />
</p>

### Every Control Explained

1. **`minutes` Slider:** Sets the starting clock for **both** White and Black (from fast blitz up to long rapid games).
2. **`increment in seconds` Slider:** Adds bonus seconds to a player's clock every time they finish a move (for example, `10 minutes + 5 seconds` means you gain 5 seconds after each move).
3. **Privacy Pre-Flight Toggles (3 Circular Icons):** Want to join silently before turning your camera on? Tap any toggle before starting:
   - **Mute Mic (Microphone icon):** Joins the room with your microphone muted.
   - **Camera Off (Video camera icon):** Joins with your webcam disabled — you can still play full chess and chat even if your device has no webcam at all!
   - **Chat Off (Speech bubble icon):** Hides the Lobby Chat panel at startup to maximize screen space.
4. **`create session` Button:** Requests a unique, unguessable room ID (like `cs-7k9m2p4q8x`) from the backend, randomly assigns you **White** or **Black**, and opens the Match Arena.

> **Tip:** Every room ID is cryptographically generated with ~50 bits of randomness, so strangers can never guess your private room code.

---

## 2. The Waiting Room & Sharing Your Room Code

As soon as you create a session, you enter the Arena in **Waiting Mode**:

<p align="center">
  <img src="./images/08-arena-waiting-room.png" alt="Arena Waiting Room with copyable room code" width="320" />
</p>

Notice three helpful details while you wait:

- **Copyable Room Code Pill (`cs-7k9m2p4q8x 📋`):** Located right in the middle of the top player bar. Tap it once to copy the code to your clipboard and send it to a friend.
- **Connection Status (`Opponent · Waiting...`):** Clearly tells you that your opponent hasn't connected yet.
- **Protected Chessboard (`Waiting for opponent to join...`):** Pieces stay locked until your opponent connects, so neither player can accidentally move early or start the clocks prematurely.

*(If you change your mind and tap the red Hang Up button before anyone joins, the app notifies the backend to clean up the empty room immediately!)*

---

## 3. Joining a Friend's Room (`Join with Private Room Code`)

When your friend sends you a room code, tap **`Join with Private Room Code`** on the Home Lobby:

<p align="center">
  <img src="./images/06-join-private-dialog.png" alt="Join Private Match dialog" width="320" />
</p>

1. Paste the code (`cs-7k9m2p4q8x`) into the input box.
2. Tap **`Join Match`**.
3. You are automatically assigned the opposite color, connected to your friend's exact time control, and placed straight into the live match!

*(What if a third person tries to paste a room code that already has two players? The backend rejects it with a safe `409 Conflict` room-full guard so nobody can hijack an active match.)*

---

## 4. Instant Random Matchmaking (`find session`)

Don't have a specific friend online? Tap **`find session`** on the Home Lobby. The backend atomically pairs you with an available waiting player (with mutex locking so two joiners can never collide into the same room) and connects you face-to-face right away.

---

👉 **Next up:** [Part 3 — Inside the Match Arena: Every Button, Slider, Chat & Sync Feature](./03-playing-in-the-arena-board-video-and-chat.md)
