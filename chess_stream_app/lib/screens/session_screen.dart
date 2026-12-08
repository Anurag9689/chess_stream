import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chess_board/flutter_chess_board.dart' hide Color;
import 'package:chess/chess.dart' as chess;
import '../services/auth_service.dart';
import '../services/match_transport.dart';
import '../widgets/bubble_button.dart';
import '../widgets/speech_bubble_painter.dart';

/// Optional deterministic UI state used strictly by widget & screenshot tests.
@visibleForTesting
class SessionPreviewConfig {
  final TransportMode mode;
  final bool opponentConnected;
  final String? initialPgn;
  final int? whiteSeconds;
  final int? blackSeconds;
  final List<Map<String, String>> messages;
  final bool showPopover;
  final bool showChessButtons;

  const SessionPreviewConfig({
    this.mode = TransportMode.p2pDirect,
    this.opponentConnected = true,
    this.initialPgn,
    this.whiteSeconds,
    this.blackSeconds,
    this.messages = const [],
    this.showPopover = false,
    this.showChessButtons = true,
  });
}

class SessionScreen extends StatefulWidget {
  final bool isHost;
  final String roomId;
  final bool livekitAvailable;
  final String playerColor;
  final int gameMinutes;
  final int incrementSeconds;
  final bool startMuted;
  final bool startCameraOff;
  final bool startChatOff;
  @visibleForTesting
  final SessionPreviewConfig? previewConfig;

  const SessionScreen({
    super.key,
    required this.isHost,
    required this.roomId,
    this.livekitAvailable = false,
    required this.playerColor,
    this.gameMinutes = 10,
    this.incrementSeconds = 0,
    this.startMuted = false,
    this.startCameraOff = false,
    this.startChatOff = false,
    this.previewConfig,
  });

  @override
  State<SessionScreen> createState() => _SessionScreenState();
}

class _SessionScreenState extends State<SessionScreen> {
  final ChessBoardController _boardController = ChessBoardController();
  PlayerColor _boardOrientation = PlayerColor.white;
  bool _isGameOver = false;
  String _gameStatusMessage = "White's turn";

  // Hybrid Direct P2P -> LiveKit Cloud Fallback transport
  late final MatchTransport _transport;

  // Panel Visibilities
  bool _showOpponentFeed = true;
  bool _showLocalFeed = true;
  bool _showChat = true;
  bool _showChessButtons = true;
  bool _showPopover = false;

  // Chess clocks tracked in milliseconds + monotonic turn-start timestamp
  // so browser tab throttling cannot drift clock times.
  late int _whiteMs;
  late int _blackMs;
  int? _turnStartedAtMs;
  Timer? _chessClockTimer;

  int _lastMoveCount = 0;
  String _lastValidPgn = '';
  String _lastValidFen = '';
  bool _applyingRemoteState = false;
  bool _timeoutBroadcasted = false;

  // Dynamic Layout heights / widths
  double? _opponentHeight;
  double? _bottomHeight;
  double? _userVideoWidth;
  double? _lastNetHeight;
  double? _lastTotalWidth;

  // Live direct chat messages
  final List<Map<String, String>> _messages = [];

  final TextEditingController _chatInputController = TextEditingController();

  bool get _isUserWhite => widget.playerColor.toLowerCase() == 'white';
  bool get _isWhiteTurn => _boardController.game.turn == chess.Color.WHITE;
  bool get _isUserTurn => _isWhiteTurn == _isUserWhite;
  bool get _canUserMove =>
      !_isGameOver &&
      !_isConnecting &&
      _transport.opponentConnected &&
      _isUserTurn;

  bool get _isClockRunning =>
      !_isGameOver &&
      !_isConnecting &&
      _transport.opponentConnected &&
      _lastMoveCount >= 1 &&
      _turnStartedAtMs != null;

  int get _liveWhiteMs {
    if (_isClockRunning && _isWhiteTurn) {
      final elapsed = DateTime.now().millisecondsSinceEpoch - _turnStartedAtMs!;
      return max(0, _whiteMs - max(0, elapsed));
    }
    return max(0, _whiteMs);
  }

  int get _liveBlackMs {
    if (_isClockRunning && !_isWhiteTurn) {
      final elapsed = DateTime.now().millisecondsSinceEpoch - _turnStartedAtMs!;
      return max(0, _blackMs - max(0, elapsed));
    }
    return max(0, _blackMs);
  }

  Duration get _displayWhiteTime => Duration(milliseconds: _liveWhiteMs);
  Duration get _displayBlackTime => Duration(milliseconds: _liveBlackMs);

  bool get _micMuted => _transport.micMuted;
  bool get _cameraOn => _transport.cameraOn;
  bool get _opponentMuted => _transport.opponentAudioMuted;
  bool get _isConnecting => !_transport.isReady;
  String? get _connectionError => _transport.fatalError;

