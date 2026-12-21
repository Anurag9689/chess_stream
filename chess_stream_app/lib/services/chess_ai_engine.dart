import 'dart:async';
import 'dart:math';
import 'package:dartchess/dartchess.dart';
import 'package:flutter/material.dart';
import 'chess_game_engine.dart';

/// 3-Star Bot Assistance Mode controlling hints, messages, and emoji mood tells.
enum BotAssistMode {
  oneStar(
    stars: 1,
    shortLabel: '1★ Guided',
    description: 'Full coach: reactive emojis + bot messages + Hint button',
    allowEmojiMood: true,
    allowMessages: true,
    allowHints: true,
  ),
  twoStars(
    stars: 2,
    shortLabel: '2★ Emote Only',
    description: 'Reactive emoji moods only — no messages, no hints',
    allowEmojiMood: true,
    allowMessages: false,
    allowHints: false,
  ),
  threeStars(
    stars: 3,
    shortLabel: '3★ Pure Mode',
    description: 'Poker face — no emoji changes, no messages, no hints',
    allowEmojiMood: false,
    allowMessages: false,
    allowHints: false,
  );

  final int stars;
  final String shortLabel;
  final String description;
  final bool allowEmojiMood;
  final bool allowMessages;
  final bool allowHints;

  const BotAssistMode({
    required this.stars,
    required this.shortLabel,
    required this.description,
    required this.allowEmojiMood,
    required this.allowMessages,
    required this.allowHints,
  });

  String get starIcons => '★' * stars;
}

/// Selectable Bot personality & rating tier (600 → 2100 Elo).
class BotProfile {
  final String id;
  final String name;
  final int rating;
  final String tagline;
  final String baseEmoji;
  final int searchDepth;
  final int noiseCp; // Random eval jitter in centipawns to mimic human level
  final double blunderChance; // Probability of picking a suboptimal top-4 move
  final Color accentColor;

  const BotProfile({
    required this.id,
    required this.name,
    required this.rating,
    required this.tagline,
    required this.baseEmoji,
    required this.searchDepth,
    required this.noiseCp,
    required this.blunderChance,
    required this.accentColor,
  });
}

const List<BotProfile> kBotProfiles = [
  BotProfile(
    id: 'kitten_600',
    name: 'Casual Kitten',
    rating: 600,
    tagline: 'Friendly beginner — misses tactics & leaves pieces loose',
    baseEmoji: '😺',
    searchDepth: 1,
    noiseCp: 260,
    blunderChance: 0.42,
    accentColor: Color(0xFF4ADE80),
  ),
  BotProfile(
    id: 'rookie_900',
    name: 'Club Rookie',
    rating: 900,
    tagline: 'Knows basic openings & simple captures',
    baseEmoji: '🦊',
    searchDepth: 2,
    noiseCp: 165,
    blunderChance: 0.25,
    accentColor: Color(0xFF38BDF8),
  ),
  BotProfile(
    id: 'tactician_1200',
    name: 'Tactician Owl',
    rating: 1200,
    tagline: 'Spots forks, pins & basic mates — fun balanced challenge',
    baseEmoji: '🦉',
    searchDepth: 2,
    noiseCp: 75,
    blunderChance: 0.12,
    accentColor: Color(0xFF818CF8),
  ),
  BotProfile(
    id: 'pro_1500',
    name: 'Tournament Lion',
    rating: 1500,
    tagline: 'Solid positional play with sharp tactical calculation',
    baseEmoji: '🦁',
    searchDepth: 3,
    noiseCp: 35,
    blunderChance: 0.05,
    accentColor: Color(0xFFF59E0B),
  ),
  BotProfile(
    id: 'cm_1800',
    name: 'Candidate Eagle',
    rating: 1800,
    tagline: 'Punishes mistakes quickly & defends accurately',
    baseEmoji: '🦅',
    searchDepth: 3,
    noiseCp: 10,
    blunderChance: 0.0,
    accentColor: Color(0xFFF97316),
  ),
  BotProfile(
    id: 'gm_2100',
    name: 'Arena Grandmaster',
    rating: 2100,
    tagline: 'Full-strength deep tactical search with quiescence',
    baseEmoji: '👑',
    searchDepth: 4,
    noiseCp: 0,
    blunderChance: 0.0,
    accentColor: Color(0xFFA855F7),
  ),
];

/// Dynamic expressive emoji mood for the Bot's live video/emoji feed!
class BotMood {
  final String emoji;
  final String label;
  final Color glowColor;
  final double energy; // 0..1 visual animation intensity

  const BotMood({
    required this.emoji,
    required this.label,
    required this.glowColor,
    required this.energy,
  });

