import 'dart:io';
import 'package:flutter/foundation.dart';

/// Centralized application configuration.
/// Ensures clean separation of backend endpoints, anti-bot keys, and WebRTC URLs.
class AppConfig {
  /// Base URL of the Go backend coordinator.
  /// Pass at build/run time using:
  /// `flutter build web --release --dart-define=BACKEND_URL=https://chess-api.feignbird.live --dart-define=TURNSTILE_SITE_KEY=<key>`
  static const String _envBackendUrl = String.fromEnvironment('BACKEND_URL');

  /// Optional Cloudflare Turnstile Site Key (used on Web for 1-click anti-bot verification).
  /// When empty (or on mobile), the client seamlessly falls back to server-verified SHA-256 PoW.
  static const String turnstileSiteKey = String.fromEnvironment('TURNSTILE_SITE_KEY');

  /// Returns the normalized backend base URL (no trailing slash).
  static String get backendUrl {
    if (_envBackendUrl.isNotEmpty) {
      return _envBackendUrl.replaceAll(RegExp(r'/+$'), '');
    }

    if (kIsWeb) {
      return 'http://localhost:8080';
    }

    if (Platform.isAndroid) {
      return 'http://10.0.2.2:8080';
    }

    return 'http://localhost:8080';
  }

  /// Formats LiveKit WebRTC URLs for the current platform.
  /// - For LiveKit Cloud (wss://*.livekit.cloud), returns unchanged.
  /// - For local Docker dev (ws://localhost:7880), maps localhost to 10.0.2.2 on Android emulator.
  static String formatLiveKitUrl(String url) {
    if (url.contains('localhost') && !kIsWeb && Platform.isAndroid) {
      return url.replaceAll('localhost', '10.0.2.2');
    }
    return url;
  }
}
