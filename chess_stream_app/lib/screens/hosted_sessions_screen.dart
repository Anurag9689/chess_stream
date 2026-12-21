import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';
import '../services/auth_service.dart';
import '../widgets/app_toast.dart';
import 'create_session_screen.dart';
import 'entry_screen_1.dart';
import 'session_screen.dart';
import 'spectate_screen.dart';

/// Public Hosted Sessions Dashboard where players browse open chess tables
/// (to join with 1 tap) AND view ongoing live matches happening right now.
class HostedSessionsScreen extends StatefulWidget {
  final VoidCallback? onPlayBotTap;

  const HostedSessionsScreen({super.key, this.onPlayBotTap});

  @override
  State<HostedSessionsScreen> createState() => _HostedSessionsScreenState();
}

class _HostedSessionsScreenState extends State<HostedSessionsScreen> {
  List<Map<String, dynamic>> _sessions = [];
  List<Map<String, dynamic>> _liveMatches = [];
  int _waitingRooms = 0;
  int _activeMatches = 0;
  int _playersOnline = 0;
  bool _loading = true;
  bool _joining = false;
  String? _error;
  String _filter = 'all'; // 'all' | 'live' | 'p2p' | 'blitz' | 'rapid'
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_fetchSessions());
    _pollTimer = Timer.periodic(
      const Duration(seconds: 4),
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
        final rawOpen = (data['sessions'] as List<dynamic>? ?? []);
        final rawLive = (data['live_matches'] as List<dynamic>? ?? []);
        final stats = data['stats'] as Map<String, dynamic>? ?? {};
        setState(() {
          _sessions =
              rawOpen.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          _liveMatches =
              rawLive.map((e) => Map<String, dynamic>.from(e as Map)).toList();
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
        AppToast.showError(
          context,
          err['error']?.toString() ?? 'Session already taken!',
        );
        unawaited(_fetchSessions(silent: true));
      }
    } catch (_) {
      if (mounted) {
        AppToast.showError(context, 'Network error while joining room.');
      }
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  List<Map<String, dynamic>> get _filteredOpenSessions {
    if (_filter == 'live') return const [];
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

  List<Map<String, dynamic>> get _filteredLiveMatches {
    return _liveMatches.where((m) {
      final mins = (m['game_minutes'] as num?)?.toInt() ?? 10;
      final forceP2P = m['force_p2p'] == true;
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

  String _durationLabel(int sec) {
    if (sec < 60) return '${sec}s';
    final m = sec ~/ 60;
    final s = sec % 60;
    if (m < 60) return '${m}m ${s}s';
    return '${m ~/ 60}h ${m % 60}m';
  }

  @override
  Widget build(BuildContext context) {
    final openList = _filteredOpenSessions;
    final liveList = _filteredLiveMatches;
    final bool hasAnything = openList.isNotEmpty || liveList.isNotEmpty;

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
                                'Join open tables or see live matches currently underway',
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

                  // Exact Live Arena Stats Bar
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _statChip(
                          Icons.people_outline,
                          '$_playersOnline online',
                          Colors.greenAccent,
                        ),
                        _statChip(
                          Icons.table_restaurant_outlined,
                          '$_waitingRooms open',
                          const Color(0xFF06B6D4),
                        ),
                        _statChip(
                          Icons.live_tv_outlined,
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
                        _filterPill(
                          'all',
                          'All (${_sessions.length + _liveMatches.length})',
                        ),
                        const SizedBox(width: 8),
                        _filterPill(
                          'live',
                          'Live Matches (${_liveMatches.length})',
                        ),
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

                  // Sessions + Live Matches List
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
                                        color: Colors.redAccent,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    ElevatedButton(
                                      onPressed: _fetchSessions,
                                      child: const Text('Retry'),
                                    ),
                                  ],
                                ),
                              )
                            : !hasAnything
                                ? _buildEmptyState()
                                : RefreshIndicator(
                                    onRefresh: () => _fetchSessions(),
                                    child: ListView(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        4,
                                        16,
                                        24,
                                      ),
                                      children: [
                                        if (openList.isNotEmpty) ...[
                                          _sectionHeader(
                                            'OPEN TABLES — READY TO JOIN (${openList.length})',
                                            const Color(0xFF06B6D4),
                                          ),
                                          const SizedBox(height: 8),
                                          for (final s in openList) ...[
                                            _buildOpenSessionCard(s),
                                            const SizedBox(height: 10),
                                          ],
                                        ],
                                        if (liveList.isNotEmpty) ...[
                                          if (openList.isNotEmpty)
                                            const SizedBox(height: 8),
                                          _sectionHeader(
                                            'ONGOING LIVE MATCHES (${liveList.length})',
                                            Colors.amberAccent,
                                          ),
                                          const SizedBox(height: 8),
                                          for (final m in liveList) ...[
                                            _buildLiveMatchCard(m),
                                            const SizedBox(height: 10),
                                          ],
                                        ],
                                      ],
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

  Widget _sectionHeader(String title, Color color) {
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.7,
            color: color,
          ),
        ),
      ],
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
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(
            text,
            style: TextStyle(
              fontSize: 12,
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
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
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
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.bold : FontWeight.w500,
            color: selected ? Colors.white : Colors.white70,
          ),
        ),
      ),
    );
  }

  Widget _buildOpenSessionCard(Map<String, dynamic> s) {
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
                    fontSize: 10.5,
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
                    fontSize: 15.5,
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
                    _miniTag('${_durationLabel(waitSec)} ago', Colors.white60),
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
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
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
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveMatchCard(Map<String, dynamic> m) {
    final roomId = m['room_id']?.toString() ?? '';
    final name = m['session_name']?.toString() ?? roomId;
    final mins = (m['game_minutes'] as num?)?.toInt() ?? 10;
    final inc = (m['increment_seconds'] as num?)?.toInt() ?? 0;
    final forceP2P = m['force_p2p'] == true;
    final players = (m['players_connected'] as num?)?.toInt() ?? 2;
    final spectators = (m['spectators'] as num?)?.toInt() ?? 0;
    final maxSpecs = (m['max_spectators'] as num?)?.toInt() ?? 3;
    final elapsed = (m['elapsed_seconds'] as num?)?.toInt() ?? 0;
    final bool specsFull = spectators >= maxSpecs;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B).withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: Colors.amberAccent.withValues(alpha: 0.45),
          width: 1.2,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 66,
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: Colors.amberAccent.withValues(alpha: 0.35),
              ),
            ),
            child: Column(
              children: [
                Text(
                  '$mins+$inc',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: Colors.amberAccent,
                    fontFamily: 'monospace',
                  ),
                ),
                Text(
                  _timeCategory(mins),
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: Colors.white60,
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
                    fontSize: 15.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    _miniTag('$players/2 players', Colors.greenAccent),
                    _miniTag(
                      '👁 $spectators/$maxSpecs watching',
                      specsFull ? Colors.redAccent : const Color(0xFF06B6D4),
                    ),
                    _miniTag(
                      forceP2P ? 'Direct P2P · 24h' : 'Hybrid · P2P/10m',
                      forceP2P ? Colors.greenAccent : const Color(0xFF06B6D4),
                    ),
                    _miniTag(
                      'Live · ${_durationLabel(elapsed)}',
                      Colors.amberAccent,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          ElevatedButton.icon(
            onPressed: specsFull
                ? null
                : () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => SpectateScreen(
                          roomId: roomId,
                          sessionName: name,
                          gameMinutes: mins,
                          incrementSeconds: inc,
                          initialSpectators: spectators + 1,
                          maxSpectators: maxSpecs,
                        ),
                      ),
                    );
                    unawaited(_fetchSessions(silent: true));
                  },
            style: ElevatedButton.styleFrom(
              backgroundColor: specsFull
                  ? const Color(0xFF334155)
                  : const Color(0xFF06B6D4),
              foregroundColor: specsFull ? Colors.white54 : Colors.black,
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            icon: Icon(
              specsFull ? Icons.visibility_off : Icons.visibility,
              size: 16,
            ),
            label: Text(
              specsFull ? 'Full' : 'Watch',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniTag(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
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
              'No Open Tables or Live Matches Right Now',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Host a table — it appears live here immediately for anyone to join — or challenge our Tactical Bot!',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13.5, color: Color(0xFF94A3B8)),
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