  /// Computes mood strictly from the BOT'S perspective (`botAdvantageCp > 0` = bot winning).
  static BotMood fromAdvantage(int botAdvantageCp, {bool isThinking = false}) {
    if (isThinking) {
      if (botAdvantageCp <= -250) {
        return const BotMood(
          emoji: '😓',
          label: 'Looking for a defense...',
          glowColor: Color(0xFFF97316),
          energy: 0.75,
        );
      }
      return const BotMood(
        emoji: '🤔',
        label: 'Calculating...',
        glowColor: Color(0xFF38BDF8),
        energy: 0.45,
      );
    }

    if (botAdvantageCp >= 500) {
      return const BotMood(
        emoji: '🤩',
        label: 'Crushing it!',
        glowColor: Color(0xFFA855F7),
        energy: 1.0,
      );
    }
    if (botAdvantageCp >= 200) {
      return const BotMood(
        emoji: '😄',
        label: 'Very happy!',
        glowColor: Color(0xFF22C55E),
        energy: 0.8,
      );
    }
    if (botAdvantageCp >= 65) {
      return const BotMood(
        emoji: '😊',
        label: 'Feeling good',
        glowColor: Color(0xFF10B981),
        energy: 0.55,
      );
    }
    if (botAdvantageCp > -65) {
      return const BotMood(
        emoji: '🙂',
        label: 'Dead even',
        glowColor: Color(0xFF06B6D4),
        energy: 0.3,
      );
    }
    if (botAdvantageCp > -200) {
      return const BotMood(
        emoji: '😬',
        label: 'Getting tricky...',
        glowColor: Color(0xFFF59E0B),
        energy: 0.6,
      );
    }
    if (botAdvantageCp > -450) {
      return const BotMood(
        emoji: '😰',
        label: 'Tense! Under pressure',
        glowColor: Color(0xFFF97316),
        energy: 0.85,
      );
    }
    return const BotMood(
      emoji: '😱',
      label: 'In big trouble!',
      glowColor: Color(0xFFEF4444),
      energy: 1.0,
    );
  }
}

/// Cooperative cancellation token so rapid move-scrubbing immediately cancels stale searches.
class EngineCancelToken {
  bool isCancelled = false;
  void cancel() => isCancelled = true;
}

/// One principal variation line computed by the client-side engine.
class EngineLine {
  final Move firstMove;
  final List<String> sanMoves;
  final List<String> uciMoves;

  /// Centipawn score from **White's perspective** (`+150` = White up 1.5 pawns).
  final int scoreWhiteCp;

  /// Non-null when forced mate is detected (positive = White mates in N, negative = Black mates in N).
  final int? mateInWhite;

  final int depth;

  const EngineLine({
    required this.firstMove,
    required this.sanMoves,
    required this.uciMoves,
    required this.scoreWhiteCp,
    this.mateInWhite,
    required this.depth,
  });

  String get formattedScore {
    if (mateInWhite != null) {
      final n = mateInWhite!.abs();
      return mateInWhite! > 0 ? '+M$n' : '-M$n';
    }
    final pawns = scoreWhiteCp / 100.0;
    final sign = pawns > 0.04 ? '+' : '';
    return '$sign${pawns.toStringAsFixed(1)}';
  }
}

/// Lichess-style move classification for Post-Match Review.
enum MoveClassification {
  best('Best', '★', Color(0xFF22C55E)),
  good('Good', '✓', Color(0xFF38BDF8)),
  inaccuracy('Inaccuracy', '?!', Color(0xFFFACC15)),
  mistake('Mistake', '?', Color(0xFFFB923C)),
  blunder('Blunder', '??', Color(0xFFEF4444));

  final String label;
  final String symbol;
  final Color color;

  const MoveClassification(this.label, this.symbol, this.color);
}

/// Per-ply engine evaluation & coaching summary produced by Post-Match Review.
class MoveReviewEntry {
  final int ply;
  final String playedSan;
  final Move playedMove;
  final Move? bestMove;
  final String? bestMoveSan;
  final int evalBeforeWhiteCp;
  final int evalAfterWhiteCp;
  final int cpLoss;
  final MoveClassification classification;
  final String explanation;

  const MoveReviewEntry({
    required this.ply,
    required this.playedSan,
    required this.playedMove,
    required this.bestMove,
    required this.bestMoveSan,
    required this.evalBeforeWhiteCp,
    required this.evalAfterWhiteCp,
    required this.cpLoss,
    required this.classification,
    required this.explanation,
  });
}

/// Aggregate accuracy & classification counts for a reviewed match.
class GameReviewSummary {
  final List<MoveReviewEntry> entries;
  final double whiteAccuracy;
  final double blackAccuracy;
  final Map<MoveClassification, int> whiteCounts;
  final Map<MoveClassification, int> blackCounts;

  const GameReviewSummary({
    required this.entries,
    required this.whiteAccuracy,
    required this.blackAccuracy,
    required this.whiteCounts,
    required this.blackCounts,
  });

  MoveReviewEntry? entryForPly(int ply) {
    if (ply <= 0 || ply > entries.length) return null;
    return entries[ply - 1];
  }
}

/// Floating tactical coach / threat popup shown during Bot games (and optionally Review).
class TacticalAlert {
  final String title;
  final String message;
  final String emoji;
  final Color color;
  final Move? highlightMove;

  const TacticalAlert({
    required this.title,
    required this.message,
    required this.emoji,
    required this.color,
    this.highlightMove,
  });
}

