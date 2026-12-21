import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';
import '../services/auth_service.dart';
import '../services/board_preferences.dart';
import 'entry_screen_1.dart';
import 'session_screen.dart';

class CreateSessionScreen extends StatefulWidget {
  const CreateSessionScreen({super.key});

  @override
  State<CreateSessionScreen> createState() => _CreateSessionScreenState();
}

class _CreateSessionScreenState extends State<CreateSessionScreen> {
  static const _adjectives = [
    'Velvet', 'Crimson', 'Golden', 'Silver', 'Midnight', 'Emerald',
    'Royal', 'Cobalt', 'Amber', 'Aurora', 'Stellar', 'Noble', 'Swift',
    'Radiant', 'Arctic', 'Cosmic', 'Sapphire', 'Ivory',
  ];
  static const _nouns = [
    'Knight', 'Gambit', 'Rook', 'Queen', 'Bishop', 'Citadel',
    'Crown', 'Castle', 'Endgame', 'Vanguard', 'Arena', 'Duel',
    'Tactic', 'Beacon', 'Fortress',
  ];

  final TextEditingController _nameController = TextEditingController();
  final Random _rng = Random();

  int _minutes = 10;
  int _incrementSeconds = 0;
  bool _startMuted = false;
  bool _startCameraOff = false;
  bool _startChatOff = false;
  bool _forceP2P = false;
  bool _isPrivate = false;
  bool _isCreating = false;

  @override
  void initState() {
    super.initState();
    _rerollName();
    unawaited(_loadDefaultForceP2P());
  }

  Future<void> _loadDefaultForceP2P() async {
    final prefs = await BoardPreferences.load();
    if (!mounted) return;
    setState(() => _forceP2P = prefs.defaultForceP2P);
  }

