import 'dart:io';
import 'package:flutter/foundation.dart';

/// Centralized application configuration.
/// Ensures clean separation of backend endpoints and WebRTC media URLs.
class AppConfig {
  /// Base URL of the Go backend coordinator.
  /// Can be configured at run time using:
  /// `flutter run --dart-define=BACKEND_URL=http://<YOUR_IP>:8080`
  static const String _envBackendUrl = String.fromEnvironment('BACKEND_URL');

  /// Returns the appropriate backend URL based on platform and environment.
  static String get backendUrl {
    // 1. If explicit environment variable passed at runtime, prioritize it
    if (_envBackendUrl.isNotEmpty) {
      return _envBackendUrl;
    }

    // 2. Web client defaults to localhost
    if (kIsWeb) {
      return 'http://localhost:8080';
    }

    // 3. Android emulator automatically aliases host machine loopback to 10.0.2.2
    if (Platform.isAndroid) {
      return 'http://10.0.2.2:8080';
    }

    // 4. iOS Simulator, macOS, Linux, Windows default to localhost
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
