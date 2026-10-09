import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_chess_board/flutter_chess_board.dart' hide Color;
import 'package:chess/chess.dart' as chess;
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';
import '../widgets/bubble_button.dart';
import '../widgets/speech_bubble_painter.dart';

class SessionScreen extends StatefulWidget {
  final bool isHost;
  final String roomId;
  final String livekitUrl;
  final String token;
  final String playerColor;
  final int gameMinutes;
  final int incrementSeconds;
  final bool startMuted;
  final bool startCameraOff;
  final bool startChatOff;

  const SessionScreen({
    super.key,
    required this.isHost,
    required this.roomId,
    required this.livekitUrl,
    required this.token,
    required this.playerColor,
    this.gameMinutes = 10,
    this.incrementSeconds = 0,
    this.startMuted = false,
    this.startCameraOff = false,
    this.startChatOff = false,
  });

  @override
  State<SessionScreen> createState() => _SessionScreenState();
}

class _SessionScreenState extends State<SessionScreen> {
  final ChessBoardController _boardController = ChessBoardController();
  PlayerColor _boardOrientation = PlayerColor.white;
  bool _isGameOver = false;
  String _gameStatusMessage = "White's turn";

  // LiveKit WebRTC state
  Room? _room;
  EventsListener<RoomEvent>? _roomListener;
  VideoTrack? _localVideoTrack;
  VideoTrack? _remoteVideoTrack;
  bool _isConnecting = true;
  String? _connectionError;

  // State controls
  bool _micMuted = false;
  bool _cameraOn = true;
  bool _opponentMuted = false;

  // Panel Visibilities
  bool _showOpponentFeed = true;
  bool _showLocalFeed = true;
  bool _showChat = true;
  bool _showChessButtons = true;
  bool _showPopover = false;

  // Chess clocks: Black (Opponent) and White (User)
  late Duration _whiteTime;
  late Duration _blackTime;
  Timer? _chessClockTimer;

  bool _whiteFirstMoveMade = false;
  bool _blackFirstMoveMade = false;
  int _lastMoveCount = 0;

  // Dynamic Layout heights / widths
  double? _opponentHeight;
  double? _bottomHeight;
  double? _userVideoWidth;
  double? _lastNetHeight;
  double? _lastTotalWidth;

  // Live direct chat messages
  final List<Map<String, String>> _messages = [];

  final TextEditingController _chatInputController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _micMuted = widget.startMuted;
    _cameraOn = !widget.startCameraOff;
    _showChat = !widget.startChatOff;

    _whiteTime = Duration(minutes: widget.gameMinutes);
    _blackTime = Duration(minutes: widget.gameMinutes);

    // Apply randomly selected color from backend
    _boardOrientation = widget.playerColor == 'white' ? PlayerColor.white : PlayerColor.black;

    _boardController.addListener(_onGameUpdate);

    // Connect to LiveKit Room
    _connectToRoom();

