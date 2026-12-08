import 'package:dartchess/dartchess.dart';

/// Immutable record of a single half-move (ply) played in a match.
class MoveRecord {
  final int ply;
  final String uci;
  final String san;
  final String fen;
  final Move move;
  final Position positionAfter;

  const MoveRecord({
    required this.ply,
    required this.uci,
    required this.san,
    required this.fen,
    required this.move,
    required this.positionAfter,
  });
}

/// Pure-Dart authoritative chess engine powered by Lichess's `dartchess`.
///
/// Tracks legal moves, SAN/UCI history, threefold repetition, 50-move draw,
/// captured pieces, material balance, ply scrubbing, and PGN export with
/// zero backend dependency.
class ChessGameEngine {
  Position _position = Chess.initial;
  final List<MoveRecord> _history = [];
  final Map<String, int> _repetitionCounts = {};

  ChessGameEngine() {
    _recordRepetition(_position);
  }

  Position get position => _position;
  List<MoveRecord> get history => List.unmodifiable(_history);
  int get ply => _history.length;
  Side get turn => _position.turn;
  String get fen => _position.fen;
  bool get isCheck => _position.isCheck;
  Move? get lastMove => _history.isEmpty ? null : _history.last.move;

  Square? get kingSquareInCheck =>
      _position.isCheck ? _position.board.kingOf(_position.turn) : null;

  Map<Square, Set<Square>> get validMoves => makeLegalMoves(_position);

  List<String> get uciHistory => _history.map((e) => e.uci).toList(growable: false);

  bool get isThreefoldRepetition =>
      (_repetitionCounts[_positionKey(_position)] ?? 0) >= 3;

  bool get isFiftyMoveRule => _position.halfmoves >= 100;

  bool get isGameOver =>
      _position.isGameOver || isThreefoldRepetition || isFiftyMoveRule;

  String? get gameOverMessage {
    if (_position.isCheckmate) {
      final winner = _position.turn == Side.white ? 'Black' : 'White';
      return 'Checkmate! $winner wins!';
    }
    if (_position.isStalemate) return 'Game Drawn (Stalemate)';
    if (_position.isInsufficientMaterial) {
      return 'Game Drawn (Insufficient material)';
    }
    if (isThreefoldRepetition) return 'Game Drawn (Threefold repetition)';
    if (isFiftyMoveRule) return 'Game Drawn (50-move rule)';
    if (_position.isGameOver) return 'Game Over';
    return null;
  }

  /// Resets the engine back to the standard initial chess position.
  void reset() {
    _position = Chess.initial;
    _history.clear();
    _repetitionCounts.clear();
    _recordRepetition(_position);
  }

  /// Validates and plays [move]. Returns the created [MoveRecord], or `null` if illegal.
  MoveRecord? playMove(Move move) {
    final normalized = move is NormalMove ? _position.normalizeMove(move) : move;
    final candidate = _position.isLegal(move)
        ? move
        : (_position.isLegal(normalized) ? normalized : null);
    if (candidate == null) return null;

    final (nextPos, san) = _position.makeSan(candidate);
    final record = MoveRecord(
      ply: _history.length + 1,
      uci: move.uci,
      san: san,
      fen: nextPos.fen,
      move: move,
      positionAfter: nextPos,
    );
    _position = nextPos;
    _history.add(record);
    _recordRepetition(nextPos);
    return record;
  }

  /// Parses a UCI move string (e.g., `e2e4`, `e7e8q`) and plays it if legal.
  MoveRecord? playUci(String uci) {
    final parsed = Move.parse(uci.trim());
    if (parsed == null) return null;
    return playMove(parsed);
  }

  /// Parses a SAN move string (e.g., `Nf3`, `O-O`, `e8=Q`) and plays it if legal.
  MoveRecord? playSan(String san) {
    final parsed = _position.parseSan(san.trim());
    if (parsed == null) return null;
    return playMove(parsed);
  }

  /// Replays a list of UCI moves from the starting position. Falls back to [fallbackFen] if needed.
  bool loadFromUciHistory(List<String> ucis, {String? fallbackFen}) {
    reset();
    bool allValid = true;
    for (final raw in ucis) {
      if (raw.trim().isEmpty) continue;
      if (playUci(raw) == null) {
        allValid = false;
        break;
      }
    }
    if (allValid && (fallbackFen == null || fallbackFen.isEmpty || _position.fen == fallbackFen)) {
      return true;
    }
    if (fallbackFen != null && fallbackFen.trim().isNotEmpty) {
      return loadFen(fallbackFen);
    }
    return allValid;
  }