  void _rerollName() {
    final adj = _adjectives[_rng.nextInt(_adjectives.length)];
    final noun = _nouns[_rng.nextInt(_nouns.length)];
    final num = 10 + _rng.nextInt(90);
    _nameController.text = '$adj $noun #$num';
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _createSession() async {
    setState(() => _isCreating = true);

    try {
      final prefs = await BoardPreferences.load();
      await prefs.copyWith(defaultForceP2P: _forceP2P).save();

      final backendUrl = AppConfig.backendUrl;
      final headers = await AuthService.authHeaders();
      final response = await http.post(
        Uri.parse('$backendUrl/api/session/create'),
        headers: headers,
        body: jsonEncode({
          'session_name': _nameController.text.trim(),
          'game_minutes': _minutes,
          'increment_seconds': _incrementSeconds,
          'start_muted': _startMuted,
          'start_camera_off': _startCameraOff,
          'start_chat_off': _startChatOff,
          'force_p2p': _forceP2P,
          'is_private': _isPrivate,
        }),
      );

      if (!mounted) return;

      if (response.statusCode == 401) {
        await AuthService.clearSession();
        if (!mounted) return;
        _showErrorSnackBar(
          'Session expired. Please complete the quick security check.',
        );
        Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(builder: (context) => const EntryScreen1()),
          (_) => false,
        );
        return;
      }

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => SessionScreen(
              isHost: true,
              roomId: data['room_id'] as String,
              sessionName: data['session_name'] as String?,
              livekitAvailable: data['livekit_available'] == true,
              forceP2P: data['force_p2p'] == true,
              livekitMaxSeconds:
                  (data['livekit_max_seconds'] as num?)?.toInt() ?? 600,
              playerColor: data['color'] as String,
              gameMinutes: (data['game_minutes'] as num?)?.toInt() ?? _minutes,
              incrementSeconds:
                  (data['increment_seconds'] as num?)?.toInt() ??
                      _incrementSeconds,
              startMuted: _startMuted,
              startCameraOff: _startCameraOff,
              startChatOff: _startChatOff,
            ),
          ),
        );
      } else {
        final errData = jsonDecode(response.body);
        _showErrorSnackBar(
          errData['error']?.toString() ?? 'Failed to create session',
        );
      }
    } catch (_) {
      _showErrorSnackBar('Network error. Is the server running?');
    } finally {
      if (mounted) {
        setState(() => _isCreating = false);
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

  void _applyPreset(int mins, int inc) {
    setState(() {
      _minutes = mins;
      _incrementSeconds = inc;
    });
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
              ? const Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CircularProgressIndicator(
                        valueColor:
                            AlwaysStoppedAnimation<Color>(Color(0xFF7C3AED)),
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
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20.0,
                        vertical: 14.0,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Header
                          Row(
                            children: [
                              IconButton(
                                icon: const Icon(
                                  Icons.arrow_back,
                                  color: Colors.white,
                                ),
                                onPressed: () => Navigator.pop(context),
                              ),
                              const SizedBox(width: 6),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Image.asset(
                                  'assets/images/logo.png',
                                  width: 40,
                                  height: 40,
                                ),
                              ),
                              const SizedBox(width: 12),
                              const Text(
                                'Host Chess Session',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),

                          // Hosted Table Name
                          const Text(
                            'HOSTED TABLE NAME (SHOWN ON DASHBOARD)',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF94A3B8),
                              letterSpacing: 0.6,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _nameController,
                                  maxLength: 32,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                  decoration: InputDecoration(
                                    counterText: '',
                                    hintText: 'e.g. Velvet Knight #42',
                                    hintStyle: const TextStyle(
                                      color: Colors.white30,
                                    ),
                                    filled: true,
                                    fillColor: const Color(0xFF1E293B),
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 12,
                                    ),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      borderSide: const BorderSide(
                                        color: Color(0xFF334155),
                                      ),
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      borderSide: const BorderSide(
                                        color: Color(0xFF334155),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              IconButton.filled(
                                tooltip: 'Generate new nice table name',
                                style: IconButton.styleFrom(
                                  backgroundColor: const Color(0xFF1E293B),
                                  side: const BorderSide(
                                    color: Color(0xFF334155),
                                  ),
                                  padding: const EdgeInsets.all(12),
                                ),
                                icon: const Icon(
                                  Icons.casino_outlined,
                                  color: Color(0xFF06B6D4),
                                ),
                                onPressed: () => setState(_rerollName),
                              ),
                            ],
                          ),

                          const SizedBox(height: 18),

                          // Quick Time Control Presets
                          const Text(
                            'QUICK TIME CONTROL',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF94A3B8),
                              letterSpacing: 0.6,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _presetChip('1+0 Bullet', 1, 0),
                              _presetChip('3+2 Blitz', 3, 2),
                              _presetChip('5+3 Blitz', 5, 3),
                              _presetChip('10+0 Rapid', 10, 0),
                              _presetChip('15+10 Rapid', 15, 10),
                            ],
                          ),
                          const SizedBox(height: 14),

                          // Minutes Slider
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Minutes per side',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                              Text(
                                '$_minutes min',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF06B6D4),
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            value: _minutes.toDouble(),
                            min: 0,
                            max: 30,
                            divisions: 30,
                            activeColor: const Color(0xFF06B6D4),
                            inactiveColor: Colors.white12,
                            onChanged: (val) {
                              setState(() {
                                _minutes = val.round();
                                if (_minutes == 0 && _incrementSeconds < 2) {
                                  _incrementSeconds = 2;
                                }
                              });
                            },
                          ),

                          // Increment Slider
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Increment per move',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                              Text(
                                '+$_incrementSeconds sec',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF06B6D4),
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            value: _incrementSeconds
                                .toDouble()
                                .clamp(minIncrement, 30.0),
                            min: minIncrement,
                            max: 30,
                            divisions: (30 - minIncrement).toInt(),
                            activeColor: const Color(0xFF06B6D4),
                            inactiveColor: Colors.white12,
                            onChanged: (val) => setState(
                              () => _incrementSeconds = val.round(),
                            ),
                          ),

                          const SizedBox(height: 10),

                          // Connection & Privacy Cards
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF1E293B),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: _forceP2P
                                    ? Colors.greenAccent.withValues(alpha: 0.6)
                                    : const Color(0xFF334155),
                              ),
                            ),
                            child: Column(
                              children: [
                                SwitchListTile.adaptive(
                                  contentPadding: EdgeInsets.zero,
                                  activeThumbColor: Colors.greenAccent,
                                  title: const Text(
                                    'Force Direct P2P Only (24h Free)',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                  subtitle: Text(
                                    _forceP2P
                                        ? 'Locked to Direct P2P — free 24-hour sessions, never burns LiveKit quota.'
                                        : 'Hybrid: tries free 24h P2P first; falls back to 10-min LiveKit relay only if firewall blocks.',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: Color(0xFF94A3B8),
                                    ),
                                  ),
                                  value: _forceP2P,
                                  onChanged: (v) =>
                                      setState(() => _forceP2P = v),
                                ),
                                const Divider(height: 1, color: Colors.white10),
                                SwitchListTile.adaptive(
                                  contentPadding: EdgeInsets.zero,
                                  activeThumbColor: const Color(0xFF7C3AED),
                                  title: const Text(
                                    'Private Room (Code Only)',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                  subtitle: Text(
                                    _isPrivate
                                        ? 'Hidden from Public Dashboard — only friends with your code can join.'
                                        : 'Listed publicly on the Hosted Sessions Dashboard & Quick Match.',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: Color(0xFF94A3B8),
                                    ),
                                  ),
                                  value: _isPrivate,
                                  onChanged: (v) =>
                                      setState(() => _isPrivate = v),
                                ),
                              ],
                            ),
                          ),

                          const SizedBox(height: 18),

                          // 3 Media Toggles
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              _buildToggleButton(
                                icon: _startMuted ? Icons.mic_off : Icons.mic,
                                label: _startMuted ? 'Mic Muted' : 'Mic On',
                                color: Colors.greenAccent,
                                isActive: _startMuted,
                                onTap: () => setState(
                                  () => _startMuted = !_startMuted,
                                ),
                              ),
                              const SizedBox(width: 24),
                              _buildToggleButton(
                                icon: _startCameraOff
                                    ? Icons.videocam_off
                                    : Icons.videocam,
                                label:
                                    _startCameraOff ? 'Cam Off' : 'Cam On',
                                color: Colors.blueAccent,
                                isActive: _startCameraOff,
                                onTap: () => setState(
                                  () => _startCameraOff = !_startCameraOff,
                                ),
                              ),
                              const SizedBox(width: 24),
                              _buildToggleButton(
                                icon: _startChatOff
                                    ? Icons.chat_bubble_outline
                                    : Icons.chat,
                                label:
                                    _startChatOff ? 'Chat Off' : 'Chat On',
                                color: Colors.purpleAccent,
                                isActive: _startChatOff,
                                onTap: () => setState(
                                  () => _startChatOff = !_startChatOff,
                                ),
                              ),
                            ],
                          ),

                          const SizedBox(height: 22),

                          // Create Button
                          ElevatedButton(
                            onPressed: _createSession,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF7C3AED),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 18),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            child: const Text(
                              'Launch Hosted Session',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _presetChip(String label, int mins, int inc) {
    final selected = _minutes == mins && _incrementSeconds == inc;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => _applyPreset(mins, inc),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF7C3AED).withValues(alpha: 0.3)
              : const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color:
                selected ? const Color(0xFF06B6D4) : const Color(0xFF334155),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.bold : FontWeight.w500,
            color: selected ? Colors.white : Colors.white70,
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
            duration: const Duration(milliseconds: 220),
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isActive ? color.withValues(alpha: 0.2) : Colors.transparent,
              border: Border.all(
                color: isActive ? color : color.withValues(alpha: 0.45),
                width: 2.5,
              ),
            ),
            child: Icon(
              icon,
              size: 26,
              color: isActive ? color : Colors.white70,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: isActive ? color : Colors.white70,
            ),
          ),
        ],
      ),
    );
  }
}
