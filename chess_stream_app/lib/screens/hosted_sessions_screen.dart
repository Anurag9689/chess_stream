import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';
import '../services/auth_service.dart';
import 'create_session_screen.dart';
import 'entry_screen_1.dart';
import 'session_screen.dart';

/// Public Hosted Sessions Dashboard where players browse open chess tables
/// with unique memorable names, time controls, and P2P/Hybrid mode tags.
class HostedSessionsScreen extends StatefulWidget {
  final VoidCallback? onPlayBotTap;

  const HostedSessionsScreen({super.key, this.onPlayBotTap});

  @override
  State<HostedSessionsScreen> createState() => _HostedSessionsScreenState();
}

class _HostedSessionsScreenState extends State<HostedSessionsScreen> {
  List<Map<String, dynamic>> _sessions = [];
  int _waitingRooms = 0;
  int _activeMatches = 0;
  int _playersOnline = 0;
  bool _loading = true;
  bool _joining = false;
  String? _error;
  String _filter = 'all'; // 'all' | 'p2p' | 'blitz' | 'rapid'
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_fetchSessions());
    _pollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_fetchSessions(silent: true)),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _fetchSessions({bool silent = false}) async {
    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final headers = await AuthService.authHeaders();
      final resp = await http
          .get(
            Uri.parse('${AppConfig.backendUrl}/api/session/list'),
            headers: headers,
          )
          .timeout(const Duration(seconds: 10));

      if (!mounted) return;
      if (resp.statusCode == 401) {
        await AuthService.clearSession();
        if (!mounted) return;
        Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(builder: (_) => const EntryScreen1()),
          (_) => false,
        );
        return;
      }
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final rawList = (data['sessions'] as List<dynamic>? ?? []);
        final stats = data['stats'] as Map<String, dynamic>? ?? {};
        setState(() {
          _sessions =
              rawList.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          _waitingRooms = (stats['waiting_rooms'] as num?)?.toInt() ?? 0;
          _activeMatches = (stats['active_matches'] as num?)?.toInt() ?? 0;
          _playersOnline = (stats['players_online'] as num?)?.toInt() ?? 0;
          _loading = false;
          _error = null;
        });
      } else {
        setState(() {
          _loading = false;
          _error = 'Could not load hosted sessions (${resp.statusCode})';
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Network error while fetching lobby tables.';
      });
    }
  }

  Future<void> _joinRoom(String roomId) async {
    if (_joining) return;
    setState(() => _joining = true);
    try {
      final headers = await AuthService.authHeaders();
      final resp = await http
          .post(
            Uri.parse('${AppConfig.backendUrl}/api/session/join'),
            headers: headers,
            body: jsonEncode({'room_id': roomId}),
          )
          .timeout(const Duration(seconds: 12));

      if (!mounted) return;
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => SessionScreen(
              isHost: false,
              roomId: data['room_id'] as String,
              sessionName: data['session_name'] as String?,
              livekitAvailable: data['livekit_available'] == true,
              forceP2P: data['force_p2p'] == true,
              livekitMaxSeconds:
                  (data['livekit_max_seconds'] as num?)?.toInt() ?? 600,
              playerColor: data['color'] as String,
              gameMinutes: (data['game_minutes'] as num?)?.toInt() ?? 10,
              incrementSeconds:
                  (data['increment_seconds'] as num?)?.toInt() ?? 0,
              startMuted: false,
              startCameraOff: false,
              startChatOff: false,
            ),
          ),
        );
      } else {
        final err = jsonDecode(resp.body);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(err['error']?.toString() ?? 'Session already taken!'),
            backgroundColor: Colors.redAccent,
          ),
        );
        unawaited(_fetchSessions(silent: true));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Network error while joining room.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  List<Map<String, dynamic>> get _filteredSessions {
    return _sessions.where((s) {
      final mins = (s['game_minutes'] as num?)?.toInt() ?? 10;
      final forceP2P = s['force_p2p'] == true;
      switch (_filter) {
        case 'p2p':
          return forceP2P;
        case 'blitz':
          return mins <= 5;
        case 'rapid':
          return mins > 5;
        default:
          return true;
      }
    }).toList();
  }

  String _timeCategory(int mins) {
    if (mins <= 2) return 'Bullet';
    if (mins <= 5) return 'Blitz';
    if (mins <= 15) return 'Rapid';
    return 'Classical';
  }

  String _waitLabel(int sec) {
    if (sec < 60) return '${sec}s ago';
    final m = sec ~/ 60;
    return '${m}m ago';
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredSessions;

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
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
              constraints: const BoxConstraints(maxWidth: 960),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Header
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 16, 8),
                    child: Row(
                      children: [
                        IconButton(
                          icon:
                              const Icon(Icons.arrow_back, color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                        const SizedBox(width: 4),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Hosted Sessions Dashboard',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.white,
                                ),
                              ),
                              Text(
                                'Pick any open table to start playing face-to-face',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF94A3B8),
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Refresh',
                          icon: const Icon(Icons.refresh,
                              color: Color(0xFF06B6D4)),
                          onPressed: () => _fetchSessions(),
                        ),
                        ElevatedButton.icon(
                          onPressed: () {
                            Navigator.pushReplacement(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const CreateSessionScreen(),
                              ),
                            );
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF7C3AED),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text(
                            'Host',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Live Arena Stats Bar
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        _statChip(
                          Icons.people_outline,
                          '$_playersOnline online',
                          Colors.greenAccent,
                        ),
                        const SizedBox(width: 8),
                        _statChip(
                          Icons.table_restaurant_outlined,
                          '$_waitingRooms open',
                          const Color(0xFF06B6D4),
                        ),
                        const SizedBox(width: 8),
                        _statChip(
                          Icons.sports_esports_outlined,
                          '$_activeMatches live',
                          Colors.amberAccent,
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 12),

                  // Filter Chips
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        _filterPill('all', 'All Tables (${_sessions.length})'),
                        const SizedBox(width: 8),
                        _filterPill('p2p', 'Direct P2P Only (24h)'),
                        const SizedBox(width: 8),
                        _filterPill('blitz', 'Bullet & Blitz (≤5m)'),
                        const SizedBox(width: 8),
                        _filterPill('rapid', 'Rapid (>5m)'),
                      ],
                    ),
                  ),

                  const SizedBox(height: 12),

                  // Sessions Grid / List
                  Expanded(
                    child: _loading
                        ? const Center(
                            child: CircularProgressIndicator(
                              valueColor: AlwaysStoppedAnimation<Color>(
                                Color(0xFF7C3AED),
                              ),
                            ),
                          )
                        : _error != null
                            ? Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _error!,
                                      style: const TextStyle(
                                          color: Colors.redAccent),
                                    ),
                                    const SizedBox(height: 12),
                                    ElevatedButton(
                                      onPressed: _fetchSessions,
                                      child: const Text('Retry'),
                                    ),
                                  ],
                                ),
                              )
                            : filtered.isEmpty
                                ? _buildEmptyState()
                                : RefreshIndicator(
                                    onRefresh: () => _fetchSessions(),
                                    child: ListView.separated(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        4,
                                        16,
                                        24,
                                      ),
                                      itemCount: filtered.length,
                                      separatorBuilder: (_, _) =>
                                          const SizedBox(height: 10),
                                      itemBuilder: (_, idx) =>
                                          _buildSessionCard(filtered[idx]),
                                    ),
                                  ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _statChip(IconData icon, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            text,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _filterPill(String key, String label) {
    final selected = _filter == key;
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () => setState(() => _filter = key),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF7C3AED).withValues(alpha: 0.3)
              : const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(20),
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

  Widget _buildSessionCard(Map<String, dynamic> s) {
    final roomId = s['room_id']?.toString() ?? '';
    final name = s['session_name']?.toString() ?? roomId;
    final mins = (s['game_minutes'] as num?)?.toInt() ?? 10;
    final inc = (s['increment_seconds'] as num?)?.toInt() ?? 0;
    final forceP2P = s['force_p2p'] == true;
    final waitSec = (s['waiting_seconds'] as num?)?.toInt() ?? 0;
    final muted = s['start_muted'] == true;
    final camOff = s['start_camera_off'] == true;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: forceP2P
              ? Colors.greenAccent.withValues(alpha: 0.45)
              : const Color(0xFF334155),
          width: 1.2,
        ),
      ),
      child: Row(
        children: [
          // Time control badge
          Container(
            width: 66,
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF334155)),
            ),
            child: Column(
              children: [
                Text(
                  '$mins+$inc',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    fontFamily: 'monospace',
                  ),
                ),
                Text(
                  _timeCategory(mins),
                  style: const TextStyle(
                    fontSize: 10,
                    color: Color(0xFF06B6D4),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    _miniTag(
                      forceP2P ? 'Direct P2P · 24h' : 'Hybrid · P2P/10m',
                      forceP2P ? Colors.greenAccent : const Color(0xFF06B6D4),
                    ),
                    _miniTag(
                      camOff ? 'No Cam' : 'Video',
                      camOff ? Colors.white38 : Colors.purpleAccent,
                    ),
                    _miniTag(
                      muted ? 'Muted' : 'Voice',
                      muted ? Colors.white38 : Colors.amberAccent,
                    ),
                    _miniTag(_waitLabel(waitSec), Colors.white54),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          ElevatedButton(
            onPressed: _joining ? null : () => _joinRoom(roomId),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF7C3AED),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: _joining
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text(
                    'Join',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _miniTag(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('♟️', style: TextStyle(fontSize: 48)),
            const SizedBox(height: 12),
            const Text(
              'No Open Tables Right Now',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Host a table with a custom name — players will see it live here within seconds — or practice against our Tactical Bot!',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Color(0xFF94A3B8)),
            ),
            const SizedBox(height: 20),
            Wrap(
              spacing: 12,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                ElevatedButton.icon(
                  onPressed: () {
                    Navigator.pushReplacement(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const CreateSessionScreen(),
                      ),
                    );
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF7C3AED),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                  ),
                  icon: const Icon(Icons.add_circle_outline, size: 18),
                  label: const Text('Host New Session'),
                ),
                if (widget.onPlayBotTap != null)
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onPlayBotTap!();
                    },
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Color(0xFF06B6D4)),
                      foregroundColor: const Color(0xFF06B6D4),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                    ),
                    icon: const Icon(Icons.smart_toy_outlined, size: 18),
                    label: const Text('Play vs Bot'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