    // Chess clock decrement logic
    _chessClockTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _isGameOver || _isConnecting) return;
      setState(() {
        final chess.Chess game = _boardController.game;
        final bool isUserWhite = _boardOrientation == PlayerColor.white;

        if (game.turn == chess.Color.WHITE) {
          if (_whiteFirstMoveMade) {
            _whiteTime = _whiteTime - const Duration(seconds: 1);
            if (_whiteTime.inSeconds <= 0) {
              _isGameOver = true;
              _gameStatusMessage = isUserWhite
                  ? "Opponent wins (You ran out of time)"
                  : "You win (Opponent ran out of time)";
            }
          }
        } else {
          if (_blackFirstMoveMade) {
            _blackTime = _blackTime - const Duration(seconds: 1);
            if (_blackTime.inSeconds <= 0) {
              _isGameOver = true;
              _gameStatusMessage = isUserWhite
                  ? "You win (Opponent ran out of time)"
                  : "Opponent wins (You ran out of time)";
            }
          }
        }
      });
    });
  }

  @override
  void dispose() {
    _boardController.removeListener(_onGameUpdate);
    _chessClockTimer?.cancel();
    _chatInputController.dispose();
    _room?.removeListener(_onRoomUpdate);
    _room?.localParticipant?.removeListener(_onRoomUpdate);
    _roomListener?.dispose();
    _room?.disconnect();
    super.dispose();
  }

  Future<bool> _requestMediaPermissions() async {
    final statuses = await [
      Permission.camera,
      Permission.microphone,
    ].request();
    return statuses[Permission.camera] == PermissionStatus.granted &&
           statuses[Permission.microphone] == PermissionStatus.granted;
  }

  Future<void> _connectToRoom() async {
    final hasPermissions = await _requestMediaPermissions();
    if (!hasPermissions) {
      if (mounted) {
        setState(() {
          _isConnecting = false;
          _connectionError = "Camera and Microphone permissions are required to stream.";
        });
      }
      return;
    }

    try {
      _room = Room();
      _roomListener = _room!.createListener();

      _roomListener!
        ..on<RoomDisconnectedEvent>((event) {
          if (mounted) {
            _showErrorSnackBar("Disconnected from stream room.");
            Navigator.pop(context);
          }
        })
        ..on<TrackSubscribedEvent>((event) {
          if (event.track is RemoteVideoTrack) {
            setState(() {
              _remoteVideoTrack = event.track as RemoteVideoTrack;
            });
          } else if (event.track is RemoteAudioTrack) {
            if (_opponentMuted) {
              event.publication.unsubscribe();
            }
          }
        })
        ..on<TrackUnsubscribedEvent>((event) {
          if (event.track is RemoteVideoTrack) {
            setState(() {
              if (_remoteVideoTrack == event.track) {
                _remoteVideoTrack = null;
              }
            });
          }
        })
        ..on<ParticipantDisconnectedEvent>((event) {
          _showErrorSnackBar("${event.participant.identity} left the match.");
          setState(() {
            _remoteVideoTrack = null;
          });
        })
        ..on<DataReceivedEvent>((event) {
          _handleIncomingData(event);
        });

      await _room!.connect(widget.livekitUrl, widget.token);

      if (!widget.startCameraOff) {
        await _room!.localParticipant?.setCameraEnabled(true);
      }
      if (!widget.startMuted) {
        await _room!.localParticipant?.setMicrophoneEnabled(true);
      }

      final localVideoPub = _room!.localParticipant?.videoTrackPublications.firstOrNull;
      
      _room!.addListener(_onRoomUpdate);
      _room!.localParticipant?.addListener(_onRoomUpdate);

      if (mounted) {
        setState(() {
          _localVideoTrack = localVideoPub?.track as VideoTrack?;
          _isConnecting = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isConnecting = false;
          _connectionError = "Failed to connect: $e";
        });
      }
    }
  }

  void _onRoomUpdate() {
    if (!mounted) return;
    setState(() {
      final opponent = _room?.remoteParticipants.values.firstOrNull;
      final remoteVideoPub = opponent?.videoTrackPublications.firstOrNull;
      if (remoteVideoPub != null && remoteVideoPub.track != null) {
        _remoteVideoTrack = remoteVideoPub.track as VideoTrack?;
      } else {
        _remoteVideoTrack = null;
      }

      final localVideoPub = _room?.localParticipant?.videoTrackPublications.firstOrNull;
      if (localVideoPub != null && localVideoPub.track != null) {
        _localVideoTrack = localVideoPub.track as VideoTrack?;
      } else {
        _localVideoTrack = null;
      }
    });
  }

  void _handleIncomingData(DataReceivedEvent event) {
    try {
      final text = utf8.decode(event.data);
      final json = jsonDecode(text);
      final type = json['type'];

      if (type == 'move') {
        final from = json['from'];
        final to = json['to'];

        final chess.Chess game = _boardController.game;
        final bool isWhiteTurn = game.turn == chess.Color.WHITE;
        final bool isUserWhite = _boardOrientation == PlayerColor.white;
        final bool isOpponentTurn = isWhiteTurn != isUserWhite;

        if (isOpponentTurn) {
          _boardController.makeMove(from: from, to: to);
        }
      } else if (type == 'chat') {
        final message = json['message'];
        setState(() {
          _messages.add({
            "user": "Opponent",
            "msg": message,
          });
        });
      } else if (type == 'action') {
        final action = json['action'];
        if (action == 'resign') {
          setState(() {
            _isGameOver = true;
            _gameStatusMessage = "You win (Opponent resigned)";
          });
          _showActionNotification("Opponent resigned. You win!");
        } else if (action == 'draw_offer') {
          _showReceiveDrawOfferDialog();
        } else if (action == 'draw_accept') {
          setState(() {
            _isGameOver = true;
            _gameStatusMessage = "Game Drawn (Agreement)";
          });
          _showActionNotification("Draw offer accepted. Game Drawn.");
        } else if (action == 'draw_decline') {
          _showActionNotification("Opponent declined draw offer.");
        }
      }
    } catch (e) {
      print("Error parsing incoming data packet: $e");
    }
  }

  void _showActionNotification(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: const Color(0xFF7C3AED),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  void _showErrorSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Colors.redAccent,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  void _showReceiveDrawOfferDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Draw Offer', style: TextStyle(color: Colors.white)),
        content: const Text('Your opponent offers a draw. Do you accept?', style: TextStyle(color: Color(0xFF94A3B8))),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _sendAction('draw_decline');
            },
            child: const Text('Decline', style: TextStyle(color: Colors.redAccent)),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _sendAction('draw_accept');
              setState(() {
                _isGameOver = true;
                _gameStatusMessage = "Game Drawn (Agreement)";
              });
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
            child: const Text('Accept', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  Future<void> _sendDataPacket(Map<String, dynamic> data) async {
    if (_room?.localParticipant != null) {
      try {
        final text = jsonEncode(data);
        final bytes = utf8.encode(text);
        await _room!.localParticipant!.publishData(
          bytes,
          reliable: true,
        );
      } catch (e) {
        print("Error publishing WebRTC data: $e");
      }
    }
  }

  void _sendAction(String action) {
    _sendDataPacket({
      "type": "action",
      "action": action,
    });
  }

  void _onGameUpdate() {
    if (!mounted) return;
    setState(() {
      final chess.Chess game = _boardController.game;

      final int currentMoveCount = game.history.length;
      if (currentMoveCount > _lastMoveCount) {
        final bool justPlayedColorIsWhite = game.turn == chess.Color.BLACK;
        final bool isUserWhite = _boardOrientation == PlayerColor.white;
        final bool isLocalMove = justPlayedColorIsWhite == isUserWhite;

        if (justPlayedColorIsWhite) {
          _whiteFirstMoveMade = true;
          _whiteTime += Duration(seconds: widget.incrementSeconds);
        } else {
          _blackFirstMoveMade = true;
          _blackTime += Duration(seconds: widget.incrementSeconds);
        }

        if (isLocalMove) {
          final lastMove = game.history.last.move;
          final promo = lastMove.promotion;
          _sendDataPacket({
            "type": "move",
            "from": chess.Chess.algebraic(lastMove.from),
            "to": chess.Chess.algebraic(lastMove.to),
            "promotion": promo != null ? promo.name : "",
          });
        }

        _lastMoveCount = currentMoveCount;
      }

      if (game.game_over) {
        _isGameOver = true;
        if (game.in_checkmate) {
          final winner = game.turn == chess.Color.WHITE ? "Black" : "White";
          _gameStatusMessage = "Checkmate! $winner wins!";
        } else if (game.in_draw) {
          _gameStatusMessage = "Game Drawn!";
        } else {
          _gameStatusMessage = "Game Over.";
        }
      } else {
        _isGameOver = false;
        final turnStr = game.turn == chess.Color.WHITE ? "White" : "Black";
        _gameStatusMessage = "$turnStr to move";
      }
    });
  }

  void _sendChatMessage() {
    final text = _chatInputController.text.trim();
    if (text.isEmpty) return;

    setState(() {
      _messages.add({
        "user": "You",
        "msg": text,
      });
      _chatInputController.clear();
    });

    _sendDataPacket({
      "type": "chat",
      "message": text,
    });
  }

  void _toggleMic() async {
    if (_room?.localParticipant != null) {
      final newMute = !_micMuted;
      await _room!.localParticipant!.setMicrophoneEnabled(!newMute);
      setState(() {
        _micMuted = newMute;
      });
    }
  }

  void _toggleCamera() async {
    if (_room?.localParticipant != null) {
      final newCamera = !_cameraOn;
      await _room!.localParticipant!.setCameraEnabled(newCamera);
      setState(() {
        _cameraOn = newCamera;
      });
    }
  }

  void _toggleOpponentMute() {
    setState(() {
      _opponentMuted = !_opponentMuted;
      final opponent = _room?.remoteParticipants.values.firstOrNull;
      if (opponent != null) {
        for (final pub in opponent.audioTrackPublications) {
          if (_opponentMuted) {
            pub.unsubscribe();
          } else {
            pub.subscribe();
          }
        }
      }
    });
  }

  Widget _buildVideoFeed({
    required String label,
    required Color activeColor,
    required bool cameraActive,
    required double height,
    required double width,
    required VideoTrack? track,
    bool isMuted = false,
  }) {
    return Container(
      height: height,
      width: width,
      decoration: BoxDecoration(
        color: Colors.black45,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.orange.shade400, width: 1.5),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (cameraActive && track != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: VideoTrackRenderer(
                track,
                fit: VideoViewFit.cover,
              ),
            )
          else
            Icon(
              cameraActive ? Icons.person : Icons.person_off,
              size: min(min(height, width) - 20, 64),
              color: Colors.orange.shade400.withOpacity(0.3),
            ),
          Positioned(
            bottom: 8,
            left: 12,
            child: Text(
              label,
              style: TextStyle(fontSize: 11, color: activeColor, fontWeight: FontWeight.bold),
            ),
          ),
          Positioned(
            top: 8,
            right: 12,
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: cameraActive ? Colors.greenAccent : Colors.redAccent,
                shape: BoxShape.circle,
              ),
            ),
          ),
          if (isMuted)
            Positioned(
              bottom: 8,
              right: 12,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: const BoxDecoration(
                  color: Colors.red,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.volume_off,
                  size: 12,
                  color: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _formatDuration(Duration d) {
    String minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    String seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return "$minutes:$seconds";
  }

  Widget _buildPlayerProfileRow({
    required String name,
    required Duration timer,
    required bool isActive,
    required Color color,
    Widget? middleWidget,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          name,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
        ),
        if (middleWidget != null) middleWidget,
        AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: isActive ? color.withOpacity(0.3) : const Color(0xFF1E293B),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isActive ? color : const Color(0xFF334155),
              width: 2,
            ),
            boxShadow: isActive
                ? [
                    BoxShadow(
                      color: color.withOpacity(0.4),
                      blurRadius: 8,
                      spreadRadius: 1,
                    ),
                  ]
                : [],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isActive) ...[
                Icon(
                  Icons.play_arrow,
                  size: 12,
                  color: color,
                ),
                const SizedBox(width: 4),
              ],
              Icon(
                Icons.access_time_filled,
                size: 13,
                color: isActive ? Colors.white : Colors.white30,
              ),
              const SizedBox(width: 6),
              Text(
                _formatDuration(timer),
                style: TextStyle(
                  fontSize: 13,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.bold,
                  color: isActive ? Colors.white : Colors.white30,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _resign() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Resign Game?', style: TextStyle(color: Colors.white)),
        content: const Text('Are you sure you want to resign the game? Your opponent will win.', style: TextStyle(color: Color(0xFF94A3B8))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              setState(() {
                _isGameOver = true;
                _gameStatusMessage = "Opponent wins (You resigned)";
              });
              _sendAction('resign');
            },
            child: const Text('Resign', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }

  void _offerDraw() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Declare Draw?', style: TextStyle(color: Colors.white)),
        content: const Text('Send a draw offer to your opponent?', style: TextStyle(color: Color(0xFF94A3B8))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _sendAction('draw_offer');
              _showActionNotification("Draw offer sent to opponent.");
            },
            child: const Text('Offer Draw', style: TextStyle(color: Colors.amber)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isConnecting) {
      return Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: const [
              CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF7C3AED)),
              ),
              SizedBox(height: 24),
              Text(
                'Connecting to Chess Stream room...',
                style: TextStyle(
                  fontSize: 16,
                  color: Color(0xFF94A3B8),
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_connectionError != null) {
      return Scaffold(
        backgroundColor: const Color(0xFF0F172A),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.error_outline, color: Colors.redAccent, size: 64),
                const SizedBox(height: 24),
                Text(
                  _connectionError!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 16, color: Colors.white),
                ),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF7C3AED),
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Back to Home'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final bool isWhiteTurn = _boardController.game.turn == chess.Color.WHITE;
    final bool isPortrait = MediaQuery.of(context).orientation == Orientation.portrait;

    return Scaffold(
      body: Container(
        color: const Color(0xFF0F172A),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double totalHeight = constraints.maxHeight;
              final double totalWidth = constraints.maxWidth;
              
              final double netHeight = max(0.0, totalHeight - 72 - 24);

              if (_opponentHeight == null || _lastNetHeight != netHeight || _lastTotalWidth != totalWidth) {
                _opponentHeight = netHeight * 0.24;
                _bottomHeight = netHeight * 0.26;
                _userVideoWidth = totalWidth * 0.45;
                _lastNetHeight = netHeight;
                _lastTotalWidth = totalWidth;
              }

              _opponentHeight = _opponentHeight!.clamp(0.0, netHeight);
              _bottomHeight = _bottomHeight!.clamp(0.0, netHeight);
              _userVideoWidth = _userVideoWidth!.clamp(0.0, totalWidth);

              // Dynamic layout scaling based on chess buttons visibility in landscape
              final double currentOpponentHeight = _showOpponentFeed 
                  ? (isPortrait 
                      ? _opponentHeight! 
                      : (_showChessButtons ? _opponentHeight! : netHeight * 0.16))
                  : 0.0;
              
              final double currentBottomHeight = (_showLocalFeed || _showChat)
                  ? (isPortrait
                      ? _bottomHeight!
                      : (_showChessButtons ? _bottomHeight! : netHeight * 0.16))
                  : 0.0;

              return Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 1. OPPONENT VIDEO FEED
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.fastOutSlowIn,
                        height: currentOpponentHeight,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 250),
                          opacity: _showOpponentFeed ? 1.0 : 0.0,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12.0),
                            child: _buildVideoFeed(
                              label: "Opponent",
                              activeColor: Colors.white,
                              cameraActive: _remoteVideoTrack != null,
                              height: isPortrait 
                                  ? _opponentHeight! 
                                  : (_showChessButtons ? _opponentHeight! : netHeight * 0.16),
                              width: totalWidth - 24,
                              track: _remoteVideoTrack,
                              isMuted: _opponentMuted,
                            ),
                          ),
                        ),
                      ),

                      // HORIZONTAL SLIDER 1
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.fastOutSlowIn,
                        height: _showOpponentFeed ? 12.0 : 0.0,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onVerticalDragUpdate: (details) {
                            setState(() {
                              double newOpponentHeight = _opponentHeight! + details.delta.dy;
                              double remainingHeight = netHeight - newOpponentHeight - ((_showLocalFeed || _showChat) ? _bottomHeight! : 0.0);
                              final double minBoardHeight = isPortrait ? 180.0 : 90.0;
                              final double minOpponentHeight = isPortrait ? 60.0 : 40.0;
                              if (newOpponentHeight > minOpponentHeight && remainingHeight > minBoardHeight) {
                                _opponentHeight = newOpponentHeight;
                              }
                            });
                          },
                          child: Container(
                            height: 12,
                            width: double.infinity,
                            alignment: Alignment.center,
                            child: Container(
                              width: 48,
                              height: 4,
                              decoration: BoxDecoration(
                                color: const Color(0xFF475569),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),

                      // 2. CHESS BOARD CONTAINER CARD (Middle Section)
                      Expanded(
                        child: Container(
                          margin: EdgeInsets.symmetric(
                            horizontal: isPortrait 
                                ? (_showChessButtons ? 12.0 : 4.0) 
                                : 12.0,
                          ),
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: Colors.green.shade400, width: 1.5),
                          ),
                          child: Stack(
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  // Opponent Profile Row
                                  _buildPlayerProfileRow(
                                    name: widget.isHost ? "Opponent (Joiner)" : "Host Player",
                                    timer: _boardOrientation == PlayerColor.white ? _blackTime : _whiteTime,
                                    isActive: (_boardOrientation == PlayerColor.white ? !isWhiteTurn : isWhiteTurn) && !_isGameOver,
                                    color: Colors.purple,
                                  ),
                                  const SizedBox(height: 4),
                                  Center(
                                    child: Text(
                                      _gameStatusMessage,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: _isGameOver ? Colors.redAccent : Colors.greenAccent,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 6),

                                  // Chessboard + responsive controls
                                  Expanded(
                                    child: LayoutBuilder(
                                      builder: (context, chessBoxConstraints) {
                                        final bool isCompact = chessBoxConstraints.maxHeight < 280;
                                        final double spacing = isCompact ? 16.0 : 24.0;
                                        final double btnWidth = isCompact ? 32.0 : 44.0;
                                        final double D = btnWidth + spacing;
                                        final double targetX = totalWidth / 2 - 36.0;

                                        return isPortrait
                                            ? Column(
                                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                                children: [
                                                  Expanded(
                                                    child: Center(
                                                      child: AspectRatio(
                                                        aspectRatio: 1.0,
                                                        child: ClipRRect(
                                                          borderRadius: BorderRadius.circular(8),
                                                          child: ChessBoard(
                                                            controller: _boardController,
                                                            boardColor: BoardColor.orange,
                                                            boardOrientation: _boardOrientation,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  AnimatedContainer(
                                                    duration: const Duration(milliseconds: 300),
                                                    curve: Curves.easeInOut,
                                                    height: _showChessButtons ? (isCompact ? 54.0 : 76.0) : 0.0,
                                                    child: SingleChildScrollView(
                                                      scrollDirection: Axis.horizontal,
                                                      clipBehavior: Clip.none,
                                                      child: ConstrainedBox(
                                                        constraints: BoxConstraints(
                                                          minWidth: chessBoxConstraints.maxWidth,
                                                        ),
                                                        child: Row(
                                                          mainAxisAlignment: MainAxisAlignment.center,
                                                          children: [
                                                            // Resign
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? (targetX + D) : 0.0,
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.flag,
                                                                    label: "Resign",
                                                                    color: Colors.red,
                                                                    onTap: _resign,
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                            SizedBox(width: isCompact ? 16 : 24),
                                                            // Draw
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? targetX : 0.0,
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.handshake,
                                                                    label: "Draw",
                                                                    color: Colors.amber,
                                                                    onTap: _offerDraw,
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                            SizedBox(width: isCompact ? 16 : 24),
                                                            // Flip
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? (targetX - D) : 0.0,
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.flip,
                                                                    label: "Flip",
                                                                    color: Colors.blue,
                                                                    onTap: () {
                                                                      setState(() {
                                                                        _boardOrientation = _boardOrientation == PlayerColor.white
                                                                            ? PlayerColor.black
                                                                            : PlayerColor.white;
                                                                      });
                                                                    },
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              )
                                            : Row(
                                                children: [
                                                  Expanded(
                                                    flex: 5,
                                                    child: Center(
                                                      child: AspectRatio(
                                                        aspectRatio: 1.0,
                                                        child: ClipRRect(
                                                          borderRadius: BorderRadius.circular(8),
                                                          child: ChessBoard(
                                                            controller: _boardController,
                                                            boardColor: BoardColor.orange,
                                                            boardOrientation: _boardOrientation,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 8),

                                                  // Landscape Chess buttons
                                                  AnimatedContainer(
                                                    duration: const Duration(milliseconds: 300),
                                                    curve: Curves.easeInOut,
                                                    width: _showChessButtons ? (isCompact ? 48.0 : 68.0) : 0.0,
                                                    child: SingleChildScrollView(
                                                      clipBehavior: Clip.none,
                                                      child: ConstrainedBox(
                                                        constraints: BoxConstraints(
                                                          minHeight: chessBoxConstraints.maxHeight,
                                                        ),
                                                        child: Column(
                                                          mainAxisAlignment: MainAxisAlignment.center,
                                                          crossAxisAlignment: CrossAxisAlignment.center,
                                                          children: [
                                                            // Resign
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                !_showChessButtons ? (2 * D) : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.flag,
                                                                    label: "Resign",
                                                                    color: Colors.red,
                                                                    onTap: _resign,
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                            SizedBox(height: isCompact ? 8 : 12),
                                                            // Draw
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                !_showChessButtons ? D : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.handshake,
                                                                    label: "Draw",
                                                                    color: Colors.amber,
                                                                    onTap: _offerDraw,
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                            SizedBox(height: isCompact ? 8 : 12),
                                                            // Flip
                                                            AnimatedContainer(
                                                              duration: const Duration(milliseconds: 300),
                                                              curve: Curves.easeInOut,
                                                              transform: Matrix4.translationValues(
                                                                !_showChessButtons ? -44.0 : 0.0,
                                                                !_showChessButtons ? 0.0 : 0.0,
                                                                0.0,
                                                              ),
                                                              child: AnimatedOpacity(
                                                                duration: const Duration(milliseconds: 250),
                                                                opacity: !_showChessButtons ? 0.0 : 1.0,
                                                                child: AnimatedScale(
                                                                  duration: const Duration(milliseconds: 300),
                                                                  scale: !_showChessButtons ? 0.0 : 1.0,
                                                                  child: BubbleButton(
                                                                    icon: Icons.flip,
                                                                    label: "Flip",
                                                                    color: Colors.blue,
                                                                    onTap: () {
                                                                      setState(() {
                                                                        _boardOrientation = _boardOrientation == PlayerColor.white
                                                                            ? PlayerColor.black
                                                                            : PlayerColor.white;
                                                                      });
                                                                    },
                                                                    compact: isCompact,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              );
                                      },
                                    ),
                                  ),
                                  const SizedBox(height: 6),

                                  // Your Profile Row
                                  _buildPlayerProfileRow(
                                    name: "You (${widget.playerColor.toUpperCase()})",
                                    timer: _boardOrientation == PlayerColor.white ? _whiteTime : _blackTime,
                                    isActive: (_boardOrientation == PlayerColor.white ? isWhiteTurn : !isWhiteTurn) && !_isGameOver,
                                    color: const Color(0xFF06B6D4),
                                    middleWidget: BubbleButton(
                                      icon: Icons.keyboard_arrow_down,
                                      label: _showChessButtons ? "Hide" : "Show",
                                      color: const Color(0xFF64748B),
                                      onTap: () {
                                        setState(() {
                                          _showChessButtons = !_showChessButtons;
                                        });
                                      },
                                      compact: true,
                                      rotateTurns: _showChessButtons ? 0.0 : 0.5,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),

                      // HORIZONTAL SLIDER 2
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.fastOutSlowIn,
                        height: (_showLocalFeed || _showChat) ? 12.0 : 0.0,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onVerticalDragUpdate: (details) {
                            setState(() {
                              double newBottomHeight = _bottomHeight! - details.delta.dy;
                              double remainingHeight = netHeight - (_showOpponentFeed ? _opponentHeight! : 0.0) - newBottomHeight;
                              final double minBoardHeight = isPortrait ? 180.0 : 90.0;
                              final double minBottomHeight = isPortrait ? 60.0 : 40.0;
                              if (newBottomHeight > minBottomHeight && remainingHeight > minBoardHeight) {
                                _bottomHeight = newBottomHeight;
                              }
                            });
                          },
                          child: Container(
                            height: 12,
                            width: double.infinity,
                            alignment: Alignment.center,
                            child: Container(
                              width: 48,
                              height: 4,
                              decoration: BoxDecoration(
                                color: const Color(0xFF475569),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),

                      // 3. BOTTOM SECTION
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.fastOutSlowIn,
                        height: currentBottomHeight,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 250),
                          opacity: (_showLocalFeed || _showChat) ? 1.0 : 0.0,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12.0),
                            child: Row(
                              children: [
                                // User Video Feed Box
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 350),
                                  curve: Curves.fastOutSlowIn,
                                  width: _showLocalFeed
                                      ? (_showChat ? _userVideoWidth! : (totalWidth - 24))
                                      : 0.0,
                                  height: currentBottomHeight,
                                  clipBehavior: Clip.hardEdge,
                                  decoration: const BoxDecoration(),
                                  child: AnimatedOpacity(
                                    duration: const Duration(milliseconds: 250),
                                    opacity: _showLocalFeed ? 1.0 : 0.0,
                                    child: _buildVideoFeed(
                                      label: "Local Feed",
                                      activeColor: const Color(0xFF06B6D4),
                                      cameraActive: _cameraOn,
                                      height: currentBottomHeight,
                                      width: _showChat ? _userVideoWidth! : (totalWidth - 24),
                                      track: _localVideoTrack,
                                    ),
                                  ),
                                ),

                                // VERTICAL SLIDER
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 350),
                                  curve: Curves.fastOutSlowIn,
                                  width: (_showLocalFeed && _showChat) ? 12.0 : 0.0,
                                  height: currentBottomHeight,
                                  clipBehavior: Clip.hardEdge,
                                  decoration: const BoxDecoration(),
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.translucent,
                                    onHorizontalDragUpdate: (details) {
                                      setState(() {
                                        double newUserVideoWidth = _userVideoWidth! + details.delta.dx;
                                        if (newUserVideoWidth > 60 && totalWidth - newUserVideoWidth > 100) {
                                          _userVideoWidth = newUserVideoWidth;
                                        }
                                      });
                                    },
                                    child: Container(
                                      width: 12,
                                      height: double.infinity,
                                      alignment: Alignment.center,
                                      child: Container(
                                        width: 4,
                                        height: 32,
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF475569),
                                          borderRadius: BorderRadius.circular(2),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),

                                // Miniature Chat Window Box
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 350),
                                  curve: Curves.fastOutSlowIn,
                                  width: _showChat
                                      ? (_showLocalFeed
                                          ? (totalWidth - 24 - _userVideoWidth! - 12)
                                          : (totalWidth - 24))
                                      : 0.0,
                                  height: currentBottomHeight,
                                  clipBehavior: Clip.hardEdge,
                                  decoration: const BoxDecoration(),
                                  child: AnimatedOpacity(
                                    duration: const Duration(milliseconds: 250),
                                    opacity: _showChat ? 1.0 : 0.0,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1E293B),
                                        borderRadius: BorderRadius.circular(16),
                                        border: Border.all(color: Colors.purple.shade400, width: 1.5),
                                      ),
                                      padding: const EdgeInsets.all(8),
                                      child: Stack(
                                        children: [
                                          Column(
                                            crossAxisAlignment: CrossAxisAlignment.stretch,
                                            children: [
                                              Row(
                                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                                children: [
                                                  const Text(
                                                    "Lobby Chat",
                                                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white70),
                                                  ),
                                                  Text(
                                                    "Room ID: ${widget.roomId}",
                                                    style: const TextStyle(fontSize: 9, color: Colors.white30, fontFamily: 'monospace'),
                                                  ),
                                                ],
                                              ),
                                              const Divider(height: 8, color: Colors.white10),
                                              Expanded(
                                                child: ListView.builder(
                                                  itemCount: _messages.length,
                                                  reverse: true,
                                                  itemBuilder: (context, index) {
                                                    final msg = _messages[_messages.length - 1 - index];
                                                    final isSelf = msg['user'] == 'You';
                                                    return Padding(
                                                      padding: const EdgeInsets.symmetric(vertical: 2.0),
                                                      child: Text.rich(
                                                        TextSpan(
                                                          children: [
                                                            TextSpan(
                                                              text: "${msg['user']}: ",
                                                              style: TextStyle(
                                                                fontWeight: FontWeight.bold,
                                                                fontSize: 10,
                                                                color: isSelf ? const Color(0xFF06B6D4) : Colors.purpleAccent,
                                                              ),
                                                            ),
                                                            TextSpan(
                                                              text: msg['msg'] ?? '',
                                                              style: const TextStyle(fontSize: 10, color: Colors.white70),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    );
                                                  },
                                                ),
                                              ),
                                            ],
                                          ),
                                          Positioned(
                                            top: 0,
                                            right: 0,
                                            child: GestureDetector(
                                              onTap: _showExpandedChat,
                                              child: Container(
                                                width: 18,
                                                height: 18,
                                                decoration: const BoxDecoration(
                                                  color: Colors.grey,
                                                  shape: BoxShape.circle,
                                                ),
                                                child: const Icon(
                                                  Icons.open_in_full,
                                                  size: 10,
                                                  color: Colors.black,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      
                      const SizedBox(height: 8),

                      // 4. SESSION CONTROL BAR
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8.0),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _buildToolbarButton(
                              icon: _micMuted ? Icons.mic_off : Icons.mic,
                              activeColor: _micMuted ? Colors.red : const Color(0xFF7C3AED),
                              onTap: _toggleMic,
                            ),
                            const SizedBox(width: 18),
                            _buildToolbarButton(
                              icon: _cameraOn ? Icons.videocam : Icons.videocam_off,
                              activeColor: _cameraOn ? const Color(0xFF06B6D4) : Colors.red,
                              onTap: _toggleCamera,
                            ),
                            const SizedBox(width: 18),
                            _buildToolbarButton(
                              icon: Icons.call_end,
                              activeColor: Colors.red,
                              onTap: () {
                                Navigator.pop(context);
                              },
                            ),
                            const SizedBox(width: 18),
                            _buildToolbarButton(
                              icon: Icons.more_horiz,
                              activeColor: _showPopover ? const Color(0xFF06B6D4) : const Color(0xFF475569),
                              onTap: () {
                                setState(() {
                                  _showPopover = !_showPopover;
                                });
                              },
                            ),
                          ],
                        ),
                      )
                    ],
                  ),

                  // -----------------------------------------------------------
                  // CUSTOM POPOVER DIALOG OVERLAY
                  // -----------------------------------------------------------
                  if (_showPopover) ...[
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: () {
                          setState(() {
                            _showPopover = false;
                          });
                        },
                        child: Container(color: Colors.transparent),
                      ),
                    ),
                    Positioned(
                      bottom: 66,
                      right: (totalWidth / 2 - 209).clamp(16.0, totalWidth - 236.0),
                      child: Builder(
                        builder: (context) {
                          final double rightOffset = (totalWidth / 2 - 209).clamp(16.0, totalWidth - 236.0);
                          final double arrowX = rightOffset + 319 - totalWidth / 2;
                          return Material(
                            color: Colors.transparent,
                            child: CustomPaint(
                              painter: SpeechBubblePainter(
                                color: const Color(0xFF1E293B),
                                borderColor: const Color(0xFF334155),
                                arrowX: arrowX,
                                arrowWidth: 16,
                                arrowHeight: 10,
                                borderRadius: 12,
                              ),
                              child: Container(
                                width: 220,
                                padding: const EdgeInsets.only(top: 8, bottom: 18),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _buildPopoverItem(
                                      icon: _showOpponentFeed ? Icons.visibility : Icons.visibility_off,
                                      name: "Opponent Video",
                                      isActive: _showOpponentFeed,
                                      onTap: () {
                                        setState(() {
                                          _showOpponentFeed = !_showOpponentFeed;
                                        });
                                      },
                                    ),
                                    const Divider(height: 1, color: Colors.white10),
                                    _buildPopoverItem(
                                      icon: _opponentMuted ? Icons.volume_off : Icons.volume_up,
                                      name: "Mute Opponent",
                                      isActive: _opponentMuted,
                                      onTap: _toggleOpponentMute,
                                    ),
                                    const Divider(height: 1, color: Colors.white10),
                                    _buildPopoverItem(
                                      icon: _showLocalFeed ? Icons.visibility : Icons.visibility_off,
                                      name: "Local Video",
                                      isActive: _showLocalFeed,
                                      onTap: () {
                                        setState(() {
                                          _showLocalFeed = !_showLocalFeed;
                                        });
                                      },
                                    ),
                                    const Divider(height: 1, color: Colors.white10),
                                    _buildPopoverItem(
                                      icon: _showChat ? Icons.visibility : Icons.visibility_off,
                                      name: "Lobby Chat",
                                      isActive: _showChat,
                                      onTap: () {
                                        setState(() {
                                          _showChat = !_showChat;
                                        });
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildPopoverItem({
    required IconData icon,
    required String name,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
        child: Row(
          children: [
            Icon(
              icon,
              size: 16,
              color: isActive ? const Color(0xFF06B6D4) : Colors.white30,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                name,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: isActive ? Colors.white : Colors.white30,
                ),
              ),
            ),
            if (isActive)
              const Icon(
                Icons.check,
                size: 14,
                color: Colors.greenAccent,
              ),
          ],
        ),
      ),
    );
  }


  Widget _buildToolbarButton({
    required IconData icon,
    required Color activeColor,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: activeColor.withOpacity(0.2),
          shape: BoxShape.circle,
          border: Border.all(color: activeColor, width: 1.5),
          boxShadow: [
            BoxShadow(
              color: activeColor.withOpacity(0.1),
              blurRadius: 8,
            ),
          ],
        ),
        child: Icon(icon, size: 22, color: Colors.white),
      ),
    );
  }

  void _showExpandedChat() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1E293B),
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter modalState) {
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom,
                left: 16,
                right: 16,
                top: 16,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        "Lobby Conversation",
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      )
                    ],
                  ),
                  const Divider(color: Colors.white10),
                  SizedBox(
                    height: 250,
                    child: ListView.builder(
                      itemCount: _messages.length,
                      itemBuilder: (context, index) {
                        final msg = _messages[index];
                        final isSelf = msg['user'] == 'You';
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4.0),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: "${msg['user']}: ",
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                    color: isSelf ? const Color(0xFF06B6D4) : Colors.purpleAccent,
                                  ),
                                ),
                                TextSpan(
                                  text: msg['msg'] ?? '',
                                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12.0),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _chatInputController,
                            decoration: const InputDecoration(
                              hintText: 'Send a message to opponent...',
                              border: OutlineInputBorder(),
                              contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () {
                            if (_chatInputController.text.trim().isNotEmpty) {
                              _sendChatMessage();
                              modalState(() {}); // rebuild bottom sheet
                              setState(() {}); // rebuild behind screen
                            }
                          },
                          child: const Icon(Icons.send),
                        )
                      ],
                    ),
                  )
                ],
              ),
            );
          },
        );
      },
    );
  }
}
