import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';
import '../services/auth_service.dart';
import '../services/board_preferences.dart';
import '../services/chess_ai_engine.dart';
import '../widgets/app_toast.dart';
import 'create_session_screen.dart';
import 'entry_screen_1.dart';
import 'hosted_sessions_screen.dart';
import 'session_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _isSearching = false;
  int _dailyPoints = 0;
  int _dailyWins = 0;
  int _openTablesCount = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshHomeStats());
  }

  Future<void> _refreshHomeStats() async {
    final daily = await DailyPointsStore.loadToday();
    if (mounted) {
      setState(() {
        _dailyPoints = daily.points;
        _dailyWins = daily.wins;
      });
    }
    try {
      final headers = await AuthService.authHeaders();
      final resp = await http
          .get(
            Uri.parse('${AppConfig.backendUrl}/api/session/list'),
            headers: headers,
          )
          .timeout(const Duration(seconds: 6));
      if (mounted && resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final sessions = data['sessions'] as List<dynamic>? ?? [];
        setState(() => _openTablesCount = sessions.length);
      }
    } catch (_) {}
  }

  Future<void> _handleUnauthorized() async {
    await AuthService.clearSession();
    if (!mounted) return;
    _showErrorSnackBar(
      'Session expired. Please complete the quick security check.',
    );
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (context) => const EntryScreen1()),
    );
  }

  Future<void> _findRandomSession() async {
    setState(() => _isSearching = true);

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
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        if (data['found'] == true) {
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => SessionScreen(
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
          unawaited(_refreshHomeStats());
        } else {
          _showNoMatchFoundDialog();
        }
      } else {
        final errData = jsonDecode(response.body);
        _showErrorSnackBar(
          errData['error']?.toString() ?? 'Failed to find session',
        );
      }
    } catch (_) {
      _showErrorSnackBar('Network error. Is the server running?');
    } finally {
      if (mounted) {
        setState(() => _isSearching = false);
      }
    }
  }

  void _showNoMatchFoundDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text(
          'No Open Games Found',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'No strangers are waiting right now. Host a table on the dashboard, enter a friend\'s code, or play our Tactical Bot!',
          style: TextStyle(color: Color(0xFF94A3B8), fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _showBotSetupSheet();
            },
            child: const Text(
              'Play vs Bot',
              style: TextStyle(color: Colors.amberAccent),
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _showJoinDialog();
            },
            child: const Text(
              'Private Code',
              style: TextStyle(color: Color(0xFF06B6D4)),
            ),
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

  void _showBotSetupSheet() {
    BotProfile selectedBot = kBotProfiles[2]; // Tactician Owl (1200) default
    BotAssistMode selectedAssist = BotAssistMode.oneStar;
    String selectedColor = 'white'; // 'white' | 'black' | 'random'
    int selectedMinutes = 10; // 0 = untimed/casual
    int selectedInc = 0;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return Center(
              heightFactor: 1.0,
              child: Material(
                color: const Color(0xFF1E293B),
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(22)),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 560,
                    maxHeight: MediaQuery.of(ctx).size.height * 0.88,
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Row(
                              children: [
                                Icon(
                                  Icons.smart_toy_outlined,
                                  color: Colors.amberAccent,
                                  size: 22,
                                ),
                                SizedBox(width: 8),
                                Text(
                                  'Play vs Tactical AI Bot',
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                            IconButton(
                              icon: const Icon(Icons.close,
                                  color: Colors.white70),
                              onPressed: () => Navigator.pop(ctx),
                            ),
                          ],
                        ),
                        const Text(
                          'Live reactive emoji mood feed, coach hints, threat popups, and full post-match Lichess engine review.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFF94A3B8),
                          ),
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'SELECT BOT LEVEL / RATING',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF94A3B8),
                            letterSpacing: 0.6,
                          ),
                        ),
                        const SizedBox(height: 8),
                        ...kBotProfiles.map((bot) {
                          final sel = selectedBot.id == bot.id;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () =>
                                  setSheetState(() => selectedBot = bot),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 9,
                                ),
                                decoration: BoxDecoration(
                                  color: sel
                                      ? bot.accentColor.withValues(alpha: 0.16)
                                      : const Color(0xFF0F172A),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: sel
                                        ? bot.accentColor
                                        : const Color(0xFF334155),
                                    width: sel ? 1.7 : 1.0,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Text(
                                      bot.baseEmoji,
                                      style: const TextStyle(fontSize: 24),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Text(
                                                bot.name,
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.bold,
                                                  color: Colors.white,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 1,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: bot.accentColor
                                                      .withValues(alpha: 0.2),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  '${bot.rating} Elo',
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.bold,
                                                    color: bot.accentColor,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            bot.tagline,
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: Color(0xFF94A3B8),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (sel)
                                      Icon(
                                        Icons.check_circle,
                                        color: bot.accentColor,
                                        size: 20,
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        }),
                        const SizedBox(height: 12),
                        const Text(
                          'BOT ASSISTANCE MODE (1★ – 3★)',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF94A3B8),
                            letterSpacing: 0.6,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: BotAssistMode.values.map((m) {
                            final sel = selectedAssist == m;
                            return Expanded(
                              child: Padding(
                                padding: EdgeInsets.only(
                                  right: m == BotAssistMode.threeStars ? 0 : 6,
                                ),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: () =>
                                      setSheetState(() => selectedAssist = m),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 9,
                                    ),
                                    decoration: BoxDecoration(
                                      color: sel
                                          ? Colors.amberAccent
                                              .withValues(alpha: 0.18)
                                          : const Color(0xFF0F172A),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: sel
                                            ? Colors.amberAccent
                                            : const Color(0xFF334155),
                                        width: sel ? 1.6 : 1.0,
                                      ),
                                    ),
                                    child: Column(
                                      children: [
                                        Text(
                                          m.starIcons,
                                          style: const TextStyle(
                                            fontSize: 14,
                                            color: Colors.amberAccent,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          m == BotAssistMode.oneStar
                                              ? 'Guided'
                                              : (m == BotAssistMode.twoStars
                                                  ? 'Emote Only'
                                                  : 'Pure Mode'),
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          selectedAssist.description,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.amberAccent,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'PLAY AS',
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
                            for (final opt in [
                              ('white', '♔ White'),
                              ('random', '🎲 Random'),
                              ('black', '♚ Black'),
                            ])
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(10),
                                    onTap: () => setSheetState(
                                      () => selectedColor = opt.$1,
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 9,
                                      ),
                                      decoration: BoxDecoration(
                                        color: selectedColor == opt.$1
                                            ? const Color(0xFF7C3AED)
                                                .withValues(alpha: 0.3)
                                            : const Color(0xFF0F172A),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: selectedColor == opt.$1
                                              ? const Color(0xFF06B6D4)
                                              : const Color(0xFF334155),
                                        ),
                                      ),
                                      child: Text(
                                        opt.$2,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Builder(
                          builder: (_) {
                            final int effSec =
                                selectedMinutes * 60 + selectedInc * 40;
                            final String tcLabel =
                                (selectedMinutes == 0 && selectedInc == 0)
                                    ? 'No Clock (Untimed)'
                                    : '$selectedMinutes+$selectedInc · ${effSec < 180 ? "Bullet" : (effSec < 480 ? "Blitz" : (effSec < 1500 ? "Rapid" : "Classical"))}';
                            return Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  'CLOCK & VARIABLE TIMING',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF94A3B8),
                                    letterSpacing: 0.6,
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF06B6D4)
                                        .withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: const Color(0xFF06B6D4)
                                          .withValues(alpha: 0.45),
                                    ),
                                  ),
                                  child: Text(
                                    tcLabel,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFF7DD3FC),
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 7,
                          runSpacing: 6,
                          children: [
                            for (final tc in [
                              ('No Clock', 0, 0),
                              ('1+0', 1, 0),
                              ('3+2', 3, 2),
                              ('5+3', 5, 3),
                              ('10+0', 10, 0),
                              ('15+10', 15, 10),
                              ('30+0', 30, 0),
                            ])
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => setSheetState(() {
                                  selectedMinutes = tc.$2;
                                  selectedInc = tc.$3;
                                }),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: selectedMinutes == tc.$2 &&
                                            selectedInc == tc.$3
                                        ? const Color(0xFF7C3AED)
                                            .withValues(alpha: 0.3)
                                        : const Color(0xFF0F172A),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: selectedMinutes == tc.$2 &&
                                              selectedInc == tc.$3
                                          ? const Color(0xFF06B6D4)
                                          : const Color(0xFF334155),
                                    ),
                                  ),
                                  child: Text(
                                    tc.$1,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0F172A),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFF334155)),
                          ),
                          child: Column(
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    'Minutes per side',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
                                    ),
                                  ),
                                  Text(
                                    selectedMinutes == 0 && selectedInc == 0
                                        ? 'Untimed'
                                        : '$selectedMinutes min',
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF06B6D4),
                                    ),
                                  ),
                                ],
                              ),
                              SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 3,
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 7,
                                  ),
                                  overlayShape: const RoundSliderOverlayShape(
                                    overlayRadius: 14,
                                  ),
                                ),
                                child: Slider(
                                  value: selectedMinutes.toDouble(),
                                  min: 0,
                                  max: 60,
                                  divisions: 60,
                                  activeColor: const Color(0xFF06B6D4),
                                  inactiveColor: Colors.white12,
                                  onChanged: (val) => setSheetState(
                                    () => selectedMinutes = val.round(),
                                  ),
                                ),
                              ),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    'Increment per move',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
                                    ),
                                  ),
                                  Text(
                                    '+$selectedInc sec',
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF06B6D4),
                                    ),
                                  ),
                                ],
                              ),
                              SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 3,
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 7,
                                  ),
                                  overlayShape: const RoundSliderOverlayShape(
                                    overlayRadius: 14,
                                  ),
                                ),
                                child: Slider(
                                  value: selectedInc.toDouble(),
                                  min: 0,
                                  max: 60,
                                  divisions: 60,
                                  activeColor: const Color(0xFF06B6D4),
                                  inactiveColor: Colors.white12,
                                  onChanged: (val) => setSheetState(
                                    () => selectedInc = val.round(),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 18),
                        ElevatedButton.icon(
                          onPressed: () async {
                            final chosenColor = selectedColor == 'random'
                                ? (Random().nextBool() ? 'white' : 'black')
                                : selectedColor;
                            Navigator.pop(ctx);
                            await Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => SessionScreen(
                                  isHost: true,
                                  roomId: 'bot-${selectedBot.id}',
                                  sessionName:
                                      '${selectedBot.name} (${selectedBot.rating})',
                                  playerColor: chosenColor,
                                  gameMinutes: selectedMinutes,
                                  incrementSeconds: selectedInc,
                                  botProfile: selectedBot,
                                  botAssistMode: selectedAssist,
                                  startMuted: true,
                                  startCameraOff: true,
                                ),
                              ),
                            );
                            unawaited(_refreshHomeStats());
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF7C3AED),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 15),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          icon: const Icon(Icons.play_arrow_rounded, size: 22),
                          label: Text(
                            'Play ${selectedBot.name} · ${selectedAssist.shortLabel}',
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showJoinDialog() {
    final TextEditingController roomController = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text(
          'Join Private Match',
          style: TextStyle(color: Colors.white),
        ),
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
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                letterSpacing: 1,
              ),
              keyboardType: TextInputType.text,
              textAlign: TextAlign.center,
              decoration: InputDecoration(
                hintText: 'cs-k9m4p2x7q1',
                hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.3)),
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
            child: const Text(
              'Cancel',
              style: TextStyle(color: Color(0xFF94A3B8)),
            ),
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
    setState(() => _isSearching = true);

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
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => SessionScreen(
              isHost: false,
              roomId: data['room_id'] as String,
              sessionName: data['session_name'] as String?,
              playerColor: data['color'] as String,
              livekitAvailable: data['livekit_available'] == true,
              forceP2P: data['force_p2p'] == true,
              livekitMaxSeconds:
                  (data['livekit_max_seconds'] as num?)?.toInt() ?? 600,
              gameMinutes: (data['game_minutes'] as num?)?.toInt() ?? 10,
              incrementSeconds:
                  (data['increment_seconds'] as num?)?.toInt() ?? 0,
              startMuted: false,
              startCameraOff: false,
              startChatOff: false,
            ),
          ),
        );
        unawaited(_refreshHomeStats());
      } else {
        final errData = jsonDecode(response.body);
        _showErrorSnackBar(
          errData['error']?.toString() ?? 'Failed to join session',
        );
      }
    } catch (_) {
      _showErrorSnackBar('Network error. Is the server running?');
    } finally {
      if (mounted) {
        setState(() => _isSearching = false);
      }
    }
  }

  void _showErrorSnackBar(String message) {
    AppToast.showError(context, message);
  }

  Future<void> _createSession() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const CreateSessionScreen()),
    );
    unawaited(_refreshHomeStats());
  }

  Future<void> _openHostedDashboard() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => HostedSessionsScreen(
          onPlayBotTap: _showBotSetupSheet,
        ),
      ),
    );
    unawaited(_refreshHomeStats());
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
          child: LayoutBuilder(
            builder: (context, constraints) {
              final bool isWide = constraints.maxWidth >= 880 &&
                  constraints.maxWidth > constraints.maxHeight;

              if (_isSearching) {
                return const Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CircularProgressIndicator(
                        valueColor:
                            AlwaysStoppedAnimation<Color>(Color(0xFF7C3AED)),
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
                );
              }

              final dailyPill = Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: Colors.amberAccent.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.bolt,
                      size: 14,
                      color: Colors.amberAccent,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Today: +$_dailyPoints pts · $_dailyWins win${_dailyWins == 1 ? '' : 's'}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.amberAccent,
                      ),
                    ),
                  ],
                ),
              );

              final actionButtons = Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 1. Hosted Sessions Dashboard
                  ElevatedButton.icon(
                    onPressed: _openHostedDashboard,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF7C3AED),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        vertical: 17,
                        horizontal: 16,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.dashboard_outlined, size: 22),
                    label: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Browse Hosted Sessions',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (_openTablesCount > 0) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.greenAccent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '$_openTablesCount',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w900,
                                color: Colors.black,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // 2. Quick Random Match + Host Session Row
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _findRandomSession,
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(
                              color: Color(0xFF06B6D4),
                              width: 1.6,
                            ),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 15),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(
                            Icons.shuffle_rounded,
                            size: 19,
                            color: Color(0xFF06B6D4),
                          ),
                          label: const Text(
                            'Quick Match',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _createSession,
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(
                              color: Colors.greenAccent,
                              width: 1.6,
                            ),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 15),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(
                            Icons.add_circle_outline,
                            size: 19,
                            color: Colors.greenAccent,
                          ),
                          label: const Text(
                            'Host Session',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // 3. Play vs AI Bot
                  OutlinedButton.icon(
                    onPressed: _showBotSetupSheet,
                    style: OutlinedButton.styleFrom(
                      backgroundColor:
                          Colors.amberAccent.withValues(alpha: 0.08),
                      side: BorderSide(
                        color: Colors.amberAccent.withValues(alpha: 0.65),
                        width: 1.6,
                      ),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 15),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(
                      Icons.smart_toy_outlined,
                      size: 20,
                      color: Colors.amberAccent,
                    ),
                    label: const Text(
                      'Play vs Tactical Bot (600–2100 Elo)',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // 4. Private Code
                  TextButton.icon(
                    onPressed: _showJoinDialog,
                    icon: const Icon(
                      Icons.key_rounded,
                      size: 17,
                      color: Color(0xFF06B6D4),
                    ),
                    label: const Text(
                      'Join with Private Room Code',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF06B6D4),
                      ),
                    ),
                  ),
                ],
              );

              if (isWide) {
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1080),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 40,
                        vertical: 24,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 6,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(14),
                                      child: Image.asset(
                                        'assets/images/logo.png',
                                        width: 66,
                                        height: 66,
                                      ),
                                    ),
                                    const SizedBox(width: 18),
                                    const Flexible(
                                      child: Text(
                                        'Chess Stream Arena',
                                        style: TextStyle(
                                          fontSize: 32,
                                          fontWeight: FontWeight.w900,
                                          letterSpacing: 0.5,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 14),
                                dailyPill,
                                const SizedBox(height: 16),
                                const Text(
                                  'Lichess-powered chess meets instant Omegle-style live video & voice chat — zero signup. Browse open tables, force 24-hour free Direct P2P, battle reactive emoji Bots, and review every game with our MultiPV engine.',
                                  style: TextStyle(
                                    fontSize: 15,
                                    height: 1.55,
                                    color: Color(0xFF94A3B8),
                                  ),
                                ),
                                const SizedBox(height: 22),
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 10,
                                  children: [
                                    _buildFeatureBadge(
                                      Icons.bolt,
                                      '24h Free Direct P2P / 10m Relay',
                                    ),
                                    _buildFeatureBadge(
                                      Icons.psychology,
                                      'MultiPV Engine Review & Coach',
                                    ),
                                    _buildFeatureBadge(
                                      Icons.smart_toy_outlined,
                                      '600–2100 Elo Emoji Bots',
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 44),
                          Expanded(
                            flex: 5,
                            child: Container(
                              padding: const EdgeInsets.all(26),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1E293B),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: const Color(0xFF334155),
                                  width: 1.4,
                                ),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  const Text(
                                    'Enter the Arena',
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  const Text(
                                    'Join an open table, challenge a Bot, or host your own video match.',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Color(0xFF94A3B8),
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  actionButtons,
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }

              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22.0,
                      vertical: 16.0,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Image.asset(
                                'assets/images/logo.png',
                                width: 46,
                                height: 46,
                              ),
                            ),
                            const SizedBox(width: 14),
                            const Expanded(
                              child: Text(
                                'Chess Stream',
                                style: TextStyle(
                                  fontSize: 23,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0.6,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Align(alignment: Alignment.centerLeft, child: dailyPill),
                        const SizedBox(height: 24),
                        actionButtons,
                        const SizedBox(height: 16),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildFeatureBadge(IconData icon, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: const Color(0xFF06B6D4)),
          const SizedBox(width: 6),
          Text(
            text,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.white70,
            ),
          ),
        ],
      ),
    );
  }
}
