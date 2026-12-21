import 'dart:async';
import 'dart:math';
import 'package:chessground/chessground.dart' as cg;
import 'package:dartchess/dartchess.dart' as dc;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/auth_service.dart';
import '../services/board_preferences.dart';
import '../services/chess_ai_engine.dart';
import '../services/chess_game_engine.dart';
import '../services/match_transport.dart';
import '../widgets/app_toast.dart';
import '../widgets/board_theme_sheet.dart';
import '../widgets/bot_emoji_feed.dart';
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
  final bool openReviewMode;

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
    this.openReviewMode = false,
  });
}

class SessionScreen extends StatefulWidget {
  final bool isHost;
  final String roomId;
  final String? sessionName;
  final bool livekitAvailable;
  final bool forceP2P;
  final int livekitMaxSeconds;
  final String playerColor;
  final int gameMinutes;
  final int incrementSeconds;
  final bool startMuted;
  final bool startCameraOff;
  final bool startChatOff;
  final BotProfile? botProfile;
  final BotAssistMode botAssistMode;
  @visibleForTesting
  final SessionPreviewConfig? previewConfig;

  const SessionScreen({
    super.key,
    required this.isHost,
    required this.roomId,
    this.sessionName,
    this.livekitAvailable = false,
    this.forceP2P = false,
    this.livekitMaxSeconds = 600,
    required this.playerColor,
    this.gameMinutes = 10,
    this.incrementSeconds = 0,
    this.startMuted = false,
    this.startCameraOff = false,
    this.startChatOff = false,
    this.botProfile,
    this.botAssistMode = BotAssistMode.oneStar,
    this.previewConfig,
  });

  @override
  State<SessionScreen> createState() => _SessionScreenState();
}

class _SessionScreenState extends State<SessionScreen> {
  // Authoritative Lichess dartchess engine + Chessground controller + Local AI Coach/Reviewer
  final ChessGameEngine _engine = ChessGameEngine();
  final ChessAiEngine _aiEngine = ChessAiEngine();
  final Random _rng = Random();
  late final cg.ChessboardController _boardController;
  BoardPreferences _boardPrefs = const BoardPreferences();

  // Immutable match side for this player (swaps on accepted Rematch or next challenger)
  late dc.Side _mySide;
  late dc.Side _boardOrientation;
  late bool _isRoomHost;
  bool _pendingResetForNextChallenger = false;
  String? _pendingHostColor;

  // Optional past ply inspection (null == live position)
  int? _viewingPly;

  bool _isGameOver = false;
  String _gameResult = '*';
  String _gameStatusMessage = 'Waiting for opponent to join...';
  bool _pointsAwardedForCurrentGame = false;

  // Metrics panel values (from user mockup!)
  int _dailyPoints = 0;
  int _winsVsOpponent = 0;
  int _lossesVsOpponent = 0;
  int _drawsVsOpponent = 0;

  // Hybrid Direct P2P (24h) -> LiveKit Cloud Relay (10m cap) transport (null in Bot mode)
  MatchTransport? _transport;

  // Pause-on-disconnect elapsed timer
  int _pausedSeconds = 0;
  Timer? _pauseElapsedTimer;

  // Bot & Coach state
  bool get _isBotMode => widget.botProfile != null;
  bool _botThinking = false;
  int _lastEvalWhiteCp = 0;
  int? _lastMateWhite;
  String? _botLatestComment;
  TacticalAlert? _activeAlert;
  Timer? _alertDismissTimer;
  dc.Move? _hintMove;
  EngineCancelToken? _botCancel;

  // Post-Match Lichess-style Engine Review & Live MultiPV Analysis
  bool _reviewMode = false;
  bool _reviewComputing = false;
  int _reviewDonePlies = 0;
  int _reviewTotalPlies = 0;
  GameReviewSummary? _reviewSummary;
  List<EngineLine> _liveAnalysisLines = const [];
  bool _analyzingPosition = false;
  EngineCancelToken? _analysisCancel;
  EngineCancelToken? _reviewCancel;

  // Panel visibilities & Popover
  bool _showOpponentFeed = true;
  bool _showLocalFeed = true;
  bool _showPopover = false;
  int _unreadChatCount = 0;
  bool _chatSheetOpen = false;

  // Millisecond clocks + wall-clock monotonic turn-start timestamp
  late int _whiteMs;
  late int _blackMs;
  int? _turnStartedAtMs;
  Timer? _chessClockTimer;
  bool _timeoutBroadcasted = false;

  // Live direct chat messages
  final List<Map<String, String>> _messages = [];
  final TextEditingController _chatInputController = TextEditingController();
  final ScrollController _moveListScroll = ScrollController();

  bool get _hasClock => widget.gameMinutes > 0 || widget.incrementSeconds > 0;
  int get _initialClockMs => widget.gameMinutes > 0
      ? widget.gameMinutes * 60 * 1000
      : widget.incrementSeconds * 1000;
  bool get _isUserWhite => _mySide == dc.Side.white;
  bool get _isWhiteTurn => _engine.turn == dc.Side.white;
  bool get _isUserTurn => _engine.turn == _mySide;
  bool get _isViewingPast => _viewingPly != null && _viewingPly! < _engine.ply;
  int get _activePly => _viewingPly ?? _engine.ply;

  bool get _opponentConnected =>
      _isBotMode ? true : (_transport?.opponentConnected ?? false);
  bool get _opponentPaused =>
      !_isBotMode && (_transport?.opponentTemporarilyDisconnected ?? false);
  bool get _isConnecting => _isBotMode ? false : !(_transport?.isReady ?? false);
  String? get _connectionError => _isBotMode ? null : _transport?.fatalError;

  bool get _micMuted => _transport?.micMuted ?? true;
  bool get _cameraOn => _transport?.cameraOn ?? false;
  bool get _opponentMuted => _transport?.opponentAudioMuted ?? false;

  int get _viewerCount => _isBotMode ? 0 : (_transport?.spectatorCount ?? 0);

  int get _botAdvantageCp {
    final botSide = _mySide.opposite;
    return botSide == dc.Side.white ? _lastEvalWhiteCp : -_lastEvalWhiteCp;
  }

  bool get _isClockRunning =>
      _hasClock &&
      !_isGameOver &&
      !_isConnecting &&
      _opponentConnected &&
      !_opponentPaused &&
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

  String get _displayTitle {
    if (_isBotMode) {
      return '${widget.botProfile!.name} (${widget.botProfile!.rating})';
    }
    final name = widget.sessionName?.trim() ?? '';
    return name.isNotEmpty ? name : widget.roomId;
  }

