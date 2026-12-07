import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';
import '../services/auth_service.dart';
import 'entry_screen_1.dart';
import 'session_screen.dart';

class CreateSessionScreen extends StatefulWidget {
  const CreateSessionScreen({super.key});

  @override
  State<CreateSessionScreen> createState() => _CreateSessionScreenState();
}

class _CreateSessionScreenState extends State<CreateSessionScreen> {
  int _minutes = 10;
  int _incrementSeconds = 0;
  bool _startMuted = false;
  bool _startCameraOff = false;
  bool _startChatOff = false;
  bool _isCreating = false;

  Future<void> _createSession() async {
    setState(() {
      _isCreating = true;
    });

    try {
      final backendUrl = AppConfig.backendUrl;
      final headers = await AuthService.authHeaders();
      final response = await http.post(
        Uri.parse('$backendUrl/api/session/create'),
        headers: headers,
        body: jsonEncode({
          'game_minutes': _minutes,
          'increment_seconds': _incrementSeconds,
          'start_muted': _startMuted,
          'start_camera_off': _startCameraOff,
          'start_chat_off': _startChatOff,
        }),
      );

      if (!mounted) return;

      if (response.statusCode == 401) {
        await AuthService.clearSession();
        if (!mounted) return;
        _showErrorSnackBar('Session expired. Please complete the quick security check.');
        Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(builder: (context) => const EntryScreen1()),
          (_) => false,
        );
        return;
      }

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => SessionScreen(
              isHost: true,
              roomId: data['room_id'],
              livekitAvailable: data['livekit_available'] == true,
              playerColor: data['color'],
              gameMinutes: data['game_minutes'] ?? _minutes,
              incrementSeconds: data['increment_seconds'] ?? _incrementSeconds,
              startMuted: _startMuted,
              startCameraOff: _startCameraOff,
              startChatOff: _startChatOff,
            ),
          ),
        );
      } else {
        final errData = jsonDecode(response.body);
        _showErrorSnackBar(errData['error'] ?? 'Failed to create session');
      }
    } catch (e) {
      _showErrorSnackBar('Network error. Is the server running?');
    } finally {
      if (mounted) {
        setState(() {
          _isCreating = false;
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

  @override
  Widget build(BuildContext context) {
    final double minIncrement = _minutes == 0 ? 2.0 : 0.0;
    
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
          child: _isCreating
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: const [
                      CircularProgressIndicator(
                        valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF7C3AED)),
                      ),
                      SizedBox(height: 24),
                      Text(
                        'Creating chess stream session...',
                        style: TextStyle(
                          fontSize: 16,
                          color: Color(0xFF94A3B8),
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 20),
                      // Top Row: Logo & Text
                      Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.arrow_back, color: Colors.white),
                            onPressed: () => Navigator.pop(context),
                          ),
                          const SizedBox(width: 8),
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

                      // Title
                      const Center(
                        child: Text(
                          'Select\nMatch timing',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                            height: 1.3,
                          ),
                        ),
                      ),

                      const SizedBox(height: 40),

                      // Minutes Slider Label
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16.0),
                        child: Text(
                          'minutes : $_minutes',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      // Minutes Slider
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: Colors.white,
                          inactiveTrackColor: Colors.white24,
                          thumbColor: Colors.white,
                          overlayColor: Colors.white.withOpacity(0.12),
                          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
                          trackHeight: 4,
                        ),
                        child: Slider(
                          value: _minutes.toDouble(),
                          min: 0,
                          max: 15,
                          divisions: 15,
                          onChanged: (val) {
                            setState(() {
                              _minutes = val.round();
                              if (_minutes == 0 && _incrementSeconds < 2) {
                                _incrementSeconds = 2;
                              }
                            });
                          },
                        ),
                      ),

                      const SizedBox(height: 24),

                      // Increment Slider Label
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16.0),
                        child: Text(
                          'increment in seconds : $_incrementSeconds',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      // Increment Slider
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: Colors.white,
                          inactiveTrackColor: Colors.white24,
                          thumbColor: Colors.white,
                          overlayColor: Colors.white.withOpacity(0.12),
                          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
                          trackHeight: 4,
                        ),
                        child: Slider(
                          value: _incrementSeconds.toDouble().clamp(minIncrement, 30.0),
                          min: minIncrement,
                          max: 30,
                          divisions: (30 - minIncrement).toInt(),
                          onChanged: (val) {
                            setState(() {
                              _incrementSeconds = val.round();
                            });
                          },
                        ),
                      ),

                      const Spacer(),

                      // 3 Circular Toggle Buttons
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          // Green circle: start muted
                          _buildToggleButton(
                            icon: _startMuted ? Icons.mic_off : Icons.mic,
                            label: "Mute Mic",
                            color: Colors.greenAccent,
                            isActive: _startMuted,
                            onTap: () {
                              setState(() {
                                _startMuted = !_startMuted;
                              });
                            },
                          ),
                          const SizedBox(width: 24),
                          // Blue circle: camera off
                          _buildToggleButton(
                            icon: _startCameraOff ? Icons.videocam_off : Icons.videocam,
                            label: "Camera Off",
                            color: Colors.blueAccent,
                            isActive: _startCameraOff,
                            onTap: () {
                              setState(() {
                                _startCameraOff = !_startCameraOff;
                              });
                            },
                          ),
                          const SizedBox(width: 24),
                          // Red circle: chat off
                          _buildToggleButton(
                            icon: _startChatOff ? Icons.chat_bubble_outline : Icons.chat,
                            label: "Chat Off",
                            color: Colors.redAccent,
                            isActive: _startChatOff,
                            onTap: () {
                              setState(() {
                                _startChatOff = !_startChatOff;
                              });
                            },
                          ),
                        ],
                      ),

                      const Spacer(),

                      // Create Session Button
                      Container(
                        margin: const EdgeInsets.symmetric(horizontal: 16.0),
                        child: OutlinedButton(
                          onPressed: _createSession,
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: Colors.white, width: 2.5),
                            padding: const EdgeInsets.symmetric(vertical: 20),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            'create session',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                    ],
                  ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildToggleButton({
    required IconData icon,
    required String label,
    required Color color,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isActive ? color.withOpacity(0.2) : Colors.transparent,
              border: Border.all(
                color: isActive ? color : color.withOpacity(0.4),
                width: 3.0,
              ),
              boxShadow: isActive
                  ? [
                      BoxShadow(
                        color: color.withOpacity(0.5),
                        blurRadius: 16,
                        spreadRadius: 2,
                      )
                    ]
                  : [],
            ),
            child: Icon(
              icon,
              size: 32,
              color: isActive ? color : Colors.white.withOpacity(0.75),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: isActive ? color : Colors.white.withOpacity(0.75),
            ),
          ),
        ],
      ),
    );
  }
}
