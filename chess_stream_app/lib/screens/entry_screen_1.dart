import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'entry_screen_2.dart';

class EntryScreen1 extends StatefulWidget {
  const EntryScreen1({super.key});

  @override
  State<EntryScreen1> createState() => _EntryScreen1State();
}

class _EntryScreen1State extends State<EntryScreen1> {
  bool _isChecking = false;
  bool _isVerified = false;

  void _showCaptchaVerification() {
    setState(() {
      _isChecking = true;
    });

    // Show interactive captcha selection dialog
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return const CaptchaDialog();
      },
    ).then((verified) async {
      if (verified == true) {
        // Save verified time to SharedPreferences
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('recaptcha_solved_at', DateTime.now().toIso8601String());

        setState(() {
          _isChecking = false;
          _isVerified = true;
        });

        // Small delay then go to Entry Screen 2
        Timer(const Duration(milliseconds: 1000), () {
          if (!mounted) return;
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (context) => const EntryScreen2()),
          );
        });
      } else {
        setState(() {
          _isChecking = false;
          _isVerified = false;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32.0, vertical: 24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 30),
              // App Logo
              Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.asset(
                    'assets/images/logo.png',
                    width: 120,
                    height: 120,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              const Center(
                child: Text(
                  'CHESS STREAM',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.0,
                  ),
                ),
              ),
              const Spacer(),

              // Genuine reCaptcha Window Box
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: const Color(0xFFF9F9F9),
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: const Color(0xFFD3D3D3), width: 1.5),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.05),
                      blurRadius: 4,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    // Checkbox / Spinner
                    GestureDetector(
                      onTap: (_isChecking || _isVerified) ? null : _showCaptchaVerification,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 300),
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(2),
                          border: Border.all(
                            color: _isVerified ? Colors.green : const Color(0xFFC1C1C1),
                            width: 2,
                          ),
                        ),
                        child: _isChecking
                            ? const Padding(
                                padding: EdgeInsets.all(4.0),
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  valueColor: AlwaysStoppedAnimation<Color>(Colors.blue),
                                ),
                              )
                            : _isVerified
                                ? const Icon(Icons.check, color: Colors.green, size: 22)
                                : null,
                      ),
                    ),
                    const SizedBox(width: 16),
                    const Expanded(
                      child: Text(
                        "I'm not a robot",
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w400,
                          color: Colors.black87,
                        ),
                      ),
                    ),
                    // Recaptcha Logo / Info
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Image.network(
                          'https://www.gstatic.com/recaptcha/api2/logo_48.png',
                          width: 32,
                          height: 32,
                          errorBuilder: (context, error, stackTrace) => const Icon(
                            Icons.security,
                            color: Colors.blue,
                            size: 30,
                          ),
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          'reCAPTCHA',
                          style: TextStyle(fontSize: 8, color: Color(0xFF555555), fontWeight: FontWeight.bold),
                        ),
                        const Text(
                          'Privacy - Terms',
                          style: TextStyle(fontSize: 7, color: Color(0xFF555555)),
                        ),
                      ],
                    )
                  ],
                ),
              ),

              const Spacer(),
            ],
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Interactive Captcha Dialog Widget
// -----------------------------------------------------------------------------
class CaptchaDialog extends StatefulWidget {
  const CaptchaDialog({super.key});

  @override
  State<CaptchaDialog> createState() => _CaptchaDialogState();
}

class _CaptchaDialogState extends State<CaptchaDialog> {
  final List<bool> _selected = List.generate(9, (_) => false);
  final List<IconData> _icons = [
    Icons.star, // 0 - star
    Icons.directions_car, // 1 - car
    Icons.traffic, // 2 - traffic light
    Icons.emoji_events, // 3 - chess trophy
    Icons.motorcycle, // 4 - bike
    Icons.storefront, // 5 - shop
    Icons.lightbulb, // 6 - bulb
    Icons.extension, // 7 - puzzle piece
    Icons.navigation, // 8 - compass arrow
  ];

  final List<String> _labels = [
    "Star",
    "Car",
    "Traffic Light",
    "Trophy",
    "Motorcycle",
    "Store",
    "Bulb",
    "Puzzle",
    "Compass",
  ];

  final List<int> _solution = [0, 3, 7];

  void _verify() {
    bool correct = true;
    for (int i = 0; i < 9; i++) {
      if (_solution.contains(i)) {
        if (!_selected[i]) correct = false;
      } else {
        if (_selected[i]) correct = false;
      }
    }

    Navigator.pop(context, correct);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF1E293B),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      contentPadding: const EdgeInsets.all(16),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: Colors.blue.shade700,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                Text(
                  'Select all matching squares',
                  style: TextStyle(fontSize: 12, color: Colors.white70),
                ),
                SizedBox(height: 4),
                Text(
                  'CHESS / GAME items (Star, Trophy, Puzzle)',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // 3x3 Grid
          SizedBox(
            width: 270,
            height: 270,
            child: GridView.builder(
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 4,
                mainAxisSpacing: 4,
              ),
              itemCount: 9,
              itemBuilder: (context, index) {
                final isSelected = _selected[index];
                return GestureDetector(
                  onTap: () {
                    setState(() {
                      _selected[index] = !isSelected;
                    });
                  },
                  child: Stack(
                    children: [
                      Container(
                        color: Colors.grey.shade800,
                        alignment: Alignment.center,
                        child: Icon(_icons[index], size: 36, color: Colors.white70),
                      ),
                      if (isSelected)
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.blue.withOpacity(0.4),
                            border: Border.all(color: Colors.blue.shade300, width: 3),
                          ),
                        ),
                      if (isSelected)
                        const Positioned(
                          top: 4,
                          left: 4,
                          child: Icon(Icons.check_circle, color: Colors.blue, size: 20),
                        ),
                      Positioned(
                        bottom: 2,
                        right: 2,
                        child: Text(
                          _labels[index],
                          style: const TextStyle(fontSize: 8, color: Colors.white30),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('CANCEL', style: TextStyle(color: Colors.white70)),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: _verify,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue.shade700,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                ),
                child: const Text('VERIFY', style: TextStyle(color: Colors.white)),
              ),
            ],
          )
        ],
      ),
    );
  }
}