/// Pure-Dart, zero-backend chess engine & tactical coach powered by Lichess's `dartchess`.
///
/// Runs cleanly on Web (`dart2js`), Wasm, and Android without freezing the UI thread.
class ChessAiEngine {
  static const int _mateScore = 30000;
  static const int _inf = 999999;

  static const Map<Role, int> _pieceValues = {
    Role.pawn: 100,
    Role.knight: 320,
    Role.bishop: 330,
    Role.rook: 500,
    Role.queen: 900,
    Role.king: 20000,
  };

  // Standard PeSTO-inspired piece-square tables (indexed 0 = a8 .. 63 = h1 for White)
  static const List<int> _pawnPst = [
    0, 0, 0, 0, 0, 0, 0, 0,
    50, 50, 50, 50, 50, 50, 50, 50,
    12, 12, 22, 32, 32, 22, 12, 12,
    6, 6, 12, 27, 27, 12, 6, 6,
    0, 0, 4, 24, 24, 4, 0, 0,
    5, -4, -8, 2, 2, -8, -4, 5,
    5, 10, 10, -20, -20, 10, 10, 5,
    0, 0, 0, 0, 0, 0, 0, 0,
  ];

  static const List<int> _knightPst = [
    -50, -40, -30, -30, -30, -30, -40, -50,
    -40, -20, 0, 4, 4, 0, -20, -40,
    -30, 4, 14, 18, 18, 14, 4, -30,
    -30, 6, 18, 22, 22, 18, 6, -30,
    -30, 4, 16, 22, 22, 16, 4, -30,
    -30, 6, 12, 16, 16, 12, 6, -30,
    -40, -20, 0, 6, 6, 0, -20, -40,
    -50, -40, -30, -30, -30, -30, -40, -50,
  ];

  static const List<int> _bishopPst = [
    -20, -10, -10, -10, -10, -10, -10, -20,
    -10, 2, 0, 0, 0, 0, 2, -10,
    -10, 4, 8, 12, 12, 8, 4, -10,
    -10, 6, 8, 14, 14, 8, 6, -10,
    -10, 2, 12, 14, 14, 12, 2, -10,
    -10, 10, 10, 10, 10, 10, 10, -10,
    -10, 6, 0, 0, 0, 0, 6, -10,
    -20, -10, -10, -10, -10, -10, -10, -20,
  ];

  static const List<int> _rookPst = [
    0, 0, 2, 6, 6, 2, 0, 0,
    6, 12, 12, 12, 12, 12, 12, 6,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    0, 0, 4, 10, 10, 4, 0, 0,
  ];

  static const List<int> _queenPst = [
    -20, -10, -10, -5, -5, -10, -10, -20,
    -10, 0, 0, 0, 0, 0, 0, -10,
    -10, 0, 6, 6, 6, 6, 0, -10,
    -5, 0, 6, 8, 8, 6, 0, -5,
    0, 0, 6, 8, 8, 6, 0, -5,
    -10, 5, 6, 6, 6, 6, 0, -10,
    -10, 0, 5, 0, 0, 0, 0, -10,
    -20, -10, -10, -5, -5, -10, -10, -20,
  ];

  static const List<int> _kingMidPst = [
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -20, -30, -30, -40, -40, -30, -30, -20,
    -10, -20, -20, -20, -20, -20, -20, -10,
    20, 20, 0, 0, 0, 0, 20, 20,
    20, 32, 12, 0, 0, 12, 32, 20,
  ];

  static const List<int> _kingEndPst = [
    -40, -30, -20, -15, -15, -20, -30, -40,
    -25, -10, 0, 5, 5, 0, -10, -25,
    -20, 0, 15, 22, 22, 15, 0, -20,
    -15, 5, 22, 30, 30, 22, 5, -15,
    -15, 5, 22, 30, 30, 22, 5, -15,
    -20, 0, 15, 22, 22, 15, 0, -20,
    -25, -10, 0, 5, 5, 0, -10, -25,
    -40, -30, -20, -15, -15, -20, -30, -40,
  ];

  static const Map<String, String> _openingBook = {
    'e2e4 e7e5 g1f3 b8c6 f1c4 f8c5': 'Giuoco Piano (Italian Game)',
    'e2e4 e7e5 g1f3 b8c6 f1c4 g8f6': 'Two Knights Defense',
    'e2e4 e7e5 g1f3 b8c6 f1c4': 'Italian Game',
    'e2e4 e7e5 g1f3 b8c6 f1b5': 'Ruy Lopez (Spanish Opening)',
    'e2e4 e7e5 g1f3 b8c6 d2d4': 'Scotch Game',
    'e2e4 e7e5 f2f4': "King's Gambit",
    'e2e4 e7e5 g1f3 g8f6': "Petrov's Defense",
    'e2e4 e7e5 f1c4': "Bishop's Opening",
    'e2e4 e7e5 d1h5': "Wayward Queen (Watch for Scholar's Mate!)",
    'e2e4 c7c5 g1f3 d7d6 d2d4': 'Open Sicilian Defense',
    'e2e4 c7c5': 'Sicilian Defense',
    'e2e4 e7e6': 'French Defense',
    'e2e4 c7c6': 'Caro-Kann Defense',
    'e2e4 d7d5': 'Scandinavian Defense',
    'e2e4 d7d6': 'Pirc Defense',
    'd2d4 d7d5 c2c4 e7e6': "Queen's Gambit Declined",
    'd2d4 d7d5 c2c4 d5c4': "Queen's Gambit Accepted",
    'd2d4 d7d5 c2c4 c7c6': 'Slav Defense',
    'd2d4 d7d5 c2c4': "Queen's Gambit",
    'd2d4 d7d5 c1f4': 'London System',
    'd2d4 g8f6 c2c4 g7g6': "King's Indian Defense",
    'd2d4 g8f6 c1f4': 'London System',
    'c2c4': 'English Opening',
    'g1f3': 'Réti Opening',
  };

