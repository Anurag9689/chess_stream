import 'package:chessground/chessground.dart' as cg;
import 'package:dartchess/dartchess.dart' as dc;
import 'package:flutter/material.dart';
import '../services/board_preferences.dart';

/// Modal sheet allowing players to customize Lichess board themes, piece sets,
/// board coordinates, premoves, and client-side engine analysis settings
/// (MultiPV lines, search depth, best-move arrows, tactical popups).
class BoardThemeSheet extends StatefulWidget {
  final BoardPreferences initial;
  final ValueChanged<BoardPreferences> onChanged;
  final bool focusEngineSection;

  const BoardThemeSheet({
    super.key,
    required this.initial,
    required this.onChanged,
    this.focusEngineSection = false,
  });

  @override
  State<BoardThemeSheet> createState() => _BoardThemeSheetState();
}

class _BoardThemeSheetState extends State<BoardThemeSheet> {
  late BoardPreferences _prefs;

  @override
  void initState() {
    super.initState();
    _prefs = widget.initial;
  }

  void _update(BoardPreferences next) {
    setState(() => _prefs = next);
    widget.onChanged(next);
    next.save();
  }

  String _depthLabel(int d) {
    switch (d) {
      case 2:
        return 'Depth 2 (Instant)';
      case 3:
        return 'Depth 3 (Balanced)';
      case 4:
        return 'Depth 4 (Deep)';
      default:
        return 'Depth 5 (Max Deep)';
    }
  }

