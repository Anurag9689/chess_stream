import 'dart:math';
import 'package:flutter/material.dart';
import '../services/chess_ai_engine.dart';

/// Animated Bot Avatar / Emoji Mood feed rendered in the opponent video panel (`op1`)
/// when playing against an AI Bot. Reacts dynamically as the bot gains or loses advantage!
class BotEmojiFeed extends StatelessWidget {
  final BotProfile bot;
  final BotMood mood;
  final int botAdvantageCp;
  final bool isThinking;
  final String? latestComment;

  const BotEmojiFeed({
    super.key,
    required this.bot,
    required this.mood,
    required this.botAdvantageCp,
    required this.isThinking,
    this.latestComment,
  });

  String get _advantageText {
    if (botAdvantageCp.abs() < 40) return 'Even';
    final pawns = (botAdvantageCp / 100.0).abs().toStringAsFixed(1);
    return botAdvantageCp > 0 ? 'Bot +$pawns' : 'You +$pawns';
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final bool tiny = constraints.maxHeight < 120 || constraints.maxWidth < 130;
        final double emojiSize = tiny ? 32 : min(54.0, constraints.maxHeight * 0.34);

        return AnimatedContainer(
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment.center,
              radius: 1.05,
              colors: [
                mood.glowColor.withValues(alpha: 0.28),
                const Color(0xFF0B1120),
              ],
            ),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: mood.glowColor.withValues(alpha: 0.85),
              width: 1.6,
            ),
            boxShadow: [
              BoxShadow(
                color: mood.glowColor.withValues(alpha: 0.16 * mood.energy),
                blurRadius: 14,
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: tiny ? 4 : 8,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 280),
                        transitionBuilder: (child, anim) => ScaleTransition(
                          scale: CurvedAnimation(
                            parent: anim,
                            curve: Curves.elasticOut,
                          ),
                          child: FadeTransition(opacity: anim, child: child),
                        ),
                        child: Text(
                          mood.emoji,
                          key: ValueKey(mood.emoji),
                          style: TextStyle(fontSize: emojiSize, height: 1.05),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        mood.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: tiny ? 10 : 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      if (!tiny && latestComment != null && latestComment!.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: mood.glowColor.withValues(alpha: 0.4),
                            ),
                          ),
                          child: Text(
                            latestComment!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 10,
                              color: Colors.white70,
                              height: 1.25,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              // Top-left Bot badge
              Positioned(
                top: 6,
                left: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(bot.baseEmoji, style: const TextStyle(fontSize: 10)),
                      const SizedBox(width: 4),
                      Text(
                        '${bot.rating}',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: bot.accentColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // Top-right eval / thinking chip
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: isThinking
                      ? const SizedBox(
                          width: 11,
                          height: 11,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            valueColor:
                                AlwaysStoppedAnimation<Color>(Color(0xFF38BDF8)),
                          ),
                        )
                      : Text(
                          _advantageText,
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            color: mood.glowColor,
                          ),
                        ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Lichess-style vertical Evaluation Bar shown alongside the board in Engine Review mode.
class EvalBarWidget extends StatelessWidget {
  final int evalWhiteCp;
  final int? mateInWhite;
  final bool flipped; // true when Black is at the bottom
  final double width;

  const EvalBarWidget({
    super.key,
    required this.evalWhiteCp,
    this.mateInWhite,
    required this.flipped,
    this.width = 18,
  });

  double get _whiteShare {
    if (mateInWhite != null) {
      return mateInWhite! > 0 ? 0.98 : 0.02;
    }
    // Smooth sigmoid mapping centipawns [-900..+900] -> [0.05..0.95]
    final clamped = evalWhiteCp.clamp(-900, 900).toDouble();
    final sig = 1.0 / (1.0 + exp(-0.004 * clamped));
    return sig.clamp(0.05, 0.95);
  }

  String get _shortLabel {
    if (mateInWhite != null) {
      return 'M${mateInWhite!.abs()}';
    }
    final pawns = (evalWhiteCp / 100.0).abs();
    return pawns >= 10 ? pawns.toStringAsFixed(0) : pawns.toStringAsFixed(1);
  }

  @override
  Widget build(BuildContext context) {
    final whiteShare = _whiteShare;
    final topBlack = !flipped;
    final topShare = topBlack ? (1.0 - whiteShare) : whiteShare;
    final whiteAhead = mateInWhite != null ? mateInWhite! > 0 : evalWhiteCp >= 0;

    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: Container(
        width: width,
        color: const Color(0xFF1E293B),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final h = constraints.maxHeight;
            final topH = (h * topShare).clamp(0.0, h);
            final botH = max(0.0, h - topH);
            return Stack(
              children: [
                Column(
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOut,
                      height: topH,
                      color: topBlack
                          ? const Color(0xFF1E293B)
                          : const Color(0xFFF1F5F9),
                    ),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOut,
                      height: botH,
                      color: topBlack
                          ? const Color(0xFFF1F5F9)
                          : const Color(0xFF1E293B),
                    ),
                  ],
                ),
                Positioned(
                  top: whiteAhead == !topBlack ? 3 : null,
                  bottom: whiteAhead == !topBlack ? null : 3,
                  left: 0,
                  right: 0,
                  child: Text(
                    _shortLabel,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 8,
                      fontWeight: FontWeight.w900,
                      color: whiteAhead ? Colors.black87 : Colors.white,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
