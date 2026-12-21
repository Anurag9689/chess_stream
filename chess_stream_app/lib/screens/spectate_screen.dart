import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:chessground/chessground.dart' as cg;
import 'package:dartchess/dartchess.dart' as dc;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../config/app_config.dart';
import '../services/auth_service.dart';
import '../services/board_preferences.dart';
import '../services/chess_ai_engine.dart';
import '../services/chess_game_engine.dart';
import '../widgets/app_toast.dart';
import '../widgets/board_theme_sheet.dart';
import '../widgets/bot_emoji_feed.dart';

/// Read-only live match spectator screen (strictly chess board, moves & clocks —
/// zero video, zero audio, zero chat) with an optional 100% client-side live
/// Lichess evaluation meter and MultiPV engine lines!
class SpectateScreen extends StatefulWidget {
  final String roomId;
  final String sessionName;
  final int gameMinutes;
  final int incrementSeconds;
  final int initialSpectators;
  final int maxSpectators;
  @visibleForTesting
  final String? previewPgn;

  const SpectateScreen({
    super.key,
    required this.roomId,
    required this.sessionName,
    this.gameMinutes = 10,
    this.incrementSeconds = 0,
    this.initialSpectators = 1,
    this.maxSpectators = 3,
    this.previewPgn,
  });

  @override
  State<SpectateScreen> createState() => _SpectateScreenState();
}

class _SpectateScreenState extends State<SpectateScreen> {
  final ChessGameEngine _engine = ChessGameEngine();
  final ChessAiEngine _aiEngine = ChessAiEngine();
  late final cg.ChessboardController _boardController;
  BoardPreferences _boardPrefs = const BoardPreferences();

  dc.Side _orientation = dc.Side.white;
  int? _viewingPly;

  WebSocketChannel? _ws;
  StreamSubscription? _wsSub;
  Timer? _pingTimer;
  Timer? _clockTimer;

  bool _connecting = true;
  bool _matchEnded = false;
  String? _error;
  String _statusMessage = 'Connecting to live board...';
  String _result = '*';

  late int _spectators;
  late int _maxSpectators;
  late int _whiteMs;
  late int _blackMs;
  int? _lastUpdateAtMs;
  bool _isGameOver = false;

  // Toggleable client-side Live Evaluation Meter + MultiPV Engine Lines
  bool _showLiveEval = true;
  bool _analyzing = false;
  int _evalWhiteCp = 0;
  int? _mateWhite;
  List<EngineLine> _lines = const [];
  EngineCancelToken? _analysisCancel;

  final ScrollController _moveScroll = ScrollController();

  int get _activePly => _viewingPly ?? _engine.ply;
  bool get _isViewingPast => _viewingPly != null && _viewingPly! < _engine.ply;
  bool get _hasClock => widget.gameMinutes > 0 || widget.incrementSeconds > 0;
  bool get _clockTicking =>
      _hasClock && !_isGameOver && !_matchEnded && _engine.ply >= 1 && _lastUpdateAtMs != null;

  int get _liveWhiteMs {
    if (_clockTicking && _engine.turn == dc.Side.white) {
      final elapsed = DateTime.now().millisecondsSinceEpoch - _lastUpdateAtMs!;
      return max(0, _whiteMs - max(0, elapsed));
    }
    return max(0, _whiteMs);
  }

  int get _liveBlackMs {
    if (_clockTicking && _engine.turn == dc.Side.black) {
      final elapsed = DateTime.now().millisecondsSinceEpoch - _lastUpdateAtMs!;
      return max(0, _blackMs - max(0, elapsed));
    }
    return max(0, _blackMs);
  }