  @override
  void initState() {
    super.initState();
    _showChat = !widget.startChatOff;

    final initialMs = widget.gameMinutes * 60 * 1000;
    _whiteMs = initialMs;
    _blackMs = initialMs;
    _boardOrientation = _isUserWhite ? PlayerColor.white : PlayerColor.black;

    _boardController.addListener(_onGameUpdate);

    _transport = MatchTransport(
      roomId: widget.roomId,
      isHost: widget.isHost,
      livekitAvailable: widget.livekitAvailable,
      startCameraOff: widget.startCameraOff,
      startMuted: widget.startMuted,
      onStateChanged: () {
        if (!mounted) return;
        setState(() {
          _refreshStatusMessage();
        });
      },
      onDataReceived: _handleIncomingPacket,
      onNotice: (msg) {
        if (mounted) _showActionNotification(msg);
      },
      onError: (msg) {
        if (mounted) _showErrorSnackBar(msg);
      },
      onOpponentLeft: () {
        if (!mounted) return;
        _freezeClocks();
        setState(() {
          _refreshStatusMessage();
        });
        _showErrorSnackBar("Opponent left the match.");
      },
      onPeerReady: _onPeerReady,
    );

    final preview = widget.previewConfig;
    if (preview != null) {
      _transport.isReady = true;
      _transport.mode = preview.mode;
      _transport.opponentConnected = preview.opponentConnected;
      _transport.opponentEverJoined = preview.opponentConnected;
      _showPopover = preview.showPopover;
      _showChessButtons = preview.showChessButtons;
      if (preview.whiteSeconds != null) _whiteMs = preview.whiteSeconds! * 1000;
      if (preview.blackSeconds != null) _blackMs = preview.blackSeconds! * 1000;
      if (preview.messages.isNotEmpty) _messages.addAll(preview.messages);
      if (preview.initialPgn != null && preview.initialPgn!.isNotEmpty) {
        _loadAuthoritativeBoard(pgn: preview.initialPgn);
        _lastMoveCount = _boardController.game.history.length;
        _lastValidPgn = _boardController.game.pgn();
        _lastValidFen = _boardController.getFen();
        if (preview.opponentConnected && _lastMoveCount >= 1) {
          _turnStartedAtMs = DateTime.now().millisecondsSinceEpoch;
        }
      }
      _refreshStatusMessage();
      return;
    }

    _refreshStatusMessage();
    unawaited(_transport.start());

    // 200ms UI clock refresh based on monotonic wall-clock delta (drift-free).
    _chessClockTimer = Timer.periodic(const Duration(milliseconds: 200), (timer) {
      if (!mounted || !_isClockRunning) return;
      final wMs = _liveWhiteMs;
      final bMs = _liveBlackMs;
      setState(() {
        if (_isWhiteTurn && wMs <= 0) {
          _whiteMs = 0;
          _declareTimeout('white', broadcast: true);
        } else if (!_isWhiteTurn && bMs <= 0) {
          _blackMs = 0;
          _declareTimeout('black', broadcast: true);
        }
      });
    });
  }

  void _onPeerReady() {
    if (!mounted) return;
    if (_lastMoveCount >= 1 && !_isGameOver && _turnStartedAtMs == null) {
      _turnStartedAtMs = DateTime.now().millisecondsSinceEpoch;
    }
    setState(() {
      _refreshStatusMessage();
    });
    // Reconcile board + clocks on initial P2P connect or mid-game LiveKit switch.
    unawaited(_sendDataPacket({
      'type': 'sync_request',
      'ply': _lastMoveCount,
    }));
  }

  void _freezeClocks() {
    if (_isClockRunning) {
      if (_isWhiteTurn) {
        _whiteMs = _liveWhiteMs;
      } else {
        _blackMs = _liveBlackMs;
      }
    }
    _turnStartedAtMs = null;
  }

  void _declareTimeout(String loserColor, {required bool broadcast}) {
    _isGameOver = true;
    _turnStartedAtMs = null;
    if (loserColor == 'white') {
      _whiteMs = 0;
    } else {
      _blackMs = 0;
    }
    final bool userLost = (loserColor == 'white') == _isUserWhite;
    _gameStatusMessage = userLost
        ? "Opponent wins (You ran out of time)"
        : "You win (Opponent ran out of time)";
    if (broadcast && !_timeoutBroadcasted) {
      _timeoutBroadcasted = true;
      unawaited(_sendDataPacket({
        'type': 'action',
        'action': 'timeout',
        'loser': loserColor,
        'ply': _lastMoveCount,
      }));
    }
  }

  void _refreshStatusMessage() {
    if (_isGameOver) return;
    final chess.Chess game = _boardController.game;
    if (game.game_over) {
      _isGameOver = true;
      _freezeClocks();
      if (game.in_checkmate) {
        final winner = game.turn == chess.Color.WHITE ? "Black" : "White";
        _gameStatusMessage = "Checkmate! $winner wins!";
      } else if (game.in_stalemate) {
        _gameStatusMessage = "Game Drawn (Stalemate)";
      } else if (game.in_threefold_repetition) {
        _gameStatusMessage = "Game Drawn (Repetition)";
      } else if (game.insufficient_material) {
        _gameStatusMessage = "Game Drawn (Insufficient material)";
      } else if (game.in_draw) {
        _gameStatusMessage = "Game Drawn!";
      } else {
        _gameStatusMessage = "Game Over.";
      }
      return;
    }

    if (!_transport.opponentConnected) {
      _gameStatusMessage = _transport.opponentEverJoined
          ? "Opponent disconnected — waiting..."
          : "Waiting for opponent to join...";
      return;
    }

    final turnColor = _isWhiteTurn ? "White" : "Black";
    final checkSuffix = game.in_check ? " · Check!" : "";
    _gameStatusMessage = _isUserTurn
        ? "Your turn ($turnColor)$checkSuffix"
        : "Opponent's turn ($turnColor)$checkSuffix";
  }

  void _loadAuthoritativeBoard({String? pgn, String? fen}) {
    _applyingRemoteState = true;
    try {
      if (pgn != null && pgn.trim().isNotEmpty) {
        _boardController.resetBoard();
        _boardController.loadPGN(pgn);
        if (fen == null || fen.trim().isEmpty || _boardController.getFen() == fen) {
          return;
        }
      }
      if (fen != null && fen.trim().isNotEmpty) {
        _boardController.loadFen(fen);
      } else {
        _boardController.resetBoard();
      }
    } finally {
      _applyingRemoteState = false;
    }
  }

  void _sendSyncState() {
    unawaited(_sendDataPacket({
      'type': 'sync_state',
      'ply': _lastMoveCount,
      'fen': _boardController.getFen(),
      'pgn': _boardController.game.pgn(),
      'white_ms': _liveWhiteMs,
      'black_ms': _liveBlackMs,
      'game_over': _isGameOver,
      'status': _gameStatusMessage,
    }));
  }

  @override
  void dispose() {
    if (widget.previewConfig == null) {
      if (widget.isHost && !_transport.opponentEverJoined) {
        unawaited(AuthService.leaveRoom(widget.roomId));
      }
      unawaited(_transport.dispose());
    }
    _boardController.removeListener(_onGameUpdate);
    _chessClockTimer?.cancel();
    _chatInputController.dispose();
    super.dispose();
  }