  final Random _rng = Random();
  int _nodes = 0;

  /// Fast static evaluation from **White's perspective** in centipawns.
  int evaluateWhiteCp(Position pos) {
    if (pos.isCheckmate) {
      return pos.turn == Side.white ? -_mateScore : _mateScore;
    }
    if (pos.isStalemate || pos.isInsufficientMaterial) {
      return 0;
    }

    final board = pos.board;
    int score = 0;
    int nonPawnMaterial = 0;
    int whiteBishops = 0;
    int blackBishops = 0;

    for (final sq in board.occupied.squares) {
      final piece = board.pieceAt(sq);
      if (piece == null) continue;
      final isW = piece.color == Side.white;
      final file = sq.file.value;
      final rank = sq.rank.value; // 0 = rank 1, 7 = rank 8
      final pstIdx = isW ? ((7 - rank) * 8 + file) : (rank * 8 + file);

      int val = _pieceValues[piece.role] ?? 0;
      if (piece.role != Role.pawn && piece.role != Role.king) {
        nonPawnMaterial += val;
      }

      switch (piece.role) {
        case Role.pawn:
          val += _pawnPst[pstIdx];
          break;
        case Role.knight:
          val += _knightPst[pstIdx];
          break;
        case Role.bishop:
          val += _bishopPst[pstIdx];
          if (isW) {
            whiteBishops++;
          } else {
            blackBishops++;
          }
          break;
        case Role.rook:
          val += _rookPst[pstIdx];
          break;
        case Role.queen:
          val += _queenPst[pstIdx];
          break;
        case Role.king:
          // Placeholder; king PST added after endgame phase check below
          val = 0;
          break;
      }
      score += isW ? val : -val;
    }

    // Endgame king centralization vs middlegame king shelter
    final bool isEndgame = nonPawnMaterial <= 2600;
    final kingTable = isEndgame ? _kingEndPst : _kingMidPst;
    final wKing = board.kingOf(Side.white);
    if (wKing != null) {
      final idx = (7 - wKing.rank.value) * 8 + wKing.file.value;
      score += kingTable[idx];
    }
    final bKing = board.kingOf(Side.black);
    if (bKing != null) {
      final idx = bKing.rank.value * 8 + bKing.file.value;
      score -= kingTable[idx];
    }

    // Bishop pair bonus
    if (whiteBishops >= 2) score += 32;
    if (blackBishops >= 2) score -= 32;

    // Small tempo bonus for side to move
    score += pos.turn == Side.white ? 10 : -10;
    return score;
  }

  /// Generates all legal moves ordered by MVV-LVA captures & promotions first.
  List<Move> _orderedMoves(Position pos, {bool capturesOnly = false}) {
    final legalMap = makeLegalMoves(pos);
    final moves = <Move>[];
    final board = pos.board;

    legalMap.forEach((orig, dests) {
      final moving = board.pieceAt(orig);
      if (moving == null) return;
      for (final dest in dests) {
        final isCapture = board.pieceAt(dest) != null ||
            (moving.role == Role.pawn && dest == pos.epSquare);
        final isPromo = moving.role == Role.pawn &&
            (dest.rank == Rank.first || dest.rank == Rank.eighth);
        if (capturesOnly && !isCapture && !isPromo) continue;
        if (isPromo) {
          moves.add(NormalMove(from: orig, to: dest, promotion: Role.queen));
          if (!capturesOnly) {
            moves.add(NormalMove(from: orig, to: dest, promotion: Role.knight));
          }
        } else {
          moves.add(NormalMove(from: orig, to: dest));
        }
      }
    });

    moves.sort((a, b) => _moveOrderScore(pos, b).compareTo(_moveOrderScore(pos, a)));
    return moves;
  }

  int _moveOrderScore(Position pos, Move m) {
    if (m is! NormalMove) return 0;
    int s = 0;
    final victim = pos.board.pieceAt(m.to);
    final attacker = pos.board.pieceAt(m.from);
    if (victim != null) {
      s += 10 * (_pieceValues[victim.role] ?? 100) -
          (_pieceValues[attacker?.role] ?? 100);
    }
    if (m.promotion != null) {
      s += (_pieceValues[m.promotion!] ?? 800) * 8;
    }
    // Slight preference for central squares
    final f = m.to.file.value;
    final r = m.to.rank.value;
    if (f >= 2 && f <= 5 && r >= 2 && r <= 5) {
      s += 15;
    }
    return s;
  }