  @override
  void initState() {
    super.initState();
    _mySide = widget.playerColor.toLowerCase() == 'white'
        ? dc.Side.white
        : dc.Side.black;
    _boardOrientation = _mySide;
    _isRoomHost = widget.isHost;

    final initialMs = _initialClockMs;
    _whiteMs = initialMs;
    _blackMs = initialMs;

    if (!_isBotMode) {
      _transport = MatchTransport(
        roomId: widget.roomId,
        isHost: widget.isHost,
        livekitAvailable: widget.livekitAvailable,
        forceP2P: widget.forceP2P,
        livekitMaxSeconds: widget.livekitMaxSeconds,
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
        onOpponentPaused: (reason) {
          if (!mounted) return;
          _freezeClocks();
          _startPauseCounter();
          setState(() {
            _refreshStatusMessage();
            _syncBoardController(animate: false, resetPremove: true);
          });
          _showActionNotification('Game paused — $reason');
        },
        onOpponentResumed: () {
          if (!mounted) return;
          _stopPauseCounter();
          if (_engine.ply >= 1 && !_isGameOver) {
            _turnStartedAtMs = DateTime.now().millisecondsSinceEpoch;
          }
          setState(() {
            _refreshStatusMessage();
            _syncBoardController(animate: false);
          });
        },
        onOpponentLeft: () {
          if (!mounted) return;
          _freezeClocks();
          _stopPauseCounter();
          setState(() {
            _refreshStatusMessage();
            _syncBoardController(animate: false, resetPremove: true);
          });
          _showErrorSnackBar('Opponent left the match.');
        },
        onLiveKitExpired: () {
          if (!mounted) return;
          _freezeClocks();
          _startPauseCounter();
          setState(() {
            _refreshStatusMessage();
          });
          _showActionNotification(
            '10-minute LiveKit Relay finished — retrying free 24h Direct P2P!',
          );
        },
        onPromotedToHost: (newColor) {
          if (!mounted) return;
          _freezeClocks();
          _stopPauseCounter();
          setState(() {
            _isRoomHost = true;
            _pendingHostColor = newColor;
            if (_engine.ply >= 1 && !_isGameOver) {
              _isGameOver = true;
              _gameResult = _isUserWhite ? '1-0' : '0-1';
              _gameStatusMessage =
                  'Opponent left — You win! Now hosting for next challenger...';
              _recordMatchOutcome(userWon: true);
              _pendingResetForNextChallenger = true;
            } else {
              _pendingResetForNextChallenger = false;
              if (newColor != null) {
                _mySide = newColor.toLowerCase() == 'white'
                    ? dc.Side.white
                    : dc.Side.black;
                _boardOrientation = _mySide;
              }
              _resetForRematch(swapColors: false);
            }
            _syncBoardController(animate: false, resetPremove: true);
          });
          _showActionNotification(
            'Opponent left — you are now Host! Your table is open on Find Session.',
          );
        },
        onDisconnectTimeout: () {
          if (!mounted) return;
          _freezeClocks();
          _stopPauseCounter();
          setState(() {
            _isGameOver = true;
            if (_engine.ply >= 2) {
              _gameResult = _isUserWhite ? '1-0' : '0-1';
              _gameStatusMessage =
                  'Opponent timed out disconnecting (50s) — You win!';
              _recordMatchOutcome(userWon: true);
            } else {
              _gameResult = '*';
              _gameStatusMessage =
                  'Opponent disconnected and did not return within 50s.';
            }
            _syncBoardController(animate: false, resetPremove: true);
          });
          _showErrorSnackBar(
            'Opponent did not reconnect within 50s. Connection closed.',
          );
        },
        onSpectatorCountChanged: (count) {
          if (!mounted) return;
          setState(() {});
        },
        onSpectatorSyncRequested: () {
          if (!mounted) return;
          _publishSpectatorSnapshot(force: true);
        },
        onPeerReady: _onPeerReady,
      );
    }

    final preview = widget.previewConfig;
    if (preview != null) {
      if (_transport != null) {
        _transport!.isReady = true;
        _transport!.mode = preview.mode;
        _transport!.opponentConnected = preview.opponentConnected;
        _transport!.opponentEverJoined = preview.opponentConnected;
      }
      _showPopover = preview.showPopover;
      _reviewMode = preview.openReviewMode;
      _boardPrefs = BoardPreferences(
        theme: preview.boardTheme ?? ArenaBoardTheme.brown,
        pieceSet: preview.pieceSet ?? cg.PieceSet.cburnett,
      );
      if (preview.whiteSeconds != null) _whiteMs = preview.whiteSeconds! * 1000;
      if (preview.blackSeconds != null) _blackMs = preview.blackSeconds! * 1000;
      if (preview.messages.isNotEmpty) _messages.addAll(preview.messages);
      if (preview.initialPgn != null && preview.initialPgn!.isNotEmpty) {
        _engine.loadFromSanString(preview.initialPgn!);
        _lastEvalWhiteCp = _aiEngine.evaluateWhiteCp(_engine.position);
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
    unawaited(_loadInitialPrefsAndMetrics());
    if (_transport != null) {
      unawaited(_transport!.start());
    } else if (_isBotMode) {
      if (widget.botAssistMode.allowMessages) {
        _botLatestComment = 'Ready when you are! Good luck!';
      }
      if (!_isUserTurn) {
        unawaited(_triggerBotTurn());
      }
    }

    _chessClockTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!mounted || !_isClockRunning) return;
      final wMs = _liveWhiteMs;
      final bMs = _liveBlackMs;
      setState(() {
        if (_isWhiteTurn && wMs <= 0) {
          _whiteMs = 0;
          _declareTimeout('white', broadcast: !_isBotMode);
        } else if (!_isWhiteTurn && bMs <= 0) {
          _blackMs = 0;
          _declareTimeout('black', broadcast: !_isBotMode);
        }
      });
    });
  }

  Future<void> _loadInitialPrefsAndMetrics() async {
    final loaded = await BoardPreferences.load();
    final daily = await DailyPointsStore.loadToday();
    if (!mounted) return;
    setState(() {
      _boardPrefs = loaded;
      _dailyPoints = daily.points;
    });
  }

  void _startPauseCounter() {
    _pauseElapsedTimer?.cancel();
    _pausedSeconds = 0;
    _pauseElapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _pausedSeconds++);
    });
  }

  void _stopPauseCounter() {
    _pauseElapsedTimer?.cancel();
    _pauseElapsedTimer = null;
    _pausedSeconds = 0;
  }

  Set<cg.Shape> _buildBoardShapes() {
    final shapes = <cg.Shape>{};

    // Coach Hint arrow (1★ Guided Mode only)
    if (_hintMove is dc.NormalMove &&
        (!_isBotMode || widget.botAssistMode.allowHints) &&
        !_isViewingPast &&
        !_isGameOver) {
      final m = _hintMove as dc.NormalMove;
      shapes.add(
        cg.Arrow(
          color: const Color(0xCC22C55E),
          orig: m.from,
          dest: m.to,
          scale: 1.0,
        ),
      );
    }

    // Active tactical alert highlight arrow (1★ Guided Mode only)
    if (_activeAlert?.highlightMove is dc.NormalMove &&
        (!_isBotMode || widget.botAssistMode.allowMessages) &&
        _boardPrefs.showBestMoveArrows &&
        !_reviewMode) {
      final m = _activeAlert!.highlightMove as dc.NormalMove;
      shapes.add(
        cg.Arrow(
          color: _activeAlert!.color.withValues(alpha: 0.72),
          orig: m.from,
          dest: m.to,
          scale: 0.92,
        ),
      );
    }

    // Engine Review arrows: Green = Engine Best Move, Red/Orange = Mistake/Blunder played
    if (_reviewMode && _boardPrefs.showBestMoveArrows) {
      final entry = _reviewSummary?.entryForPly(_activePly);
      if (entry != null &&
          entry.bestMove is dc.NormalMove &&
          entry.bestMove!.uci != entry.playedMove.uci &&
          (entry.classification == MoveClassification.inaccuracy ||
              entry.classification == MoveClassification.mistake ||
              entry.classification == MoveClassification.blunder)) {
        final played = entry.playedMove as dc.NormalMove;
        shapes.add(
          cg.Arrow(
            color: entry.classification.color.withValues(alpha: 0.72),
            orig: played.from,
            dest: played.to,
            scale: 0.85,
          ),
        );
      }
      // Show top MultiPV best move for current position
      if (_liveAnalysisLines.isNotEmpty &&
          _liveAnalysisLines.first.firstMove is dc.NormalMove) {
        final best = _liveAnalysisLines.first.firstMove as dc.NormalMove;
        shapes.add(
          cg.Arrow(
            color: const Color(0xCC22C55E),
            orig: best.from,
            dest: best.to,
            scale: 1.0,
          ),
        );
      } else if (entry?.bestMove is dc.NormalMove) {
        final best = entry!.bestMove as dc.NormalMove;
        shapes.add(
          cg.Arrow(
            color: const Color(0xCC22C55E),
            orig: best.from,
            dest: best.to,
            scale: 1.0,
          ),
        );
      }
    }

    return shapes;
  }

  cg.GameData _buildGameData() {
    final bool inspecting = _isViewingPast;
    final dc.Position pos =
        inspecting ? _engine.positionAtPly(_viewingPly!) : _engine.position;
    final dc.Move? shownLast =
        inspecting ? _engine.moveAtPly(_viewingPly!) : _engine.lastMove;

    final cg.PlayerSide allowedSide =
        (!_opponentConnected || _opponentPaused || _isGameOver || inspecting || _botThinking)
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
    _stopPauseCounter();
    if (_pendingResetForNextChallenger) {
      _pendingResetForNextChallenger = false;
      _winsVsOpponent = 0;
      _lossesVsOpponent = 0;
      _drawsVsOpponent = 0;
      _messages.clear();
      if (_pendingHostColor != null) {
        _mySide = _pendingHostColor!.toLowerCase() == 'white'
            ? dc.Side.white
            : dc.Side.black;
        _boardOrientation = _mySide;
        _pendingHostColor = null;
      }
      setState(() {
        _resetForRematch(swapColors: false);
      });
      _showActionNotification('New challenger connected! Match starting.');
      return;
    }
    if (_engine.ply >= 1 && !_isGameOver && _turnStartedAtMs == null) {
      _turnStartedAtMs = DateTime.now().millisecondsSinceEpoch;
    }
    setState(() {
      _refreshStatusMessage();
      _syncBoardController(animate: false);
    });
    unawaited(_sendDataPacket({
      'type': 'sync_request',
      'ply': _engine.ply,
    }));
  }

  Future<void> _reopenAsHostForNextOpponent() async {
    if (_transport == null) return;
    final ok = await _transport!.reopenAsHost();
    if (!mounted) return;
    if (ok) {
      _showActionNotification(
        'Table re-opened as Host! Waiting for the next challenger...',
      );
    } else {
      _showErrorSnackBar('Room expired — please host a new session from Home.');
    }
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

  void _recordMatchOutcome({required bool? userWon}) {
    if (_pointsAwardedForCurrentGame) return;
    _pointsAwardedForCurrentGame = true;
    int deltaPts;
    if (userWon == true) {
      _winsVsOpponent++;
      deltaPts = _isBotMode ? 12 : 15;
    } else if (userWon == false) {
      _lossesVsOpponent++;
      deltaPts = 3;
    } else {
      _drawsVsOpponent++;
      deltaPts = 7;
    }
    unawaited(
      DailyPointsStore.addPoints(deltaPts, isWin: userWon == true).then((res) {
        if (!mounted) return;
        setState(() => _dailyPoints = res.points);
      }),
    );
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
    _recordMatchOutcome(userWon: !userLost);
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
        final whiteWon = _engine.turn == dc.Side.black;
        _gameResult = whiteWon ? '1-0' : '0-1';
        _recordMatchOutcome(userWon: whiteWon == _isUserWhite);
      } else {
        _gameResult = '1/2-1/2';
        _recordMatchOutcome(userWon: null);
      }
      _gameStatusMessage = _engine.gameOverMessage ?? 'Game Over';
      return;
    }

    if (_opponentPaused) {
      _gameStatusMessage =
          _transport?.pauseReason ?? 'Game paused — reconnecting...';
      return;
    }

    if (!_opponentConnected) {
      _gameStatusMessage = (_transport?.opponentEverJoined ?? false)
          ? 'Opponent left — waiting...'
          : 'Waiting for opponent to join...';
      return;
    }

    if (_isViewingPast) {
      _gameStatusMessage = 'Reviewing move $_viewingPly / ${_engine.ply}';
      return;
    }

    if (_botThinking) {
      _gameStatusMessage = '${widget.botProfile!.name} is thinking...';
      return;
    }

    final turnColor = _isWhiteTurn ? 'White' : 'Black';
    final checkSuffix = _engine.isCheck ? ' · Check!' : '';
    _gameStatusMessage = _isUserTurn
        ? 'Your turn ($turnColor)$checkSuffix'
        : "${_isBotMode ? widget.botProfile!.name : 'Opponent'}'s turn ($turnColor)$checkSuffix";
  }

  void _showTacticalPopup(TacticalAlert alert) {
    if (_isBotMode && !widget.botAssistMode.allowMessages) return;
    if (!_boardPrefs.showTacticalPopups && alert.emoji != '💡') return;
    _alertDismissTimer?.cancel();
    setState(() {
      _activeAlert = alert;
      if (_isBotMode) {
        _botLatestComment = '${alert.emoji} ${alert.message}';
      }
    });
    _alertDismissTimer = Timer(const Duration(seconds: 7), () {
      if (mounted) {
        setState(() => _activeAlert = null);
      }
    });
  }

  void _publishSpectatorSnapshot({bool force = false}) {
    if (_isBotMode || _transport == null) return;
    _transport!.publishSpectatorState({
      'ply': _engine.ply,
      'fen': _engine.fen,
      'uci_history': _engine.uciHistory,
      'white_ms': _liveWhiteMs,
      'black_ms': _liveBlackMs,
      'game_over': _isGameOver,
      'result': _gameResult,
      'status': _gameStatusMessage,
    }, force: force);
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
    _botCancel?.cancel();
    _analysisCancel?.cancel();
    _reviewCancel?.cancel();
    _engine.reset();
    _viewingPly = null;
    _isGameOver = false;
    _pointsAwardedForCurrentGame = false;
    _reviewMode = false;
    _reviewComputing = false;
    _reviewSummary = null;
    _liveAnalysisLines = const [];
    _hintMove = null;
    _activeAlert = null;
    _lastEvalWhiteCp = 0;
    _lastMateWhite = null;
    _gameResult = '*';
    _timeoutBroadcasted = false;
    final initialMs = _initialClockMs;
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
    if (_isBotMode && !_isUserTurn) {
      unawaited(_triggerBotTurn());
    }
  }

  @override
  void dispose() {
    _botCancel?.cancel();
    _analysisCancel?.cancel();
    _reviewCancel?.cancel();
    _alertDismissTimer?.cancel();
    _pauseElapsedTimer?.cancel();
    if (widget.previewConfig == null && _transport != null) {
      if (_isRoomHost && !_transport!.opponentEverJoined) {
        unawaited(AuthService.leaveRoom(widget.roomId));
      }
      unawaited(_transport!.dispose());
    }
    _chessClockTimer?.cancel();
    _chatInputController.dispose();
    _moveListScroll.dispose();
    _boardController.dispose();
    super.dispose();
  }

  void _onBoardMove(dc.Move move, {bool? viaDragAndDrop}) {
    if (!mounted) return;
    if (_isGameOver ||
        !_opponentConnected ||
        _opponentPaused ||
        _isViewingPast ||
        !_isUserTurn ||
        _botThinking) {
      _syncBoardController(animate: false, resetPremove: true);
      return;
    }
    _executeLocalMove(move);
  }

  void _executeLocalMove(dc.Move move) {
    final dc.Position beforePos = _engine.position;
    final int evalBefore = _lastEvalWhiteCp;
    final bool movingWhite = _engine.turn == dc.Side.white;
    final int prevPly = _engine.ply;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int elapsedMs = (_hasClock && prevPly >= 1 && _turnStartedAtMs != null)
        ? max(0, nowMs - _turnStartedAtMs!)
        : 0;
    final int incMs = widget.incrementSeconds * 1000;

    final record = _engine.playMove(move);
    if (record == null) {
      _syncBoardController(animate: false, resetPremove: true);
      return;
    }

    if (_hasClock) {
      if (movingWhite) {
        _whiteMs = max(0, _whiteMs - elapsedMs) + (prevPly >= 1 ? incMs : 0);
      } else {
        _blackMs = max(0, _blackMs - elapsedMs) + incMs;
      }
      _turnStartedAtMs = _engine.isGameOver ? null : nowMs;
    }

    _viewingPly = null;
    _hintMove = null;
    final int evalAfter = _aiEngine.evaluateWhiteCp(_engine.position);
    _lastEvalWhiteCp = evalAfter;

    setState(() {
      _refreshStatusMessage();
      _syncBoardController(animate: true, resetPremove: true);
    });
    _scrollMoveListToEnd();

    if (_isBotMode) {
      if (widget.botAssistMode.allowMessages) {
        final alert = _aiEngine.detectTacticalAlert(
          beforePos: beforePos,
          afterPos: _engine.position,
          lastMove: move,
          lastSan: record.san,
          uciHistory: _engine.uciHistory,
          humanSide: _mySide,
          evalBeforeWhiteCp: evalBefore,
          evalAfterWhiteCp: evalAfter,
        );
        if (alert != null) _showTacticalPopup(alert);
      }
      if (!_isGameOver) {
        unawaited(_triggerBotTurn());
      }
      return;
    }

    final fromSq = move is dc.NormalMove ? move.from.name : '';
    final toSq = move is dc.NormalMove ? move.to.name : '';
    final promoStr = move is dc.NormalMove && move.promotion != null
        ? move.promotion!.letter
        : '';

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
    // Zero-overhead when 0 spectators; updates ≤3 live watchers instantaneously!
    _publishSpectatorSnapshot();
  }

  Future<void> _triggerBotTurn() async {
    if (!_isBotMode || _isGameOver || _isUserTurn || _botThinking) return;
    _botCancel?.cancel();
    final cancel = EngineCancelToken();
    _botCancel = cancel;

    setState(() {
      _botThinking = true;
      _refreshStatusMessage();
      _syncBoardController(animate: false);
    });

    // Brief natural thinking delay so the emoji feed feels alive
    final startTs = DateTime.now().millisecondsSinceEpoch;
    final beforePos = _engine.position;
    final evalBefore = _lastEvalWhiteCp;

    final result = await _aiEngine.chooseBotMove(
      beforePos,
      widget.botProfile!,
      cancel: cancel,
    );
    if (!mounted || cancel.isCancelled || _isGameOver) return;

    // Realistic human-like bot thinking time:
    //  - Timed match: continuous random delay in [0.5s .. 5.5s] while Bot's clock ticks down!
    //  - Untimed casual match: brisk natural [0.5s .. 1.4s] think
    final int targetDelayMs;
    if (_hasClock) {
      final rawMs = (500 + _rng.nextDouble() * 5000).round();
      final botRemMs =
          _engine.turn == dc.Side.white ? _liveWhiteMs : _liveBlackMs;
      if (botRemMs > 0) {
        final floorMs = botRemMs <= 1500 ? 200 : 450;
        final capMs = max(floorMs, (botRemMs * 0.40).round());
        targetDelayMs = min(rawMs, capMs);
      } else {
        targetDelayMs = rawMs;
      }
    } else {
      targetDelayMs = (500 + _rng.nextDouble() * 900).round();
    }

    int remainingWait =
        targetDelayMs - (DateTime.now().millisecondsSinceEpoch - startTs);
    while (remainingWait > 0 && mounted && !cancel.isCancelled && !_isGameOver) {
      final step = min(120, remainingWait);
      await Future.delayed(Duration(milliseconds: step));
      remainingWait =
          targetDelayMs - (DateTime.now().millisecondsSinceEpoch - startTs);
    }
    if (!mounted || cancel.isCancelled || _isGameOver) return;

    if (result == null) {
      setState(() {
        _botThinking = false;
        _refreshStatusMessage();
        _syncBoardController(animate: false);
      });
      return;
    }

    final movingWhite = _engine.turn == dc.Side.white;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final moveElapsed = (_hasClock && _turnStartedAtMs != null)
        ? max(0, nowMs - _turnStartedAtMs!)
        : 0;
    final incMs = widget.incrementSeconds * 1000;

    final rec = _engine.playMove(result.move);
    if (rec == null) {
      setState(() => _botThinking = false);
      return;
    }

    if (_hasClock) {
      if (movingWhite) {
        _whiteMs = max(0, _whiteMs - moveElapsed) + incMs;
      } else {
        _blackMs = max(0, _blackMs - moveElapsed) + incMs;
      }
      _turnStartedAtMs = _engine.isGameOver ? null : nowMs;
    }

    _lastEvalWhiteCp = result.evalWhiteCp;
    _lastMateWhite =
        result.lines.isNotEmpty ? result.lines.first.mateInWhite : null;

    setState(() {
      _botThinking = false;
      _viewingPly = null;
      _refreshStatusMessage();
      _syncBoardController(animate: true, resetPremove: _isGameOver);
    });
    _scrollMoveListToEnd();

    if (widget.botAssistMode.allowMessages) {
      final alert = _aiEngine.detectTacticalAlert(
        beforePos: beforePos,
        afterPos: _engine.position,
        lastMove: result.move,
        lastSan: rec.san,
        uciHistory: _engine.uciHistory,
        humanSide: _mySide,
        evalBeforeWhiteCp: evalBefore,
        evalAfterWhiteCp: result.evalWhiteCp,
      );
      if (alert != null) {
        _showTacticalPopup(alert);
      } else {
        final mood = BotMood.fromAdvantage(_botAdvantageCp);
        setState(() {
          _botLatestComment = 'Played ${rec.san} · ${mood.label}';
        });
      }
    }

    if (!_isGameOver) {
      _tryExecuteQueuedPremove();
    }
  }

  Future<void> _requestHint() async {
    if (_isBotMode && !widget.botAssistMode.allowHints) return;
    if (_isGameOver || !_isUserTurn || _botThinking) {
      _showActionNotification('Hints are available on your turn!');
      return;
    }
    final hint = await _aiEngine.computeHint(
      _engine.position,
      depth: _boardPrefs.engineDepth.clamp(2, 4),
    );
    if (!mounted || hint == null) return;
    setState(() {
      _hintMove = hint.line.firstMove;
    });
    _showTacticalPopup(hint.alert);
  }

  /// Opens Lichess-style Post-Match Engine Review (ONLY available after the match ends!).
  Future<void> _openEngineReview() async {
    if (!_isGameOver && widget.previewConfig?.openReviewMode != true) {
      _showActionNotification(
        'Engine Review unlocks as soon as the match is completed.',
      );
      return;
    }
    setState(() {
      _reviewMode = true;
      _viewingPly = _engine.ply;
    });
    unawaited(_analyzeCurrentPly());

    if (_engine.history.isNotEmpty && _reviewSummary == null && !_reviewComputing) {
      _reviewCancel?.cancel();
      final cancel = EngineCancelToken();
      _reviewCancel = cancel;
      setState(() {
        _reviewComputing = true;
        _reviewDonePlies = 0;
        _reviewTotalPlies = _engine.history.length;
      });
      final summary = await _aiEngine.reviewFullGame(
        _engine.history,
        depth: _boardPrefs.engineDepth.clamp(2, 4),
        onProgress: (done, total) {
          if (mounted && !cancel.isCancelled) {
            setState(() {
              _reviewDonePlies = done;
              _reviewTotalPlies = total;
            });
          }
        },
        cancel: cancel,
      );
      if (!mounted || cancel.isCancelled) return;
      setState(() {
        _reviewComputing = false;
        _reviewSummary = summary;
      });
    }
  }

  Future<void> _analyzeCurrentPly() async {
    if (!_reviewMode) return;
    _analysisCancel?.cancel();
    final cancel = EngineCancelToken();
    _analysisCancel = cancel;

    final pos = _engine.positionAtPly(_activePly);
    setState(() {
      _analyzingPosition = true;
      _liveAnalysisLines = const [];
    });

    final lines = await _aiEngine.analyzePositionMultiPv(
      pos,
      depth: _boardPrefs.engineDepth,
      multiPv: _boardPrefs.engineMultiPv,
      cancel: cancel,
    );
    if (!mounted || cancel.isCancelled) return;
    setState(() {
      _analyzingPosition = false;
      _liveAnalysisLines = lines;
      if (lines.isNotEmpty) {
        _lastEvalWhiteCp = lines.first.scoreWhiteCp;
        _lastMateWhite = lines.first.mateInWhite;
      }
    });
  }

  void _jumpToPly(int targetPly) {
    final clamped = targetPly.clamp(0, _engine.ply);
    setState(() {
      _viewingPly = (clamped == _engine.ply && !_reviewMode) ? null : clamped;
      _refreshStatusMessage();
      _syncBoardController(animate: false, resetPremove: true);
      final entry = _reviewSummary?.entryForPly(clamped);
      if (entry != null) {
        _lastEvalWhiteCp = entry.evalAfterWhiteCp;
        _lastMateWhite = null;
      }
    });
    if (_reviewMode) {
      unawaited(_analyzeCurrentPly());
    }
  }

  void _tryExecuteQueuedPremove() {
    final premove = _boardController.premove;
    if (premove == null ||
        _isGameOver ||
        !_opponentConnected ||
        _opponentPaused ||
        !_isUserTurn) {
      return;
    }
    _boardController.premove = null;

    dc.Move candidate = premove;
    if (premove is dc.NormalMove && premove.promotion == null) {
      final piece = _engine.position.board.pieceAt(premove.from);
      final isBackRank = premove.to.rank == dc.Rank.first ||
          premove.to.rank == dc.Rank.eighth;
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
        final int incomingPly =
            (json['ply'] as num?)?.toInt() ?? (_engine.ply + 1);
        final String? uci = json['uci'] as String?;
        final String? from = json['from'] as String?;
        final String? to = json['to'] as String?;
        final String promo =
            (json['promotion'] as String? ?? '').trim().toLowerCase();
        final String? fen = json['fen'] as String?;
        final List<String> uciHist = (json['uci_history'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [];
        final int? incomingWhiteMs = (json['white_ms'] as num?)?.toInt();
        final int? incomingBlackMs = (json['black_ms'] as num?)?.toInt();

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

        if (!applied) {
          if (uciHist.isNotEmpty) {
            _engine.loadFromUciHistory(uciHist, fallbackFen: fen);
          } else if (fen != null && fen.isNotEmpty) {
            _engine.loadFen(fen);
          } else {
            unawaited(
              _sendDataPacket({'type': 'sync_request', 'ply': _engine.ply}),
            );
            return;
          }
        }

        _lastEvalWhiteCp = _aiEngine.evaluateWhiteCp(_engine.position);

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
        _publishSpectatorSnapshot();

        if (!_isGameOver) {
          _tryExecuteQueuedPremove();
        }
      } else if (type == 'sync_request') {
        final int peerPly = (json['ply'] as num?)?.toInt() ?? 0;
        if (_engine.ply > peerPly ||
            (_engine.ply == peerPly && _isRoomHost) ||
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

        final bool shouldAdoptBoard = peerPly > _engine.ply ||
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
            (peerPly == _engine.ply && !_isRoomHost) ||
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
              _turnStartedAtMs = _engine.ply >= 1
                  ? DateTime.now().millisecondsSinceEpoch
                  : null;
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
            if (!_chatSheetOpen) _unreadChatCount++;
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
            _recordMatchOutcome(userWon: true);
            _syncBoardController(animate: false, resetPremove: true);
          });
          _showActionNotification('Opponent resigned. You win!');
        } else if (action == 'timeout') {
          final loser = json['loser'] as String?;
          if (loser == 'white' || loser == 'black') {
            setState(() => _declareTimeout(loser!, broadcast: false));
          }
        } else if (action == 'draw_offer') {
          if (!_isGameOver) _showReceiveDrawOfferDialog();
        } else if (action == 'draw_accept') {
          _freezeClocks();
          setState(() {
            _isGameOver = true;
            _gameResult = '1/2-1/2';
            _gameStatusMessage = 'Game Drawn (Agreement)';
            _recordMatchOutcome(userWon: null);
            _syncBoardController(animate: false, resetPremove: true);
          });
          _showActionNotification('Draw offer accepted. Game Drawn.');
        } else if (action == 'draw_decline') {
          _showActionNotification('Opponent declined draw offer.');
        } else if (action == 'rematch_offer') {
          _showReceiveRematchDialog();
        } else if (action == 'rematch_accept') {
          setState(() => _resetForRematch(swapColors: true));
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
    await _transport?.sendData(data);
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

    if (_isBotMode) {
      if (widget.botAssistMode.allowMessages) {
        final mood = BotMood.fromAdvantage(_botAdvantageCp);
        Future.delayed(const Duration(milliseconds: 450), () {
          if (!mounted) return;
          setState(() {
            _messages.add({
              'user': widget.botProfile!.name,
              'msg':
                  '${mood.emoji} ${mood.label}! Tap 💡 Hint anytime for a move suggestion.',
            });
          });
        });
      }
      return;
    }

    unawaited(_sendDataPacket({'type': 'chat', 'message': text}));
  }

  Future<void> _copyPgn() async {
    final pgn = _engine.exportPgn(
      whiteName: _isUserWhite
          ? 'You'
          : (_isBotMode ? widget.botProfile!.name : 'Opponent'),
      blackName: _isUserWhite
          ? (_isBotMode ? widget.botProfile!.name : 'Opponent')
          : 'You',
      minutes: widget.gameMinutes,
      incrementSeconds: widget.incrementSeconds,
      result: _gameResult,
    );
    await Clipboard.setData(ClipboardData(text: pgn));
    if (mounted) {
      _showActionNotification(
        'PGN copied! You can also analyze right here with Engine Review.',
      );
    }
  }

  void _openBoardThemeSheet({bool focusEngine = false}) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Center(
        heightFactor: 1.0,
        child: BoardThemeSheet(
          initial: _boardPrefs,
          focusEngineSection: focusEngine,
          onChanged: (next) {
            final engineChanged = next.engineDepth != _boardPrefs.engineDepth ||
                next.engineMultiPv != _boardPrefs.engineMultiPv;
            setState(() {
              _boardPrefs = next;
              if (!next.enablePremoves) {
                _boardController.premove = null;
              }
            });
            if (engineChanged && _reviewMode) {
              unawaited(_analyzeCurrentPly());
            }
          },
        ),
      ),
    );
  }

  void _showActionNotification(String msg) {
    final lower = msg.toLowerCase();
    final AppToastType type;
    if (lower.contains('paused') ||
        lower.contains('waiting') ||
        lower.contains('disconnected')) {
      type = AppToastType.warning;
    } else if (lower.contains('copied') ||
        lower.contains('connected') ||
        lower.contains('win') ||
        lower.contains('accepted') ||
        lower.contains('starting') ||
        lower.contains('re-listed') ||
        lower.contains('promoted') ||
        lower.contains('host')) {
      type = AppToastType.success;
    } else {
      type = AppToastType.info;
    }
    AppToast.show(context, msg, type: type);
  }

  void _showErrorSnackBar(String message) {
    AppToast.showError(context, message);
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
              _sendAction('draw_accept');
              _freezeClocks();
              setState(() {
                _isGameOver = true;
                _gameResult = '1/2-1/2';
                _gameStatusMessage = 'Game Drawn (Agreement)';
                _recordMatchOutcome(userWon: null);
                _syncBoardController(animate: false, resetPremove: true);
              });
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
            child: const Text('Accept Draw'),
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
          'Your opponent wants a rematch with swapped colors. Ready?',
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
              setState(() => _resetForRematch(swapColors: true));
            },
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF7C3AED)),
            child: const Text('Accept Rematch'),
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
        title: const Text('Resign Match', style: TextStyle(color: Colors.white)),
        content: const Text(
          'Are you sure you want to resign this game?',
          style: TextStyle(color: Color(0xFF94A3B8)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              if (!_isBotMode) _sendAction('resign');
              _freezeClocks();
              setState(() {
                _isGameOver = true;
                _gameResult = _isUserWhite ? '0-1' : '1-0';
                _gameStatusMessage = 'Opponent wins (You resigned)';
                _recordMatchOutcome(userWon: false);
                _syncBoardController(animate: false, resetPremove: true);
              });
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            child: const Text('Resign'),
          ),
        ],
      ),
    );
  }

  void _offerDraw() {
    if (_isGameOver) return;
    if (_isBotMode) {
      if (_botAdvantageCp <= -150) {
        _freezeClocks();
        setState(() {
          _isGameOver = true;
          _gameResult = '1/2-1/2';
          _gameStatusMessage = 'Game Drawn (Bot accepted!)';
          _recordMatchOutcome(userWon: null);
          _syncBoardController(animate: false, resetPremove: true);
        });
      } else {
        _showActionNotification(
          '${widget.botProfile!.name} declines the draw — keep fighting!',
        );
      }
      return;
    }
    _sendAction('draw_offer');
    _showActionNotification('Draw offer sent to opponent.');
  }

  void _offerRematch() {
    if (_isBotMode) {
      setState(() => _resetForRematch(swapColors: true));
      _showActionNotification(
        'Rematch vs ${widget.botProfile!.name}! You are ${_isUserWhite ? "WHITE" : "BLACK"}.',
      );
      return;
    }
    _sendAction('rematch_offer');
    _showActionNotification('Rematch offer sent to opponent.');
  }

  Future<void> _hangUpAndExit() async {
    if (_transport != null) {
      await _transport!.leaveGracefully();
    }
    if (mounted) {
      Navigator.pop(context);
    }
  }

  void _toggleMic() => unawaited(_transport?.setMicrophoneMuted(!_micMuted));
  void _toggleCam() => unawaited(_transport?.setCameraEnabled(!_cameraOn));
  void _toggleOpponentMute() =>
      _transport?.setOpponentAudioMuted(!_opponentMuted);

  String _formatDuration(Duration d) {
    final totalSecs = d.inSeconds.clamp(0, 359999);
    final mins = (totalSecs ~/ 60).toString().padLeft(2, '0');
    final secs = (totalSecs % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  // ---------------------------------------------------------------------------
  // SHARED UI BUILDING BLOCKS
  // ---------------------------------------------------------------------------

  /// Slim Top Metrics Panel (matching the green box in the user's mockup):
  ///  - Session name / connection badge (24h P2P vs 10m Relay countdown vs Bot)
  ///  - Viewers watching · Daily gained points · Head-to-head wins vs opponent
  Widget _buildMetricsTopBar({bool compact = false}) {
    final mode = _transport?.mode;
    Color badgeColor;
    String badgeText;
    if (_isBotMode) {
      badgeColor = widget.botProfile!.accentColor;
      badgeText = '${widget.botProfile!.baseEmoji} ${widget.botProfile!.rating}';
    } else if (mode == TransportMode.p2pDirect) {
      badgeColor = Colors.greenAccent;
      badgeText = _transport!.forceP2P ? 'P2P 24h' : 'P2P 24h';
    } else if (mode == TransportMode.livekitCloud) {
      final rem = _transport!.livekitRemainingSeconds;
      badgeColor = (rem ?? 600) <= 60
          ? Colors.redAccent
          : ((rem ?? 600) <= 120 ? Colors.amberAccent : const Color(0xFF06B6D4));
      if (rem != null) {
        final m = (rem ~/ 60).toString().padLeft(2, '0');
        final s = (rem % 60).toString().padLeft(2, '0');
        badgeText = 'Relay $m:$s';
      } else {
        badgeText = 'Relay 10m';
      }
    } else if (mode == TransportMode.reconnectingP2P) {
      badgeColor = Colors.orangeAccent;
      badgeText = 'Paused';
    } else if (mode == TransportMode.waitingForPeer) {
      badgeColor = Colors.white70;
      badgeText = _transport!.forceP2P ? 'P2P Wait' : 'Waiting';
    } else {
      badgeColor = Colors.white70;
      badgeText = 'Connecting';
    }

    return Container(
      height: compact ? 34 : 40,
      padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 8),
      decoration: const BoxDecoration(
        color: Color(0xFF0B1120),
        border: Border(bottom: BorderSide(color: Color(0xFF1E293B), width: 1)),
      ),
      child: Row(
        children: [
          // Back / Menu button
          GestureDetector(
            onTap: _hangUpAndExit,
            child: const Padding(
              padding: EdgeInsets.only(right: 5),
              child: Icon(Icons.arrow_back_ios_new,
                  size: 16, color: Colors.white70),
            ),
          ),
          // Connection / Room Badge (tappable to copy code in PvP!)
          GestureDetector(
            onTap: _isBotMode
                ? null
                : () {
                    Clipboard.setData(ClipboardData(text: widget.roomId));
                    _showActionNotification(
                      'Room code ${widget.roomId} copied! Share with a friend.',
                    );
                  },
            child: Container(
              padding: EdgeInsets.symmetric(
                  horizontal: compact ? 6 : 8, vertical: 3.5),
              decoration: BoxDecoration(
                color: badgeColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: badgeColor.withValues(alpha: 0.55)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: badgeColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    badgeText,
                    style: TextStyle(
                      fontSize: compact ? 10.5 : 11.5,
                      fontWeight: FontWeight.w800,
                      color: badgeColor,
                    ),
                  ),
                  if (!_isBotMode) ...[
                    const SizedBox(width: 3),
                    Icon(Icons.copy, size: 11, color: badgeColor),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          // Hosted Table Name
          Expanded(
            child: Text(
              _displayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 11.5 : 12.5,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 4),
          // 1. Live spectators watching
          _metricChip(
            Icons.visibility_outlined,
            '$_viewerCount',
            const Color(0xFFCBD5E1),
            compact: compact,
            tooltip:
                '$_viewerCount/${_transport?.maxSpectators ?? 50} spectators watching this match',
          ),
          const SizedBox(width: 4),
          // 2. Daily gained points
          _metricChip(
            Icons.bolt,
            '+$_dailyPoints',
            Colors.amberAccent,
            compact: compact,
            tooltip: 'Daily gained arena points',
          ),
          const SizedBox(width: 4),
          // 3. Head-to-head wins vs this opponent
          _metricChip(
            Icons.emoji_events_outlined,
            '$_winsVsOpponent-$_lossesVsOpponent',
            Colors.greenAccent,
            compact: compact,
            tooltip:
                'Session score vs opponent (W:$_winsVsOpponent L:$_lossesVsOpponent D:$_drawsVsOpponent)',
          ),
        ],
      ),
    );
  }

  Widget _metricChip(
    IconData icon,
    String value,
    Color color, {
    bool compact = false,
    required String tooltip,
  }) {
    return Tooltip(
      message: tooltip,
      child: Container(
        padding: EdgeInsets.symmetric(
            horizontal: compact ? 5 : 7, vertical: 3),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: compact ? 12 : 13, color: color),
            const SizedBox(width: 3),
            Text(
              value,
              style: TextStyle(
                fontSize: compact ? 10.5 : 11.5,
                fontWeight: FontWeight.w800,
                color: color,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Compact Lichess-style Player Bar (Name + Captured Pieces + Big Crisp Clock)
  Widget _buildLichessPlayerBar({
    required String name,
    required dc.Side playerSide,
    required Duration timer,
    required bool isActive,
    required bool isOnline,
  }) {
    final shownPos = _engine.positionAtPly(_activePly);
    final captured = _engine.capturedPiecesBy(playerSide, forPosition: shownPos);
    final matAdv = _engine.materialAdvantage(playerSide, forPosition: shownPos);
    final bool lowTime = _hasClock && timer.inSeconds <= 20 && isActive;

    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      color: const Color(0xFF111827),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: isOnline ? Colors.greenAccent : Colors.orangeAccent,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: CapturedPiecesRow(
                capturedRoles: captured,
                capturedPieceColor: playerSide.opposite,
                materialAdvantage: matAdv,
                pieceAssets: _boardPrefs.pieceSet.assets,
              ),
            ),
          ),
          const SizedBox(width: 6),
          if (_hasClock)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: lowTime
                    ? Colors.red.shade900
                    : (isActive
                        ? const Color(0xFF0E7490)
                        : const Color(0xFF1F2937)),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: lowTime
                      ? Colors.redAccent
                      : (isActive ? const Color(0xFF22D3EE) : Colors.white12),
                  width: 1.2,
                ),
              ),
              child: Text(
                _formatDuration(timer),
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                  fontFamily: 'monospace',
                  color: isActive ? Colors.white : Colors.white70,
                ),
              ),
            )
          else
            const Text(
              '∞ Casual',
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.white60,
                fontWeight: FontWeight.w700,
              ),
            ),
        ],
      ),
    );
  }

  /// Official Lichess `chessground` Board + Optional Eval Bar + Floating Tactical Alert
  Widget _buildBoardWithOverlays({required double maxW, required double maxH}) {
    final bool showEval = _reviewMode;
    final double evalW = showEval ? 18.0 : 0.0;
    final double gap = showEval ? 4.0 : 0.0;
    final double boardSize = max(120.0, min(maxW - evalW - gap, maxH));
    final shapes = _buildBoardShapes();

    return SizedBox(
      width: boardSize + evalW + gap,
      height: boardSize,
      child: Stack(
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showEval) ...[
                EvalBarWidget(
                  evalWhiteCp: _lastEvalWhiteCp,
                  mateInWhite: _lastMateWhite,
                  flipped: _boardOrientation == dc.Side.black,
                  width: evalW,
                ),
                SizedBox(width: gap),
              ],
              SizedBox(
                width: boardSize,
                height: boardSize,
                child: cg.Chessboard(
                  size: boardSize,
                  orientation: _boardOrientation,
                  controller: _boardController,
                  shapes: shapes,
                  settings: cg.ChessboardSettings(
                    colorScheme: _boardPrefs.theme.scheme,
                    pieceAssets: _boardPrefs.pieceSet.assets,
                    enableCoordinates: _boardPrefs.showCoordinates,
                    enablePremoves: _boardPrefs.enablePremoves,
                    autoQueenPromotionOnPremove: true,
                    animationDuration: const Duration(milliseconds: 180),
                    showLastMove: true,
                    showValidMoves: true,
                    dragFeedbackScale: 1.55,
                  ),
                  onMove: _onBoardMove,
                ),
              ),
            ],
          ),

          // Pause-on-Disconnect Overlay Banner (never kicks player out!)
          if (_opponentPaused)
            Positioned(
              top: 8,
              left: evalW + gap + 8,
              right: 8,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xEE1E293B),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.orangeAccent, width: 1.4),
                ),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor:
                            AlwaysStoppedAnimation<Color>(Colors.orangeAccent),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Paused · ${_formatDuration(Duration(seconds: _transport?.disconnectRemainingSeconds ?? 0))} left · ${_transport?.pauseReason ?? "Waiting for opponent..."}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.orangeAccent,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    TextButton(
                      onPressed: () => unawaited(_transport?.retryDirectP2P()),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        minimumSize: Size.zero,
                        backgroundColor:
                            Colors.greenAccent.withValues(alpha: 0.15),
                      ),
                      child: const Text(
                        'Retry P2P',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: Colors.greenAccent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // Game Over Banner with 1-Tap Engine Review & Rematch! (No bot alerts ever cover the board!)
          if (_isGameOver && !_reviewMode)
            Positioned(
              bottom: 10,
              left: evalW + gap + 10,
              right: 10,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xF20F172A),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF7C3AED), width: 1.5),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _gameStatusMessage,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: Colors.amberAccent,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      alignment: WrapAlignment.center,
                      children: [
                        if (_engine.history.isNotEmpty)
                          ElevatedButton.icon(
                            onPressed: _openEngineReview,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF06B6D4),
                              foregroundColor: Colors.black,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              minimumSize: Size.zero,
                            ),
                            icon:
                                const Icon(Icons.analytics_outlined, size: 16),
                            label: const Text(
                              'Engine Review',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        if (_isBotMode || _opponentConnected)
                          ElevatedButton.icon(
                            onPressed: _offerRematch,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF7C3AED),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              minimumSize: Size.zero,
                            ),
                            icon: const Icon(Icons.replay, size: 16),
                            label: const Text(
                              'Rematch',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          )
                        else if (!_isBotMode &&
                            (_transport?.disconnectTimedOut ?? false))
                          ElevatedButton.icon(
                            onPressed: _reopenAsHostForNextOpponent,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.greenAccent.shade700,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              minimumSize: Size.zero,
                            ),
                            icon: const Icon(Icons.person_search, size: 16),
                            label: const Text(
                              'Wait as Host',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Comfortable, Eye-Friendly Controls Strip (matching the mockup's `controls` box + pink Chat Overlay Button!)
  Widget _buildControlsStrip() {
    return Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: const BoxDecoration(
        color: Color(0xFF111827),
        border: Border.symmetric(
          horizontal: BorderSide(color: Color(0xFF1E293B), width: 1.2),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                if (!_isBotMode) ...[
                  _compactControlIcon(
                    icon: _micMuted ? Icons.mic_off : Icons.mic,
                    label: _micMuted ? 'Muted' : 'Mic',
                    color:
                        _micMuted ? Colors.redAccent : const Color(0xFF7C3AED),
                    onTap: _toggleMic,
                  ),
                  _compactControlIcon(
                    icon: _cameraOn ? Icons.videocam : Icons.videocam_off,
                    label: _cameraOn ? 'Cam' : 'Cam Off',
                    color:
                        _cameraOn ? const Color(0xFF06B6D4) : Colors.redAccent,
                    onTap: _toggleCam,
                  ),
                ] else if (widget.botAssistMode.allowHints) ...[
                  _compactControlIcon(
                    icon: Icons.lightbulb_outline,
                    label: 'Hint',
                    color: Colors.amberAccent,
                    onTap: _requestHint,
                  ),
                ],

                // CHAT OVERLAY BUTTON (opens from bottom, dismissible by tapping anywhere or X!)
                _compactControlIcon(
                  icon: Icons.chat_bubble_outline,
                  label: 'Chat',
                  color: const Color(0xFFEC4899),
                  badgeCount: _unreadChatCount,
                  onTap: _openChatBottomSheet,
                ),

                if (_isGameOver || _reviewMode)
                  _compactControlIcon(
                    icon: _reviewMode
                        ? Icons.close_fullscreen
                        : Icons.analytics_outlined,
                    label: _reviewMode ? 'Close Rev' : 'Review',
                    color: const Color(0xFF06B6D4),
                    onTap: () {
                      if (_reviewMode) {
                        setState(() {
                          _reviewMode = false;
                          _viewingPly = null;
                          _syncBoardController(animate: false);
                        });
                      } else {
                        unawaited(_openEngineReview());
                      }
                    },
                  )
                else ...[
                  _compactControlIcon(
                    icon: Icons.flag_outlined,
                    label: 'Resign',
                    color: Colors.redAccent,
                    onTap: _resign,
                  ),
                  if (!_isBotMode)
                    _compactControlIcon(
                      icon: Icons.handshake_outlined,
                      label: 'Draw',
                      color: Colors.amber,
                      onTap: _offerDraw,
                    ),
                ],

                _compactControlIcon(
                  icon: Icons.flip,
                  label: 'Flip',
                  color: Colors.lightBlueAccent,
                  onTap: () => setState(
                    () => _boardOrientation = _boardOrientation.opposite,
                  ),
                ),

                _compactControlIcon(
                  icon: Icons.tune,
                  label: 'More',
                  color: Colors.white,
                  onTap: () => setState(() => _showPopover = !_showPopover),
                ),

                _compactControlIcon(
                  icon: Icons.call_end,
                  label: 'Leave',
                  color: Colors.red,
                  filled: true,
                  onTap: _hangUpAndExit,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _compactControlIcon({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    int badgeCount = 0,
    bool filled = false,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 44,
                  height: 34,
                  decoration: BoxDecoration(
                    color: filled ? color : color.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: color.withValues(alpha: filled ? 1.0 : 0.7),
                      width: 1.3,
                    ),
                  ),
                  child: Icon(
                    icon,
                    size: 21,
                    color: filled ? Colors.white : color,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 11.5,
                    height: 1.05,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
            if (badgeCount > 0)
              Positioned(
                top: -4,
                right: -5,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEC4899),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    badgeCount > 9 ? '9+' : '$badgeCount',
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Opponent (`op1`) or Local (`op2`) Video Panel (always `contain` uncropped!)
  Widget _buildVideoPanel({
    required String label,
    required Color accentColor,
    required bool cameraActive,
    required Widget? videoWidget,
    bool isMuted = false,
    bool isAudioLive = false,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accentColor.withValues(alpha: 0.65), width: 1.2),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (cameraActive && videoWidget != null)
            videoWidget
          else
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    cameraActive ? Icons.person : Icons.videocam_off,
                    size: 28,
                    color: Colors.white24,
                  ),
                  if (isAudioLive) ...[
                    const SizedBox(height: 4),
                    const Text(
                      'Voice Active',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: Colors.greenAccent,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          Positioned(
            bottom: 5,
            left: 6,
            right: 6,
            child: Row(
              children: [
                Flexible(
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.68),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.bold,
                        color: accentColor,
                      ),
                    ),
                  ),
                ),
                if (isMuted) ...[
                  const SizedBox(width: 4),
                  Container(
                    padding: const EdgeInsets.all(2),
                    decoration: const BoxDecoration(
                      color: Colors.redAccent,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.volume_off,
                      size: 10,
                      color: Colors.white,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Renders either `BotEmojiFeed` (Bot Mode) or Opponent Video (`op1`).
  Widget _buildOp1Panel() {
    if (_isBotMode) {
      final mood = BotMood.fromAdvantage(
        _botAdvantageCp,
        isThinking: _botThinking,
      );
      return BotEmojiFeed(
        bot: widget.botProfile!,
        assistMode: widget.botAssistMode,
        mood: mood,
        botAdvantageCp: _botAdvantageCp,
        isThinking: _botThinking,
        activeAlert: widget.botAssistMode.allowMessages ? _activeAlert : null,
        latestComment:
            widget.botAssistMode.allowMessages ? _botLatestComment : null,
      );
    }
    final mode = _transport?.mode;
    return _buildVideoPanel(
      label: 'Opponent · ${_transport?.badgeLabel ?? ''}',
      accentColor: mode == TransportMode.p2pDirect
          ? Colors.greenAccent
          : (mode == TransportMode.livekitCloud
              ? const Color(0xFF06B6D4)
              : Colors.orangeAccent),
      cameraActive: _transport?.hasRemoteVideo ?? false,
      videoWidget: _transport?.buildRemoteVideoView(),
      isMuted: _opponentMuted,
      isAudioLive: _transport?.hasRemoteAudio ?? false,
    );
  }

  /// Renders either Local Camera (`op2`) or Bot Coach / Engine Mini-Summary card.
  Widget _buildOp2Panel() {
    if (_reviewMode) {
      return _buildCompactEngineReviewCard();
    }
    if (_isBotMode && !_cameraOn) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: const Color(0xFF06B6D4).withValues(alpha: 0.45),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              'You · ${widget.botAssistMode.shortLabel}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.bold,
                color: Color(0xFF06B6D4),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _gameStatusMessage,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11.5, color: Colors.white70),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              children: [
                if (widget.botAssistMode.allowHints && !_isGameOver)
                  ActionChip(
                    backgroundColor: Colors.amberAccent.withValues(alpha: 0.16),
                    side: const BorderSide(color: Colors.amberAccent),
                    label: const Text(
                      '💡 Hint',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: Colors.amberAccent,
                      ),
                    ),
                    onPressed: _requestHint,
                  ),
                if (_isGameOver && _engine.history.isNotEmpty)
                  ActionChip(
                    backgroundColor:
                        const Color(0xFF06B6D4).withValues(alpha: 0.16),
                    side: const BorderSide(color: Color(0xFF06B6D4)),
                    label: const Text(
                      '📊 Review',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF06B6D4),
                      ),
                    ),
                    onPressed: _openEngineReview,
                  ),
              ],
            ),
          ],
        ),
      );
    }
    return _buildVideoPanel(
      label: 'You (Local)',
      accentColor: const Color(0xFF06B6D4),
      cameraActive: _cameraOn && (_transport?.hasLocalVideo ?? false),
      videoWidget: _transport?.buildLocalVideoView(),
      isMuted: _micMuted,
    );
  }

  /// Lichess-style MultiPV Engine Analysis & Post-Match Review Card!
  Widget _buildCompactEngineReviewCard() {
    final entry = _reviewSummary?.entryForPly(_activePly);

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF06B6D4), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.psychology, size: 16, color: Color(0xFF06B6D4)),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  'Engine (D${_boardPrefs.engineDepth} · ${_boardPrefs.engineMultiPv}L)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
              GestureDetector(
                onTap: () => _openBoardThemeSheet(focusEngine: true),
                child: const Icon(Icons.settings, size: 18, color: Colors.white),
              ),
            ],
          ),
          if (_reviewComputing) ...[
            const SizedBox(height: 5),
            LinearProgressIndicator(
              value: _reviewTotalPlies > 0
                  ? _reviewDonePlies / _reviewTotalPlies
                  : null,
              minHeight: 4,
              backgroundColor: Colors.white12,
              valueColor:
                  const AlwaysStoppedAnimation<Color>(Color(0xFF06B6D4)),
            ),
            Text(
              'Reviewing move $_reviewDonePlies/$_reviewTotalPlies...',
              style: const TextStyle(fontSize: 11, color: Colors.white70),
            ),
          ] else if (_reviewSummary != null) ...[
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'White: ${_reviewSummary!.whiteAccuracy.toStringAsFixed(0)}%',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                Text(
                  'Black: ${_reviewSummary!.blackAccuracy.toStringAsFixed(0)}%',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.white70,
                  ),
                ),
              ],
            ),
          ],
          if (entry != null) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
              decoration: BoxDecoration(
                color: entry.classification.color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '${entry.classification.symbol} ${entry.explanation}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: entry.classification.color,
                ),
              ),
            ),
          ],
          const Divider(height: 10, color: Colors.white12),
          Expanded(
            child: _analyzingPosition && _liveAnalysisLines.isEmpty
                ? const Center(
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : ListView.builder(
                    padding: EdgeInsets.zero,
                    itemCount: _liveAnalysisLines.length,
                    itemBuilder: (_, idx) {
                      final line = _liveAnalysisLines[idx];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          children: [
                            Container(
                              width: 40,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 4, vertical: 2),
                              decoration: BoxDecoration(
                                color: line.scoreWhiteCp >= 0
                                    ? Colors.white.withValues(alpha: 0.92)
                                    : const Color(0xFF0F172A),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                line.formattedScore,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w900,
                                  color: line.scoreWhiteCp >= 0
                                      ? Colors.black
                                      : Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                line.sanMoves.join(' '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontFamily: 'monospace',
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  /// Bottom Move Scrubber Strip (`|< < 1. e4 e5 2. Nf3 ... > >|`)
  Widget _buildMoveScrubberBar() {
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      color: const Color(0xFF0B1120),
      child: Row(
        children: [
          _scrubBtn(Icons.first_page, _activePly > 0 ? () => _jumpToPly(0) : null),
          _scrubBtn(
            Icons.chevron_left,
            _activePly > 0 ? () => _jumpToPly(_activePly - 1) : null,
          ),
          Expanded(
            child: _engine.history.isEmpty
                ? Center(
                    child: Text(
                      _gameStatusMessage,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white70,
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _moveListScroll,
                    scrollDirection: Axis.horizontal,
                    itemCount: _engine.history.length,
                    itemBuilder: (_, idx) {
                      final rec = _engine.history[idx];
                      final isSelected = _activePly == rec.ply;
                      final rev = _reviewSummary?.entryForPly(rec.ply);
                      return GestureDetector(
                        onTap: () => _jumpToPly(rec.ply),
                        child: Container(
                          margin: const EdgeInsets.symmetric(
                              horizontal: 3, vertical: 4),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? const Color(0xFF7C3AED)
                                : const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                rec.ply.isOdd
                                    ? '${(rec.ply + 1) ~/ 2}.${rec.san}'
                                    : rec.san,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                              if (rev != null &&
                                  rev.classification !=
                                      MoveClassification.good) ...[
                                const SizedBox(width: 3),
                                Text(
                                  rev.classification.symbol,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w900,
                                    color: rev.classification.color,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          _scrubBtn(
            Icons.chevron_right,
            _activePly < _engine.ply ? () => _jumpToPly(_activePly + 1) : null,
          ),
          _scrubBtn(
            Icons.last_page,
            _activePly < _engine.ply ? () => _jumpToPly(_engine.ply) : null,
          ),
        ],
      ),
    );
  }

  Widget _scrubBtn(IconData icon, VoidCallback? onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5),
        child: Icon(
          icon,
          size: 20,
          color: onTap != null ? Colors.white : Colors.white24,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 1. MOBILE PORTRAIT LAYOUT (EXACT MATCH TO USER'S LICHESS MOBILE MOCKUP!)
  // ---------------------------------------------------------------------------
  Widget _buildMobilePortraitArena(double totalWidth, double totalHeight) {
    // Fixed comfortable chrome: Top metrics (40) + 2 player bars (72) + controls (64) + move strip (34) + gaps (10) = 220px
    const double fixedChrome = 40 + 36 + 36 + 64 + 34 + 10;
    final double availForBoardAndVideos = max(240.0, totalHeight - fixedChrome);

    // Reserve comfortable height for the side-by-side `op1` | `op2` streaming panels
    // while keeping the chessboard full edge-to-edge width on phones!
    final double minVideosH =
        (_showOpponentFeed || _showLocalFeed || _reviewMode) ? 140.0 : 0.0;
    final double maxBoardH = max(180.0, availForBoardAndVideos - minVideosH);
    final double boardAreaH = min(totalWidth, maxBoardH);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. TOP METRICS PANEL (viewers, daily points, wins vs opponent)
        _buildMetricsTopBar(),

        // 2. OPPONENT BAR + EDGE-TO-EDGE CHESSBOARD + YOUR BAR
        _buildLichessPlayerBar(
          name: _isBotMode
              ? '${widget.botProfile!.name} ${widget.botProfile!.rating}'
              : 'Opponent (${_isUserWhite ? "Black" : "White"})',
          playerSide: _mySide.opposite,
          timer: _isUserWhite ? _displayBlackTime : _displayWhiteTime,
          isActive: !_isUserTurn && _isClockRunning,
          isOnline: _opponentConnected && !_opponentPaused,
        ),
        Center(
          child: _buildBoardWithOverlays(
            maxW: totalWidth,
            maxH: boardAreaH,
          ),
        ),
        _buildLichessPlayerBar(
          name: 'You (${_isUserWhite ? "White" : "Black"})',
          playerSide: _mySide,
          timer: _isUserWhite ? _displayWhiteTime : _displayBlackTime,
          isActive: _isUserTurn && _isClockRunning,
          isOnline: true,
        ),

        // 3. SLIM CONTROLS STRIP (with Chat overlay button!)
        _buildControlsStrip(),

        // 4. SIDE-BY-SIDE `op1` | `op2` VIDEO / BOT EMOJI PANELS
        if (_showOpponentFeed || _showLocalFeed || _reviewMode)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 5, 6, 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_showOpponentFeed) Expanded(child: _buildOp1Panel()),
                  if (_showOpponentFeed && (_showLocalFeed || _reviewMode))
                    const SizedBox(width: 6),
                  if (_showLocalFeed || _reviewMode)
                    Expanded(child: _buildOp2Panel()),
                ],
              ),
            ),
          )
        else
          const Spacer(),

        // 5. BOTTOM MOVE SCRUBBER STRIP
        _buildMoveScrubberBar(),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 2. MOBILE LANDSCAPE LAYOUT (MAXIMIZED PLAYSCREEN ON ROTATED PHONES!)
  // ---------------------------------------------------------------------------
  Widget _buildMobileLandscapeArena(double totalWidth, double totalHeight) {
    final double maxBoardH = max(160.0, totalHeight - 64);
    final double boardSize = min(maxBoardH, totalWidth * 0.54);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Left: Full-height Chessboard + thin clock bars
        SizedBox(
          width: boardSize + (_reviewMode ? 22 : 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildLichessPlayerBar(
                name: _isBotMode ? widget.botProfile!.name : 'Opponent',
                playerSide: _mySide.opposite,
                timer: _isUserWhite ? _displayBlackTime : _displayWhiteTime,
                isActive: !_isUserTurn && _isClockRunning,
                isOnline: _opponentConnected && !_opponentPaused,
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (_, box) => Center(
                    child: _buildBoardWithOverlays(
                      maxW: box.maxWidth,
                      maxH: box.maxHeight,
                    ),
                  ),
                ),
              ),
              _buildLichessPlayerBar(
                name: 'You',
                playerSide: _mySide,
                timer: _isUserWhite ? _displayWhiteTime : _displayBlackTime,
                isActive: _isUserTurn && _isClockRunning,
                isOnline: true,
              ),
            ],
          ),
        ),
        // Right: Metrics + Side-by-side op1/op2 + Controls + Move Scrubber
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildMetricsTopBar(compact: true),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_showOpponentFeed) Expanded(child: _buildOp1Panel()),
                      if (_showOpponentFeed && (_showLocalFeed || _reviewMode))
                        const SizedBox(width: 6),
                      if (_showLocalFeed || _reviewMode)
                        Expanded(child: _buildOp2Panel()),
                    ],
                  ),
                ),
              ),
              _buildControlsStrip(),
              _buildMoveScrubberBar(),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 3. WIDE DESKTOP STUDIO LAYOUT (3-Column Full-Width Web Arena!)
  // ---------------------------------------------------------------------------
  Widget _buildWideDesktopArena(double totalWidth, double totalHeight) {
    final double usableW = min(totalWidth, 1680.0);
    final double leftW = (usableW * 0.25).clamp(240.0, 380.0);
    final double rightW = (usableW * 0.26).clamp(260.0, 400.0);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1680),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildMetricsTopBar(),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // LEFT COLUMN: Opponent Video/Bot Emoji (`op1`) + Local Video (`op2`)
                    SizedBox(
                      width: leftW,
                      child: Column(
                        children: [
                          Expanded(child: _buildOp1Panel()),
                          const SizedBox(height: 10),
                          Expanded(
                            child: _isBotMode && !_cameraOn
                                ? _buildVideoPanel(
                                    label: 'You (Camera Off)',
                                    accentColor: const Color(0xFF06B6D4),
                                    cameraActive: false,
                                    videoWidget: null,
                                  )
                                : _buildVideoPanel(
                                    label: 'You (Local)',
                                    accentColor: const Color(0xFF06B6D4),
                                    cameraActive: _cameraOn &&
                                        (_transport?.hasLocalVideo ?? false),
                                    videoWidget:
                                        _transport?.buildLocalVideoView(),
                                    isMuted: _micMuted,
                                  ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),

                    // CENTER COLUMN: Maximum-size Lichess Board + Clocks + Controls
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildLichessPlayerBar(
                            name: _isBotMode
                                ? '${widget.botProfile!.name} (${widget.botProfile!.rating})'
                                : 'Opponent (${_isUserWhite ? "Black" : "White"})',
                            playerSide: _mySide.opposite,
                            timer: _isUserWhite
                                ? _displayBlackTime
                                : _displayWhiteTime,
                            isActive: !_isUserTurn && _isClockRunning,
                            isOnline: _opponentConnected && !_opponentPaused,
                          ),
                          Expanded(
                            child: LayoutBuilder(
                              builder: (_, box) => Center(
                                child: _buildBoardWithOverlays(
                                  maxW: box.maxWidth,
                                  maxH: box.maxHeight,
                                ),
                              ),
                            ),
                          ),
                          _buildLichessPlayerBar(
                            name: 'You (${_isUserWhite ? "White" : "Black"})',
                            playerSide: _mySide,
                            timer: _isUserWhite
                                ? _displayWhiteTime
                                : _displayBlackTime,
                            isActive: _isUserTurn && _isClockRunning,
                            isOnline: true,
                          ),
                          const SizedBox(height: 4),
                          _buildControlsStrip(),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),

                    // RIGHT COLUMN: Engine Review / Move History + Inline Chat
                    SizedBox(
                      width: rightW,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_reviewMode) ...[
                            Expanded(
                              flex: 5,
                              child: _buildCompactEngineReviewCard(),
                            ),
                            const SizedBox(height: 8),
                          ],
                          Expanded(
                            flex: 5,
                            child: _buildDesktopMoveHistoryPanel(),
                          ),
                          const SizedBox(height: 8),
                          Expanded(
                            flex: 5,
                            child: _buildDesktopInlineChatPanel(),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopMoveHistoryPanel() {
    final rows = <List<MoveRecord>>[];
    for (int i = 0; i < _engine.history.length; i += 2) {
      rows.add(
        _engine.history.sublist(i, min(i + 2, _engine.history.length)),
      );
    }

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.history, size: 15, color: Color(0xFF06B6D4)),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Move History',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
              if (_isGameOver && _engine.history.isNotEmpty)
                TextButton(
                  onPressed: _openEngineReview,
                  style: TextButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    minimumSize: Size.zero,
                  ),
                  child: Text(
                    _reviewMode ? 'Reviewing' : 'Review',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF06B6D4),
                    ),
                  ),
                ),
              TextButton(
                onPressed: _engine.history.isEmpty ? null : _copyPgn,
                style: TextButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  minimumSize: Size.zero,
                ),
                child: const Text(
                  'PGN',
                  style: TextStyle(fontSize: 11, color: Colors.white70),
                ),
              ),
            ],
          ),
          const Divider(height: 8, color: Colors.white10),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Text(
                      _gameStatusMessage,
                      textAlign: TextAlign.center,
                      style:
                          const TextStyle(fontSize: 11, color: Colors.white54),
                    ),
                  )
                : ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (_, idx) {
                      final pair = rows[idx];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 26,
                              child: Text(
                                '${idx + 1}.',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.white38,
                                ),
                              ),
                            ),
                            Expanded(child: _desktopMoveCell(pair[0])),
                            Expanded(
                              child: pair.length > 1
                                  ? _desktopMoveCell(pair[1])
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 6, color: Colors.white10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _scrubBtn(
                  Icons.first_page, _activePly > 0 ? () => _jumpToPly(0) : null),
              _scrubBtn(
                Icons.chevron_left,
                _activePly > 0 ? () => _jumpToPly(_activePly - 1) : null,
              ),
              _scrubBtn(
                Icons.chevron_right,
                _activePly < _engine.ply
                    ? () => _jumpToPly(_activePly + 1)
                    : null,
              ),
              _scrubBtn(
                Icons.last_page,
                _activePly < _engine.ply
                    ? () => _jumpToPly(_engine.ply)
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _desktopMoveCell(MoveRecord rec) {
    final isSel = _activePly == rec.ply;
    final rev = _reviewSummary?.entryForPly(rec.ply);
    return GestureDetector(
      onTap: () => _jumpToPly(rec.ply),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: isSel ? const Color(0xFF7C3AED) : Colors.transparent,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              rec.san,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: isSel ? FontWeight.bold : FontWeight.w500,
                color: Colors.white,
              ),
            ),
            if (rev != null &&
                rev.classification != MoveClassification.good) ...[
              const SizedBox(width: 4),
              Text(
                rev.classification.symbol,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  color: rev.classification.color,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopInlineChatPanel() {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.purple.shade400.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Lobby Chat',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          const Divider(height: 8, color: Colors.white10),
          Expanded(
            child: ListView.builder(
              reverse: true,
              itemCount: _messages.length,
              itemBuilder: (_, i) {
                final msg = _messages[_messages.length - 1 - i];
                final isSelf = msg['user'] == 'You';
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${msg['user']}: ',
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
                          style: const TextStyle(
                            fontSize: 11,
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
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _chatInputController,
                  style: const TextStyle(fontSize: 12, color: Colors.white),
                  onSubmitted: (_) => _sendChatMessage(),
                  decoration: InputDecoration(
                    hintText: 'Message...',
                    hintStyle: const TextStyle(fontSize: 11, color: Colors.white38),
                    filled: true,
                    fillColor: const Color(0xFF0F172A),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(color: Color(0xFF334155)),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton.filled(
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFF7C3AED),
                  padding: const EdgeInsets.all(8),
                  minimumSize: const Size(34, 34),
                ),
                icon: const Icon(Icons.send, size: 15, color: Colors.white),
                onPressed: _sendChatMessage,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Chat Overlay Bottom Sheet (EXACTLY as described in user's mockup:
  /// opens from bottom over the display, easily dismissed by tapping anywhere outside OR cross button!)
  void _openChatBottomSheet() {
    setState(() {
      _unreadChatCount = 0;
      _chatSheetOpen = true;
    });

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      isDismissible: true,
      enableDrag: true,
      barrierColor: Colors.black54,
      backgroundColor: Colors.transparent,
      builder: (BuildContext ctx) {
        return StatefulBuilder(
          builder: (BuildContext ctx, StateSetter modalState) {
            return Center(
              heightFactor: 1.0,
              child: Material(
                color: const Color(0xFF1E293B),
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(20)),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Padding(
                    padding: EdgeInsets.only(
                      bottom: MediaQuery.of(ctx).viewInsets.bottom + 14,
                      left: 16,
                      right: 16,
                      top: 12,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 38,
                            height: 4,
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                const Icon(
                                  Icons.chat_bubble_outline,
                                  size: 18,
                                  color: Color(0xFFEC4899),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _isBotMode
                                      ? 'Bot Coach Chat'
                                      : 'Match Chat · ${widget.roomId}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                            IconButton(
                              tooltip: 'Close chat',
                              icon:
                                  const Icon(Icons.close, color: Colors.white70),
                              onPressed: () => Navigator.pop(ctx),
                            ),
                          ],
                        ),
                        const Divider(color: Colors.white12, height: 1),
                        SizedBox(
                          height: 240,
                          child: _messages.isEmpty
                              ? const Center(
                                  child: Text(
                                    'Say hello to your opponent!',
                                    style: TextStyle(
                                      color: Colors.white38,
                                      fontSize: 13,
                                    ),
                                  ),
                                )
                              : ListView.builder(
                                  reverse: true,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  itemCount: _messages.length,
                                  itemBuilder: (_, index) {
                                    final msg =
                                        _messages[_messages.length - 1 - index];
                                    final isSelf = msg['user'] == 'You';
                                    return Align(
                                      alignment: isSelf
                                          ? Alignment.centerRight
                                          : Alignment.centerLeft,
                                      child: Container(
                                        margin: const EdgeInsets.symmetric(
                                            vertical: 3),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isSelf
                                              ? const Color(0xFF7C3AED)
                                                  .withValues(alpha: 0.35)
                                              : const Color(0xFF0F172A),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Text.rich(
                                          TextSpan(
                                            children: [
                                              TextSpan(
                                                text: '${msg['user']}: ',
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
                                                  color: Colors.white,
                                                  fontSize: 12,
                                                ),
                                              ),
                                            ],
                                          ),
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
                                style: const TextStyle(color: Colors.white),
                                onSubmitted: (_) {
                                  if (_chatInputController.text
                                      .trim()
                                      .isNotEmpty) {
                                    _sendChatMessage();
                                    modalState(() {});
                                  }
                                },
                                decoration: InputDecoration(
                                  hintText: 'Type a message...',
                                  hintStyle:
                                      const TextStyle(color: Colors.white38),
                                  filled: true,
                                  fillColor: const Color(0xFF0F172A),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton(
                              onPressed: () {
                                if (_chatInputController.text
                                    .trim()
                                    .isNotEmpty) {
                                  _sendChatMessage();
                                  modalState(() {});
                                }
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF7C3AED),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.all(14),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              child: const Icon(Icons.send, size: 18),
                            ),
                          ],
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
    ).whenComplete(() {
      if (mounted) {
        setState(() {
          _chatSheetOpen = false;
          _unreadChatCount = 0;
        });
      }
    });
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
                'Connecting to Chess Stream Arena...',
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
                const Icon(
                  Icons.error_outline,
                  color: Colors.redAccent,
                  size: 64,
                ),
                const SizedBox(height: 20),
                Text(
                  _connectionError!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 15, color: Colors.white),
                ),
                const SizedBox(height: 22),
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
            final bool isWideDesktop =
                totalWidth >= 900 && totalWidth > totalHeight;
            final bool isMobileLandscape =
                !isWideDesktop && totalWidth > totalHeight;

            return Stack(
              children: [
                // ALWAYS MOUNT hidden Direct P2P remote audio element so Web voice
                // stays 100% loud & active even when opponent camera is off/hidden!
                if (_transport != null)
                  Positioned(
                    top: 0,
                    left: 0,
                    child: _transport!.buildHiddenRemoteAudioWidget(),
                  ),

                if (isWideDesktop)
                  _buildWideDesktopArena(totalWidth, totalHeight)
                else if (isMobileLandscape)
                  _buildMobileLandscapeArena(totalWidth, totalHeight)
                else
                  _buildMobilePortraitArena(totalWidth, totalHeight),

                // CUSTOM POPOVER MENU (Connection Mode, Board Theme, Engine Settings, Feeds)
                if (_showPopover) ...[
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => setState(() => _showPopover = false),
                      child: Container(color: Colors.transparent),
                    ),
                  ),
                  Positioned(
                    bottom: 60,
                    right: 12,
                    child: Material(
                      color: Colors.transparent,
                      child: CustomPaint(
                        painter: SpeechBubblePainter(
                          color: const Color(0xFF1E293B),
                          borderColor: const Color(0xFF334155),
                          arrowX: 200,
                          arrowWidth: 16,
                          arrowHeight: 10,
                          borderRadius: 12,
                        ),
                        child: Container(
                          width: 248,
                          padding: const EdgeInsets.only(top: 8, bottom: 18),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!_isBotMode && _transport != null) ...[
                                _buildPopoverItem(
                                  icon: Icons.bolt,
                                  name: _transport!.forceP2P
                                      ? 'Force P2P Only: ON (24h)'
                                      : 'Force P2P Only: OFF',
                                  isActive: _transport!.forceP2P,
                                  onTap: () {
                                    _transport!.setForceP2P(
                                      !_transport!.forceP2P,
                                    );
                                    setState(() {});
                                  },
                                ),
                                const Divider(height: 1, color: Colors.white10),
                                _buildPopoverItem(
                                  icon: Icons.refresh,
                                  name: 'Retry Direct P2P Now',
                                  isActive: true,
                                  onTap: () {
                                    setState(() => _showPopover = false);
                                    unawaited(_transport!.retryDirectP2P());
                                  },
                                ),
                                const Divider(height: 1, color: Colors.white10),
                                _buildPopoverItem(
                                  icon: _opponentMuted
                                      ? Icons.volume_off
                                      : Icons.volume_up,
                                  name: 'Mute Opponent Voice',
                                  isActive: _opponentMuted,
                                  onTap: _toggleOpponentMute,
                                ),
                                const Divider(height: 1, color: Colors.white10),
                              ],
                              _buildPopoverItem(
                                icon: _showOpponentFeed
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                                name: _isBotMode
                                    ? 'Bot Emoji Feed'
                                    : 'Opponent Video',
                                isActive: _showOpponentFeed,
                                onTap: () => setState(() =>
                                    _showOpponentFeed = !_showOpponentFeed),
                              ),
                              const Divider(height: 1, color: Colors.white10),
                              _buildPopoverItem(
                                icon: _showLocalFeed
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                                name: _isBotMode ? 'Coach Panel' : 'Local Video',
                                isActive: _showLocalFeed,
                                onTap: () => setState(
                                    () => _showLocalFeed = !_showLocalFeed),
                              ),
                              if (_isGameOver || _reviewMode) ...[
                                const Divider(height: 1, color: Colors.white10),
                                _buildPopoverItem(
                                  icon: Icons.analytics_outlined,
                                  name: _reviewMode
                                      ? 'Exit Engine Review'
                                      : 'Engine Review & Lines',
                                  isActive: _reviewMode,
                                  onTap: () {
                                    setState(() => _showPopover = false);
                                    if (_reviewMode) {
                                      setState(() {
                                        _reviewMode = false;
                                        _viewingPly = null;
                                        _syncBoardController(animate: false);
                                      });
                                    } else {
                                      unawaited(_openEngineReview());
                                    }
                                  },
                                ),
                              ],
                              const Divider(height: 1, color: Colors.white10),
                              _buildPopoverItem(
                                icon: Icons.psychology_outlined,
                                name:
                                    'Engine Settings (D${_boardPrefs.engineDepth}/${_boardPrefs.engineMultiPv}L)',
                                isActive: true,
                                onTap: () {
                                  setState(() => _showPopover = false);
                                  _openBoardThemeSheet(focusEngine: true);
                                },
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
                              if (_engine.history.isNotEmpty) ...[
                                const Divider(height: 1, color: Colors.white10),
                                _buildPopoverItem(
                                  icon: Icons.copy_all,
                                  name: 'Copy Match PGN',
                                  isActive: true,
                                  onTap: () {
                                    setState(() => _showPopover = false);
                                    unawaited(_copyPgn());
                                  },
                                ),
                              ],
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
        padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 10.0),
        child: Row(
          children: [
            Icon(
              icon,
              size: 16,
              color: isActive ? const Color(0xFF06B6D4) : Colors.white30,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                name,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: isActive ? Colors.white : Colors.white38,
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
}
