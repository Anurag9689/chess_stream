import 'dart:math';
import 'package:flutter/material.dart';
import '../services/chess_ai_engine.dart';

/// Animated Bot Avatar / Emoji Mood feed rendered strictly INSIDE the opponent video
/// panel (`op1`) when playing against an AI Bot.
///
/// Respects the selected 1★ / 2★ / 3★ Bot Assistance Mode:
///  - 1★ Guided: reactive emoji mood + advantage chip + tactical/hint message card
///  - 2★ Emote Only: reactive emoji mood only (NO messages, NO eval spoilers)
///  - 3★ Pure Mode: steady poker-face bot avatar (NO emoji changes, NO messages)
class BotEmojiFeed extends StatelessWidget {
  final BotProfile bot;
  final BotAssistMode assistMode;
  final BotMood mood;
  final int botAdvantageCp;
  final bool isThinking;
  final TacticalAlert? activeAlert;
  final String? latestComment;

  const BotEmojiFeed({
    super.key,
    required this.bot,
    this.assistMode = BotAssistMode.oneStar,
    required this.mood,
    required this.botAdvantageCp,
    required this.isThinking,
    this.activeAlert,
    this.latestComment,
  });

  String get _advantageText {
    if (botAdvantageCp.abs() < 40) return 'Even';
    final pawns = (botAdvantageCp / 100.0).abs().toStringAsFixed(1);
    return botAdvantageCp > 0 ? 'Bot +$pawns' : 'You +$pawns';
  }

  @override
  Widget build(BuildContext context) {
    final bool showMood = assistMode.allowEmojiMood;
    final bool showMessages = assistMode.allowMessages;

    final Color borderColor =
        showMood ? mood.glowColor : const Color(0xFF475569);
    final String shownEmoji = showMood ? mood.emoji : bot.baseEmoji;
    final String shownLabel = showMood
        ? mood.label
        : (isThinking ? 'Thinking...' : 'Pure Challenge');

    return LayoutBuilder(
      builder: (context, constraints) {
        final bool compact = constraints.maxHeight < 150 || constraints.maxWidth < 150;
        final double emojiSize = compact
            ? 34.0
            : min(56.0, constraints.maxHeight * (showMessages ? 0.25 : 0.36));

        return AnimatedContainer(
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment.center,
              radius: 1.05,
              colors: [
                borderColor.withValues(alpha: showMood ? 0.26 : 0.14),
                const Color(0xFF0B1120),
              ],
            ),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: borderColor.withValues(alpha: 0.85),
              width: 1.6,
            ),
            boxShadow: showMood
                ? [
                    BoxShadow(
                      color: borderColor.withValues(alpha: 0.16 * mood.energy),
                      blurRadius: 14,
                    ),
                  ]
                : const [],
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(8, compact ? 24 : 30, 8, 8),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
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
                        shownEmoji,
                        key: ValueKey(shownEmoji),
                        style: TextStyle(fontSize: emojiSize, height: 1.05),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      shownLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: compact ? 11.5 : 13.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),

                    // 1-Star Mode ONLY: Show ALL bot tactical alerts / hints / comments INSIDE the bot streaming box!
                    if (showMessages) ...[
                      const SizedBox(height: 6),
                      if (activeAlert != null)
                        Flexible(
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: activeAlert!.color.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(
                                color: activeAlert!.color.withValues(alpha: 0.75),
                                width: 1.2,
                              ),
                            ),
                            child: SingleChildScrollView(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '${activeAlert!.emoji} ${activeAlert!.title}',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: compact ? 11 : 12.5,
                                      fontWeight: FontWeight.w900,
                                      color: activeAlert!.color,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    activeAlert!.message,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: compact ? 10.5 : 12,
                                      color: Colors.white,
                                      height: 1.25,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      else if (latestComment != null &&
                          latestComment!.isNotEmpty)
                        Flexible(
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.48),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: borderColor.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Text(
                              latestComment!,
                              maxLines: compact ? 2 : 3,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: compact ? 10.5 : 12,
                                color: Colors.white.withValues(alpha: 0.88),
                                height: 1.25,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),

              // Top-left Bot rating + star mode badge
              Positioned(
                top: 6,
                left: 6,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(bot.baseEmoji, style: const TextStyle(fontSize: 11)),
                      const SizedBox(width: 4),
                      Text(
                        '${bot.rating}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: bot.accentColor,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        assistMode.starIcons,
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: Colors.amberAccent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Top-right thinking spinner or (1★ only) advantage chip
              Positioned(
                top: 6,
                right: 6,
                child: isThinking
                    ? Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              Color(0xFF38BDF8),
                            ),
                          ),
                        ),
                      )
                    : (showMessages
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.7),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              _advantageText,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: borderColor,
                              ),
                            ),
                          )
                        : const SizedBox.shrink()),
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
  final bool flipped;
  final double width;

  const EvalBarWidget({
    super.key,
    required this.evalWhiteCp,
    this.mateInWhite,
    required this.flipped,
    this.width = 20,
  });

  double get _whiteShare {
    if (mateInWhite != null) {
      return mateInWhite! > 0 ? 0.98 : 0.02;
    }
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
                  top: whiteAhead == !topBlack ? 4 : null,
                  bottom: whiteAhead == !topBlack ? null : 4,
                  left: 0,
                  right: 0,
                  child: Text(
                    _shortLabel,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 9,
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
