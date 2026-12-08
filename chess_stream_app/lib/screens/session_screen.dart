import 'dart:async';
import 'dart:math';
import 'package:chessground/chessground.dart' as cg;
import 'package:dartchess/dartchess.dart' as dc;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/auth_service.dart';
import '../services/board_preferences.dart';
import '../services/chess_game_engine.dart';
import '../services/match_transport.dart';
import '../widgets/board_theme_sheet.dart';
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
  final ArenaBoardTheme? boardTheme;
  final cg.PieceSet? pieceSet;

  const SessionPreviewConfig({
    this.mode = TransportMode.p2pDirect,
    this.opponentConnected = true,
    this.initialPgn,
    this.whiteSeconds,
    this.blackSeconds,
    this.messages = const [],
    this.showPopover = false,
    this.showChessButtons = true,
    this.boardTheme,
    this.pieceSet,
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
  // Authoritative Lichess dartchess engine + Chessground controller
  final ChessGameEngine _engine = ChessGameEngine();
  late final cg.ChessboardController _boardController;
  BoardPreferences _boardPrefs = const BoardPreferences();

  // Immutable match side for this player (only swaps on accepted Rematch)
  late dc.Side _mySide;
  // Visual orientation (can be freely flipped without changing _mySide!)
  late dc.Side _boardOrientation;

  // Optional past ply inspection (null == live position)
  int? _viewingPly;

  bool _isGameOver = false;
  String _gameResult = '*';
  String _gameStatusMessage = 'Waiting for opponent to join...';

  // Hybrid Direct P2P -> LiveKit Cloud Fallback transport
  late final MatchTransport _transport;

  // Panel Visibilities
  bool _showOpponentFeed = true;
  bool _showLocalFeed = true;
  bool _showChat = true;
  bool _showChessButtons = true;
  bool _showPopover = false;

  // Millisecond clocks + wall-clock monotonic turn-start timestamp (immune to tab throttling)
  late int _whiteMs;
  late int _blackMs;
  int? _turnStartedAtMs;
  Timer? _chessClockTimer;
  bool _timeoutBroadcasted = false;

  // Dynamic Portrait Layout heights / widths
  double? _opponentHeight;
  double? _bottomHeight;
  double? _userVideoWidth;
  double? _lastNetHeight;
  double? _lastTotalWidth;

  // Dynamic Wide Landscape (Desktop Web) column fractions
  double _leftColFrac = 0.26;
  double _rightColFrac = 0.25;
  double _leftVideoSplitFrac = 0.52;

  // Live direct chat messages
  final List<Map<String, String>> _messages = [];
  final TextEditingController _chatInputController = TextEditingController();
  final ScrollController _moveListScroll = ScrollController();

  bool get _isUserWhite => _mySide == dc.Side.white;
  bool get _isWhiteTurn => _engine.turn == dc.Side.white;
  bool get _isUserTurn => _engine.turn == _mySide;
  bool get _isViewingPast => _viewingPly != null && _viewingPly! < _engine.ply;

  bool get _isClockRunning =>
      !_isGameOver &&
      !_isConnecting &&
      _transport.opponentConnected &&
      _engine.ply >= 1 &&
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

    _mySide = widget.playerColor.toLowerCase() == 'white'
        ? dc.Side.white
        : dc.Side.black;
    _boardOrientation = _mySide;

    final initialMs = widget.gameMinutes * 60 * 1000;
    _whiteMs = initialMs;
    _blackMs = initialMs;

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
          _syncBoardController(animate: false);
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
          _syncBoardController(animate: false, resetPremove: true);
        });
        _showErrorSnackBar('Opponent left the match.');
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
      _boardPrefs = BoardPreferences(
        theme: preview.boardTheme ?? ArenaBoardTheme.brown,
        pieceSet: preview.pieceSet ?? cg.PieceSet.cburnett,
      );
      if (preview.whiteSeconds != null) _whiteMs = preview.whiteSeconds! * 1000;
      if (preview.blackSeconds != null) _blackMs = preview.blackSeconds! * 1000;
      if (preview.messages.isNotEmpty) _messages.addAll(preview.messages);
      if (preview.initialPgn != null && preview.initialPgn!.isNotEmpty) {
        _engine.loadFromSanString(preview.initialPgn!);
        if (preview.opponentConnected && _engine.ply >= 1) {
          _turnStartedAtMs = DateTime.now().millisecondsSinceEpoch;
        }
      }
      _refreshStatusMessage();
      _boardController = cg.ChessboardController(game: _buildGameData());
      return;
    }

    _refreshStatusMessage();
    _boardController = cg.ChessboardController(game: _buildGameData());
    unawaited(_loadBoardPrefs());
    unawaited(_transport.start());

    // 200ms UI clock refresh using wall-clock deltas (drift-free across background tabs)
    _chessClockTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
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

  Future<void> _loadBoardPrefs() async {
    final loaded = await BoardPreferences.load();
    if (!mounted) return;
    setState(() {
      _boardPrefs = loaded;
    });
  }

  cg.GameData _buildGameData() {
    final bool inspecting = _isViewingPast;
    final dc.Position pos =
        inspecting ? _engine.positionAtPly(_viewingPly!) : _engine.position;
    final dc.Move? shownLast =
        inspecting ? _engine.moveAtPly(_viewingPly!) : _engine.lastMove;

    // Strictly lock interaction: ONLY this player's own side when live & connected!
    final cg.PlayerSide allowedSide =
        (!_transport.opponentConnected || _isGameOver || inspecting)
            ? cg.PlayerSide.none
            : (_mySide == dc.Side.white
                ? cg.PlayerSide.white
                : cg.PlayerSide.black);

    return cg.GameData(
      fen: pos.fen,
      playerSide: allowedSide,
      sideToMove: pos.turn,
      validMoves:
          allowedSide == cg.PlayerSide.none ? const {} : dc.makeLegalMoves(pos),
      lastMove: shownLast,
      kingSquareInCheck: pos.isCheck ? pos.board.kingOf(pos.turn) : null,
    );
  }

  void _syncBoardController({bool animate = true, bool resetPremove = false}) {
    _boardController.updatePosition(
      _buildGameData(),
      animate: animate,
      resetPremove: resetPremove,
    );
  }

  void _scrollMoveListToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_moveListScroll.hasClients) {
        _moveListScroll.animateTo(
          _moveListScroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _onPeerReady() {
    if (!mounted) return;
    if (_engine.ply >= 1 && !_isGameOver && _turnStartedAtMs == null) {
      _turnStartedAtMs = DateTime.now().millisecondsSinceEpoch;
    }
    setState(() {
      _refreshStatusMessage();
      _syncBoardController(animate: false);
    });
    // Reconcile board + clocks on initial P2P connect or mid-game LiveKit switch
    unawaited(_sendDataPacket({
      'type': 'sync_request',
      'ply': _engine.ply,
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
      _gameResult = '0-1';
    } else {
      _blackMs = 0;
      _gameResult = '1-0';
    }
    final bool userLost = (loserColor == 'white') == _isUserWhite;
    _gameStatusMessage = userLost
        ? 'Opponent wins (You ran out of time)'
        : 'You win (Opponent ran out of time)';
    _syncBoardController(animate: false, resetPremove: true);
    if (broadcast && !_timeoutBroadcasted) {
      _timeoutBroadcasted = true;
      unawaited(_sendDataPacket({
        'type': 'action',
        'action': 'timeout',
        'loser': loserColor,
        'ply': _engine.ply,
      }));
    }
  }

  void _refreshStatusMessage() {
    if (_isGameOver) return;
    if (_engine.isGameOver) {
      _isGameOver = true;
      _freezeClocks();
      if (_engine.position.isCheckmate) {
        _gameResult = _engine.turn == dc.Side.white ? '0-1' : '1-0';
      } else {
        _gameResult = '1/2-1/2';
      }
      _gameStatusMessage = _engine.gameOverMessage ?? 'Game Over';
      return;
    }

    if (!_transport.opponentConnected) {
      _gameStatusMessage = _transport.opponentEverJoined
          ? 'Opponent disconnected — waiting...'
          : 'Waiting for opponent to join...';
      return;
    }

    if (_isViewingPast) {
      _gameStatusMessage = 'Reviewing move $_viewingPly / ${_engine.ply}';
      return;
    }

    final turnColor = _isWhiteTurn ? 'White' : 'Black';
    final checkSuffix = _engine.isCheck ? ' · Check!' : '';
    _gameStatusMessage = _isUserTurn
        ? 'Your turn ($turnColor)$checkSuffix'
        : "Opponent's turn ($turnColor)$checkSuffix";
  }

  void _sendSyncState() {
    unawaited(_sendDataPacket({
      'type': 'sync_state',
      'ply': _engine.ply,
      'fen': _engine.fen,
      'uci_history': _engine.uciHistory,
      'white_ms': _liveWhiteMs,
      'black_ms': _liveBlackMs,
      'game_over': _isGameOver,
      'result': _gameResult,
      'status': _gameStatusMessage,
    }));
  }

  void _resetForRematch({required bool swapColors}) {
    _engine.reset();
    _viewingPly = null;
    _isGameOver = false;
    _gameResult = '*';
    _timeoutBroadcasted = false;
    final initialMs = widget.gameMinutes * 60 * 1000;
    _whiteMs = initialMs;
    _blackMs = initialMs;
    _turnStartedAtMs = null;
    if (swapColors) {
      _mySide = _mySide.opposite;
      _boardOrientation = _mySide;
    }
    _boardController.clearDrawnShapes();
    _refreshStatusMessage();
    _syncBoardController(animate: false, resetPremove: true);
  }

  @override
  void dispose() {
    if (widget.previewConfig == null) {
      if (widget.isHost && !_transport.opponentEverJoined) {
        unawaited(AuthService.leaveRoom(widget.roomId));
      }
      unawaited(_transport.dispose());
    }
    _chessClockTimer?.cancel();
    _chatInputController.dispose();
    _moveListScroll.dispose();
    _boardController.dispose();
    super.dispose();
  }

  /// Called by Lichess `Chessboard` ONLY after the local player completes a legal move.
  void _onBoardMove(dc.Move move, {bool? viaDragAndDrop}) {
    if (!mounted) return;
    // Belt-and-suspenders guard: strictly verify it is our turn and live
    if (_isGameOver ||
        !_transport.opponentConnected ||
        _isViewingPast ||
        !_isUserTurn) {
      _syncBoardController(animate: false, resetPremove: true);
      return;
    }
    _executeLocalMove(move);
  }

  void _executeLocalMove(dc.Move move) {
    final bool movingWhite = _engine.turn == dc.Side.white;
    final int prevPly = _engine.ply;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int elapsedMs = (prevPly >= 1 && _turnStartedAtMs != null)
        ? max(0, nowMs - _turnStartedAtMs!)
        : 0;
    final int incMs = widget.incrementSeconds * 1000;

    final record = _engine.playMove(move);
    if (record == null) {
      _syncBoardController(animate: false, resetPremove: true);
      return;
    }

    if (movingWhite) {
      _whiteMs = max(0, _whiteMs - elapsedMs) + (prevPly >= 1 ? incMs : 0);
    } else {
      _blackMs = max(0, _blackMs - elapsedMs) + incMs;
    }
    _turnStartedAtMs = _engine.isGameOver ? null : nowMs;
    _viewingPly = null;

    setState(() {
      _refreshStatusMessage();
      _syncBoardController(animate: true, resetPremove: true);
    });
    _scrollMoveListToEnd();

    // Send UCI + FEN + full UCI history + millisecond clocks
    final fromSq = move is dc.NormalMove ? move.from.name : '';
    final toSq = move is dc.NormalMove ? move.to.name : '';
    final promoStr =
        move is dc.NormalMove && move.promotion != null ? move.promotion!.letter : '';

    unawaited(_sendDataPacket({
      'type': 'move',
      'ply': record.ply,
      'uci': record.uci,
      'from': fromSq,
      'to': toSq,
      'promotion': promoStr,
      'fen': record.fen,
      'uci_history': _engine.uciHistory,
      'white_ms': _whiteMs,
      'black_ms': _blackMs,
    }));
  }

  void _tryExecuteQueuedPremove() {
    final premove = _boardController.premove;
    if (premove == null || _isGameOver || !_transport.opponentConnected || !_isUserTurn) {
      return;
    }
    _boardController.premove = null;

    // Auto-promote to Queen on premove if pawn reaches backrank without promotion role
    dc.Move candidate = premove;
    if (premove is dc.NormalMove && premove.promotion == null) {
      final piece = _engine.position.board.pieceAt(premove.from);
      final isBackRank = premove.to.rank == dc.Rank.first || premove.to.rank == dc.Rank.eighth;
      if (piece?.role == dc.Role.pawn && isBackRank) {
        candidate = dc.NormalMove(
          from: premove.from,
          to: premove.to,
          promotion: dc.Role.queen,
        );
      }
    }

    if (_engine.position.isLegal(candidate)) {
      Future.microtask(() {
        if (mounted && !_isGameOver && _isUserTurn) {
          _executeLocalMove(candidate);
        }
      });
    }
  }

  void _handleIncomingPacket(Map<String, dynamic> json) {
    if (!mounted) return;
    try {
      final type = json['type'];

      if (type == 'move') {
        final int incomingPly = (json['ply'] as num?)?.toInt() ?? (_engine.ply + 1);
        final String? uci = json['uci'] as String?;
        final String? from = json['from'] as String?;
        final String? to = json['to'] as String?;
        final String promo = (json['promotion'] as String? ?? '').trim().toLowerCase();
        final String? fen = json['fen'] as String?;
        final List<String> uciHist = (json['uci_history'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [];
        final int? incomingWhiteMs = (json['white_ms'] as num?)?.toInt();
        final int? incomingBlackMs = (json['black_ms'] as num?)?.toInt();

        // Ignore duplicate/stale moves
        if (incomingPly <= _engine.ply) return;

        bool applied = false;
        if (incomingPly == _engine.ply + 1 && !_isUserTurn) {
          final moveUci = (uci != null && uci.isNotEmpty)
              ? uci
              : (from != null && to != null ? '$from$to$promo' : '');
          if (moveUci.isNotEmpty) {
            applied = _engine.playUci(moveUci) != null;
          }
          if (applied && fen != null && fen.isNotEmpty && _engine.fen != fen) {
            applied = false;
          }
        }

        // Self-heal from authoritative history/FEN if a packet was missed or diverged
        if (!applied) {
          if (uciHist.isNotEmpty) {
            _engine.loadFromUciHistory(uciHist, fallbackFen: fen);
          } else if (fen != null && fen.isNotEmpty) {
            _engine.loadFen(fen);
          } else {
            unawaited(_sendDataPacket({'type': 'sync_request', 'ply': _engine.ply}));
            return;
          }
        }

        setState(() {
          _viewingPly = null;
          if (incomingWhiteMs != null) _whiteMs = max(0, incomingWhiteMs);
          if (incomingBlackMs != null) _blackMs = max(0, incomingBlackMs);
          _turnStartedAtMs =
              _engine.isGameOver ? null : DateTime.now().millisecondsSinceEpoch;
          _refreshStatusMessage();
          _syncBoardController(animate: true, resetPremove: _isGameOver);
        });
        _scrollMoveListToEnd();

        // Immediately fire any valid queued premove!
        if (!_isGameOver) {
          _tryExecuteQueuedPremove();
        }
      } else if (type == 'sync_request') {
        final int peerPly = (json['ply'] as num?)?.toInt() ?? 0;
        if (_engine.ply > peerPly ||
            (_engine.ply == peerPly && widget.isHost) ||
            _isGameOver) {
          _sendSyncState();
        }
      } else if (type == 'sync_state') {
        final int peerPly = (json['ply'] as num?)?.toInt() ?? 0;
        final String? fen = json['fen'] as String?;
        final List<String> uciHist = (json['uci_history'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [];
        final int? peerWhiteMs = (json['white_ms'] as num?)?.toInt();
        final int? peerBlackMs = (json['black_ms'] as num?)?.toInt();
        final bool peerGameOver = json['game_over'] == true;
        final String? peerStatus = json['status'] as String?;
        final String? peerResult = json['result'] as String?;

        final bool shouldAdoptBoard =
            peerPly > _engine.ply ||
            (peerPly == _engine.ply &&
                fen != null &&
                fen.isNotEmpty &&
                _engine.fen != fen);

        if (shouldAdoptBoard) {
          if (uciHist.isNotEmpty) {
            _engine.loadFromUciHistory(uciHist, fallbackFen: fen);
          } else if (fen != null && fen.isNotEmpty) {
            _engine.loadFen(fen);
          }
        }

        if (peerPly > _engine.ply ||
            (peerPly == _engine.ply && !widget.isHost) ||
            (peerGameOver && !_isGameOver)) {
          setState(() {
            _viewingPly = null;
            if (peerWhiteMs != null) _whiteMs = max(0, peerWhiteMs);
            if (peerBlackMs != null) _blackMs = max(0, peerBlackMs);
            if (peerGameOver) {
              _isGameOver = true;
              _turnStartedAtMs = null;
              if (peerResult != null) _gameResult = peerResult;
              if (peerStatus != null && peerStatus.isNotEmpty) {
                _gameStatusMessage = peerStatus;
              }
            } else {
              _turnStartedAtMs =
                  _engine.ply >= 1 ? DateTime.now().millisecondsSinceEpoch : null;
              _refreshStatusMessage();
            }
            _syncBoardController(animate: false, resetPremove: true);
          });
        }
      } else if (type == 'chat') {
        final message = json['message'];
        if (message is String) {
          setState(() {
            _messages.add({'user': 'Opponent', 'msg': message});
          });
        }
      } else if (type == 'action') {
        final action = json['action'];
        if (action == 'resign') {
          _freezeClocks();
          setState(() {
            _isGameOver = true;
            _gameResult = _isUserWhite ? '1-0' : '0-1';
            _gameStatusMessage = 'You win (Opponent resigned)';
            _syncBoardController(animate: false, resetPremove: true);
          });
          _showActionNotification('Opponent resigned. You win!');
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
            _gameResult = '1/2-1/2';
            _gameStatusMessage = 'Game Drawn (Agreement)';
            _syncBoardController(animate: false, resetPremove: true);
          });
          _showActionNotification('Draw offer accepted. Game Drawn.');
        } else if (action == 'draw_decline') {
          _showActionNotification('Opponent declined draw offer.');
        } else if (action == 'rematch_offer') {
          _showReceiveRematchDialog();
        } else if (action == 'rematch_accept') {
          setState(() {
            _resetForRematch(swapColors: true);
          });
          _showActionNotification(
            'Rematch started! You are now ${_isUserWhite ? "WHITE" : "BLACK"}.',
          );
        } else if (action == 'rematch_decline') {
          _showActionNotification('Opponent declined rematch.');
        }
      }
    } catch (_) {}
  }

  Future<void> _sendDataPacket(Map<String, dynamic> data) async {
    await _transport.sendData(data);
  }

  void _sendAction(String action) {
    unawaited(_sendDataPacket({'type': 'action', 'action': action}));
  }

  void _sendChatMessage() {
    final text = _chatInputController.text.trim();
    if (text.isEmpty) return;

    setState(() {
      _messages.add({'user': 'You', 'msg': text});
      _chatInputController.clear();
    });

    unawaited(_sendDataPacket({'type': 'chat', 'message': text}));
  }

  Future<void> _copyPgn() async {
    final pgn = _engine.exportPgn(
      whiteName: _isUserWhite ? 'You' : 'Opponent',
      blackName: _isUserWhite ? 'Opponent' : 'You',
      minutes: widget.gameMinutes,
      incrementSeconds: widget.incrementSeconds,
      result: _gameResult,
    );
    await Clipboard.setData(ClipboardData(text: pgn));
    if (mounted) {
      _showActionNotification('PGN copied! Paste into lichess.org/paste to analyze.');
    }
  }

  void _openBoardThemeSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Center(
        heightFactor: 1.0,
        child: BoardThemeSheet(
          initial: _boardPrefs,
          onChanged: (next) {
            setState(() {
              _boardPrefs = next;
              if (!next.enablePremoves) {
                _boardController.premove = null;
              }
            });
          },
        ),
      ),
    );
  }

  void _showActionNotification(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: const Color(0xFF7C3AED),
        duration: const Duration(seconds: 3),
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
        content: const Text(
          'Your opponent offers a draw. Do you accept?',
          style: TextStyle(color: Color(0xFF94A3B8)),
        ),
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
                _gameResult = '1/2-1/2';
                _gameStatusMessage = 'Game Drawn (Agreement)';
                _syncBoardController(animate: false, resetPremove: true);
              });
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
            child: const Text('Accept', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  void _showReceiveRematchDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Rematch Challenge', style: TextStyle(color: Colors.white)),
        content: const Text(
          'Your opponent wants a rematch with colors swapped. Ready for Game 2?',
          style: TextStyle(color: Color(0xFF94A3B8)),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _sendAction('rematch_decline');
            },
            child: const Text('Decline', style: TextStyle(color: Colors.redAccent)),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _sendAction('rematch_accept');
              setState(() {
                _resetForRematch(swapColors: true);
              });
            },
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF7C3AED)),
            child: const Text('Accept Rematch', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  void _resign() {
    if (_isGameOver) return;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Resign Game?', style: TextStyle(color: Colors.white)),
        content: const Text(
          'Are you sure you want to resign the game? Your opponent will win.',
          style: TextStyle(color: Color(0xFF94A3B8)),
        ),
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
                _gameResult = _isUserWhite ? '0-1' : '1-0';
                _gameStatusMessage = 'Opponent wins (You resigned)';
                _syncBoardController(animate: false, resetPremove: true);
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
        content: const Text(
          'Send a draw offer to your opponent?',
          style: TextStyle(color: Color(0xFF94A3B8)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _sendAction('draw_offer');
              _showActionNotification('Draw offer sent to opponent.');
            },
            child: const Text('Offer Draw', style: TextStyle(color: Colors.amber)),
          ),
        ],
      ),
    );
  }

  void _offerRematch() {
    _sendAction('rematch_offer');
    _showActionNotification('Rematch offer sent!');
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

  void _jumpToPly(int? targetPly) {
    setState(() {
      if (targetPly == null || targetPly >= _engine.ply) {
        _viewingPly = null;
      } else {
        _viewingPly = targetPly.clamp(0, _engine.ply);
      }
      _refreshStatusMessage();
      _syncBoardController(animate: false, resetPremove: true);
    });
  }

  String _formatDuration(Duration d) {
    final totalMs = max(0, d.inMilliseconds);
    if (totalMs < 10000) {
      final secs = (totalMs ~/ 1000).toString().padLeft(2, '0');
      final tenths = (totalMs % 1000) ~/ 100;
      return '00:$secs.$tenths';
    }
    final totalSecs = (totalMs + 999) ~/ 1000;
    final minutes = (totalSecs ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSecs % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  /// Renders a full-view uncropped video pane (`contain` letterboxing on black canvas).
  Widget _buildVideoFeed({
    required String label,
    required Color activeColor,
    required bool cameraActive,
    required Widget? videoWidget,
    double? height,
    double? width,
    bool isMuted = false,
  }) {
    return Container(
      height: height,
      width: width,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.orange.shade400.withValues(alpha: 0.75), width: 1.4),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (cameraActive && videoWidget != null)
            videoWidget
          else
            Center(
              child: LayoutBuilder(
                builder: (context, c) {
                  final iconSz = min(min(c.maxHeight, c.maxWidth) * 0.45, 58.0);
                  return Icon(
                    cameraActive ? Icons.person : Icons.person_off,
                    size: max(18.0, iconSz),
                    color: Colors.orange.shade400.withValues(alpha: 0.3),
                  );
                },
              ),
            ),
          Positioned(
            bottom: 8,
            left: 10,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.68),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: activeColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          Positioned(
            top: 8,
            right: 10,
            child: Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: cameraActive ? Colors.greenAccent : Colors.redAccent,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.black54, width: 1),
              ),
            ),
          ),
          if (isMuted)
            Positioned(
              bottom: 8,
              right: 10,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: const BoxDecoration(
                  color: Colors.red,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.volume_off, size: 12, color: Colors.white),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildRoomCodePill() {
    return GestureDetector(
      onTap: () async {
        await Clipboard.setData(ClipboardData(text: widget.roomId));
        if (mounted) {
          _showActionNotification('Copied room code: ${widget.roomId}');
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
    );
  }

  Widget _buildPlayerProfileRow({
    required String name,
    required dc.Side playerSide,
    required Duration timer,
    required bool isActive,
    required Color color,
    Widget? middleWidget,
  }) {
    final pos = _isViewingPast
        ? _engine.positionAtPly(_viewingPly!)
        : _engine.position;
    final captured = _engine.capturedPiecesBy(playerSide, forPosition: pos);
    final advantage = _engine.materialAdvantage(playerSide, forPosition: pos);

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              if (captured.isNotEmpty || advantage > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: CapturedPiecesRow(
                    capturedRoles: captured,
                    capturedPieceColor: playerSide.opposite,
                    materialAdvantage: advantage,
                    pieceAssets: _boardPrefs.pieceSet.assets,
                  ),
                ),
            ],
          ),
        ),
        if (middleWidget != null) ...[
          const SizedBox(width: 6),
          middleWidget,
          const SizedBox(width: 6),
        ],
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: isActive ? color.withValues(alpha: 0.22) : const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isActive ? color : const Color(0xFF334155),
              width: isActive ? 1.5 : 1.0,
            ),
            boxShadow: isActive
                ? [
                    BoxShadow(
                      color: color.withValues(alpha: 0.25),
                      blurRadius: 8,
                    ),
                  ]
                : [],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isActive) ...[
                Icon(Icons.play_arrow, size: 12, color: color),
                const SizedBox(width: 2),
              ],
              Icon(
                Icons.access_time_filled,
                size: 13,
                color: isActive ? Colors.white : Colors.white30,
              ),
              const SizedBox(width: 5),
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

  /// Builds the official Lichess `Chessboard` widget scaled cleanly to the available square space.
  Widget _buildLichessBoard() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double size = max(120.0, min(constraints.maxWidth, constraints.maxHeight));
        return Center(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: cg.Chessboard(
              size: size,
              orientation: _boardOrientation,
              controller: _boardController,
              settings: cg.ChessboardSettings(
                colorScheme: _boardPrefs.theme.scheme,
                pieceAssets: _boardPrefs.pieceSet.assets,
                enableCoordinates: _boardPrefs.showCoordinates,
                enablePremoves: _boardPrefs.enablePremoves,
                showLastMove: true,
                showValidMoves: true,
                pieceShiftMethod: cg.PieceShiftMethod.either,
                dragTargetKind: cg.DragTargetKind.circle,
                animationDuration: const Duration(milliseconds: 180),
              ),
              onMove: _onBoardMove,
            ),
          ),
        );
      },
    );
  }

  /// Status line + post-game quick actions (Rematch / Copy PGN).
  Widget _buildStatusStrip() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: Text(
            _gameStatusMessage,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: _isGameOver
                  ? Colors.amberAccent
                  : (_isViewingPast
                      ? const Color(0xFF06B6D4)
                      : (_isUserTurn && _transport.opponentConnected
                          ? Colors.greenAccent
                          : const Color(0xFF94A3B8))),
            ),
          ),
        ),
        if (_isViewingPast) ...[
          const SizedBox(width: 8),
          InkWell(
            onTap: () => _jumpToPly(null),
            borderRadius: BorderRadius.circular(6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFF06B6D4).withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: const Color(0xFF06B6D4)),
              ),
              child: const Text(
                'Live',
                style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Color(0xFF06B6D4)),
              ),
            ),
          ),
        ],
        if (_isGameOver && _transport.opponentConnected) ...[
          const SizedBox(width: 10),
          InkWell(
            onTap: _offerRematch,
            borderRadius: BorderRadius.circular(6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFF7C3AED),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Text(
                'Rematch',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// Compact horizontal SAN move strip for Portrait/Mobile mode.
  Widget _buildCompactMoveRibbon() {
    if (_engine.history.isEmpty) return const SizedBox.shrink();
    final activePly = _viewingPly ?? _engine.ply;
    return SizedBox(
      height: 26,
      child: Row(
        children: [
          Expanded(
            child: ListView.builder(
              controller: _moveListScroll,
              scrollDirection: Axis.horizontal,
              itemCount: _engine.history.length,
              itemBuilder: (context, idx) {
                final rec = _engine.history[idx];
                final isSelected = rec.ply == activePly;
                final prefix = idx.isEven ? '${(idx ~/ 2) + 1}. ' : '';
                return GestureDetector(
                  onTap: () => _jumpToPly(rec.ply == _engine.ply ? null : rec.ply),
                  child: Container(
                    margin: const EdgeInsets.only(right: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? const Color(0xFF7C3AED).withValues(alpha: 0.35)
                          : const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: isSelected
                            ? const Color(0xFF7C3AED)
                            : const Color(0xFF334155),
                      ),
                    ),
                    child: Text(
                      '$prefix${rec.san}',
                      style: TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                        color: isSelected ? Colors.white : Colors.white70,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            icon: const Icon(Icons.chevron_left, size: 18, color: Colors.white70),
            onPressed: activePly > 0 ? () => _jumpToPly(activePly - 1) : null,
          ),
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            icon: const Icon(Icons.chevron_right, size: 18, color: Colors.white70),
            onPressed: activePly < _engine.ply ? () => _jumpToPly(activePly + 1) : null,
          ),
        ],
      ),
    );
  }

  /// Full 2-column Lichess-style Move History card for Wide Web / Landscape right panel.
  Widget _buildDesktopMoveHistoryPanel() {
    final activePly = _viewingPly ?? _engine.ply;
    final int numPairs = (_engine.history.length + 1) ~/ 2;
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF334155), width: 1.2),
      ),
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.history, size: 15, color: Color(0xFF06B6D4)),
              const SizedBox(width: 6),
              const Text(
                'Move History',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white),
              ),
              const Spacer(),
              Tooltip(
                message: 'Copy PGN for Lichess Analysis',
                child: InkWell(
                  onTap: _engine.history.isEmpty ? null : _copyPgn,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.copy_all,
                          size: 14,
                          color: _engine.history.isEmpty ? Colors.white24 : const Color(0xFF06B6D4),
                        ),
                        const SizedBox(width: 3),
                        Text(
                          'PGN',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: _engine.history.isEmpty ? Colors.white24 : const Color(0xFF06B6D4),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const Divider(height: 12, color: Colors.white12),
          Expanded(
            child: numPairs == 0
                ? const Center(
                    child: Text(
                      'No moves yet',
                      style: TextStyle(fontSize: 12, color: Colors.white38),
                    ),
                  )
                : ListView.builder(
                    controller: _moveListScroll,
                    itemCount: numPairs,
                    itemBuilder: (context, pairIdx) {
                      final wRec = _engine.history[pairIdx * 2];
                      final bRec = (pairIdx * 2 + 1) < _engine.history.length
                          ? _engine.history[pairIdx * 2 + 1]
                          : null;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 28,
                              child: Text(
                                '${pairIdx + 1}.',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontFamily: 'monospace',
                                  color: Colors.white38,
                                ),
                              ),
                            ),
                            Expanded(
                              child: _buildMoveCell(wRec, isSelected: wRec.ply == activePly),
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: bRec != null
                                  ? _buildMoveCell(bRec, isSelected: bRec.ply == activePly)
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 10, color: Colors.white12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _buildNavBtn(Icons.first_page, activePly > 0 ? () => _jumpToPly(0) : null),
              _buildNavBtn(Icons.chevron_left, activePly > 0 ? () => _jumpToPly(activePly - 1) : null),
              _buildNavBtn(
                Icons.chevron_right,
                activePly < _engine.ply ? () => _jumpToPly(activePly + 1) : null,
              ),
              _buildNavBtn(Icons.last_page, activePly < _engine.ply ? () => _jumpToPly(null) : null),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMoveCell(MoveRecord rec, {required bool isSelected}) {
    return InkWell(
      borderRadius: BorderRadius.circular(5),
      onTap: () => _jumpToPly(rec.ply == _engine.ply ? null : rec.ply),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: isSelected
              ? const Color(0xFF7C3AED).withValues(alpha: 0.35)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          rec.san,
          style: TextStyle(
            fontSize: 12,
            fontFamily: 'monospace',
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            color: isSelected ? Colors.white : Colors.white70,
          ),
        ),
      ),
    );
  }

  Widget _buildNavBtn(IconData icon, VoidCallback? onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(icon, size: 18, color: onTap != null ? Colors.white70 : Colors.white24),
      ),
    );
  }

  /// Full inline Lobby Chat panel for Wide Web / Landscape right column.
  Widget _buildDesktopChatPanel() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.purple.shade400.withValues(alpha: 0.7), width: 1.2),
      ),
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.chat_bubble_outline, size: 14, color: Colors.purpleAccent),
              const SizedBox(width: 6),
              const Text(
                'Lobby Chat',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white),
              ),
              const Spacer(),
              Text(
                widget.roomId,
                style: const TextStyle(fontSize: 10, color: Colors.white38, fontFamily: 'monospace'),
              ),
            ],
          ),
          const Divider(height: 12, color: Colors.white12),
          Expanded(
            child: _messages.isEmpty
                ? const Center(
                    child: Text(
                      'Say hello to your opponent...',
                      style: TextStyle(fontSize: 11, color: Colors.white38),
                    ),
                  )
                : ListView.builder(
                    itemCount: _messages.length,
                    reverse: true,
                    itemBuilder: (context, index) {
                      final msg = _messages[_messages.length - 1 - index];
                      final isSelf = msg['user'] == 'You';
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: "${msg['user']}: ",
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 11,
                                  color: isSelf
                                      ? const Color(0xFF06B6D4)
                                      : Colors.purpleAccent,
                                ),
                              ),
                              TextSpan(
                                text: msg['msg'] ?? '',
                                style: const TextStyle(fontSize: 11, color: Colors.white70),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _chatInputController,
                  onSubmitted: (_) => _sendChatMessage(),
                  style: const TextStyle(fontSize: 12, color: Colors.white),
                  decoration: InputDecoration(
                    hintText: 'Message opponent...',
                    hintStyle: const TextStyle(fontSize: 11, color: Colors.white38),
                    isDense: true,
                    filled: true,
                    fillColor: const Color(0xFF0F172A),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(color: Color(0xFF334155)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(color: Color(0xFF334155)),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 36,
                height: 36,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    padding: EdgeInsets.zero,
                    backgroundColor: const Color(0xFF7C3AED),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: _sendChatMessage,
                  child: const Icon(Icons.send, size: 16, color: Colors.white),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMediaControlBar({bool compact = false}) {
    final double gap = compact ? 10 : 16;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _buildToolbarButton(
          icon: _micMuted ? Icons.mic_off : Icons.mic,
          activeColor: _micMuted ? Colors.red : const Color(0xFF7C3AED),
          onTap: _toggleMic,
          size: compact ? 42 : 48,
        ),
        SizedBox(width: gap),
        _buildToolbarButton(
          icon: _cameraOn ? Icons.videocam : Icons.videocam_off,
          activeColor: _cameraOn ? const Color(0xFF06B6D4) : Colors.red,
          onTap: _toggleCamera,
          size: compact ? 42 : 48,
        ),
        SizedBox(width: gap),
        _buildToolbarButton(
          icon: Icons.palette_outlined,
          activeColor: const Color(0xFF38BDF8),
          onTap: _openBoardThemeSheet,
          size: compact ? 42 : 48,
        ),
        SizedBox(width: gap),
        _buildToolbarButton(
          icon: Icons.call_end,
          activeColor: Colors.red,
          onTap: () => Navigator.pop(context),
          size: compact ? 42 : 48,
        ),
        SizedBox(width: gap),
        _buildToolbarButton(
          icon: Icons.more_horiz,
          activeColor: _showPopover ? const Color(0xFF06B6D4) : const Color(0xFF475569),
          onTap: () => setState(() => _showPopover = !_showPopover),
          size: compact ? 42 : 48,
        ),
      ],
    );
  }

  /// 3-Column Pro Studio layout for wide Desktop Web / Landscape tablets.
  Widget _buildWideLandscapeArena(double totalWidth, double totalHeight) {
    final bool showLeftPanel = _showOpponentFeed || _showLocalFeed;
    final double leftWidth =
        showLeftPanel ? (totalWidth * _leftColFrac).clamp(210.0, totalWidth * 0.38) : 0.0;
    final double rightWidth =
        (totalWidth * _rightColFrac).clamp(240.0, totalWidth * 0.36);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1680),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // LEFT COLUMN: Full uncropped Opponent + Local WebRTC Video Streams
              if (showLeftPanel) ...[
                SizedBox(
                  width: leftWidth,
                  child: LayoutBuilder(
                    builder: (context, colConstraints) {
                      final double h = colConstraints.maxHeight;
                      final double oppH = _showLocalFeed
                          ? (h - 12) * _leftVideoSplitFrac
                          : h;
                      final double locH = _showOpponentFeed
                          ? (h - 12) * (1.0 - _leftVideoSplitFrac)
                          : h;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_showOpponentFeed)
                            SizedBox(
                              height: max(80.0, oppH),
                              child: _buildVideoFeed(
                                label: 'Opponent · ${_transport.badgeLabel}',
                                activeColor: _transport.mode == TransportMode.p2pDirect
                                    ? Colors.greenAccent
                                    : _transport.mode == TransportMode.livekitCloud
                                        ? const Color(0xFF06B6D4)
                                        : Colors.white,
                                cameraActive: _transport.hasRemoteVideo,
                                videoWidget: _transport.buildRemoteVideoView(),
                                isMuted: _opponentMuted,
                              ),
                            ),
                          if (_showOpponentFeed && _showLocalFeed)
                            GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              onVerticalDragUpdate: (d) {
                                setState(() {
                                  _leftVideoSplitFrac =
                                      (_leftVideoSplitFrac + d.delta.dy / max(1.0, h))
                                          .clamp(0.25, 0.75);
                                });
                              },
                              child: SizedBox(
                                height: 12,
                                child: Center(
                                  child: Container(
                                    width: 44,
                                    height: 4,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF475569),
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (_showLocalFeed)
                            Expanded(
                              child: SizedBox(
                                height: max(80.0, locH),
                                child: _buildVideoFeed(
                                  label: 'Local Feed',
                                  activeColor: const Color(0xFF06B6D4),
                                  cameraActive: _cameraOn && _transport.hasLocalVideo,
                                  videoWidget: _transport.buildLocalVideoView(),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
                // Left vertical resize drag handle
                GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragUpdate: (d) {
                    setState(() {
                      _leftColFrac =
                          (_leftColFrac + d.delta.dx / max(1.0, totalWidth))
                              .clamp(0.18, 0.36);
                    });
                  },
                  child: SizedBox(
                    width: 12,
                    child: Center(
                      child: Container(
                        width: 4,
                        height: 44,
                        decoration: BoxDecoration(
                          color: const Color(0xFF475569),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                ),
              ],

              // CENTER COLUMN: Huge Lichess Chessboard + Clocks + Captured Pieces + Controls
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: Colors.green.shade400.withValues(alpha: 0.7),
                      width: 1.4,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildPlayerProfileRow(
                        name: 'Opponent (${_isUserWhite ? "BLACK" : "WHITE"})',
                        playerSide: _mySide.opposite,
                        timer: _isUserWhite ? _displayBlackTime : _displayWhiteTime,
                        isActive: !_isUserTurn && _isClockRunning,
                        color: Colors.purpleAccent,
                        middleWidget: _buildRoomCodePill(),
                      ),
                      const SizedBox(height: 6),
                      _buildStatusStrip(),
                      const SizedBox(height: 8),
                      Expanded(child: _buildLichessBoard()),
                      const SizedBox(height: 8),
                      _buildPlayerProfileRow(
                        name: 'You (${_isUserWhite ? "WHITE" : "BLACK"})',
                        playerSide: _mySide,
                        timer: _isUserWhite ? _displayWhiteTime : _displayBlackTime,
                        isActive: _isUserTurn && _isClockRunning,
                        color: const Color(0xFF06B6D4),
                        middleWidget: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildDesktopActionChip(
                              icon: Icons.flag,
                              label: 'Resign',
                              color: Colors.redAccent,
                              onTap: _isGameOver ? null : _resign,
                            ),
                            const SizedBox(width: 6),
                            _buildDesktopActionChip(
                              icon: Icons.handshake,
                              label: 'Draw',
                              color: Colors.amber,
                              onTap: _isGameOver ? null : _offerDraw,
                            ),
                            const SizedBox(width: 6),
                            _buildDesktopActionChip(
                              icon: Icons.flip,
                              label: 'Flip',
                              color: Colors.lightBlueAccent,
                              onTap: () => setState(() {
                                _boardOrientation = _boardOrientation.opposite;
                              }),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Right vertical resize drag handle
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragUpdate: (d) {
                  setState(() {
                    _rightColFrac =
                        (_rightColFrac - d.delta.dx / max(1.0, totalWidth))
                            .clamp(0.18, 0.36);
                  });
                },
                child: SizedBox(
                  width: 12,
                  child: Center(
                    child: Container(
                      width: 4,
                      height: 44,
                      decoration: BoxDecoration(
                        color: const Color(0xFF475569),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
              ),

              // RIGHT COLUMN: Move History + Live Inline Lobby Chat + Media Toolbar
              SizedBox(
                width: rightWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: _showChat ? 4 : 10,
                      child: _buildDesktopMoveHistoryPanel(),
                    ),
                    if (_showChat) ...[
                      const SizedBox(height: 10),
                      Expanded(flex: 6, child: _buildDesktopChatPanel()),
                    ],
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFF334155)),
                      ),
                      child: _buildMediaControlBar(compact: true),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopActionChip({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback? onTap,
  }) {
    final disabled = onTap == null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: disabled
              ? Colors.white.withValues(alpha: 0.04)
              : color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: disabled ? Colors.white12 : color.withValues(alpha: 0.6),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: disabled ? Colors.white24 : color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: disabled ? Colors.white24 : Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Vertical Portrait / Mobile layout with drag-to-resize sliders.
  Widget _buildPortraitArena(double totalWidth, double totalHeight) {
    final bool isPortrait = totalHeight >= totalWidth;
    final double netHeight = max(0.0, totalHeight - 72 - 24);

    if (_opponentHeight == null ||
        _lastNetHeight != netHeight ||
        _lastTotalWidth != totalWidth) {
      _opponentHeight = netHeight * 0.22;
      _bottomHeight = netHeight * 0.24;
      _userVideoWidth = totalWidth * 0.45;
      _lastNetHeight = netHeight;
      _lastTotalWidth = totalWidth;
    }

    _opponentHeight = _opponentHeight!.clamp(0.0, netHeight);
    _bottomHeight = _bottomHeight!.clamp(0.0, netHeight);
    _userVideoWidth = _userVideoWidth!.clamp(0.0, totalWidth);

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

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. OPPONENT VIDEO FEED
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              curve: Curves.fastOutSlowIn,
              height: currentOpponentHeight,
              clipBehavior: Clip.hardEdge,
              decoration: const BoxDecoration(),
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 220),
                opacity: _showOpponentFeed ? 1.0 : 0.0,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12.0),
                  child: _buildVideoFeed(
                    label: 'Opponent · ${_transport.badgeLabel}',
                    activeColor: _transport.mode == TransportMode.p2pDirect
                        ? Colors.greenAccent
                        : _transport.mode == TransportMode.livekitCloud
                            ? const Color(0xFF06B6D4)
                            : Colors.white,
                    cameraActive: _transport.hasRemoteVideo,
                    height: currentOpponentHeight,
                    width: totalWidth - 24,
                    videoWidget: _transport.buildRemoteVideoView(),
                    isMuted: _opponentMuted,
                  ),
                ),
              ),
            ),

            // HORIZONTAL SLIDER 1
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              height: _showOpponentFeed ? 12.0 : 0.0,
              clipBehavior: Clip.hardEdge,
              decoration: const BoxDecoration(),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragUpdate: (details) {
                  setState(() {
                    final newH = _opponentHeight! + details.delta.dy;
                    final rem = netHeight -
                        newH -
                        ((_showLocalFeed || _showChat) ? _bottomHeight! : 0.0);
                    if (newH > 60 && rem > 190) {
                      _opponentHeight = newH;
                    }
                  });
                },
                child: Center(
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

            // 2. LICHESS CHESSBOARD CARD
            Expanded(
              child: Container(
                margin: EdgeInsets.symmetric(
                  horizontal: _showChessButtons ? 12.0 : 4.0,
                ),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.green.shade400, width: 1.5),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildPlayerProfileRow(
                      name: 'Opponent (${_isUserWhite ? "BLACK" : "WHITE"})',
                      playerSide: _mySide.opposite,
                      timer: _isUserWhite ? _displayBlackTime : _displayWhiteTime,
                      isActive: !_isUserTurn && _isClockRunning,
                      color: Colors.purple,
                      middleWidget: _buildRoomCodePill(),
                    ),
                    const SizedBox(height: 3),
                    _buildStatusStrip(),
                    const SizedBox(height: 4),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, chessBoxConstraints) {
                          final bool isCompact = chessBoxConstraints.maxHeight < 280;
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: _buildLichessBoard()),
                              if (_engine.history.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                _buildCompactMoveRibbon(),
                              ],
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeInOut,
                                height: _showChessButtons
                                    ? (isCompact ? 50.0 : 68.0)
                                    : 0.0,
                                clipBehavior: Clip.hardEdge,
                                decoration: const BoxDecoration(),
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      minWidth: chessBoxConstraints.maxWidth,
                                    ),
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        BubbleButton(
                                          icon: Icons.flag,
                                          label: 'Resign',
                                          color: Colors.red,
                                          onTap: _resign,
                                          compact: isCompact,
                                        ),
                                        SizedBox(width: isCompact ? 14 : 20),
                                        BubbleButton(
                                          icon: Icons.handshake,
                                          label: 'Draw',
                                          color: Colors.amber,
                                          onTap: _offerDraw,
                                          compact: isCompact,
                                        ),
                                        SizedBox(width: isCompact ? 14 : 20),
                                        BubbleButton(
                                          icon: Icons.flip,
                                          label: 'Flip',
                                          color: Colors.blue,
                                          onTap: () => setState(() {
                                            _boardOrientation =
                                                _boardOrientation.opposite;
                                          }),
                                          compact: isCompact,
                                        ),
                                        if (_engine.history.isNotEmpty) ...[
                                          SizedBox(width: isCompact ? 14 : 20),
                                          BubbleButton(
                                            icon: Icons.copy_all,
                                            label: 'PGN',
                                            color: const Color(0xFF06B6D4),
                                            onTap: _copyPgn,
                                            compact: isCompact,
                                          ),
                                        ],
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
                    const SizedBox(height: 4),
                    _buildPlayerProfileRow(
                      name: 'You (${_isUserWhite ? "WHITE" : "BLACK"})',
                      playerSide: _mySide,
                      timer: _isUserWhite ? _displayWhiteTime : _displayBlackTime,
                      isActive: _isUserTurn && _isClockRunning,
                      color: const Color(0xFF06B6D4),
                      middleWidget: BubbleButton(
                        icon: Icons.keyboard_arrow_down,
                        label: _showChessButtons ? 'Hide' : 'Show',
                        color: const Color(0xFF64748B),
                        onTap: () =>
                            setState(() => _showChessButtons = !_showChessButtons),
                        compact: true,
                        rotateTurns: _showChessButtons ? 0.0 : 0.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // HORIZONTAL SLIDER 2
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              height: (_showLocalFeed || _showChat) ? 12.0 : 0.0,
              clipBehavior: Clip.hardEdge,
              decoration: const BoxDecoration(),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragUpdate: (details) {
                  setState(() {
                    final newBottom = _bottomHeight! - details.delta.dy;
                    final rem = netHeight -
                        (_showOpponentFeed ? _opponentHeight! : 0.0) -
                        newBottom;
                    if (newBottom > 60 && rem > 190) {
                      _bottomHeight = newBottom;
                    }
                  });
                },
                child: Center(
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

            // 3. BOTTOM SECTION: Local Video + Mini Lobby Chat
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              curve: Curves.fastOutSlowIn,
              height: currentBottomHeight,
              clipBehavior: Clip.hardEdge,
              decoration: const BoxDecoration(),
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 220),
                opacity: (_showLocalFeed || _showChat) ? 1.0 : 0.0,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12.0),
                  child: Row(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 300),
                        width: _showLocalFeed
                            ? (_showChat ? _userVideoWidth! : (totalWidth - 24))
                            : 0.0,
                        height: currentBottomHeight,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 220),
                          opacity: _showLocalFeed ? 1.0 : 0.0,
                          child: _buildVideoFeed(
                            label: 'Local Feed',
                            activeColor: const Color(0xFF06B6D4),
                            cameraActive: _cameraOn && _transport.hasLocalVideo,
                            height: currentBottomHeight,
                            width: _showChat ? _userVideoWidth! : (totalWidth - 24),
                            videoWidget: _transport.buildLocalVideoView(),
                          ),
                        ),
                      ),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 300),
                        width: (_showLocalFeed && _showChat) ? 12.0 : 0.0,
                        height: currentBottomHeight,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onHorizontalDragUpdate: (details) {
                            setState(() {
                              final newW = _userVideoWidth! + details.delta.dx;
                              if (newW > 60 && totalWidth - newW > 110) {
                                _userVideoWidth = newW;
                              }
                            });
                          },
                          child: Center(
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
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 300),
                        width: _showChat
                            ? (_showLocalFeed
                                ? max(0.0, totalWidth - 24 - _userVideoWidth! - 12)
                                : (totalWidth - 24))
                            : 0.0,
                        height: currentBottomHeight,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 220),
                          opacity: _showChat ? 1.0 : 0.0,
                          child: Container(
                            decoration: BoxDecoration(
                              color: const Color(0xFF1E293B),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: Colors.purple.shade400,
                                width: 1.4,
                              ),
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
                                            'Lobby Chat',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                              color: Colors.white70,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              widget.roomId,
                                              textAlign: TextAlign.right,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 9,
                                                color: Colors.white30,
                                                fontFamily: 'monospace',
                                              ),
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
                                                      color: isSelf
                                                          ? const Color(0xFF06B6D4)
                                                          : Colors.purpleAccent,
                                                    ),
                                                  ),
                                                  TextSpan(
                                                    text: msg['msg'] ?? '',
                                                    style: const TextStyle(
                                                      fontSize: 10,
                                                      color: Colors.white70,
                                                    ),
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
              child: _buildMediaControlBar(),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isConnecting) {
      return const Scaffold(
        backgroundColor: Color(0xFF0F172A),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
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

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final double totalWidth = constraints.maxWidth;
            final double totalHeight = constraints.maxHeight;
            final bool isWideLandscape =
                totalWidth >= 900 && totalWidth > totalHeight;

            return Stack(
              children: [
                if (isWideLandscape)
                  _buildWideLandscapeArena(totalWidth, totalHeight)
                else
                  _buildPortraitArena(min(totalWidth, 680.0), totalHeight),

                // CUSTOM POPOVER MENU OVERLAY
                if (_showPopover) ...[
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => setState(() => _showPopover = false),
                      child: Container(color: Colors.transparent),
                    ),
                  ),
                  Positioned(
                    bottom: isWideLandscape ? 72 : 66,
                    right: isWideLandscape
                        ? 20
                        : max(16.0, (totalWidth - min(totalWidth, 680.0)) / 2 + 16),
                    child: Material(
                      color: Colors.transparent,
                      child: CustomPaint(
                        painter: SpeechBubblePainter(
                          color: const Color(0xFF1E293B),
                          borderColor: const Color(0xFF334155),
                          arrowX: 185,
                          arrowWidth: 16,
                          arrowHeight: 10,
                          borderRadius: 12,
                        ),
                        child: Container(
                          width: 224,
                          padding: const EdgeInsets.only(top: 8, bottom: 18),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _buildPopoverItem(
                                icon: _showOpponentFeed
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                                name: 'Opponent Video',
                                isActive: _showOpponentFeed,
                                onTap: () => setState(
                                    () => _showOpponentFeed = !_showOpponentFeed),
                              ),
                              const Divider(height: 1, color: Colors.white10),
                              _buildPopoverItem(
                                icon: _opponentMuted
                                    ? Icons.volume_off
                                    : Icons.volume_up,
                                name: 'Mute Opponent',
                                isActive: _opponentMuted,
                                onTap: _toggleOpponentMute,
                              ),
                              const Divider(height: 1, color: Colors.white10),
                              _buildPopoverItem(
                                icon: _showLocalFeed
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                                name: 'Local Video',
                                isActive: _showLocalFeed,
                                onTap: () => setState(
                                    () => _showLocalFeed = !_showLocalFeed),
                              ),
                              const Divider(height: 1, color: Colors.white10),
                              _buildPopoverItem(
                                icon: _showChat
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                                name: 'Lobby Chat',
                                isActive: _showChat,
                                onTap: () =>
                                    setState(() => _showChat = !_showChat),
                              ),
                              const Divider(height: 1, color: Colors.white10),
                              _buildPopoverItem(
                                icon: Icons.palette_outlined,
                                name: 'Board & Piece Style',
                                isActive: true,
                                onTap: () {
                                  setState(() => _showPopover = false);
                                  _openBoardThemeSheet();
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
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
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 11.0),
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
              const Icon(Icons.check, size: 14, color: Colors.greenAccent),
          ],
        ),
      ),
    );
  }

  Widget _buildToolbarButton({
    required IconData icon,
    required Color activeColor,
    required VoidCallback onTap,
    double size = 48,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: activeColor.withValues(alpha: 0.2),
          shape: BoxShape.circle,
          border: Border.all(color: activeColor, width: 1.5),
          boxShadow: [
            BoxShadow(
              color: activeColor.withValues(alpha: 0.12),
              blurRadius: 8,
            ),
          ],
        ),
        child: Icon(icon, size: size * 0.45, color: Colors.white),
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
                        'Lobby Conversation',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      ),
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
                                    color: isSelf
                                        ? const Color(0xFF06B6D4)
                                        : Colors.purpleAccent,
                                  ),
                                ),
                                TextSpan(
                                  text: msg['msg'] ?? '',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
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
                            onSubmitted: (_) {
                              if (_chatInputController.text.trim().isNotEmpty) {
                                _sendChatMessage();
                                modalState(() {});
                              }
                            },
                            decoration: const InputDecoration(
                              hintText: 'Send a message to opponent...',
                              border: OutlineInputBorder(),
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () {
                            if (_chatInputController.text.trim().isNotEmpty) {
                              _sendChatMessage();
                              modalState(() {});
                            }
                          },
                          child: const Icon(Icons.send),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