  /// Quiescence search resolves captures so the engine never falls for horizon blunders.
  int _quiesce(Position pos, int alpha, int beta, int qDepth) {
    _nodes++;
    final sideSign = pos.turn == Side.white ? 1 : -1;
    final standPat = evaluateWhiteCp(pos) * sideSign;
    if (standPat >= beta) return beta;
    if (standPat > alpha) alpha = standPat;
    if (qDepth <= 0) return alpha;

    final captures = _orderedMoves(pos, capturesOnly: true);
    for (final move in captures) {
      final next = pos.playUnchecked(move);
      final score = -_quiesce(next, -beta, -alpha, qDepth - 1);
      if (score >= beta) return beta;
      if (score > alpha) alpha = score;
    }
    return alpha;
  }

  /// Cooperative alpha-beta negamax search returning score from side-to-move's perspective + PV.
  Future<(int, List<Move>)> _negamax(
    Position pos,
    int depth,
    int alpha,
    int beta,
    int ply,
    EngineCancelToken? cancel,
  ) async {
    if (cancel?.isCancelled == true) return (0, const <Move>[]);
    _nodes++;
    if (_nodes % 1200 == 0) {
      await Future<void>.delayed(Duration.zero);
      if (cancel?.isCancelled == true) return (0, const <Move>[]);
    }

    if (pos.isCheckmate) {
      return (-_mateScore + ply, const <Move>[]);
    }
    if (pos.isStalemate || pos.isInsufficientMaterial || pos.halfmoves >= 100) {
      return (0, const <Move>[]);
    }
    if (depth <= 0) {
      final q = _quiesce(pos, alpha, beta, 3);
      return (q, const <Move>[]);
    }

    final moves = _orderedMoves(pos);
    if (moves.isEmpty) {
      return (pos.isCheck ? -_mateScore + ply : 0, const <Move>[]);
    }

    int bestScore = -_inf;
    List<Move> bestPv = const <Move>[];

    for (final move in moves) {
      final next = pos.playUnchecked(move);
      final (childScore, childPv) =
          await _negamax(next, depth - 1, -beta, -alpha, ply + 1, cancel);
      if (cancel?.isCancelled == true) return (0, const <Move>[]);
      final score = -childScore;
      if (score > bestScore) {
        bestScore = score;
        bestPv = [move, ...childPv];
      }
      if (score > alpha) {
        alpha = score;
      }
      if (alpha >= beta) {
        break;
      }
    }
    return (bestScore, bestPv);
  }

  /// Analyzes [pos] and returns up to [multiPv] distinct top principal variations!
  Future<List<EngineLine>> analyzePositionMultiPv(
    Position pos, {
    int depth = 3,
    int multiPv = 3,
    EngineCancelToken? cancel,
  }) async {
    _nodes = 0;
    if (pos.isGameOver) return const [];
    final legalMoves = _orderedMoves(pos);
    if (legalMoves.isEmpty) return const [];

    final effectiveDepth = depth.clamp(1, 5);
    final effectiveMultiPv = multiPv.clamp(1, min(5, legalMoves.length));
    final sideSign = pos.turn == Side.white ? 1 : -1;

    final results = <EngineLine>[];
    final excludedUcis = <String>{};

    for (int lineIdx = 0; lineIdx < effectiveMultiPv; lineIdx++) {
      if (cancel?.isCancelled == true) break;

      Move? bestMove;
      int bestScoreSide = -_inf;
      List<Move> bestPv = const [];
      int alpha = -_inf;

      for (final move in legalMoves) {
        if (excludedUcis.contains(move.uci)) continue;
        if (cancel?.isCancelled == true) break;

        final next = pos.playUnchecked(move);
        final (childScore, childPv) = await _negamax(
          next,
          effectiveDepth - 1,
          -_inf,
          -alpha,
          1,
          cancel,
        );
        if (cancel?.isCancelled == true) break;
        final score = -childScore;
        if (score > bestScoreSide || bestMove == null) {
          bestScoreSide = score;
          bestMove = move;
          bestPv = [move, ...childPv];
        }
        if (score > alpha) {
          alpha = score;
        }
      }

      if (bestMove == null || cancel?.isCancelled == true) break;
      excludedUcis.add(bestMove.uci);

      // Build human-readable SAN PV sequence
      final sanList = <String>[];
      final uciList = <String>[];
      Position cur = pos;
      for (final m in bestPv.take(6)) {
        if (!cur.isLegal(m)) break;
        final (nxt, san) = cur.makeSan(m);
        sanList.add(san);
        uciList.add(m.uci);
        cur = nxt;
      }

      final whiteCp = bestScoreSide * sideSign;
      int? mateWhite;
      if (whiteCp.abs() >= _mateScore - 100) {
        final pliesToMate = max(1, _mateScore - whiteCp.abs());
        final movesToMate = (pliesToMate + 1) ~/ 2;
        mateWhite = whiteCp > 0 ? movesToMate : -movesToMate;
      }

      results.add(
        EngineLine(
          firstMove: bestMove,
          sanMoves: sanList,
          uciMoves: uciList,
          scoreWhiteCp: whiteCp,
          mateInWhite: mateWhite,
          depth: effectiveDepth,
        ),
      );
    }

    return results;
  }

