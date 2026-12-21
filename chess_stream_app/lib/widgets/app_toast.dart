import 'package:flutter/material.dart';

enum AppToastType { info, success, warning, error }

/// Lightweight, eye-friendly floating notification toast that replaces harsh
/// full-width colored SnackBars with a soft slate card, gentle pastel accent,
/// and crisp off-white typography.
class AppToast {
  static void showInfo(BuildContext context, String message,
      {Duration duration = const Duration(seconds: 3)}) {
    show(context, message, type: AppToastType.info, duration: duration);
  }

  static void showSuccess(BuildContext context, String message,
      {Duration duration = const Duration(seconds: 3)}) {
    show(context, message, type: AppToastType.success, duration: duration);
  }

  static void showWarning(BuildContext context, String message,
      {Duration duration = const Duration(seconds: 4)}) {
    show(context, message, type: AppToastType.warning, duration: duration);
  }

  static void showError(BuildContext context, String message,
      {Duration duration = const Duration(seconds: 4)}) {
    show(context, message, type: AppToastType.error, duration: duration);
  }

  static void show(
    BuildContext context,
    String message, {
    AppToastType type = AppToastType.info,
    Duration duration = const Duration(seconds: 3),
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    final Color accent;
    final IconData icon;
    switch (type) {
      case AppToastType.info:
        accent = const Color(0xFF7DD3FC); // Soft Sky 300
        icon = Icons.info_outline_rounded;
        break;
      case AppToastType.success:
        accent = const Color(0xFF6EE7B7); // Soft Emerald 300
        icon = Icons.check_circle_outline_rounded;
        break;
      case AppToastType.warning:
        accent = const Color(0xFFFCD34D); // Soft Amber 300
        icon = Icons.schedule_rounded;
        break;
      case AppToastType.error:
        accent = const Color(0xFFFDA4AF); // Soft Rose 300
        icon = Icons.error_outline_rounded;
        break;
    }

    final double screenWidth = MediaQuery.sizeOf(context).width;
    final bool wide = screenWidth > 540;

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        dismissDirection: DismissDirection.horizontal,
        duration: duration,
        elevation: 6,
        backgroundColor: const Color(0xF21E293B), // Soft translucent Slate 800
        width: wide ? 440 : null,
        margin: wide ? null : const EdgeInsets.fromLTRB(14, 0, 14, 14),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: accent.withValues(alpha: 0.34),
            width: 1,
          ),
        ),
        content: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 16, color: accent),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: Color(0xFFF1F5F9), // Crisp soft Slate 100
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  height: 1.35,
                  letterSpacing: 0.1,
                ),
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              onTap: () => messenger.hideCurrentSnackBar(),
              borderRadius: BorderRadius.circular(12),
              child: const Padding(
                padding: EdgeInsets.all(4),
                child: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: Color(0xFF94A3B8),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