  /// Loads a space-separated SAN/PGN move string (e.g., `1. e4 e5 2. Nf3 Nc6`).
  bool loadFromSanString(String pgnText) {
    reset();
    final tokens = pgnText
        .replaceAll(RegExp(r'\{[^}]*\}'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) =>
            t.isNotEmpty &&
            !RegExp(r'^\d+\.+$').hasMatch(t) &&
            t != '1-0' &&
            t != '0-1' &&
            t != '1/2-1/2' &&
            t != '*');
    for (final tok in tokens) {
      if (playSan(tok) == null) return false;
    }
    return true;
  }

  /// Loads an arbitrary FEN directly (used as a last-resort sync fallback).
  bool loadFen(String fenStr) {
    try {
      final setup = Setup.parseFen(fenStr.trim());
      final pos = Chess.fromSetup(setup);
      _position = pos;
      _history.clear();
      _repetitionCounts.clear();
      _recordRepetition(pos);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Returns the [Position] at [targetPly] (`0` = initial position).
  Position positionAtPly(int targetPly) {
    if (targetPly <= 0 || _history.isEmpty) return Chess.initial;
    final idx = targetPly.clamp(1, _history.length) - 1;
    return _history[idx].positionAfter;
  }

  /// Returns the [Move] played at [targetPly], or `null` at ply `0`.
  Move? moveAtPly(int targetPly) {
    if (targetPly <= 0 || _history.isEmpty) return null;
    final idx = targetPly.clamp(1, _history.length) - 1;
    return _history[idx].move;
  }

  /// Pieces captured by [capturingSide] (i.e. missing from opponent's board),
  /// sorted from highest value (Queen) to lowest (Pawn).
  List<Role> capturedPiecesBy(Side capturingSide, {Position? forPosition}) {
    final pos = forPosition ?? _position;
    final victimSide = capturingSide.opposite;
    final victimSquares = pos.board.bySide(victimSide);

    const startCounts = <Role, int>{
      Role.queen: 1,
      Role.rook: 2,
      Role.bishop: 2,
      Role.knight: 2,
      Role.pawn: 8,
    };

    final captured = <Role>[];
    for (final entry in startCounts.entries) {
      final remaining = (victimSquares & pos.board.byRole(entry.key)).size;
      final missing = entry.value - remaining;
      for (int i = 0; i < missing; i++) {
        captured.add(entry.key);
      }
    }
    return captured;
  }

  /// Positive integer material advantage for [side] (returns 0 if equal or behind).
  int materialAdvantage(Side side, {Position? forPosition}) {
    final pos = forPosition ?? _position;
    final whiteMat = _sideMaterial(pos, Side.white);
    final blackMat = _sideMaterial(pos, Side.black);
    final diff = side == Side.white ? whiteMat - blackMat : blackMat - whiteMat;
    return diff > 0 ? diff : 0;
  }

  int _sideMaterial(Position pos, Side side) {
    final sideSq = pos.board.bySide(side);
    return (sideSq & pos.board.pawns).size * 1 +
        (sideSq & pos.board.knights).size * 3 +
        (sideSq & pos.board.bishops).size * 3 +
        (sideSq & pos.board.rooks).size * 5 +
        (sideSq & pos.board.queens).size * 9;
  }

  /// Exports a clean standard PGN string for Lichess analysis or archiving.
  String exportPgn({
    required String whiteName,
    required String blackName,
    required int minutes,
    required int incrementSeconds,
    String result = '*',
  }) {
    final now = DateTime.now().toUtc();
    final dateStr =
        '${now.year.toString().padLeft(4, '0')}.${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';
    final buf = StringBuffer()
      ..writeln('[Event "Chess Stream Arena Live Match"]')
      ..writeln('[Site "https://chess.feignbird.live"]')
      ..writeln('[Date "$dateStr"]')
      ..writeln('[White "$whiteName"]')
      ..writeln('[Black "$blackName"]')
      ..writeln('[TimeControl "${minutes * 60}+$incrementSeconds"]')
      ..writeln('[Result "$result"]')
      ..writeln();

    for (int i = 0; i < _history.length; i++) {
      if (i.isEven) {
        buf.write('${(i ~/ 2) + 1}. ');
      }
      buf.write('${_history[i].san} ');
    }
    buf.write(result);
    return buf.toString().trim();
  }

  String _positionKey(Position pos) {
    final parts = pos.fen.split(' ');
    return parts.length >= 4 ? parts.take(4).join(' ') : pos.fen;
  }

  void _recordRepetition(Position pos) {
    final key = _positionKey(pos);
    _repetitionCounts[key] = (_repetitionCounts[key] ?? 0) + 1;
  }
}