  @override
  void initState() {
    super.initState();
    _spectators = widget.initialSpectators;
    _maxSpectators = widget.maxSpectators;
    final initMs = widget.gameMinutes * 60 * 1000;
    _whiteMs = initMs;
    _blackMs = initMs;

    if (widget.previewPgn != null) {
      _engine.loadFromSanString(widget.previewPgn!);
      _connecting = false;
      _statusMessage = 'Live · Move ${_engine.ply}';
      _evalWhiteCp = _aiEngine.evaluateWhiteCp(_engine.position);
      _boardController = cg.ChessboardController(game: _buildGameData());
      return;
    }

    _boardController = cg.ChessboardController(game: _buildGameData());
    unawaited(_loadPrefs());
    unawaited(_connectSpectateWS());

    _clockTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted && _clockTicking) {
        setState(() {});
      }
    });
  }

  Future<void> _loadPrefs() async {
    final loaded = await BoardPreferences.load();
    if (!mounted) return;
    setState(() => _boardPrefs = loaded);
  }

  cg.GameData _buildGameData() {
    final pos = _engine.positionAtPly(_activePly);
    final shownLast = _engine.moveAtPly(_activePly);
    return cg.GameData(
      fen: pos.fen,
      playerSide: cg.PlayerSide.none, // Strictly read-only spectator board!
      sideToMove: pos.turn,
      validMoves: const {},
      lastMove: shownLast,
      kingSquareInCheck: pos.isCheck ? pos.board.kingOf(pos.turn) : null,
    );
  }

  void _syncBoard({bool animate = true}) {
    _boardController.updatePosition(
      _buildGameData(),
      animate: animate,
      resetPremove: true,
    );
  }

  Set<cg.Shape> _buildEvalShapes() {
    if (!_showLiveEval || !_boardPrefs.showBestMoveArrows || _lines.isEmpty) {
      return const {};
    }
    final best = _lines.first.firstMove;
    if (best is! dc.NormalMove) return const {};
    return {
      cg.Arrow(
        color: const Color(0xCC22C55E),
        orig: best.from,
        dest: best.to,
        scale: 1.0,
      ),
    };
  }

  Future<void> _connectSpectateWS() async {
    try {
      final token = await AuthService.getToken();
      if (token == null || token.isEmpty) {
        setState(() {
          _connecting = false;
          _error = 'Session expired. Please go back and re-verify.';
        });
        return;
      }
      final base = AppConfig.backendUrl;
      final wsBase = base.startsWith('https://')
          ? base.replaceFirst('https://', 'wss://')
          : base.replaceFirst('http://', 'ws://');
      final uri = Uri.parse(
        '$wsBase/ws/spectate?room_id=${Uri.encodeQueryComponent(widget.roomId)}&token=${Uri.encodeQueryComponent(token)}',
      );
      _ws = WebSocketChannel.connect(uri);
      await _ws!.ready;
      if (!mounted) return;

      setState(() {
        _connecting = false;
        _statusMessage = 'Watching live — waiting for next move...';
      });

      _pingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        try {
          _ws?.sink.add(jsonEncode({'type': 'ping'}));
        } catch (_) {}
      });

      _wsSub = _ws!.stream.listen(
        _handleMessage,
        onError: (_) {
          if (!mounted) return;
          setState(() {
            _connecting = false;
            _error ??= 'Could not connect to live match (spectator limit may be full or match ended).';
          });
        },
        onDone: () {
          if (!mounted) return;
          setState(() {
            _matchEnded = true;
            _statusMessage = 'Live stream ended.';
          });
        },
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _connecting = false;
        _error = 'Unable to watch match right now (max 3 spectators or match ended).';
      });
    }
  }

  void _handleMessage(dynamic raw) {
    if (!mounted) return;
    try {
      final decoded = jsonDecode(raw.toString());
      if (decoded is! Map<String, dynamic>) return;
      final type = decoded['type'];

      if (type == 'pong') return;

      if (type == 'spectator_welcome') {
        setState(() {
          _spectators = (decoded['spectators'] as num?)?.toInt() ?? _spectators;
          _maxSpectators =
              (decoded['max_spectators'] as num?)?.toInt() ?? _maxSpectators;
        });
      } else if (type == 'spectator_count') {
        setState(() {
          _spectators = (decoded['count'] as num?)?.toInt() ?? _spectators;
        });
      } else if (type == 'match_ended') {
        setState(() {
          _matchEnded = true;
          _isGameOver = true;
          _statusMessage = decoded['reason']?.toString() ?? 'Match ended.';
        });
      } else if (type == 'spectator_state') {
        final uciHist = (decoded['uci_history'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [];
        final fen = decoded['fen'] as String?;
        final wMs = (decoded['white_ms'] as num?)?.toInt();
        final bMs = (decoded['black_ms'] as num?)?.toInt();
        final over = decoded['game_over'] == true;
        final res = decoded['result'] as String? ?? '*';
        final st = decoded['status'] as String?;

        final prevPly = _engine.ply;
        final wasFollowingLive = !_isViewingPast;

        if (uciHist.isNotEmpty) {
          _engine.loadFromUciHistory(uciHist, fallbackFen: fen);
        } else if (fen != null && fen.isNotEmpty) {
          _engine.loadFen(fen);
        }

        setState(() {
          if (wMs != null) _whiteMs = max(0, wMs);
          if (bMs != null) _blackMs = max(0, bMs);
          _isGameOver = over || _engine.isGameOver;
          _result = res;
          _lastUpdateAtMs =
              _isGameOver ? null : DateTime.now().millisecondsSinceEpoch;
          if (wasFollowingLive) _viewingPly = null;
          _statusMessage = (st != null && st.isNotEmpty)
              ? st
              : (_isGameOver
                  ? (_engine.gameOverMessage ?? 'Game Over')
                  : '${_engine.turn == dc.Side.white ? "White" : "Black"} to move');
          _syncBoard(animate: _engine.ply == prevPly + 1 && wasFollowingLive);
        });

        if (wasFollowingLive) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_moveScroll.hasClients) {
              _moveScroll.animateTo(
                _moveScroll.position.maxScrollExtent,
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOut,
              );
            }
          });
        }

        if (_showLiveEval && wasFollowingLive) {
          unawaited(_runLiveEvaluation());
        }
      }
    } catch (_) {}
  }

  Future<void> _runLiveEvaluation() async {
    if (!_showLiveEval) return;
    _analysisCancel?.cancel();
    final cancel = EngineCancelToken();
    _analysisCancel = cancel;

    final pos = _engine.positionAtPly(_activePly);
    setState(() {
      _analyzing = true;
    });

    final computed = await _aiEngine.analyzePositionMultiPv(
      pos,
      depth: _boardPrefs.engineDepth,
      multiPv: _boardPrefs.engineMultiPv,
      cancel: cancel,
    );
    if (!mounted || cancel.isCancelled) return;
    setState(() {
      _analyzing = false;
      _lines = computed;
      if (computed.isNotEmpty) {
        _evalWhiteCp = computed.first.scoreWhiteCp;
        _mateWhite = computed.first.mateInWhite;
      } else {
        _evalWhiteCp = _aiEngine.evaluateWhiteCp(pos);
        _mateWhite = null;
      }
    });
  }

  void _jumpToPly(int target) {
    final clamped = target.clamp(0, _engine.ply);
    setState(() {
      _viewingPly = clamped == _engine.ply ? null : clamped;
      _syncBoard(animate: false);
    });
    if (_showLiveEval) {
      unawaited(_runLiveEvaluation());
    }
  }

  void _openSettings() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Center(
        heightFactor: 1.0,
        child: BoardThemeSheet(
          initial: _boardPrefs,
          focusEngineSection: true,
          onChanged: (next) {
            final changed = next.engineDepth != _boardPrefs.engineDepth ||
                next.engineMultiPv != _boardPrefs.engineMultiPv;
            setState(() => _boardPrefs = next);
            if (changed && _showLiveEval) {
              unawaited(_runLiveEvaluation());
            }
          },
        ),
      ),
    );
  }

  Future<void> _copyPgn() async {
    final pgn = _engine.exportPgn(
      whiteName: 'White Player',
      blackName: 'Black Player',
      minutes: widget.gameMinutes,
      incrementSeconds: widget.incrementSeconds,
      result: _result,
    );
    await Clipboard.setData(ClipboardData(text: pgn));
    if (mounted) {
      AppToast.showSuccess(context, 'Match PGN copied to clipboard!');
    }
  }

  String _fmt(int ms) {
    final s = (ms ~/ 1000).clamp(0, 359999);
    final m = (s ~/ 60).toString().padLeft(2, '0');
    final r = (s % 60).toString().padLeft(2, '0');
    return '$m:$r';
  }

  @override
  void dispose() {
    _analysisCancel?.cancel();
    _pingTimer?.cancel();
    _clockTimer?.cancel();
    unawaited(_wsSub?.cancel());
    try {
      _ws?.sink.close();
    } catch (_) {}
    _moveScroll.dispose();
    _boardController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_connecting) {
      return const Scaffold(
        backgroundColor: Color(0xFF0F172A),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF06B6D4)),
              ),
              SizedBox(height: 18),
              Text(
                'Joining live match as spectator...',
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 15),
              ),
            ],
          ),
        ),
      );
    }

    if (_error != null) {
      return Scaffold(
        backgroundColor: Color(0xFF0F172A),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.visibility_off,
                    color: Colors.amberAccent, size: 54),
                const SizedBox(height: 16),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 15),
                ),
                const SizedBox(height: 20),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF7C3AED),
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Back to Dashboard'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final topSide = _orientation == dc.Side.white ? dc.Side.black : dc.Side.white;
    final botSide = _orientation;

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isWide =
                constraints.maxWidth >= 820 && constraints.maxWidth > constraints.maxHeight;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildTopBar(),
                Expanded(
                  child: isWide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              flex: 7,
                              child: _buildBoardColumn(topSide, botSide),
                            ),
                            SizedBox(
                              width: min(360.0, constraints.maxWidth * 0.34),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(0, 8, 10, 8),
                                child: _buildEnginePanel(),
                              ),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              flex: _showLiveEval ? 7 : 10,
                              child: _buildBoardColumn(topSide, botSide),
                            ),
                            if (_showLiveEval)
                              Expanded(
                                flex: 3,
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                                  child: _buildEnginePanel(),
                                ),
                              ),
                          ],
                        ),
                ),
                _buildMoveStrip(),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: const BoxDecoration(
        color: Color(0xFF0B1120),
        border: Border(bottom: BorderSide(color: Color(0xFF1E293B))),
      ),
      child: Row(
        children: [
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            icon: const Icon(Icons.arrow_back_ios_new,
                size: 16, color: Colors.white),
            onPressed: () => Navigator.pop(context),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.redAccent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.redAccent.withValues(alpha: 0.6)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.visibility, size: 12, color: Colors.redAccent),
                const SizedBox(width: 4),
                Text(
                  'LIVE $_spectators/$_maxSpectators',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    color: Colors.redAccent,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.sessionName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ),
          // Live Eval Meter Toggle
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              setState(() => _showLiveEval = !_showLiveEval);
              if (_showLiveEval) unawaited(_runLiveEvaluation());
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: _showLiveEval
                    ? const Color(0xFF06B6D4).withValues(alpha: 0.2)
                    : const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _showLiveEval
                      ? const Color(0xFF06B6D4)
                      : const Color(0xFF334155),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.analytics_outlined,
                    size: 15,
                    color: _showLiveEval
                        ? const Color(0xFF06B6D4)
                        : Colors.white60,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Eval',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: _showLiveEval
                          ? const Color(0xFF06B6D4)
                          : Colors.white60,
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: 'Flip board',
            icon: const Icon(Icons.flip, size: 20, color: Colors.white70),
            onPressed: () => setState(() => _orientation = _orientation.opposite),
          ),
          IconButton(
            tooltip: 'Engine & Board Settings',
            icon: const Icon(Icons.settings, size: 20, color: Colors.white70),
            onPressed: _openSettings,
          ),
        ],
      ),
    );
  }

  Widget _buildBoardColumn(dc.Side topSide, dc.Side botSide) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPlayerStrip(topSide),
        Expanded(
          child: LayoutBuilder(
            builder: (_, box) {
              final evalW = _showLiveEval ? 22.0 : 0.0;
              final gap = _showLiveEval ? 4.0 : 0.0;
              final size = max(140.0, min(box.maxWidth - evalW - gap, box.maxHeight));
              return Center(
                child: SizedBox(
                  width: size + evalW + gap,
                  height: size,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_showLiveEval) ...[
                        EvalBarWidget(
                          evalWhiteCp: _evalWhiteCp,
                          mateInWhite: _mateWhite,
                          flipped: _orientation == dc.Side.black,
                          width: evalW,
                        ),
                        SizedBox(width: gap),
                      ],
                      SizedBox(
                        width: size,
                        height: size,
                        child: cg.Chessboard(
                          size: size,
                          orientation: _orientation,
                          controller: _boardController,
                          shapes: _buildEvalShapes(),
                          settings: cg.ChessboardSettings(
                            colorScheme: _boardPrefs.theme.scheme,
                            pieceAssets: _boardPrefs.pieceSet.assets,
                            enableCoordinates: _boardPrefs.showCoordinates,
                            enablePremoves: false,
                            animationDuration:
                                const Duration(milliseconds: 180),
                            showLastMove: true,
                            showValidMoves: false,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        _buildPlayerStrip(botSide),
      ],
    );
  }

  Widget _buildPlayerStrip(dc.Side side) {
    final isW = side == dc.Side.white;
    final pos = _engine.positionAtPly(_activePly);
    final captured = _engine.capturedPiecesBy(side, forPosition: pos);
    final mat = _engine.materialAdvantage(side, forPosition: pos);
    final ms = isW ? _liveWhiteMs : _liveBlackMs;
    final active = _clockTicking && _engine.turn == side;

    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      color: const Color(0xFF111827),
      child: Row(
        children: [
          Icon(
            Icons.circle,
            size: 10,
            color: isW ? Colors.white : const Color(0xFF64748B),
          ),
          const SizedBox(width: 7),
          Text(
            isW ? 'White' : 'Black',
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: CapturedPiecesRow(
                capturedRoles: captured,
                capturedPieceColor: side.opposite,
                materialAdvantage: mat,
                pieceAssets: _boardPrefs.pieceSet.assets,
              ),
            ),
          ),
          if (_hasClock)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: active ? const Color(0xFF0E7490) : const Color(0xFF1F2937),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: active ? const Color(0xFF22D3EE) : Colors.white12,
                ),
              ),
              child: Text(
                _fmt(ms),
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  fontFamily: 'monospace',
                  color: active ? Colors.white : Colors.white60,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEnginePanel() {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFF06B6D4).withValues(alpha: 0.6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.psychology, size: 17, color: Color(0xFF06B6D4)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Live Client Engine · D${_boardPrefs.engineDepth} · ${_boardPrefs.engineMultiPv} Lines',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
              if (_engine.history.isNotEmpty)
                TextButton(
                  onPressed: _copyPgn,
                  style: TextButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    minimumSize: Size.zero,
                  ),
                  child: const Text(
                    'PGN',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Color(0xFF06B6D4),
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            _statusMessage,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11.5, color: Colors.white70),
          ),
          const Divider(height: 10, color: Colors.white12),
          Expanded(
            child: _analyzing && _lines.isEmpty
                ? const Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : _lines.isEmpty
                    ? const Center(
                        child: Text(
                          'Live evaluation runs on your device (zero server load).',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12, color: Colors.white54),
                        ),
                      )
                    : ListView.builder(
                        padding: EdgeInsets.zero,
                        itemCount: _lines.length,
                        itemBuilder: (_, idx) {
                          final line = _lines[idx];
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 5),
                            child: Row(
                              children: [
                                Container(
                                  width: 44,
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
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    line.sanMoves.join(' '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12.5,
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

  Widget _buildMoveStrip() {
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      color: const Color(0xFF0B1120),
      child: Row(
        children: [
          _btn(Icons.first_page, _activePly > 0 ? () => _jumpToPly(0) : null),
          _btn(Icons.chevron_left,
              _activePly > 0 ? () => _jumpToPly(_activePly - 1) : null),
          Expanded(
            child: _engine.history.isEmpty
                ? Center(
                    child: Text(
                      _statusMessage,
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white60),
                    ),
                  )
                : ListView.builder(
                    controller: _moveScroll,
                    scrollDirection: Axis.horizontal,
                    itemCount: _engine.history.length,
                    itemBuilder: (_, idx) {
                      final rec = _engine.history[idx];
                      final sel = _activePly == rec.ply;
                      return GestureDetector(
                        onTap: () => _jumpToPly(rec.ply),
                        child: Container(
                          margin: const EdgeInsets.symmetric(
                              horizontal: 3, vertical: 5),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: sel
                                ? const Color(0xFF7C3AED)
                                : const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            rec.ply.isOdd
                                ? '${(rec.ply + 1) ~/ 2}.${rec.san}'
                                : rec.san,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight:
                                  sel ? FontWeight.bold : FontWeight.w500,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (_isViewingPast)
            TextButton(
              onPressed: () => _jumpToPly(_engine.ply),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
              ),
              child: const Text(
                'LIVE',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w900,
                  color: Colors.redAccent,
                ),
              ),
            ),
          _btn(Icons.chevron_right,
              _activePly < _engine.ply ? () => _jumpToPly(_activePly + 1) : null),
          _btn(Icons.last_page,
              _activePly < _engine.ply ? () => _jumpToPly(_engine.ply) : null),
        ],
      ),
    );
  }

  Widget _btn(IconData icon, VoidCallback? onTap) {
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
}