  /// Picks a move tuned to [bot]'s Elo tier (600 → 2100) and returns the move + eval!
  Future<({Move move, int evalWhiteCp, List<EngineLine> lines})?> chooseBotMove(
    Position pos,
    BotProfile bot, {
    EngineCancelToken? cancel,
  }) async {
    final multi = bot.blunderChance > 0 || bot.noiseCp > 0 ? 4 : 1;
    final lines = await analyzePositionMultiPv(
      pos,
      depth: bot.searchDepth,
      multiPv: multi,
      cancel: cancel,
    );
    if (lines.isEmpty || cancel?.isCancelled == true) return null;

    // For lower Elo bots, apply controlled noise / occasional natural inaccuracy
    EngineLine chosen = lines.first;
    if (lines.length > 1) {
      if (bot.blunderChance > 0 && _rng.nextDouble() < bot.blunderChance) {
        final pickIdx = 1 + _rng.nextInt(min(lines.length - 1, 3));
        chosen = lines[pickIdx];
      } else if (bot.noiseCp > 0) {
        final sideSign = pos.turn == Side.white ? 1 : -1;
        int bestNoisy = -_inf;
        for (final line in lines) {
          final jitter = _rng.nextInt(bot.noiseCp * 2 + 1) - bot.noiseCp;
          final noisyScore = line.scoreWhiteCp * sideSign + jitter;
          if (noisyScore > bestNoisy) {
            bestNoisy = noisyScore;
            chosen = line;
          }
        }
      }
    }

    return (
      move: chosen.firstMove,
      evalWhiteCp: chosen.scoreWhiteCp,
      lines: lines,
    );
  }

  /// Computes a player Hint with move arrow + human-readable tactical explanation.
  Future<({EngineLine line, TacticalAlert alert})?> computeHint(
    Position pos, {
    int depth = 3,
    EngineCancelToken? cancel,
  }) async {
    final lines = await analyzePositionMultiPv(
      pos,
      depth: depth,
      multiPv: 2,
      cancel: cancel,
    );
    if (lines.isEmpty) return null;
    final best = lines.first;
    final san = best.sanMoves.isNotEmpty ? best.sanMoves.first : best.firstMove.uci;

    String reason = 'Best move (${best.formattedScore})';
    if (best.mateInWhite != null) {
      reason = 'Forces checkmate in ${best.mateInWhite!.abs()}!';
    } else if (san.startsWith('O-O')) {
      reason = 'Castles to safeguard your King (${best.formattedScore})';
    } else if (san.contains('x')) {
      reason = 'Strong capture gaining material (${best.formattedScore})';
    } else if (san.contains('+')) {
      reason = 'Seizes the initiative with check (${best.formattedScore})';
    } else if (best.sanMoves.length >= 2) {
      reason = 'Line: ${best.sanMoves.take(4).join(' ')} (${best.formattedScore})';
    }

    return (
      line: best,
      alert: TacticalAlert(
        title: 'Coach Hint: $san',
        message: reason,
        emoji: '💡',
        color: const Color(0xFF22C55E),
        highlightMove: best.firstMove,
      ),
    );
  }