  void _handleIncomingPacket(Map<String, dynamic> json) {
    if (!mounted) return;
    try {
      final type = json['type'];

      if (type == 'move') {
        final from = json['from'] as String?;
        final to = json['to'] as String?;
        final promo = (json['promotion'] as String? ?? '').trim().toLowerCase();
        final fen = json['fen'] as String?;
        final pgn = json['pgn'] as String?;
        final int incomingPly = (json['ply'] as num?)?.toInt() ?? (_lastMoveCount + 1);
        final int? incomingWhiteMs = (json['white_ms'] as num?)?.toInt();
        final int? incomingBlackMs = (json['black_ms'] as num?)?.toInt();

        // Ignore duplicate/stale moves.
        if (incomingPly <= _lastMoveCount) return;

        // If we somehow missed an intermediate move (e.g. during transport switch),
        // snap directly to the sender's authoritative PGN/FEN + clocks.
        if (incomingPly > _lastMoveCount + 1) {
          _loadAuthoritativeBoard(pgn: pgn, fen: fen);
          setState(() {
            _lastMoveCount = incomingPly;
            _lastValidPgn = _boardController.game.pgn();
            _lastValidFen = _boardController.getFen();
            if (incomingWhiteMs != null) _whiteMs = max(0, incomingWhiteMs);
            if (incomingBlackMs != null) _blackMs = max(0, incomingBlackMs);
            _turnStartedAtMs = DateTime.now().millisecondsSinceEpoch;
            _refreshStatusMessage();
          });
          return;
        }

        // Reject move if it isn't actually opponent's turn; request full sync instead.
        if (_isUserTurn) {
          unawaited(_sendDataPacket({'type': 'sync_request', 'ply': _lastMoveCount}));
          return;
        }

        if (from == null || to == null) return;

        _applyingRemoteState = true;
        try {
          if (promo.isNotEmpty) {
            _boardController.makeMoveWithPromotion(
              from: from,
              to: to,
              pieceToPromoteTo: promo,
            );
          } else {
            _boardController.makeMove(from: from, to: to);
          }
        } finally {
          _applyingRemoteState = false;
        }

        // Verify FEN matches sender's board exactly; self-heal if any discrepancy.
        if (fen != null && fen.isNotEmpty && _boardController.getFen() != fen) {
          _loadAuthoritativeBoard(pgn: pgn, fen: fen);
        }

        setState(() {
          _lastMoveCount = incomingPly;
          _lastValidPgn = _boardController.game.pgn();
          _lastValidFen = _boardController.getFen();
          if (incomingWhiteMs != null) {
            _whiteMs = max(0, incomingWhiteMs);
          }
          if (incomingBlackMs != null) {
            _blackMs = max(0, incomingBlackMs);
          }
          _turnStartedAtMs = DateTime.now().millisecondsSinceEpoch;
          _refreshStatusMessage();
        });
      } else if (type == 'sync_request') {
        final int peerPly = (json['ply'] as num?)?.toInt() ?? 0;
        if (_lastMoveCount > peerPly || (_lastMoveCount == peerPly && widget.isHost) || _isGameOver) {
          _sendSyncState();
        }
      } else if (type == 'sync_state') {
        final int peerPly = (json['ply'] as num?)?.toInt() ?? 0;
        final String? fen = json['fen'] as String?;
        final String? pgn = json['pgn'] as String?;
        final int? peerWhiteMs = (json['white_ms'] as num?)?.toInt();
        final int? peerBlackMs = (json['black_ms'] as num?)?.toInt();
        final bool peerGameOver = json['game_over'] == true;
        final String? peerStatus = json['status'] as String?;

        final bool shouldAdoptBoard =
            peerPly > _lastMoveCount ||
            (peerPly == _lastMoveCount &&
                fen != null &&
                fen.isNotEmpty &&
                _boardController.getFen() != fen);

        if (shouldAdoptBoard) {
          _loadAuthoritativeBoard(pgn: pgn, fen: fen);
        }

        if (peerPly > _lastMoveCount ||
            (peerPly == _lastMoveCount && !widget.isHost) ||
            (peerGameOver && !_isGameOver)) {
          setState(() {
            if (peerPly > _lastMoveCount) {
              _lastMoveCount = peerPly;
            }
            _lastValidPgn = _boardController.game.pgn();
            _lastValidFen = _boardController.getFen();
            if (peerWhiteMs != null) _whiteMs = max(0, peerWhiteMs);
            if (peerBlackMs != null) _blackMs = max(0, peerBlackMs);
            if (peerGameOver) {
              _isGameOver = true;
              _turnStartedAtMs = null;
              if (peerStatus != null && peerStatus.isNotEmpty) {
                _gameStatusMessage = peerStatus;
              }
            } else {
              _turnStartedAtMs =
                  _lastMoveCount >= 1 ? DateTime.now().millisecondsSinceEpoch : null;
              _refreshStatusMessage();
            }
          });
        }
      } else if (type == 'chat') {
        final message = json['message'];
        if (message is String) {
          setState(() {
            _messages.add({
              "user": "Opponent",
              "msg": message,
            });
          });
        }
      } else if (type == 'action') {
        final action = json['action'];
        if (action == 'resign') {
          _freezeClocks();
          setState(() {
            _isGameOver = true;
            _gameStatusMessage = "You win (Opponent resigned)";
          });
          _showActionNotification("Opponent resigned. You win!");
        } else if (action == 'timeout') {
          final loser = json['loser'] as String?;
          if (loser == 'white' || loser == 'black') {
            setState(() {
              _declareTimeout(loser!, broadcast: false);
            });
          }
        } else if (action == 'draw_offer') {
          if (!_isGameOver) _showReceiveDrawOfferDialog();
        } else if (action == 'draw_accept') {
          _freezeClocks();
          setState(() {
            _isGameOver = true;
            _gameStatusMessage = "Game Drawn (Agreement)";
          });
          _showActionNotification("Draw offer accepted. Game Drawn.");
        } else if (action == 'draw_decline') {
          _showActionNotification("Opponent declined draw offer.");
        }
      }
    } catch (_) {}
  }

