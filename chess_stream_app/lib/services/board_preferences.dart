import 'package:chessground/chessground.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Curated Lichess board color themes bundled directly in `chessground`.
enum ArenaBoardTheme {
  brown('Classic Brown', ChessboardColorScheme.brown),
  blue('Lichess Blue', ChessboardColorScheme.blue),
  green('Tournament Green', ChessboardColorScheme.green),
  wood('Warm Wood', ChessboardColorScheme.wood),
  blueMarble('Blue Marble', ChessboardColorScheme.blueMarble),
  purple('Arena Purple', ChessboardColorScheme.purple),
  ic('IC Classic', ChessboardColorScheme.ic),
  grey('Slate Grey', ChessboardColorScheme.grey),
  maple('Maple', ChessboardColorScheme.maple),
  marble('Emerald Marble', ChessboardColorScheme.marble);

  final String label;
  final ChessboardColorScheme scheme;

  const ArenaBoardTheme(this.label, this.scheme);

  static ArenaBoardTheme fromKey(String? key) {
    for (final t in values) {
      if (t.name == key) return t;
    }
    return ArenaBoardTheme.brown;
  }
}

/// Curated Lichess piece sets bundled in `chessground`.
const List<PieceSet> kArenaPieceSets = [
  PieceSet.cburnett,
  PieceSet.merida,
  PieceSet.alpha,
  PieceSet.california,
  PieceSet.staunty,
  PieceSet.cardinal,
  PieceSet.maestro,
  PieceSet.tatiana,
  PieceSet.caliente,
  PieceSet.pixel,
];

/// Persists client-side Lichess board appearance, engine analysis settings,
/// and default connection preferences locally.
class BoardPreferences {
  static const _kThemeKey = 'arena_board_theme';
  static const _kPieceSetKey = 'arena_piece_set';
  static const _kCoordsKey = 'arena_show_coords';
  static const _kPremovesKey = 'arena_enable_premoves';
  static const _kEngineMultiPvKey = 'arena_engine_multipv';
  static const _kEngineDepthKey = 'arena_engine_depth';
  static const _kShowArrowsKey = 'arena_show_engine_arrows';
  static const _kShowTacticsKey = 'arena_show_tactical_popups';
  static const _kForceP2PKey = 'arena_default_force_p2p';

  final ArenaBoardTheme theme;
  final PieceSet pieceSet;
  final bool showCoordinates;
  final bool enablePremoves;

  /// Number of principal variation lines (1..5) shown in Engine Review / Analysis.
  final int engineMultiPv;

  /// Search depth (2..5) controlling how deeply the local engine thinks.
  final int engineDepth;

  /// Draw green best-move arrows on board during hints & review.
  final bool showBestMoveArrows;

  /// Show floating tactical/threat/blunder coaching popups in bot & review mode.
  final bool showTacticalPopups;

  /// Default preference for forcing Direct P2P Only (24h free, no LiveKit fallback).
  final bool defaultForceP2P;

  const BoardPreferences({
    this.theme = ArenaBoardTheme.brown,
    this.pieceSet = PieceSet.cburnett,
    this.showCoordinates = true,
    this.enablePremoves = true,
    this.engineMultiPv = 3,
    this.engineDepth = 3,
    this.showBestMoveArrows = true,
    this.showTacticalPopups = true,
    this.defaultForceP2P = false,
  });

  BoardPreferences copyWith({
    ArenaBoardTheme? theme,
    PieceSet? pieceSet,
    bool? showCoordinates,
    bool? enablePremoves,
    int? engineMultiPv,
    int? engineDepth,
    bool? showBestMoveArrows,
    bool? showTacticalPopups,
    bool? defaultForceP2P,
  }) {
    return BoardPreferences(
      theme: theme ?? this.theme,
      pieceSet: pieceSet ?? this.pieceSet,
      showCoordinates: showCoordinates ?? this.showCoordinates,
      enablePremoves: enablePremoves ?? this.enablePremoves,
      engineMultiPv: (engineMultiPv ?? this.engineMultiPv).clamp(1, 5),
      engineDepth: (engineDepth ?? this.engineDepth).clamp(2, 5),
      showBestMoveArrows: showBestMoveArrows ?? this.showBestMoveArrows,
      showTacticalPopups: showTacticalPopups ?? this.showTacticalPopups,
      defaultForceP2P: defaultForceP2P ?? this.defaultForceP2P,
    );
  }

  static Future<BoardPreferences> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final theme = ArenaBoardTheme.fromKey(prefs.getString(_kThemeKey));
      final pieceName = prefs.getString(_kPieceSetKey);
      PieceSet pieceSet = PieceSet.cburnett;
      for (final ps in kArenaPieceSets) {
        if (ps.name == pieceName) {
          pieceSet = ps;
          break;
        }
      }
      return BoardPreferences(
        theme: theme,
        pieceSet: pieceSet,
        showCoordinates: prefs.getBool(_kCoordsKey) ?? true,
        enablePremoves: prefs.getBool(_kPremovesKey) ?? true,
        engineMultiPv: (prefs.getInt(_kEngineMultiPvKey) ?? 3).clamp(1, 5),
        engineDepth: (prefs.getInt(_kEngineDepthKey) ?? 3).clamp(2, 5),
        showBestMoveArrows: prefs.getBool(_kShowArrowsKey) ?? true,
        showTacticalPopups: prefs.getBool(_kShowTacticsKey) ?? true,
        defaultForceP2P: prefs.getBool(_kForceP2PKey) ?? false,
      );
    } catch (_) {
      return const BoardPreferences();
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kThemeKey, theme.name);
      await prefs.setString(_kPieceSetKey, pieceSet.name);
      await prefs.setBool(_kCoordsKey, showCoordinates);
      await prefs.setBool(_kPremovesKey, enablePremoves);
      await prefs.setInt(_kEngineMultiPvKey, engineMultiPv);
      await prefs.setInt(_kEngineDepthKey, engineDepth);
      await prefs.setBool(_kShowArrowsKey, showBestMoveArrows);
      await prefs.setBool(_kShowTacticsKey, showTacticalPopups);
      await prefs.setBool(_kForceP2PKey, defaultForceP2P);
    } catch (_) {}
  }
}

/// Tracks daily gained arena points locally (auto-resets each calendar day).
class DailyPointsStore {
  static const _kDateKey = 'arena_daily_points_date';
  static const _kPointsKey = 'arena_daily_points_total';
  static const _kWinsKey = 'arena_daily_wins_total';

  static String _todayKey() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  static Future<({int points, int wins})> loadToday() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedDate = prefs.getString(_kDateKey);
      if (savedDate != _todayKey()) {
        await prefs.setString(_kDateKey, _todayKey());
        await prefs.setInt(_kPointsKey, 0);
        await prefs.setInt(_kWinsKey, 0);
        return (points: 0, wins: 0);
      }
      return (
        points: prefs.getInt(_kPointsKey) ?? 0,
        wins: prefs.getInt(_kWinsKey) ?? 0,
      );
    } catch (_) {
      return (points: 0, wins: 0);
    }
  }

  static Future<({int points, int wins})> addPoints(
    int delta, {
    bool isWin = false,
  }) async {
    final cur = await loadToday();
    final nextPts = cur.points + delta;
    final nextWins = cur.wins + (isWin ? 1 : 0);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kDateKey, _todayKey());
      await prefs.setInt(_kPointsKey, nextPts);
      await prefs.setInt(_kWinsKey, nextWins);
    } catch (_) {}
    return (points: nextPts, wins: nextWins);
  }
}
