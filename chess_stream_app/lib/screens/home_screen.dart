import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';
import '../services/auth_service.dart';
import 'create_session_screen.dart';
import 'entry_screen_1.dart';
import 'session_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _isSearching = false;

  Future<void> _handleUnauthorized() async {
    await AuthService.clearSession();
    if (!mounted) return;
    _showErrorSnackBar('Session expired. Please complete the quick security check.');
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (context) => const EntryScreen1()),
    );
  }

  Future<void> _findRandomSession() async {
    setState(() {
      _isSearching = true;
    });

    try {
      final backendUrl = AppConfig.backendUrl;
      final headers = await AuthService.authHeaders();
      final response = await http.post(
        Uri.parse('$backendUrl/api/session/find_random'),
        headers: headers,
      );

      if (!mounted) return;

      if (response.statusCode == 401) {
        await _handleUnauthorized();
        return;
      }

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['found'] == true) {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => SessionScreen(
                isHost: false,
                roomId: data['room_id'],
                livekitAvailable: data['livekit_available'] == true,
                playerColor: data['color'],
                gameMinutes: data['game_minutes'] ?? 10,
                incrementSeconds: data['increment_seconds'] ?? 0,
                startMuted: false,
                startCameraOff: false,
                startChatOff: false,
              ),
            ),
          );
        } else {
          // No open stranger room available right now
          _showNoMatchFoundDialog();
        }
      } else {
        final errData = jsonDecode(response.body);
        _showErrorSnackBar(errData['error'] ?? 'Failed to find session');
      }
    } catch (e) {
      _showErrorSnackBar('Network error. Is the server running?');
    } finally {
      if (mounted) {
        setState(() {
          _isSearching = false;
        });
      }
    }
  }

  void _showNoMatchFoundDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('No Active Games Found', style: TextStyle(color: Colors.white)),
        content: const Text(
          'There are no strangers waiting for a match right now. Would you like to host a new session or join with a private code?',
          style: TextStyle(color: Color(0xFF94A3B8), fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _showJoinDialog();
            },
            child: const Text('Private Code', style: TextStyle(color: Color(0xFF06B6D4))),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _createSession();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF7C3AED),
              foregroundColor: Colors.white,
            ),
            child: const Text('Host Session'),
          ),
        ],
      ),
    );
  }

  void _showJoinDialog() {
    final TextEditingController roomController = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Join Private Match', style: TextStyle(color: Colors.white)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Enter the private room code shared by your friend:',
              style: TextStyle(color: Color(0xFF94A3B8), fontSize: 14),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: roomController,
              style: const TextStyle(color: Colors.white, fontSize: 18, letterSpacing: 1),
              keyboardType: TextInputType.text,
              textAlign: TextAlign.center,
              decoration: InputDecoration(
                hintText: 'cs-k9m4p2x7q1',
                hintStyle: TextStyle(color: Colors.white.withOpacity(0.3)),
                filled: true,
                fillColor: const Color(0xFF0F172A),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Color(0xFF475569)),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel', style: TextStyle(color: Color(0xFF94A3B8))),
          ),
          ElevatedButton(
            onPressed: () {
              final code = roomController.text.trim();
              if (code.isNotEmpty) {
                Navigator.pop(context);
                _joinSession(code);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF7C3AED),
              foregroundColor: Colors.white,
            ),
            child: const Text('Join Match'),
          ),
        ],
      ),
    );
  }

  Future<void> _joinSession(String roomId) async {
    setState(() {
      _isSearching = true;
    });

    try {
      final backendUrl = AppConfig.backendUrl;
      final headers = await AuthService.authHeaders();
      final response = await http.post(
        Uri.parse('$backendUrl/api/session/join'),
        headers: headers,
        body: jsonEncode({'room_id': roomId}),
      );

      if (!mounted) return;

      if (response.statusCode == 401) {
        await _handleUnauthorized();
        return;
      }

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => SessionScreen(
              isHost: false,
              roomId: data['room_id'],
              playerColor: data['color'],
              livekitAvailable: data['livekit_available'] == true,
              gameMinutes: data['game_minutes'] ?? 10,
              incrementSeconds: data['increment_seconds'] ?? 0,
              startMuted: false,
              startCameraOff: false,
              startChatOff: false,
            ),
          ),
        );
      } else {
        final errData = jsonDecode(response.body);
        _showErrorSnackBar(errData['error'] ?? 'Failed to join session');
      }
    } catch (e) {
      _showErrorSnackBar('Network error. Is the server running?');
    } finally {
      if (mounted) {
        setState(() {
          _isSearching = false;
        });
      }
    }
  }

  void _showErrorSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Colors.redAccent,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  void _createSession() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const CreateSessionScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0F172A), Color(0xFF020617)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 16.0),
            child: _isSearching
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: const [
                        CircularProgressIndicator(
                          valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF7C3AED)),
                        ),
                        SizedBox(height: 24),
                        Text(
                          'Searching/Connecting to session...',
                          style: TextStyle(
                            fontSize: 16,
                            color: Color(0xFF94A3B8),
                            letterSpacing: 0.5,
                          ),
                        ),
                      ],
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 20),
                      // Top Row: Logo & Text
                      Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.asset(
                              'assets/images/logo.png',
                              width: 48,
                              height: 48,
                            ),
                          ),
                          const SizedBox(width: 16),
                          const Text(
                            'chess stream',
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.0,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),

                      const Spacer(),

                      // Find Session Button
                      OutlinedButton(
                        onPressed: _findRandomSession,
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: Color(0xFF334155), width: 2),
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: const Text(
                          'find session',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ),

                      const SizedBox(height: 24),

                      // Create Session Button
                      ElevatedButton(
                        onPressed: _createSession,
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: const Text(
                          'create session',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ),

                      const SizedBox(height: 16),

                      TextButton.icon(
                        onPressed: _showJoinDialog,
                        icon: const Icon(Icons.key_rounded, size: 18, color: Color(0xFF06B6D4)),
                        label: const Text(
                          'Join with Private Room Code',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF06B6D4),
                          ),
                        ),
                      ),

                      const Spacer(),
                    ],
                  ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
