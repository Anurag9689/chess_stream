import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../config/app_config.dart';

/// Manages the backend-signed 24-hour guest session token obtained via
/// Cloudflare Turnstile (Web) or cryptographic SHA-256 Proof-of-Work (Android / fallback).
class AuthService {
  static const String _tokenKey = 'chess_session_token';
  static const String _expiresAtKey = 'chess_session_expires_at';

  /// Returns true if a valid, unexpired backend-signed session token is cached locally.
  static Future<bool> hasValidSession() async {
    final token = await getToken();
    return token != null && token.isNotEmpty;
  }

  /// Returns the cached session token if still valid (with a 5-minute safety margin).
  static Future<String?> getToken() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_tokenKey);
    final exp = prefs.getInt(_expiresAtKey) ?? 0;
    if (token == null || token.isEmpty) return null;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (nowSec + 300 >= exp) {
      await clearSession();
      return null;
    }
    return token;
  }

  static Future<void> clearSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    await prefs.remove(_expiresAtKey);
  }

  static Future<void> _saveSession(String token, int expiresAt) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, token);
    await prefs.setInt(_expiresAtKey, expiresAt);
  }

  /// Builds JSON headers including the Bearer session token.
  static Future<Map<String, String>> authHeaders() async {
    final token = await getToken();
    return {
      'Content-Type': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  /// Exchanges a Cloudflare Turnstile response token for a signed 24h backend session JWT.
  static Future<void> verifyWithTurnstile(String turnstileToken) async {
    final resp = await http
        .post(
          Uri.parse('${AppConfig.backendUrl}/api/auth/verify'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'turnstile_token': turnstileToken}),
        )
        .timeout(const Duration(seconds: 12));

    if (resp.statusCode != 200) {
      final msg = _extractError(resp.body, 'Human verification failed');
      throw Exception(msg);
    }

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final token = data['session_token'] as String?;
    final exp = (data['expires_at'] as num?)?.toInt() ?? 0;
    if (token == null || token.isEmpty) {
      throw Exception('Invalid verification response from server');
    }
    await _saveSession(token, exp);
  }

  /// Fetches a signed server challenge, solves SHA-256 Proof-of-Work asynchronously,
  /// and exchanges the solution for a signed 24h backend session JWT.
  static Future<void> verifyWithProofOfWork() async {
    final chResp = await http
        .get(Uri.parse('${AppConfig.backendUrl}/api/auth/challenge'))
        .timeout(const Duration(seconds: 12));

    if (chResp.statusCode != 200) {
      final msg = _extractError(chResp.body, 'Could not reach server for verification');
      throw Exception(msg);
    }

    final ch = jsonDecode(chResp.body) as Map<String, dynamic>;
    final challengeId = ch['challenge_id'] as String;
    final nonce = ch['nonce'] as String;
    final difficulty = (ch['difficulty'] as num).toInt();

    final solution = await _solvePoW(nonce, difficulty);

    final verResp = await http
        .post(
          Uri.parse('${AppConfig.backendUrl}/api/auth/verify'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'challenge_id': challengeId,
            'solution': solution,
          }),
        )
        .timeout(const Duration(seconds: 12));

    if (verResp.statusCode != 200) {
      final msg = _extractError(verResp.body, 'Verification rejected by server');
      throw Exception(msg);
    }

    final data = jsonDecode(verResp.body) as Map<String, dynamic>;
    final token = data['session_token'] as String?;
    final exp = (data['expires_at'] as num?)?.toInt() ?? 0;
    if (token == null || token.isEmpty) {
      throw Exception('Invalid session response from server');
    }
    await _saveSession(token, exp);
  }

  /// Non-blocking fire-and-forget cleanup when a host exits a waiting room early.
  static Future<void> leaveRoom(String roomId) async {
    try {
      final headers = await authHeaders();
      await http
          .post(
            Uri.parse('${AppConfig.backendUrl}/api/session/leave'),
            headers: headers,
            body: jsonEncode({'room_id': roomId}),
          )
          .timeout(const Duration(seconds: 4));
    } catch (_) {}
  }

  static Future<String> _solvePoW(String nonce, int difficulty) async {
    int counter = 0;
    while (true) {
      final candidate = counter.toString();
      final digest = sha256.convert(utf8.encode('$nonce:$candidate')).bytes;
      if (_hasLeadingZeroBits(digest, difficulty)) {
        return candidate;
      }
      counter++;
      if (counter % 1500 == 0) {
        await Future<void>.delayed(Duration.zero);
      }
    }
  }

  static bool _hasLeadingZeroBits(List<int> bytes, int bits) {
    final fullBytes = bits ~/ 8;
    final remBits = bits % 8;
    for (int i = 0; i < fullBytes; i++) {
      if (bytes[i] != 0) return false;
    }
    if (remBits > 0) {
      final mask = (0xFF << (8 - remBits)) & 0xFF;
      if ((bytes[fullBytes] & mask) != 0) return false;
    }
    return true;
  }

  static String _extractError(String body, String fallback) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] is String && (decoded['error'] as String).isNotEmpty) {
        return decoded['error'] as String;
      }
    } catch (_) {}
    return fallback;
  }
}
