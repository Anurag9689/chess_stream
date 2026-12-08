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

/// Persists client-side Lichess board appearance preferences locally.
class BoardPreferences {
  static const _kThemeKey = 'arena_board_theme';
  static const _kPieceSetKey = 'arena_piece_set';
  static const _kCoordsKey = 'arena_show_coords';
  static const _kPremovesKey = 'arena_enable_premoves';

  final ArenaBoardTheme theme;
  final PieceSet pieceSet;
  final bool showCoordinates;
  final bool enablePremoves;

  const BoardPreferences({
    this.theme = ArenaBoardTheme.brown,
    this.pieceSet = PieceSet.cburnett,
    this.showCoordinates = true,
    this.enablePremoves = true,
  });

  BoardPreferences copyWith({
    ArenaBoardTheme? theme,
    PieceSet? pieceSet,
    bool? showCoordinates,
    bool? enablePremoves,
  }) {
    return BoardPreferences(
      theme: theme ?? this.theme,
      pieceSet: pieceSet ?? this.pieceSet,
      showCoordinates: showCoordinates ?? this.showCoordinates,
      enablePremoves: enablePremoves ?? this.enablePremoves,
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
    } catch (_) {}
  }
}
