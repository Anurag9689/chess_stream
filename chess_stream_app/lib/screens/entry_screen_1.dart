import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../config/app_config.dart';
import '../services/auth_service.dart';
import '../widgets/turnstile_widget.dart';
import 'entry_screen_2.dart';

class EntryScreen1 extends StatefulWidget {
  const EntryScreen1({super.key});

  @override
  State<EntryScreen1> createState() => _EntryScreen1State();
}

class _EntryScreen1State extends State<EntryScreen1> {
  bool _verifying = false;
  bool _verified = false;
  bool _turnstileUnavailable = false;
  int _turnstileAttempt = 0;
  String? _errorMsg;

  bool get _useTurnstile =>
      kIsWeb && AppConfig.turnstileSiteKey.isNotEmpty && !_turnstileUnavailable;

  Future<void> _handleTurnstileToken(String token) async {
    if (_verifying || _verified) return;
    setState(() {
      _verifying = true;
      _errorMsg = null;
    });
    try {
      await AuthService.verifyWithTurnstile(token);
      _onVerificationSuccess();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifying = false;
        _turnstileAttempt++;
        _errorMsg = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _runProofOfWorkVerification() async {
    if (_verifying || _verified) return;
    setState(() {
      _verifying = true;
      _errorMsg = null;
    });
    try {
      await AuthService.verifyWithProofOfWork();
      _onVerificationSuccess();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifying = false;
        _turnstileAttempt++;
        _errorMsg = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _onVerificationSuccess() {
    if (!mounted) return;
    setState(() {
      _verifying = false;
      _verified = true;
      _errorMsg = null;
    });
    Timer(const Duration(milliseconds: 700), () {
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (context) => const EntryScreen2()),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0F172A), Color(0xFF020617)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28.0, vertical: 24.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 24),
                    Center(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: Image.asset(
                          'assets/images/logo.png',
                          width: 112,
                          height: 112,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Center(
                      child: Text(
                        'CHESS STREAM ARENA',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.5,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    const Spacer(),

                    Container(
                      padding: const EdgeInsets.all(22),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: _verified
                              ? Colors.greenAccent
                              : const Color(0xFF334155),
                          width: 1.5,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(
                                _verified ? Icons.verified_user : Icons.shield_outlined,
                                color: _verified
                                    ? Colors.greenAccent
                                    : const Color(0xFF06B6D4),
                                size: 22,
                              ),
                              const SizedBox(width: 10),
                              const Expanded(
                                child: Text(
                                  'Quick Security Check',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _useTurnstile
                                ? 'Complete the Cloudflare check below to start a verified 24-hour play session.'
                                : 'Tap below to run a fast cryptographic anti-bot check and start your 24-hour play session.',
                            style: const TextStyle(
                              fontSize: 13,
                              color: Color(0xFF94A3B8),
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: 18),

                          if (_verified)
                            Container(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              decoration: BoxDecoration(
                                color: Colors.green.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.greenAccent),
                              ),
                              child: const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.check_circle, color: Colors.greenAccent, size: 20),
                                  SizedBox(width: 8),
                                  Text(
                                    'Verified! Entering arena...',
                                    style: TextStyle(
                                      color: Colors.greenAccent,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else if (_useTurnstile) ...[
                            TurnstileWidget(
                              key: ValueKey(_turnstileAttempt),
                              siteKey: AppConfig.turnstileSiteKey,
                              onVerified: _handleTurnstileToken,
                              onError: (_) {
                                if (!mounted) return;
                                setState(() {
                                  _turnstileUnavailable = true;
                                });
                              },
                            ),
                            if (_verifying)
                              const Padding(
                                padding: EdgeInsets.only(top: 12),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Color(0xFF06B6D4),
                                      ),
                                    ),
                                    SizedBox(width: 10),
                                    Text(
                                      'Issuing secure session...',
                                      style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                                    ),
                                  ],
                                ),
                              ),
                          ] else
                            ElevatedButton.icon(
                              onPressed: _verifying ? null : _runProofOfWorkVerification,
                              icon: _verifying
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.verified_user_outlined, size: 20),
                              label: Text(
                                _verifying ? 'Verifying device...' : 'Verify & Enter Arena',
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),

                          if (_errorMsg != null) ...[
                            const SizedBox(height: 12),
                            Text(
                              _errorMsg!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.redAccent,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),

                    const Spacer(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