  void _showActionNotification(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: const Color(0xFF7C3AED),
        duration: const Duration(seconds: 4),
      ),
    );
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

  void _showReceiveDrawOfferDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Draw Offer', style: TextStyle(color: Colors.white)),
        content: const Text('Your opponent offers a draw. Do you accept?', style: TextStyle(color: Color(0xFF94A3B8))),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _sendAction('draw_decline');
            },
            child: const Text('Decline', style: TextStyle(color: Colors.redAccent)),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _freezeClocks();
              _sendAction('draw_accept');
              setState(() {
                _isGameOver = true;
                _gameStatusMessage = "Game Drawn (Agreement)";
              });
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
            child: const Text('Accept', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  Future<void> _sendDataPacket(Map<String, dynamic> data) async {
    await _transport.sendData(data);
  }

  void _sendAction(String action) {
    _sendDataPacket({
      "type": "action",
      "action": action,
    });
  }

  void _onGameUpdate() {
    if (!mounted || _applyingRemoteState) return;
    final chess.Chess game = _boardController.game;
    final int currentMoveCount = game.history.length;

    if (currentMoveCount > _lastMoveCount) {
      final bool justPlayedColorIsWhite = game.turn == chess.Color.BLACK;
      final bool isAuthorizedLocalMove =
          !_isGameOver &&
          _transport.opponentConnected &&
          justPlayedColorIsWhite == _isUserWhite;

      if (!isAuthorizedLocalMove) {
        // Belt-and-suspenders guard: revert any out-of-turn / disconnected move immediately.
        _loadAuthoritativeBoard(
          pgn: _lastMoveCount > 0 ? _lastValidPgn : null,
          fen: _lastMoveCount > 0 ? _lastValidFen : null,
        );
        return;
      }

      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      final int elapsedMs = (_lastMoveCount >= 1 && _turnStartedAtMs != null)
          ? max(0, nowMs - _turnStartedAtMs!)
          : 0;
      final int incMs = widget.incrementSeconds * 1000;

      if (justPlayedColorIsWhite) {
        _whiteMs = max(0, _whiteMs - elapsedMs) + (_lastMoveCount >= 1 ? incMs : 0);
      } else {
        _blackMs = max(0, _blackMs - elapsedMs) + incMs;
      }

      final lastMove = game.history.last.move;
      final promo = lastMove.promotion;
      final int newPly = currentMoveCount;
      _lastMoveCount = newPly;
      _lastValidPgn = game.pgn();
      _lastValidFen = _boardController.getFen();
      _turnStartedAtMs = nowMs;

      unawaited(_sendDataPacket({
        "type": "move",
        "ply": newPly,
        "from": chess.Chess.algebraic(lastMove.from),
        "to": chess.Chess.algebraic(lastMove.to),
        "promotion": promo != null ? promo.name : "",
        "fen": _boardController.getFen(),
        "pgn": game.pgn(),
        "white_ms": _whiteMs,
        "black_ms": _blackMs,
      }));
    }

    setState(() {
      _refreshStatusMessage();
    });
  }

  void _sendChatMessage() {
    final text = _chatInputController.text.trim();
    if (text.isEmpty) return;

    setState(() {
      _messages.add({
        "user": "You",
        "msg": text,
      });
      _chatInputController.clear();
    });

    _sendDataPacket({
      "type": "chat",
      "message": text,
    });
  }

  void _toggleMic() async {
    await _transport.setMicrophoneMuted(!_micMuted);
  }

  void _toggleCamera() async {
    await _transport.setCameraEnabled(!_cameraOn);
  }

  void _toggleOpponentMute() {
    _transport.setOpponentAudioMuted(!_opponentMuted);
  }

  Widget _buildVideoFeed({
    required String label,
    required Color activeColor,
    required bool cameraActive,
    required double height,
    required double width,
    required Widget? videoWidget,
    bool isMuted = false,
  }) {
    return Container(
      height: height,
      width: width,
      decoration: BoxDecoration(
        color: Colors.black45,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.orange.shade400, width: 1.5),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (cameraActive && videoWidget != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: videoWidget,
            )
          else
            Icon(
              cameraActive ? Icons.person : Icons.person_off,
              size: min(min(height, width) - 20, 64),
              color: Colors.orange.shade400.withOpacity(0.3),
            ),
          Positioned(
            bottom: 8,
            left: 12,
            child: Text(
              label,
              style: TextStyle(fontSize: 11, color: activeColor, fontWeight: FontWeight.bold),
            ),
          ),
          Positioned(
            top: 8,
            right: 12,
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: cameraActive ? Colors.greenAccent : Colors.redAccent,
                shape: BoxShape.circle,
              ),
            ),
          ),
          if (isMuted)
            Positioned(
              bottom: 8,
              right: 12,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: const BoxDecoration(
                  color: Colors.red,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.volume_off,
                  size: 12,
                  color: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _formatDuration(Duration d) {
    final totalMs = max(0, d.inMilliseconds);
    if (totalMs < 10000) {
      final secs = (totalMs ~/ 1000).toString().padLeft(2, '0');
      final tenths = (totalMs % 1000) ~/ 100;
      return "00:$secs.$tenths";
    }
    final totalSecs = (totalMs + 999) ~/ 1000;
    final minutes = (totalSecs ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSecs % 60).toString().padLeft(2, '0');
    return "$minutes:$seconds";
  }

  Widget _buildPlayerProfileRow({
    required String name,
    required Duration timer,
    required bool isActive,
    required Color color,
    Widget? middleWidget,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          name,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
        ),
        if (middleWidget != null) middleWidget,
        AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: isActive ? color.withOpacity(0.3) : const Color(0xFF1E293B),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isActive ? color : const Color(0xFF334155),
              width: 2,
            ),
            boxShadow: isActive
                ? [
                    BoxShadow(
                      color: color.withOpacity(0.4),
                      blurRadius: 8,
                      spreadRadius: 1,
                    ),
                  ]
                : [],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isActive) ...[
                Icon(
                  Icons.play_arrow,
                  size: 12,
                  color: color,
                ),
                const SizedBox(width: 4),
              ],
              Icon(
                Icons.access_time_filled,
                size: 13,
                color: isActive ? Colors.white : Colors.white30,
              ),
              const SizedBox(width: 6),
              Text(
                _formatDuration(timer),
                style: TextStyle(
                  fontSize: 13,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.bold,
                  color: isActive ? Colors.white : Colors.white30,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _resign() {
    if (_isGameOver) return;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Resign Game?', style: TextStyle(color: Colors.white)),
        content: const Text('Are you sure you want to resign the game? Your opponent will win.', style: TextStyle(color: Color(0xFF94A3B8))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _freezeClocks();
              setState(() {
                _isGameOver = true;
                _gameStatusMessage = "Opponent wins (You resigned)";
              });
              _sendAction('resign');
            },
            child: const Text('Resign', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }

  void _offerDraw() {
    if (_isGameOver) return;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Declare Draw?', style: TextStyle(color: Colors.white)),
        content: const Text('Send a draw offer to your opponent?', style: TextStyle(color: Color(0xFF94A3B8))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _sendAction('draw_offer');
              _showActionNotification("Draw offer sent to opponent.");
            },
            child: const Text('Offer Draw', style: TextStyle(color: Colors.amber)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isConnecting) {
      return Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: const [
              CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF7C3AED)),
              ),
              SizedBox(height: 24),
              Text(
                'Connecting to Chess Stream room...',
                style: TextStyle(
                  fontSize: 16,
                  color: Color(0xFF94A3B8),
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_connectionError != null) {
      return Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.error_outline, color: Colors.redAccent, size: 64),
                const SizedBox(height: 24),
                Text(
                  _connectionError!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 16, color: Colors.white),
                ),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF7C3AED),
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Back to Home'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final bool isPortrait = MediaQuery.of(context).orientation == Orientation.portrait;

    return Scaffold(
      body: Container(
        color: const Color(0xFF0F172A),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: LayoutBuilder(
            builder: (context, constraints) {
              final double totalHeight = constraints.maxHeight;
              final double totalWidth = constraints.maxWidth;
              
              final double netHeight = max(0.0, totalHeight - 72 - 24);

              if (_opponentHeight == null || _lastNetHeight != netHeight || _lastTotalWidth != totalWidth) {
                _opponentHeight = netHeight * 0.24;
                _bottomHeight = netHeight * 0.26;
                _userVideoWidth = totalWidth * 0.45;
                _lastNetHeight = netHeight;
                _lastTotalWidth = totalWidth;
              }

              _opponentHeight = _opponentHeight!.clamp(0.0, netHeight);
              _bottomHeight = _bottomHeight!.clamp(0.0, netHeight);
              _userVideoWidth = _userVideoWidth!.clamp(0.0, totalWidth);

              // Dynamic layout scaling based on chess buttons visibility in landscape
              final double currentOpponentHeight = _showOpponentFeed 
                  ? (isPortrait 
                      ? _opponentHeight! 
                      : (_showChessButtons ? _opponentHeight! : netHeight * 0.16))
                  : 0.0;
              
              final double currentBottomHeight = (_showLocalFeed || _showChat)
                  ? (isPortrait
                      ? _bottomHeight!
                      : (_showChessButtons ? _bottomHeight! : netHeight * 0.16))
                  : 0.0;

              return Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 1. OPPONENT VIDEO FEED
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.fastOutSlowIn,
                        height: currentOpponentHeight,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 250),
                          opacity: _showOpponentFeed ? 1.0 : 0.0,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12.0),
                            child: _buildVideoFeed(
                              label: "Opponent · ${_transport.badgeLabel}",
                              activeColor: _transport.mode == TransportMode.p2pDirect
                                  ? Colors.greenAccent
                                  : _transport.mode == TransportMode.livekitCloud
                                      ? const Color(0xFF06B6D4)
                                      : Colors.white,
                              cameraActive: _transport.hasRemoteVideo,
                              height: isPortrait 
                                  ? _opponentHeight! 
                                  : (_showChessButtons ? _opponentHeight! : netHeight * 0.16),
                              width: totalWidth - 24,
                              videoWidget: _transport.buildRemoteVideoView(),
                              isMuted: _opponentMuted,
                            ),
                          ),
                        ),
                      ),

                      // HORIZONTAL SLIDER 1
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.fastOutSlowIn,
                        height: _showOpponentFeed ? 12.0 : 0.0,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onVerticalDragUpdate: (details) {
                            setState(() {
                              double newOpponentHeight = _opponentHeight! + details.delta.dy;
                              double remainingHeight = netHeight - newOpponentHeight - ((_showLocalFeed || _showChat) ? _bottomHeight! : 0.0);
                              final double minBoardHeight = isPortrait ? 180.0 : 90.0;
                              final double minOpponentHeight = isPortrait ? 60.0 : 40.0;
                              if (newOpponentHeight > minOpponentHeight && remainingHeight > minBoardHeight) {
                                _opponentHeight = newOpponentHeight;
                              }
                            });
                          },
                          child: Container(
                            height: 12,
                            width: double.infinity,
                            alignment: Alignment.center,
                            child: Container(
                              width: 48,
                              height: 4,
                              decoration: BoxDecoration(
                                color: const Color(0xFF475569),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),

                      // 2. CHESS BOARD CONTAINER CARD (Middle Section)
                      Expanded(
                        child: Container(
                          margin: EdgeInsets.symmetric(
                            horizontal: isPortrait 
                                ? (_showChessButtons ? 12.0 : 4.0) 
                                : 12.0,
                          ),
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: Colors.green.shade400, width: 1.5),
                          ),
                          child: Stack(
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  // Opponent Profile Row + Shareable Room Code pill
                                  _buildPlayerProfileRow(
                                    name: "Opponent (${_isUserWhite ? 'BLACK' : 'WHITE'})",
                                    timer: _isUserWhite ? _displayBlackTime : _displayWhiteTime,
                                    isActive: !_isUserTurn && _isClockRunning,
                                    color: Colors.purple,
                                    middleWidget: GestureDetector(
                                      onTap: () async {
                                        await Clipboard.setData(ClipboardData(text: widget.roomId));
                                        if (mounted) {
                                          _showActionNotification("Copied room code: ${widget.roomId}");
                                        }
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF0F172A),
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: const Color(0xFF334155)),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              widget.roomId,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontFamily: 'monospace',
                                                color: Color(0xFF06B6D4),
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            const Icon(Icons.copy, size: 11, color: Color(0xFF94A3B8)),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Center(
                                    child: Text(
                                      _gameStatusMessage,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: _isGameOver ? Colors.redAccent : Colors.greenAccent,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 6),

                                  // Chessboard + responsive controls
                                  Expanded(
                                    child: LayoutBuilder(
                                      builder: (context, chessBoxConstraints) {
                                        final bool isCompact = chessBoxConstraints.maxHeight < 280;
                                        final double spacing = isCompact ? 16.0 : 24.0;
                                        final double btnWidth = isCompact ? 32.0 : 44.0;
                                        final double D = btnWidth + spacing;
                                        final double targetX = totalWidth / 2 - 36.0;

                                        return isPortrait
                                            ? Column(
                                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                                children: [
                                                  Expanded(
                                                    child: Center(
                                                      child: AspectRatio(
                                                        aspectRatio: 1.0,
                                                        child: ClipRRect(
                                                          borderRadius: BorderRadius.circular(8),
                                                          child: AbsorbPointer(
                                                            absorbing: !_canUserMove,
                                                            child: ChessBoard(
                                                              controller: _boardController,
                                                              enableUserMoves: _canUserMove,
                                                              boardColor: BoardColor.orange,
                                                              boardOrientation: _boardOrientation,
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  AnimatedContainer(
                                                    duration: const Duration(milliseconds: 300),
                                                    curve: Curves.easeInOut,
                                                    height: _showChessButtons ? (isCompact ? 54.0 : 76.0) : 0.0,
                                                    child: SingleChildScrollView(
                                                      scrollDirection: Axis.horizontal,
                                                      clipBehavior: Clip.none,
                                                      child: ConstrainedBox(
                                                        constraints: BoxConstraints(
                                                          minWidth: chessBoxConstraints.maxWidth,
                                                        ),
                                                        child: Row(
                                                          mainAxisAlignment: MainAxisAlignment.center,
                                                          children: [
                                                            // Resign
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? (targetX + D) : 0.0,
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.flag,
                                                                    label: "Resign",
                                                                    color: Colors.red,
                                                                    onTap: _resign,
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                            SizedBox(width: isCompact ? 16 : 24),
                                                            // Draw
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? targetX : 0.0,
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.handshake,
                                                                    label: "Draw",
                                                                    color: Colors.amber,
                                                                    onTap: _offerDraw,
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                            SizedBox(width: isCompact ? 16 : 24),
                                                            // Flip
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? (targetX - D) : 0.0,
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.flip,
                                                                    label: "Flip",
                                                                    color: Colors.blue,
                                                                    onTap: () {
                                                                      setState(() {
                                                                        _boardOrientation = _boardOrientation == PlayerColor.white
                                                                            ? PlayerColor.black
                                                                            : PlayerColor.white;
                                                                      });
                                                                    },
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              )
                                            : Row(
                                                children: [
                                                  Expanded(
                                                    flex: 5,
                                                    child: Center(
                                                      child: AspectRatio(
                                                        aspectRatio: 1.0,
                                                        child: ClipRRect(
                                                          borderRadius: BorderRadius.circular(8),
                                                          child: AbsorbPointer(
                                                            absorbing: !_canUserMove,
                                                            child: ChessBoard(
                                                              controller: _boardController,
                                                              enableUserMoves: _canUserMove,
                                                              boardColor: BoardColor.orange,
                                                              boardOrientation: _boardOrientation,
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 8),

                                                  // Landscape Chess buttons
                                                  AnimatedContainer(
                                                    duration: const Duration(milliseconds: 300),
                                                    curve: Curves.easeInOut,
                                                    width: _showChessButtons ? (isCompact ? 48.0 : 68.0) : 0.0,
                                                    child: SingleChildScrollView(
                                                      clipBehavior: Clip.none,
                                                      child: ConstrainedBox(
                                                        constraints: BoxConstraints(
                                                          minHeight: chessBoxConstraints.maxHeight,
                                                        ),
                                                        child: Column(
                                                          mainAxisAlignment: MainAxisAlignment.center,
                                                          crossAxisAlignment: CrossAxisAlignment.center,
                                                          children: [
                                                            // Resign
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                !_showChessButtons ? (2 * D) : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.flag,
                                                                    label: "Resign",
                                                                    color: Colors.red,
                                                                    onTap: _resign,
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                            SizedBox(height: isCompact ? 8 : 12),
                                                            // Draw
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                !_showChessButtons ? D : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.handshake,
                                                                    label: "Draw",
                                                                    color: Colors.amber,
                                                                    onTap: _offerDraw,
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                            SizedBox(height: isCompact ? 8 : 12),
                                                            // Flip
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                !_showChessButtons ? 0.0 : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.flip,
                                                                    label: "Flip",
                                                                    color: Colors.blue,
                                                                    onTap: () {
                                                                      setState(() {
                                                                        _boardOrientation = _boardOrientation == PlayerColor.white
                                                                            ? PlayerColor.black
                                                                            : PlayerColor.white;
                                                                      });
                                                                    },
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              );
                                      },
                                    ),
                                  ),
                                  const SizedBox(height: 6),

                                  // Your Profile Row
                                  _buildPlayerProfileRow(
                                    name: "You (${widget.playerColor.toUpperCase()})",
                                    timer: _isUserWhite ? _displayWhiteTime : _displayBlackTime,
                                    isActive: _isUserTurn && _isClockRunning,
                                    color: const Color(0xFF06B6D4),
                                    middleWidget: BubbleButton(
                                      icon: Icons.keyboard_arrow_down,
                                      label: _showChessButtons ? "Hide" : "Show",
                                      color: const Color(0xFF64748B),
                                      onTap: () {
                                        setState(() {
                                          _showChessButtons = !_showChessButtons;
                                        });
                                      },
                                      compact: true,
                                      rotateTurns: _showChessButtons ? 0.0 : 0.5,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),

                      // HORIZONTAL SLIDER 2
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.fastOutSlowIn,
                        height: (_showLocalFeed || _showChat) ? 12.0 : 0.0,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onVerticalDragUpdate: (details) {
                            setState(() {
                              double newBottomHeight = _bottomHeight! - details.delta.dy;
                              double remainingHeight = netHeight - (_showOpponentFeed ? _opponentHeight! : 0.0) - newBottomHeight;
                              final double minBoardHeight = isPortrait ? 180.0 : 90.0;
                              final double minBottomHeight = isPortrait ? 60.0 : 40.0;
                              if (newBottomHeight > minBottomHeight && remainingHeight > minBoardHeight) {
                                _bottomHeight = newBottomHeight;
                              }
                            });
                          },
                          child: Container(
                            height: 12,
                            width: double.infinity,
                            alignment: Alignment.center,
                            child: Container(
                              width: 48,
                              height: 4,
                              decoration: BoxDecoration(
                                color: const Color(0xFF475569),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),

                      // 3. BOTTOM SECTION
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.fastOutSlowIn,
                        height: currentBottomHeight,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 250),
                          opacity: (_showLocalFeed || _showChat) ? 1.0 : 0.0,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12.0),
                            child: Row(
                              children: [
                                // User Video Feed Box
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 350),
                                  curve: Curves.fastOutSlowIn,
                                  width: _showLocalFeed
                                      ? (_showChat ? _userVideoWidth! : (totalWidth - 24))
                                      : 0.0,
                                  height: currentBottomHeight,
                                  clipBehavior: Clip.hardEdge,
                                  decoration: const BoxDecoration(),
                                  child: AnimatedOpacity(
                                    duration: const Duration(milliseconds: 250),
                                    opacity: _showLocalFeed ? 1.0 : 0.0,
                                    child: _buildVideoFeed(
                                      label: "Local Feed",
                                      activeColor: const Color(0xFF06B6D4),
                                      cameraActive: _cameraOn && _transport.hasLocalVideo,
                                      height: currentBottomHeight,
                                      width: _showChat ? _userVideoWidth! : (totalWidth - 24),
                                      videoWidget: _transport.buildLocalVideoView(),
                                    ),
                                  ),
                                ),

                                // VERTICAL SLIDER
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 350),
                                  curve: Curves.fastOutSlowIn,
                                  width: (_showLocalFeed && _showChat) ? 12.0 : 0.0,
                                  height: currentBottomHeight,
                                  clipBehavior: Clip.hardEdge,
                                  decoration: const BoxDecoration(),
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.translucent,
                                    onHorizontalDragUpdate: (details) {
                                      setState(() {
                                        double newUserVideoWidth = _userVideoWidth! + details.delta.dx;
                                        if (newUserVideoWidth > 60 && totalWidth - newUserVideoWidth > 100) {
                                          _userVideoWidth = newUserVideoWidth;
                                        }
                                      });
                                    },
                                    child: Container(
                                      width: 12,
                                      height: double.infinity,
                                      alignment: Alignment.center,
                                      child: Container(
                                        width: 4,
                                        height: 32,
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF475569),
                                          borderRadius: BorderRadius.circular(2),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),

                                // Miniature Chat Window Box
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 350),
                                  curve: Curves.fastOutSlowIn,
                                  width: _showChat
                                      ? (_showLocalFeed
                                          ? (totalWidth - 24 - _userVideoWidth! - 12)
                                          : (totalWidth - 24))
                                      : 0.0,
                                  height: currentBottomHeight,
                                  clipBehavior: Clip.hardEdge,
                                  decoration: const BoxDecoration(),
                                  child: AnimatedOpacity(
                                    duration: const Duration(milliseconds: 250),
                                    opacity: _showChat ? 1.0 : 0.0,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1E293B),
                                        borderRadius: BorderRadius.circular(16),
                                        border: Border.all(color: Colors.purple.shade400, width: 1.5),
                                      ),
                                      padding: const EdgeInsets.all(8),
                                      child: Stack(
                                        children: [
                                          Column(
                                            crossAxisAlignment: CrossAxisAlignment.stretch,
                                            children: [
                                              Padding(
                                                padding: const EdgeInsets.only(right: 22.0),
                                                child: Row(
                                                  children: [
                                                    const Text(
                                                      "Lobby Chat",
                                                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white70),
                                                    ),
                                                    const SizedBox(width: 6),
                                                    Expanded(
                                                      child: Text(
                                                        widget.roomId,
                                                        textAlign: TextAlign.right,
                                                        overflow: TextOverflow.ellipsis,
                                                        style: const TextStyle(fontSize: 9, color: Colors.white30, fontFamily: 'monospace'),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const Divider(height: 8, color: Colors.white10),
                                              Expanded(
                                                child: ListView.builder(
                                                  itemCount: _messages.length,
                                                  reverse: true,
                                                  itemBuilder: (context, index) {
                                                    final msg = _messages[_messages.length - 1 - index];
                                                    final isSelf = msg['user'] == 'You';
                                                    return Padding(
                                                      padding: const EdgeInsets.symmetric(vertical: 2.0),
                                                      child: Text.rich(
                                                        TextSpan(
                                                          children: [
                                                            TextSpan(
                                                              text: "${msg['user']}: ",
                                                              style: TextStyle(
                                                                fontWeight: FontWeight.bold,
                                                                fontSize: 10,
                                                                color: isSelf ? const Color(0xFF06B6D4) : Colors.purpleAccent,
                                                              ),
                                                            ),
                                                            TextSpan(
                                                              text: msg['msg'] ?? '',
                                                              style: const TextStyle(fontSize: 10, color: Colors.white70),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    );
                                                  },
                                                ),
                                              ),
                                            ],
                                          ),
                                          Positioned(
                                            top: 0,
                                            right: 0,
                                            child: GestureDetector(
                                              onTap: _showExpandedChat,
                                              child: Container(
                                                width: 18,
                                                height: 18,
                                                decoration: const BoxDecoration(
                                                  color: Colors.grey,
                                                  shape: BoxShape.circle,
                                                ),
                                                child: const Icon(
                                                  Icons.open_in_full,
                                                  size: 10,
                                                  color: Colors.black,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      
                      const SizedBox(height: 8),

                      // 4. SESSION CONTROL BAR
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8.0),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _buildToolbarButton(
                              icon: _micMuted ? Icons.mic_off : Icons.mic,
                              activeColor: _micMuted ? Colors.red : const Color(0xFF7C3AED),
                              onTap: _toggleMic,
                            ),
                            const SizedBox(width: 18),
                            _buildToolbarButton(
                              icon: _cameraOn ? Icons.videocam : Icons.videocam_off,
                              activeColor: _cameraOn ? const Color(0xFF06B6D4) : Colors.red,
                              onTap: _toggleCamera,
                            ),
                            const SizedBox(width: 18),
                            _buildToolbarButton(
                              icon: Icons.call_end,
                              activeColor: Colors.red,
                              onTap: () {
                                Navigator.pop(context);
                              },
                            ),
                            const SizedBox(width: 18),
                            _buildToolbarButton(
                              icon: Icons.more_horiz,
                              activeColor: _showPopover ? const Color(0xFF06B6D4) : const Color(0xFF475569),
                              onTap: () {
                                setState(() {
                                  _showPopover = !_showPopover;
                                });
                              },
                            ),
                          ],
                        ),
                      )
                    ],
                  ),

                  // -----------------------------------------------------------
                  // CUSTOM POPOVER DIALOG OVERLAY
                  // -----------------------------------------------------------
                  if (_showPopover) ...[
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: () {
                          setState(() {
                            _showPopover = false;
                          });
                        },
                        child: Container(color: Colors.transparent),
                      ),
                    ),
                    Positioned(
                      bottom: 66,
                      right: (totalWidth / 2 - 209).clamp(16.0, totalWidth - 236.0),
                      child: Builder(
                        builder: (context) {
                          final double rightOffset = (totalWidth / 2 - 209).clamp(16.0, totalWidth - 236.0);
                          final double arrowX = rightOffset + 319 - totalWidth / 2;
                          return Material(
                            color: Colors.transparent,
                            child: CustomPaint(
                              painter: SpeechBubblePainter(
                                color: const Color(0xFF1E293B),
                                borderColor: const Color(0xFF334155),
                                arrowX: arrowX,
                                arrowWidth: 16,
                                arrowHeight: 10,
                                borderRadius: 12,
                              ),
                              child: Container(
                                width: 220,
                                padding: const EdgeInsets.only(top: 8, bottom: 18),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _buildPopoverItem(
                                      icon: _showOpponentFeed ? Icons.visibility : Icons.visibility_off,
                                      name: "Opponent Video",
                                      isActive: _showOpponentFeed,
                                      onTap: () {
                                        setState(() {
                                          _showOpponentFeed = !_showOpponentFeed;
                                        });
                                      },
                                    ),
                                    const Divider(height: 1, color: Colors.white10),
                                    _buildPopoverItem(
                                      icon: _opponentMuted ? Icons.volume_off : Icons.volume_up,
                                      name: "Mute Opponent",
                                      isActive: _opponentMuted,
                                      onTap: _toggleOpponentMute,
                                    ),
                                    const Divider(height: 1, color: Colors.white10),
                                    _buildPopoverItem(
                                      icon: _showLocalFeed ? Icons.visibility : Icons.visibility_off,
                                      name: "Local Video",
                                      isActive: _showLocalFeed,
                                      onTap: () {
                                        setState(() {
                                          _showLocalFeed = !_showLocalFeed;
                                        });
                                      },
                                    ),
                                    const Divider(height: 1, color: Colors.white10),
                                    _buildPopoverItem(
                                      icon: _showChat ? Icons.visibility : Icons.visibility_off,
                                      name: "Lobby Chat",
                                      isActive: _showChat,
                                      onTap: () {
                                        setState(() {
                                          _showChat = !_showChat;
                                        });
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPopoverItem({
    required IconData icon,
    required String name,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
        child: Row(
          children: [
            Icon(
              icon,
              size: 16,
              color: isActive ? const Color(0xFF06B6D4) : Colors.white30,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                name,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: isActive ? Colors.white : Colors.white30,
                ),
              ),
            ),
            if (isActive)
              const Icon(
                Icons.check,
                size: 14,
                color: Colors.greenAccent,
              ),
          ],
        ),
      ),
    );
  }


  Widget _buildToolbarButton({
    required IconData icon,
    required Color activeColor,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: activeColor.withOpacity(0.2),
          shape: BoxShape.circle,
          border: Border.all(color: activeColor, width: 1.5),
          boxShadow: [
            BoxShadow(
              color: activeColor.withOpacity(0.1),
              blurRadius: 8,
            ),
          ],
        ),
        child: Icon(icon, size: 22, color: Colors.white),
      ),
    );
  }

  void _showExpandedChat() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1E293B),
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter modalState) {
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom,
                left: 16,
                right: 16,
                top: 16,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        "Lobby Conversation",
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      )
                    ],
                  ),
                  const Divider(color: Colors.white10),
                  SizedBox(
                    height: 250,
                    child: ListView.builder(
                      itemCount: _messages.length,
                      itemBuilder: (context, index) {
                        final msg = _messages[index];
                        final isSelf = msg['user'] == 'You';
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4.0),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: "${msg['user']}: ",
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                    color: isSelf ? const Color(0xFF06B6D4) : Colors.purpleAccent,
                                  ),
                                ),
                                TextSpan(
                                  text: msg['msg'] ?? '',
                                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12.0),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _chatInputController,
                            decoration: const InputDecoration(
                              hintText: 'Send a message to opponent...',
                              border: OutlineInputBorder(),
                              contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () {
                            if (_chatInputController.text.trim().isNotEmpty) {
                              _sendChatMessage();
                              modalState(() {}); // rebuild bottom sheet
                              setState(() {}); // rebuild behind screen
                            }
                          },
                          child: const Icon(Icons.send),
                        )
                      ],
                    ),
                  )
                ],
              ),
            );
          },
        );
      },
    );
  }
}
