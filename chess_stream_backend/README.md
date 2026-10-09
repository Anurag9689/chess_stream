# Chess Stream - Go Backend Coordinator

This directory contains the Go backend service for **Chess Stream Arena**.

## 🚀 Responsibilities
- Room creation and random stranger matchmaking.
- Generating signed LiveKit WebRTC JWT tokens for host and joiner participants.
- In-memory session tracking and room occupancy locking.

## 🛠️ Configuration
Copy `.env.example` to `.env` or set the environment variables directly:
```bash
export LIVEKIT_URL="wss://<your-project>.livekit.cloud"
export LIVEKIT_API_KEY="your_api_key_here"
export LIVEKIT_API_SECRET="your_api_secret_here"
export PORT="8080"
```

## ▶️ Building & Running
```bash
# Run directly:
go run main.go

# Or build executable binary:
go build -o server main.go
./server
```

Refer to the root [README.md](../README.md) for full project architecture and deployment details.
