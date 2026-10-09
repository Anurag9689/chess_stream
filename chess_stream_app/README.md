# Chess Stream - Flutter Client

This directory contains the cross-platform Flutter application for **Chess Stream Arena**.

## 📱 Features
- Real-time video/audio rendering powered by `livekit_client`.
- Turn-based chess engine with move validation using `flutter_chess_board` and `chess`.
- Dynamic fluid layout resizing and animation.
- Instant public matchmaking and private room code support.
- In-game live chat over WebRTC data channels.

## 🚀 Running the App
```bash
# Get dependencies
flutter pub get

# Run on Android Emulator, iOS Simulator, or Desktop (defaults to loopback):
flutter run

# Run on a physical phone connected over Wi-Fi (pointing to laptop's LAN IP):
flutter run --dart-define=BACKEND_URL=http://<YOUR_LAN_IP>:8080
```

### ⚙️ Configuration
Backend endpoints and LiveKit URL mapping are managed centrally in `lib/config/app_config.dart`.
By default:
- Android Emulator automatically connects to `http://10.0.2.2:8080`.
- iOS Simulator & Desktop automatically connect to `http://localhost:8080`.
- Physical devices can pass `--dart-define=BACKEND_URL=...` at run time.

Refer to the root [README.md](../README.md) for full project architecture and backend configuration.