  @override
  Widget build(BuildContext context) {
    final engineSection = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'ENGINE ANALYSIS & COACH (LICHESS STYLE)',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: Color(0xFF06B6D4),
            letterSpacing: 0.7,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Multiple Lines (MultiPV)',
              style: TextStyle(fontSize: 13, color: Colors.white),
            ),
            Text(
              '${_prefs.engineMultiPv} line${_prefs.engineMultiPv == 1 ? '' : 's'}',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: Color(0xFF06B6D4),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: List.generate(5, (idx) {
            final val = idx + 1;
            final sel = _prefs.engineMultiPv == val;
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: idx == 4 ? 0 : 6),
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => _update(_prefs.copyWith(engineMultiPv: val)),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    decoration: BoxDecoration(
                      color: sel
                          ? const Color(0xFF7C3AED).withValues(alpha: 0.35)
                          : const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: sel
                            ? const Color(0xFF06B6D4)
                            : const Color(0xFF334155),
                        width: sel ? 1.6 : 1.0,
                      ),
                    ),
                    child: Text(
                      '$val',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: sel ? Colors.white : Colors.white60,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Deep Thinking (Search Depth)',
              style: TextStyle(fontSize: 13, color: Colors.white),
            ),
            Text(
              _depthLabel(_prefs.engineDepth),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: Colors.amberAccent,
              ),
            ),
          ],
        ),
        Slider(
          value: _prefs.engineDepth.toDouble(),
          min: 2,
          max: 5,
          divisions: 3,
          activeColor: const Color(0xFF06B6D4),
          inactiveColor: Colors.white12,
          onChanged: (v) => _update(_prefs.copyWith(engineDepth: v.round())),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          activeThumbColor: const Color(0xFF06B6D4),
          title: const Text(
            'Best-Move Board Arrows',
            style: TextStyle(fontSize: 13, color: Colors.white),
          ),
          subtitle: const Text(
            'Draw green arrows for hints & review best moves',
            style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
          ),
          value: _prefs.showBestMoveArrows,
          onChanged: (v) => _update(_prefs.copyWith(showBestMoveArrows: v)),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          activeThumbColor: const Color(0xFF06B6D4),
          title: const Text(
            'Tactical & Threat Popups',
            style: TextStyle(fontSize: 13, color: Colors.white),
          ),
          subtitle: const Text(
            'Alerts for forks, hanging pieces, openings & blunders',
            style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
          ),
          value: _prefs.showTacticalPopups,
          onChanged: (v) => _update(_prefs.copyWith(showTacticalPopups: v)),
        ),
      ],
    );

    final styleSection = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'BOARD THEME',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: Color(0xFF94A3B8),
            letterSpacing: 0.7,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: ArenaBoardTheme.values.map((t) {
            final selected = _prefs.theme == t;
            return InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _update(_prefs.copyWith(theme: t)),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: selected
                      ? const Color(0xFF7C3AED).withValues(alpha: 0.25)
                      : const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: selected
                        ? const Color(0xFF06B6D4)
                        : const Color(0xFF334155),
                    width: selected ? 1.8 : 1.0,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: Column(
                          children: [
                            Row(
                              children: [
                                Container(
                                    width: 9,
                                    height: 9,
                                    color: t.scheme.lightSquare),
                                Container(
                                    width: 9,
                                    height: 9,
                                    color: t.scheme.darkSquare),
                              ],
                            ),
                            Row(
                              children: [
                                Container(
                                    width: 9,
                                    height: 9,
                                    color: t.scheme.darkSquare),
                                Container(
                                    width: 9,
                                    height: 9,
                                    color: t.scheme.lightSquare),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      t.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            selected ? FontWeight.bold : FontWeight.w500,
                        color: selected ? Colors.white : Colors.white70,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 16),
        const Text(
          'PIECE SET',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: Color(0xFF94A3B8),
            letterSpacing: 0.7,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: kArenaPieceSets.map((ps) {
            final selected = _prefs.pieceSet == ps;
            final previewAsset = ps.assets[dc.PieceKind.whiteKnight];
            return InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _update(_prefs.copyWith(pieceSet: ps)),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: selected
                      ? const Color(0xFF7C3AED).withValues(alpha: 0.25)
                      : const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: selected
                        ? const Color(0xFF06B6D4)
                        : const Color(0xFF334155),
                    width: selected ? 1.8 : 1.0,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (previewAsset != null)
                      Image(image: previewAsset, width: 22, height: 22),
                    const SizedBox(width: 6),
                    Text(
                      ps.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            selected ? FontWeight.bold : FontWeight.w500,
                        color: selected ? Colors.white : Colors.white70,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 14),
        const Divider(color: Colors.white12),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          activeThumbColor: const Color(0xFF06B6D4),
          title: const Text(
            'Board Coordinates (a–h, 1–8)',
            style: TextStyle(fontSize: 13, color: Colors.white),
          ),
          value: _prefs.showCoordinates,
          onChanged: (v) => _update(_prefs.copyWith(showCoordinates: v)),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          activeThumbColor: const Color(0xFF06B6D4),
          title: const Text(
            'Enable Premoves',
            style: TextStyle(fontSize: 13, color: Colors.white),
          ),
          subtitle: const Text(
            'Queue your reply during opponent\'s turn',
            style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
          ),
          value: _prefs.enablePremoves,
          onChanged: (v) => _update(_prefs.copyWith(enablePremoves: v)),
        ),
      ],
    );

    return Material(
      color: const Color(0xFF1E293B),
      borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 560,
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Icon(
                          widget.focusEngineSection
                              ? Icons.psychology_outlined
                              : Icons.palette_outlined,
                          color: const Color(0xFF06B6D4),
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          widget.focusEngineSection
                              ? 'Engine & Board Settings'
                              : 'Lichess Board, Style & Engine',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white70),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
                const Divider(color: Colors.white12),
                const SizedBox(height: 8),
                if (widget.focusEngineSection) ...[
                  engineSection,
                  const SizedBox(height: 16),
                  const Divider(color: Colors.white12),
                  const SizedBox(height: 12),
                  styleSection,
                ] else ...[
                  styleSection,
                  const SizedBox(height: 16),
                  const Divider(color: Colors.white12),
                  const SizedBox(height: 12),
                  engineSection,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Renders compact captured piece icons + positive material advantage badge.
class CapturedPiecesRow extends StatelessWidget {
  final List<dc.Role> capturedRoles;
  final dc.Side capturedPieceColor;
  final int materialAdvantage;
  final cg.PieceAssets pieceAssets;

  const CapturedPiecesRow({
    super.key,
    required this.capturedRoles,
    required this.capturedPieceColor,
    required this.materialAdvantage,
    required this.pieceAssets,
  });

  dc.PieceKind _kindFor(dc.Role role) {
    final isW = capturedPieceColor == dc.Side.white;
    switch (role) {
      case dc.Role.queen:
        return isW ? dc.PieceKind.whiteQueen : dc.PieceKind.blackQueen;
      case dc.Role.rook:
        return isW ? dc.PieceKind.whiteRook : dc.PieceKind.blackRook;
      case dc.Role.bishop:
        return isW ? dc.PieceKind.whiteBishop : dc.PieceKind.blackBishop;
      case dc.Role.knight:
        return isW ? dc.PieceKind.whiteKnight : dc.PieceKind.blackKnight;
      case dc.Role.pawn:
        return isW ? dc.PieceKind.whitePawn : dc.PieceKind.blackPawn;
      case dc.Role.king:
        return isW ? dc.PieceKind.whiteKing : dc.PieceKind.blackKing;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (capturedRoles.isEmpty && materialAdvantage <= 0) {
      return const SizedBox.shrink();
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final role in capturedRoles.take(10))
          if (pieceAssets[_kindFor(role)] != null)
            Padding(
              padding: const EdgeInsets.only(right: 1),
              child: Image(
                image: pieceAssets[_kindFor(role)]!,
                width: 13,
                height: 13,
              ),
            ),
        if (materialAdvantage > 0) ...[
          const SizedBox(width: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(
              color: Colors.greenAccent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              '+$materialAdvantage',
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: Colors.greenAccent,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
