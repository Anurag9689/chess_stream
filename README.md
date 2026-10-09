# ♟️ Chess Stream Arena

[![Flutter](https://img.shields.io/badge/Frontend-Flutter%203.x-02569B?logo=flutter)](https://flutter.dev)
[![Go](https://img.shields.io/badge/Backend-Go%201.20%2B-00ADD8?logo=go)](https://golang.org)
[![LiveKit](https://img.shields.io/badge/WebRTC-LiveKit%20SFU-FF6B6B?logo=webrtc)](https://livekit.io)
[![License](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

**Chess Stream Arena** is a modern, real-time 1v1 video and chess streaming platform. It features synchronized audio/video feeds, random stranger matchmaking, private friend match rooms, lossless chess move synchronization over WebRTC data channels, and low-latency in-game lobby chat.

---

## 📑 Table of Contents
- [Architecture Overview](#-architecture-overview)
- [Repository Structure](#-repository-structure)
- [Prerequisites](#-prerequisites)
- [Setup & Installation](#-setup--installation)
  - [1. Clone Repository](#1-clone-repository)
  - [2. LiveKit Cloud / SFU Setup](#2-livekit-cloud--sfu-setup)
  - [3. Start the Go Backend](#3-start-the-go-backend)
  - [4. Launch the Flutter Client](#4-launch-the-flutter-client)
- [Testing with Physical Phone & Emulator](#-testing-with-physical-phone--emulator)
- [Data Synchronization Protocol](#-data-synchronization-protocol)
- [Backend API Reference](#-backend-api-reference)
- [Key Features & UI Highlights](#-key-features--ui-highlights)
- [Production Roadmap](#-production-roadmap)

---

## 🏛️ Architecture Overview

The system combines a lightweight, stateless **Go Backend** coordinator for authentication and room management, a **LiveKit WebRTC SFU** for media routing and peer synchronization, and a cross-platform **Flutter App**.

```mermaid
graph TD
    subgraph Clients
        Host["Host Player (Flutter App)"]
        Joiner["Opponent / Stranger (Flutter App)"]
    end

    subgraph "Go Coordinator (Port 8080)"
        API["REST API (/api/session)"]
        Matchmaker["Matchmaker & Token Issuer"]
    end

    subgraph "WebRTC SFU"
        LiveKit["LiveKit Server / Cloud (Port 7880 / 443)"]
        DataChannel["Lossless WebRTC Data Channel"]
        MediaRouter["Dynacast Video/Audio Router"]
    end

    Host -->|1. Create Room| API
    Joiner -->|2. Find Random Match| API
    API --> Matchmaker
    Matchmaker -->|3. Signed JWT Credentials| Host
    Matchmaker -->|3. Signed JWT Credentials| Joiner

    Host <-->|4. Audio/Video Streams| MediaRouter
    Joiner <-->|4. Audio/Video Streams| MediaRouter
    Host <-->|5. Chess Moves & Chat| DataChannel
    Joiner <-->|5. Chess Moves & Chat| DataChannel
```

---

## 📂 Repository Structure

This monorepo contains both the frontend application and backend service:

```
chess_stream/
├── .gitignore                      # Monorepo ignore rules (Flutter, Go, OS, IDEs)
├── README.md                       # Comprehensive setup and architecture guide
├── chess_stream_app/               # Flutter mobile & multiplatform client
│   ├── android/                    # Android project configuration & permissions
│   ├── assets/images/              # Logo and graphical assets
│   ├── ios/                        # iOS project & Info.plist permissions
│   ├── lib/
│   │   ├── main.dart               # App entrypoint and routing
│   │   ├── screens/                # UI screens (Splash, Home, Session, Create)
│   │   └── widgets/                # Custom widgets (BubbleButton, SpeechBubble)
│   ├── pubspec.yaml                # Flutter dependencies (livekit_client, chess)
│   └── ...
└── chess_stream_backend/           # Go token issuer & matchmaking service
    ├── .env.example                # Sample environment variables
    ├── go.mod                      # Go module definitions
    ├── go.sum                      # Checksum database
    └── main.go                     # API handlers, JWT generation, & matchmaking
```

---

## ⚙️ Prerequisites

Before getting started, make sure you have the following installed:

1. **Flutter SDK**: Version `>= 3.12.2` ([Installation Guide](https://docs.flutter.dev/get-started/install))
2. **Go**: Version `>= 1.20` ([Installation Guide](https://go.dev/doc/install))
3. **Android Studio** (or Xcode for macOS) with Android SDK and an emulator installed.
4. **LiveKit Account** (Free tier at [cloud.livekit.io](https://cloud.livekit.io)) or local Docker installation.

---

## 🚀 Setup & Installation

### 1. Clone Repository

```bash
git clone git@github.com:Anurag9689/chess_stream.git
cd chess_stream
```

---

### 2. LiveKit Cloud / SFU Setup

WebRTC streaming requires a LiveKit SFU instance. You have two options:

#### Option A: LiveKit Cloud (Recommended - Free & Zero Config)
1. Sign up for a free account at [cloud.livekit.io](https://cloud.livekit.io).
2. Create a project and retrieve:
   - **WebSocket URL**: `wss://<your-project>.livekit.cloud`
   - **API Key**: `APIxxxxxxxxxxxx`
   - **API Secret**: `secretxxxxxxxxxxxxxxxxxxxxxxxx`
*(LiveKit Cloud provides built-in globally distributed STUN/TURN relays at no cost.)*

#### Option B: Local Docker
```bash
docker run --rm -p 7880:7880 -p 7881:7881 -p 7882:7882/udp \
  livekit/livekit-server \
  --config-body "keyval: { devkey: secret }"
```

---

### 3. Start the Go Backend

Navigate to the backend directory and set your LiveKit credentials:

```bash
cd chess_stream_backend

# Using environment variables:
export LIVEKIT_URL="wss://<your-project>.livekit.cloud"
export LIVEKIT_API_KEY="your_api_key_here"
export LIVEKIT_API_SECRET="your_api_secret_here"
export PORT="8080"

# Run the server
go run main.go
```

The coordinator will start on `http://localhost:8080`.

---

### 4. Launch the Flutter Client

1. Open a new terminal and navigate to the Flutter project:
   ```bash
   cd chess_stream_app
   ```
2. Install dependencies:
   ```bash
   flutter pub get
   ```
3. Backend URL Configuration:
   - **Android Emulator**: Works automatically out-of-the-box (`http://10.0.2.2:8080`).
   - **iOS Simulator / Desktop**: Works automatically out-of-the-box (`http://localhost:8080`).
   - **Physical Phone**: Pass your laptop's local LAN IP at run time:
     ```bash
     flutter run --dart-define=BACKEND_URL=http://<YOUR_LAN_IP>:8080
     ```
   *(Managed centrally in `lib/config/app_config.dart`).*
4. Run on a connected device or emulator:
   ```bash
   flutter run
   ```

---

## 📱 Testing with Physical Phone & Emulator

You can test real-time streaming and matchmaking between your laptop's Android emulator and your physical phone on the same Wi-Fi:

1. **Verify Local LAN IP**:
   ```bash
   hostname -I
   # Example: 192.168.29.25
   ```
2. **Start Backend**: Ensure `main.go` is running on your laptop.
3. **Connect Phone**: Connect your phone via USB with **USB Debugging** enabled, connected to the same Wi-Fi network.
4. **Launch Two Instances**:
   ```bash
   # Terminal 1 - Run on Physical Phone (pointing to your laptop's Wi-Fi IP)
   flutter run -d <physical-device-id> --dart-define=BACKEND_URL=http://192.168.x.x:8080

   # Terminal 2 - Run on Android Emulator (aliases host machine automatically)
   flutter run -d <emulator-device-id>
   ```
5. **Test the Matchmaking**:
   - On **Device 1**: Tap **Create Session** $\rightarrow$ Configure timing $\rightarrow$ Tap **Create Session**.
   - On **Device 2**: Tap **Find Session**.
   - **Result**: The stranger automatically connects to Device 1 without typing any codes. Video and audio stream simultaneously, and chess moves sync in real time!

---

## 🔄 Data Synchronization Protocol

Chess moves, chat, and game control events are broadcast via LiveKit's **lossless WebRTC Data Channel** using JSON packets:

### 1. Chess Move (`type: "move"`)
```json
{
  "type": "move",
  "from": "e2",
  "to": "e4",
  "promotion": "q"
}
```

### 2. In-Game Lobby Chat (`type: "chat"`)
```json
{
  "type": "chat",
  "message": "Good game! Nice opening move."
}
```

### 3. Game Control Actions (`type: "action"`)
```json
{
  "type": "action",
  "action": "resign" | "draw_offer" | "draw_accept" | "draw_decline"
}
```

---

## 📡 Backend API Reference

| Endpoint | Method | Description |
| :--- | :--- | :--- |
| `/api/session/create` | `POST` | Creates a new match room, assigns random player color, and issues Host LiveKit JWT. |
| `/api/session/find_random` | `POST` / `GET` | Finds an available waiting room, locks it (`IsOccupied = true`), and issues Joiner JWT. |
| `/api/session/join` | `POST` | Joins a specific private room code (`{"room_id": "room_123456"}`). |
| `/health` | `GET` | Service liveness healthcheck (`HTTP 200 OK`). |

---

## ✨ Key Features & UI Highlights

- **Dynamic Public Matchmaking**: Strangers find each other with a single tap. Private codes are preserved for friends.
- **Bi-directional Video & Audio**: Opponent and local feeds rendered via `VideoTrackRenderer` with hardware camera switching.
- **Smart Chessboard Layout**: Hiding the chess control buttons smoothly scales down surrounding containers, giving the chessboard physical room to expand.
- **Selective Audio Muting**: Mute opponent audio without disrupting video via track subscription controls.
- **Responsive Clocks**: Configurable match minutes and second increments per move. Timers only start after White's first move.
- **Mutual Draw & Resign Protocol**: Interactive dialogs to send and accept/decline draw offers.

---

## 🛣️ Production Roadmap

- [x] WebRTC SFU integration with LiveKit Go SDK and Flutter Client.
- [x] Automatic stranger matchmaking and private room code fallback.
- [x] Smooth responsive chessboard expansion animations.
- [ ] **Redis Cluster Cache**: Migrate Go backend's in-memory `sync.Map` to Redis for multi-node load balancing.
- [ ] **Lifecycle Reconnection Overlay**: Auto-pause clocks when a player's phone receives an incoming call or minimizes the app.
- [ ] **Turn History Notation**: Export PGN notation of matches upon completion.

---

## 👤 Author & License

- **Author**: Anurag Pandey ([@Anurag9689](https://github.com/Anurag9689))
- **Repository**: [git@github.com:Anurag9689/chess_stream.git](https://github.com/Anurag9689/chess_stream.git)
- **License**: MIT