  /// Inspects the latest move & resulting board for engaging tactical/threat popups!
  TacticalAlert? detectTacticalAlert({
    required Position beforePos,
    required Position afterPos,
    required Move lastMove,
    required String lastSan,
    required List<String> uciHistory,
    required Side humanSide,
    int? evalBeforeWhiteCp,
    int? evalAfterWhiteCp,
  }) {
    // 1. Opening recognition (first 6 plies)
    if (uciHistory.length <= 6) {
      final key = uciHistory.join(' ');
      final openingName = _openingBook[key];
      if (openingName != null) {
        return TacticalAlert(
          title: 'Opening: $openingName',
          message: 'Classic book line — keep developing toward the center!',
          emoji: '📖',
          color: const Color(0xFF38BDF8),
        );
      }
    }

    // 2. Check / Mate alerts
    if (afterPos.isCheckmate) {
      final humanWon = afterPos.turn != humanSide;
      return TacticalAlert(
        title: humanWon ? 'Checkmate! Brilliant!' : 'Checkmate!',
        message: humanWon
            ? 'You delivered the knockout blow with $lastSan!'
            : 'The bot finished the attack with $lastSan.',
        emoji: humanWon ? '🏆' : '⚔️',
        color: humanWon ? const Color(0xFF22C55E) : const Color(0xFFEF4444),
      );
    }

    // 3. Detect Fork created by the moved piece
    if (lastMove is NormalMove) {
      final mover = afterPos.board.pieceAt(lastMove.to);
      if (mover != null && mover.role != Role.king) {
        final enemySide = mover.color.opposite;
        final attackedValuables = <String>[];
        final attacks = attacksBySquare(afterPos.board, lastMove.to, mover);
        for (final sq in attacks.squares) {
          final target = afterPos.board.pieceAt(sq);
          if (target != null && target.color == enemySide) {
            final targetVal = _pieceValues[target.role] ?? 100;
            final moverVal = _pieceValues[mover.role] ?? 100;
            final isDefended = _isSquareDefended(afterPos.board, sq, enemySide);
            if (target.role == Role.king ||
                targetVal > moverVal ||
                (targetVal >= 300 && !isDefended)) {
              attackedValuables.add(_roleName(target.role));
            }
          }
        }
        if (attackedValuables.length >= 2) {
          final isBotMove = mover.color != humanSide;
          return TacticalAlert(
            title: isBotMove ? 'Tactic Alert: Fork!' : 'Nice Fork!',
            message:
                '${_roleName(mover.role)} on ${lastMove.to.name} forks ${attackedValuables.take(2).join(' & ')}!',
            emoji: '🍴',
            color: isBotMove ? const Color(0xFFF97316) : const Color(0xFF22C55E),
            highlightMove: lastMove,
          );
        }
      }
    }

    // 4. Warn human if their high-value piece is hanging right now on their turn
    if (afterPos.turn == humanSide) {
      final botSide = humanSide.opposite;
      Square? mostValuableThreat;
      int highestVal = 0;
      for (final sq in afterPos.board.bySide(humanSide).squares) {
        final p = afterPos.board.pieceAt(sq);
        if (p == null || p.role == Role.pawn || p.role == Role.king) continue;
        final val = _pieceValues[p.role] ?? 0;
        if (val <= highestVal) continue;
        final attackedByBot = _isSquareDefended(afterPos.board, sq, botSide);
        if (!attackedByBot) continue;
        final defendedByHuman = _isSquareDefended(afterPos.board, sq, humanSide);
        if (!defendedByHuman || val >= 500) {
          highestVal = val;
          mostValuableThreat = sq;
        }
      }
      if (mostValuableThreat != null) {
        final p = afterPos.board.pieceAt(mostValuableThreat)!;
        final defended = _isSquareDefended(afterPos.board, mostValuableThreat, humanSide);
        return TacticalAlert(
          title: defended ? 'Threat Warning!' : 'Hanging Piece!',
          message: defended
              ? 'Watch out — your ${_roleName(p.role)} on ${mostValuableThreat.name} is under attack!'
              : 'Your ${_roleName(p.role)} on ${mostValuableThreat.name} is undefended!',
          emoji: '⚠️',
          color: const Color(0xFFF59E0B),
        );
      }
    }

    // 5. Eval swing reactions (Blunder / Great Move)
    if (evalBeforeWhiteCp != null && evalAfterWhiteCp != null) {
      final humanSign = humanSide == Side.white ? 1 : -1;
      final humanDelta = (evalAfterWhiteCp - evalBeforeWhiteCp) * humanSign;
      final humanJustMoved = beforePos.turn == humanSide;
      if (humanJustMoved && humanDelta <= -230) {
        return TacticalAlert(
          title: 'Whoa — Big Swing!',
          message:
              '$lastSan gave up significant advantage. Tap 💡 Hint or review after the game!',
          emoji: '😬',
          color: const Color(0xFFEF4444),
        );
      }
      if (!humanJustMoved && humanDelta >= 220) {
        return TacticalAlert(
          title: 'Opportunity Spotted!',
          message: 'The bot left a tactical opening — look for a sharp reply!',
          emoji: '🔥',
          color: const Color(0xFF22C55E),
        );
      }
    }

    if (afterPos.isCheck) {
      final humanInCheck = afterPos.turn == humanSide;
      return TacticalAlert(
        title: humanInCheck ? 'Check!' : 'Check Delivered!',
        message: humanInCheck
            ? 'Your King is in check after $lastSan — block, capture, or step aside.'
            : 'Keeping up the pressure with $lastSan!',
        emoji: '⚡',
        color: humanInCheck ? const Color(0xFFF97316) : const Color(0xFF38BDF8),
      );
    }

    return null;
  }

  SquareSet attacksBySquare(Board board, Square sq, Piece piece) {
    return attacks(piece, sq, board.occupied);
  }

  bool _isSquareDefended(Board board, Square target, Side bySide) {
    final attackers = board.attacksTo(target, bySide);
    return attackers.isNotEmpty;
  }

  String _roleName(Role role) {
    switch (role) {
      case Role.king:
        return 'King';
      case Role.queen:
        return 'Queen';
      case Role.rook:
        return 'Rook';
      case Role.bishop:
        return 'Bishop';
      case Role.knight:
        return 'Knight';
      case Role.pawn:
        return 'Pawn';
    }
  }

