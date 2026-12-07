import 'package:flutter/material.dart';

/// Non-web stub: Turnstile browser widget is not rendered on native mobile/desktop.
class TurnstileWidget extends StatelessWidget {
  final String siteKey;
  final ValueChanged<String> onVerified;
  final ValueChanged<String>? onError;

  const TurnstileWidget({
    super.key,
    required this.siteKey,
    required this.onVerified,
    this.onError,
  });

  @override
  Widget build(BuildContext context) {
    return const SizedBox.shrink();
  }
}