  /// Runs a full-game Lichess-style post-match review across every ply in [history]!
  Future<GameReviewSummary> reviewFullGame(
    List<MoveRecord> history, {
    int depth = 3,
    void Function(int done, int total)? onProgress,
    EngineCancelToken? cancel,
  }) async {
    final entries = <MoveReviewEntry>[];
    final whiteCounts = {for (final c in MoveClassification.values) c: 0};
    final blackCounts = {for (final c in MoveClassification.values) c: 0};
    final whiteAccs = <double>[];
    final blackAccs = <double>[];

    Position posBefore = Chess.initial;
    final total = history.length;

    for (int i = 0; i < total; i++) {
      if (cancel?.isCancelled == true) break;
      final rec = history[i];
      final bool isWhiteMove = posBefore.turn == Side.white;
      final int sideSign = isWhiteMove ? 1 : -1;

      final bestLines = await analyzePositionMultiPv(
        posBefore,
        depth: depth.clamp(2, 4),
        multiPv: 1,
        cancel: cancel,
      );
      if (cancel?.isCancelled == true) break;

      final EngineLine? bestLine = bestLines.isNotEmpty ? bestLines.first : null;
      final int evalBeforeWhite =
          bestLine?.scoreWhiteCp ?? evaluateWhiteCp(posBefore);

      // Evaluate resulting position after the actual played move
      int evalAfterWhite;
      if (bestLine != null && bestLine.firstMove.uci == rec.uci) {
        evalAfterWhite = evalBeforeWhite;
      } else {
        final afterLines = await analyzePositionMultiPv(
          rec.positionAfter,
          depth: max(1, depth.clamp(2, 4) - 1),
          multiPv: 1,
          cancel: cancel,
        );
        evalAfterWhite = afterLines.isNotEmpty
            ? afterLines.first.scoreWhiteCp
            : evaluateWhiteCp(rec.positionAfter);
      }

      final int cpLoss =
          max(0, (evalBeforeWhite - evalAfterWhite) * sideSign);
      final MoveClassification cls = _classifyLoss(
        cpLoss,
        isExactBest: bestLine != null && bestLine.firstMove.uci == rec.uci,
      );

      final String? bestSan =
          (bestLine != null && bestLine.sanMoves.isNotEmpty)
              ? bestLine.sanMoves.first
              : null;

      String explanation;
      if (cls == MoveClassification.best) {
        explanation = '${rec.san} was the engine\'s top choice!';
      } else if (cls == MoveClassification.good) {
        explanation = bestSan != null && bestSan != rec.san
            ? 'Solid move (${rec.san}). Engine slightly preferred $bestSan.'
            : 'Solid move (${rec.san}).';
      } else if (bestSan != null && bestSan != rec.san) {
        explanation =
            '${cls.label}: ${rec.san} lost ${(cpLoss / 100.0).toStringAsFixed(1)} pawns. Best was $bestSan.';
      } else {
        explanation =
            '${cls.label}: ${rec.san} lost ${(cpLoss / 100.0).toStringAsFixed(1)} pawns.';
      }

      entries.add(
        MoveReviewEntry(
          ply: rec.ply,
          playedSan: rec.san,
          playedMove: rec.move,
          bestMove: bestLine?.firstMove,
          bestMoveSan: bestSan,
          evalBeforeWhiteCp: evalBeforeWhite,
          evalAfterWhiteCp: evalAfterWhite,
          cpLoss: cpLoss,
          classification: cls,
          explanation: explanation,
        ),
      );

      final acc = _moveAccuracy(
        evalBeforeWhite * sideSign,
        evalAfterWhite * sideSign,
      );
      if (isWhiteMove) {
        whiteCounts[cls] = (whiteCounts[cls] ?? 0) + 1;
        whiteAccs.add(acc);
      } else {
        blackCounts[cls] = (blackCounts[cls] ?? 0) + 1;
        blackAccs.add(acc);
      }

      posBefore = rec.positionAfter;
      onProgress?.call(i + 1, total);
    }

    double avg(List<double> list) =>
        list.isEmpty ? 100.0 : list.reduce((a, b) => a + b) / list.length;

    return GameReviewSummary(
      entries: entries,
      whiteAccuracy: avg(whiteAccs),
      blackAccuracy: avg(blackAccs),
      whiteCounts: whiteCounts,
      blackCounts: blackCounts,
    );
  }

  MoveClassification _classifyLoss(int cpLoss, {required bool isExactBest}) {
    if (isExactBest || cpLoss <= 18) return MoveClassification.best;
    if (cpLoss <= 55) return MoveClassification.good;
    if (cpLoss <= 120) return MoveClassification.inaccuracy;
    if (cpLoss <= 240) return MoveClassification.mistake;
    return MoveClassification.blunder;
  }

  /// Lichess win-probability accuracy formula (`0..100`).
  double _moveAccuracy(int cpBeforeMover, int cpAfterMover) {
    double winPct(int cp) {
      final clamped = cp.clamp(-1000, 1000);
      return 50.0 + 50.0 * (2.0 / (1.0 + exp(-0.00368208 * clamped)) - 1.0);
    }

    final drop = max(0.0, winPct(cpBeforeMover) - winPct(cpAfterMover));
    final raw = 103.1668 * exp(-0.04354 * drop) - 3.1669;
    return raw.clamp(0.0, 100.0);
  }
}
